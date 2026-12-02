#!/usr/bin/env swift
import CoreGraphics
import CoreMedia
import CoreVideo
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import VideoToolbox

// Extraction and placement use the same straight-RGBA matte as build_miko_spritesheet.swift.
enum BuilderError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}

struct RGBAImage {
    let width: Int
    let height: Int
    var pixels: [UInt8] // straight RGBA8, top-down

    func cropped(x: Int, y: Int, w: Int, h: Int) -> RGBAImage {
        var out = [UInt8](repeating: 0, count: w * h * 4)
        for row in 0..<h {
            let srcOffset = ((y + row) * width + x) * 4
            let dstOffset = row * w * 4
            out.replaceSubrange(dstOffset..<(dstOffset + w * 4), with: pixels[srcOffset..<(srcOffset + w * 4)])
        }
        return RGBAImage(width: w, height: h, pixels: out)
    }
}

struct IntRect {
    var minX: Int
    var minY: Int
    var maxX: Int // inclusive
    var maxY: Int // inclusive
    var width: Int { maxX - minX + 1 }
    var height: Int { maxY - minY + 1 }
}

struct ExtractedFrame {
    var image: RGBAImage
    let fullBBox: IntRect
    let mainBodyBBox: IntRect
    let headCenterX: Double
    let headTopY: Double
    let mainBodyBottomY: Double
    let enclosedHolesRemoved: Int
}

func loadRGBADecoded(at url: URL) throws -> RGBAImage {
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw BuilderError.message("Missing image file: \(url.path)")
    }
    guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        throw BuilderError.message("Failed to decode image at \(url.path)")
    }
    return try rgbaImage(from: cg)
}

func rgbaImage(from cg: CGImage) throws -> RGBAImage {
    let width = cg.width
    let height = cg.height
    let bytesPerRow = width * 4
    var buf = [UInt8](repeating: 0, count: bytesPerRow * height)
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
        throw BuilderError.message("Unable to create sRGB color space")
    }
    let ok = buf.withUnsafeMutableBytes { raw -> Bool in
        guard let ctx = CGContext(
            data: raw.baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.interpolationQuality = .none
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }
    guard ok else {
        throw BuilderError.message("Failed to render decoded image")
    }
    // Un-premultiply (source JPEGs are opaque alpha=255 anyway)
    for i in stride(from: 0, to: buf.count, by: 4) {
        let a = Int(buf[i + 3])
        if a > 0 && a < 255 {
            buf[i] = UInt8(min(255, (Int(buf[i]) * 255 + a / 2) / a))
            buf[i + 1] = UInt8(min(255, (Int(buf[i + 1]) * 255 + a / 2) / a))
            buf[i + 2] = UInt8(min(255, (Int(buf[i + 2]) * 255 + a / 2) / a))
        }
    }
    return RGBAImage(width: width, height: height, pixels: buf)
}

func colorDistance(_ r: Double, _ g: Double, _ b: Double, _ br: Double, _ bg: Double, _ bb: Double) -> Double {
    let dr = r - br
    let dg = g - bg
    let db = b - bb
    return sqrt(dr * dr + dg * dg + db * db)
}

/// Finds the quietest seam row/column near nominal split to avoid ever slicing an overlapping hair/ear pixel.
func findBestSeamX(in img: RGBAImage, nominalX: Int, searchRadius: Int, bg: (Double, Double, Double)) -> Int {
    let lo = max(1, nominalX - searchRadius)
    let hi = min(img.width - 2, nominalX + searchRadius)
    var bestX = nominalX
    var bestPenalty = Double.infinity
    for x in lo...hi {
        var nonBg = 0
        for y in 0..<img.height {
            let idx = (y * img.width + x) * 4
            let d = colorDistance(Double(img.pixels[idx]), Double(img.pixels[idx + 1]), Double(img.pixels[idx + 2]), bg.0, bg.1, bg.2)
            if d > 28.0 { nonBg += 1 }
        }
        let penalty = Double(nonBg) * 100.0 + Double(abs(x - nominalX)) * 0.1
        if penalty < bestPenalty {
            bestPenalty = penalty
            bestX = x
        }
    }
    return bestX
}

func findBestSeamY(in img: RGBAImage, nominalY: Int, searchRadius: Int, bg: (Double, Double, Double)) -> Int {
    let lo = max(1, nominalY - searchRadius)
    let hi = min(img.height - 2, nominalY + searchRadius)
    var bestY = nominalY
    var bestPenalty = Double.infinity
    for y in lo...hi {
        var nonBg = 0
        for x in 0..<img.width {
            let idx = (y * img.width + x) * 4
            let d = colorDistance(Double(img.pixels[idx]), Double(img.pixels[idx + 1]), Double(img.pixels[idx + 2]), bg.0, bg.1, bg.2)
            if d > 28.0 { nonBg += 1 }
        }
        let penalty = Double(nonBg) * 100.0 + Double(abs(y - nominalY)) * 0.1
        if penalty < bestPenalty {
            bestPenalty = penalty
            bestY = y
        }
    }
    return bestY
}

func estimateCornerBG(of img: RGBAImage) -> (Double, Double, Double) {
    var rs: [Int] = []
    var gs: [Int] = []
    var bs: [Int] = []
    let patch = min(8, min(img.width, img.height) / 4)
    let corners = [
        (0, 0),
        (img.width - patch, 0),
        (0, img.height - patch),
        (img.width - patch, img.height - patch),
    ]
    for (cx, cy) in corners {
        for dy in 0..<patch {
            for dx in 0..<patch {
                let idx = ((cy + dy) * img.width + (cx + dx)) * 4
                rs.append(Int(img.pixels[idx]))
                gs.append(Int(img.pixels[idx + 1]))
                bs.append(Int(img.pixels[idx + 2]))
            }
        }
    }
    rs.sort(); gs.sort(); bs.sort()
    let mid = rs.count / 2
    return (Double(rs[mid]), Double(gs[mid]), Double(bs[mid]))
}

/// Removes exterior `#E6ECF5` background + enclosed cool-gray background pockets (e.g. between legs/arms),
/// applies anti-aliased edge decontamination for halo-free dark-mode rendering, and computes alignment metrics.
func extractTransparentFrame(from cell: RGBAImage, label: String) throws -> ExtractedFrame {
    let w = cell.width
    let h = cell.height
    let count = w * h
    let (bgR, bgG, bgB) = estimateCornerBG(of: cell)

    var dists = [Double](repeating: 0, count: count)
    for p in 0..<count {
        let i = p * 4
        dists[p] = colorDistance(Double(cell.pixels[i]), Double(cell.pixels[i + 1]), Double(cell.pixels[i + 2]), bgR, bgG, bgB)
    }

    // 1. Exterior BFS flood-fill from cell edges
    var isBG = [Bool](repeating: false, count: count)
    var queue = [Int]()
    queue.reserveCapacity(count / 2)
    let extThreshold = 26.0

    func seed(_ x: Int, _ y: Int) {
        let p = y * w + x
        if !isBG[p] && dists[p] <= extThreshold {
            isBG[p] = true
            queue.append(p)
        }
    }
    for x in 0..<w { seed(x, 0); seed(x, h - 1) }
    for y in 0..<h { seed(0, y); seed(w - 1, y) }

    var head = 0
    while head < queue.count {
        let p = queue[head]; head += 1
        let x = p % w
        let y = p / w
        if x > 0     { let n = p - 1; if !isBG[n] && dists[n] <= extThreshold { isBG[n] = true; queue.append(n) } }
        if x + 1 < w { let n = p + 1; if !isBG[n] && dists[n] <= extThreshold { isBG[n] = true; queue.append(n) } }
        if y > 0     { let n = p - w; if !isBG[n] && dists[n] <= extThreshold { isBG[n] = true; queue.append(n) } }
        if y + 1 < h { let n = p + w; if !isBG[n] && dists[n] <= extThreshold { isBG[n] = true; queue.append(n) } }
    }

    // 2. Interior enclosed background pocket detection (gaps between legs, armpits, twin-tail/hood/tail gap, mug handle, `?` loop).
    // Background is cool gray-blue (#E6ECF5, B > R + 5), strictly distinct from warm cream hoodie (#FBF7E9, R > B + 10),
    // mint sleeves (#A6E4D4, d > 60), white sock stripes (warm white R >= B), and tiny eye specular glints (R ≈ G ≈ B, d > 25).
    var visitedPocket = [Bool](repeating: false, count: count)
    var enclosedHolesRemoved = 0
    let pocketDistLimit = 26.0

    for start in 0..<count {
        if isBG[start] || visitedPocket[start] || dists[start] > pocketDistLimit { continue }

        var comp = [Int]()
        var bfs = [start]
        visitedPocket[start] = true
        var bi = 0
        var sumR = 0.0, sumG = 0.0, sumB = 0.0
        var coreCloseCount = 0

        while bi < bfs.count {
            let p = bfs[bi]; bi += 1
            comp.append(p)
            let pi = p * 4
            sumR += Double(cell.pixels[pi])
            sumG += Double(cell.pixels[pi + 1])
            sumB += Double(cell.pixels[pi + 2])
            if dists[p] <= 14.0 { coreCloseCount += 1 }
            let x = p % w
            let y = p / w
            let neighbors = [
                x > 0 ? p - 1 : -1,
                x + 1 < w ? p + 1 : -1,
                y > 0 ? p - w : -1,
                y + 1 < h ? p + w : -1,
            ]
            for n in neighbors where n >= 0 {
                if !isBG[n] && !visitedPocket[n] && dists[n] <= pocketDistLimit {
                    visitedPocket[n] = true
                    bfs.append(n)
                }
            }
        }

        let area = comp.count
        guard area >= 45 else { continue }
        let meanR = sumR / Double(area)
        let meanG = sumG / Double(area)
        let meanB = sumB / Double(area)
        let meanDist = colorDistance(meanR, meanG, meanB, bgR, bgG, bgB)
        // Cool gray-blue background match: mean color closely matches corner BG and retains cool B > R tint.
        let isCoolBGMatch = meanDist <= 18.0 && (meanB - meanR) >= 3.0 && coreCloseCount >= max(8, area / 4)
        if isCoolBGMatch {
            for p in comp { isBG[p] = true }
            enclosedHolesRemoved += 1
        }
    }

    // 3. Anti-aliased edge matting & RGB color decontamination (prevents pale fringe on macOS Dark Mode!)
    var outPixels = cell.pixels
    for p in 0..<count {
        if isBG[p] {
            outPixels[p * 4] = 0
            outPixels[p * 4 + 1] = 0
            outPixels[p * 4 + 2] = 0
            outPixels[p * 4 + 3] = 0
        }
    }

    // Compute 1-pixel and 2-pixel distance ring from background
    var bgDistRing = [UInt8](repeating: 3, count: count)
    for p in 0..<count where isBG[p] { bgDistRing[p] = 0 }
    for ring in UInt8(1)...UInt8(2) {
        let prev = ring - 1
        for y in 0..<h {
            for x in 0..<w {
                let p = y * w + x
                if bgDistRing[p] <= prev { continue }
                var touches = false
                for dy in -1...1 {
                    let ny = y + dy
                    if ny < 0 || ny >= h { continue }
                    for dx in -1...1 {
                        let nx = x + dx
                        if nx < 0 || nx >= w { continue }
                        if bgDistRing[ny * w + nx] == prev {
                            touches = true
                            break
                        }
                    }
                    if touches { break }
                }
                if touches { bgDistRing[p] = ring }
            }
        }
    }

    // Decontaminate pixels on the 1-2px silhouette fringe where anti-aliased dark-cocoa outline blends with #E6ECF5.
    let cocoaR = 71.0, cocoaG = 45.0, cocoaB = 43.0
    for p in 0..<count {
        let ring = bgDistRing[p]
        guard ring == 1 || ring == 2 else { continue }
        let idx = p * 4
        let r = Double(cell.pixels[idx])
        let g = Double(cell.pixels[idx + 1])
        let b = Double(cell.pixels[idx + 2])
        let d = dists[p]

        // Soft matte ramp for pale fringe pixels adjacent to background
        let maxFringeDist = (ring == 1) ? 135.0 : 65.0
        if d < maxFringeDist {
            // Project pixel color onto the segment from BG -> DarkCocoa outline to estimate true alpha coverage
            let vr = cocoaR - bgR
            let vg = cocoaG - bgG
            let vb = cocoaB - bgB
            let vLenSq = vr * vr + vg * vg + vb * vb
            let proj = ((r - bgR) * vr + (g - bgG) * vg + (b - bgB) * vb) / max(1.0, vLenSq)
            let clampedProj = max(0.0, min(1.0, proj))

            // Measure perpendicular deviation from the BG->Cocoa line (colored accents like sparkles/hearts deviate further)
            let pr = bgR + clampedProj * vr
            let pg = bgG + clampedProj * vg
            let pb = bgB + clampedProj * vb
            let perpDist = colorDistance(r, g, b, pr, pg, pb)

            if perpDist < 38.0 {
                // Outline anti-aliased fringe: map coverage cleanly and remove BG tint!
                let alphaF: Double
                if ring == 1 {
                    alphaF = max(0.0, min(1.0, (clampedProj - 0.14) / 0.72))
                } else {
                    alphaF = max(0.0, min(1.0, (clampedProj - 0.06) / 0.55))
                }
                if alphaF < 0.08 {
                    outPixels[idx] = 0; outPixels[idx + 1] = 0; outPixels[idx + 2] = 0; outPixels[idx + 3] = 0
                } else {
                    // Un-blend BG color cleanly toward true dark cocoa outline
                    let cleanR = max(0.0, min(255.0, (r - (1.0 - alphaF) * bgR) / alphaF))
                    let cleanG = max(0.0, min(255.0, (g - (1.0 - alphaF) * bgG) / alphaF))
                    let cleanB = max(0.0, min(255.0, (b - (1.0 - alphaF) * bgB) / alphaF))
                    // Slight blend toward cocoa prevents noisy high-frequency JPEG artifacts on faint fringe
                    let blend = (1.0 - alphaF) * 0.45
                    outPixels[idx]     = UInt8(round(cleanR * (1.0 - blend) + cocoaR * blend))
                    outPixels[idx + 1] = UInt8(round(cleanG * (1.0 - blend) + cocoaG * blend))
                    outPixels[idx + 2] = UInt8(round(cleanB * (1.0 - blend) + cocoaB * blend))
                    outPixels[idx + 3] = UInt8(round(alphaF * 255.0))
                }
            } else if ring == 1 && d < 52.0 {
                // Non-cocoa light colored fringe (e.g. yellow sparkle or coral heart edge)
                let alphaF = max(0.0, min(1.0, (d - 16.0) / 36.0))
                if alphaF < 0.10 {
                    outPixels[idx] = 0; outPixels[idx + 1] = 0; outPixels[idx + 2] = 0; outPixels[idx + 3] = 0
                } else {
                    outPixels[idx]     = UInt8(round(max(0.0, min(255.0, (r - (1.0 - alphaF) * bgR) / alphaF))))
                    outPixels[idx + 1] = UInt8(round(max(0.0, min(255.0, (g - (1.0 - alphaF) * bgG) / alphaF))))
                    outPixels[idx + 2] = UInt8(round(max(0.0, min(255.0, (b - (1.0 - alphaF) * bgB) / alphaF))))
                    outPixels[idx + 3] = UInt8(round(alphaF * 255.0))
                }
            }
        }
    }

    // 4. Connected components on foreground: remove tiny <10px JPEG dust specks & identify main character body
    var visitedFG = [Bool](repeating: false, count: count)
    struct FGComp {
        let pixels: [Int]
        let rect: IntRect
    }
    var comps = [FGComp]()
    for start in 0..<count {
        if visitedFG[start] || outPixels[start * 4 + 3] < 24 { continue }
        var compPixels = [Int]()
        var bfs = [start]
        visitedFG[start] = true
        var bi = 0
        var minX = w, minY = h, maxX = 0, maxY = 0
        while bi < bfs.count {
            let p = bfs[bi]; bi += 1
            compPixels.append(p)
            let x = p % w
            let y = p / w
            if x < minX { minX = x }; if x > maxX { maxX = x }
            if y < minY { minY = y }; if y > maxY { maxY = y }
            for dy in -1...1 {
                let ny = y + dy
                if ny < 0 || ny >= h { continue }
                for dx in -1...1 {
                    let nx = x + dx
                    if nx < 0 || nx >= w { continue }
                    let n = ny * w + nx
                    if !visitedFG[n] && outPixels[n * 4 + 3] >= 24 {
                        visitedFG[n] = true
                        bfs.append(n)
                    }
                }
            }
        }
        if compPixels.count < 10 {
            for p in compPixels {
                outPixels[p * 4] = 0; outPixels[p * 4 + 1] = 0; outPixels[p * 4 + 2] = 0; outPixels[p * 4 + 3] = 0
            }
        } else {
            comps.append(FGComp(pixels: compPixels, rect: IntRect(minX: minX, minY: minY, maxX: maxX, maxY: maxY)))
        }
    }

    guard let mainBody = comps.max(by: { $0.pixels.count < $1.pixels.count }) else {
        throw BuilderError.message("\(label): extracted frame is completely empty!")
    }

    var fullMinX = w, fullMinY = h, fullMaxX = 0, fullMaxY = 0
    for c in comps {
        fullMinX = min(fullMinX, c.rect.minX)
        fullMinY = min(fullMinY, c.rect.minY)
        fullMaxX = max(fullMaxX, c.rect.maxX)
        fullMaxY = max(fullMaxY, c.rect.maxY)
    }

    // Compute horizontal center-of-mass of the head band (14%..46% of main body height — immune to swinging tail!)
    let bodyRect = mainBody.rect
    let bandTop = bodyRect.minY + Int(Double(bodyRect.height) * 0.14)
    let bandBot = bodyRect.minY + Int(Double(bodyRect.height) * 0.46)
    var sumX = 0.0
    var sumCount = 0.0
    for p in mainBody.pixels {
        let y = p / w
        if y >= bandTop && y <= bandBot {
            sumX += Double(p % w)
            sumCount += 1.0
        }
    }
    let headCenterX = sumCount > 0 ? (sumX / sumCount) : Double(bodyRect.minX + bodyRect.maxX) * 0.5

    return ExtractedFrame(
        image: RGBAImage(width: w, height: h, pixels: outPixels),
        fullBBox: IntRect(minX: fullMinX, minY: fullMinY, maxX: fullMaxX, maxY: fullMaxY),
        mainBodyBBox: bodyRect,
        headCenterX: headCenterX,
        headTopY: Double(bodyRect.minY),
        mainBodyBottomY: Double(bodyRect.maxY),
        enclosedHolesRemoved: enclosedHolesRemoved
    )
}

func makeCGImage(from img: RGBAImage, colorSpace: CGColorSpace) throws -> CGImage {
    let bytesPerRow = img.width * 4
    let data = Data(img.pixels)
    guard let provider = CGDataProvider(data: data as CFData),
          let cg = CGImage(
              width: img.width,
              height: img.height,
              bitsPerComponent: 8,
              bitsPerPixel: 32,
              bytesPerRow: bytesPerRow,
              space: colorSpace,
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
              provider: provider,
              decode: nil,
              shouldInterpolate: true,
              intent: .defaultIntent
          ) else {
        throw BuilderError.message("Failed to create CGImage")
    }
    return cg
}

/// Renders an extracted transparent frame into a straight-RGBA8 buffer at exact scale and position.
func renderPlacedFrame(
    _ extracted: ExtractedFrame,
    scale: Double,
    offsetX: Double,
    offsetY: Double,
    canvasSize: Int,
    colorSpace: CGColorSpace
) throws -> [UInt8] {
    let crop = extracted.image.cropped(
        x: extracted.fullBBox.minX,
        y: extracted.fullBBox.minY,
        w: extracted.fullBBox.width,
        h: extracted.fullBBox.height
    )
    // Premultiply crop before high-quality CoreGraphics resampling so transparent pixels never bleed RGB!
    var premulCrop = crop.pixels
    for i in stride(from: 0, to: premulCrop.count, by: 4) {
        let a = Int(premulCrop[i + 3])
        if a == 0 {
            premulCrop[i] = 0; premulCrop[i + 1] = 0; premulCrop[i + 2] = 0
        } else if a < 255 {
            premulCrop[i]     = UInt8((Int(premulCrop[i]) * a + 127) / 255)
            premulCrop[i + 1] = UInt8((Int(premulCrop[i + 1]) * a + 127) / 255)
            premulCrop[i + 2] = UInt8((Int(premulCrop[i + 2]) * a + 127) / 255)
        }
    }
    let cropData = Data(premulCrop)
    guard let provider = CGDataProvider(data: cropData as CFData),
          let srcCG = CGImage(
              width: crop.width,
              height: crop.height,
              bitsPerComponent: 8,
              bitsPerPixel: 32,
              bytesPerRow: crop.width * 4,
              space: colorSpace,
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
              provider: provider,
              decode: nil,
              shouldInterpolate: true,
              intent: .defaultIntent
          ) else {
        throw BuilderError.message("Failed to build premultiplied crop CGImage")
    }

    let bytesPerRow = canvasSize * 4
    var canvas = [UInt8](repeating: 0, count: bytesPerRow * canvasSize)
    let drawW = Double(crop.width) * scale
    let drawH = Double(crop.height) * scale
    // CoreGraphics context has bottom-left origin; convert top-down offsetY to bottom-left y.
    let cgY = Double(canvasSize) - (offsetY + drawH)

    let ok = canvas.withUnsafeMutableBytes { raw -> Bool in
        guard let ctx = CGContext(
            data: raw.baseAddress,
            width: canvasSize,
            height: canvasSize,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.interpolationQuality = .high
        ctx.setShouldAntialias(true)
        ctx.draw(srcCG, in: CGRect(x: offsetX, y: cgY, width: drawW, height: drawH))
        return true
    }
    guard ok else {
        throw BuilderError.message("Failed to draw placed frame into canvas")
    }

    // Un-premultiply back to straight RGBA8
    for i in stride(from: 0, to: canvas.count, by: 4) {
        let a = Int(canvas[i + 3])
        if a == 0 {
            canvas[i] = 0; canvas[i + 1] = 0; canvas[i + 2] = 0
        } else if a < 255 {
            canvas[i]     = UInt8(min(255, (Int(canvas[i]) * 255 + a / 2) / a))
            canvas[i + 1] = UInt8(min(255, (Int(canvas[i + 1]) * 255 + a / 2) / a))
            canvas[i + 2] = UInt8(min(255, (Int(canvas[i + 2]) * 255 + a / 2) / a))
        }
    }
    return canvas
}

func writeAnimatedPNG(frames: [([UInt8], Int)], size: Int, colorSpace: CGColorSpace, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, frames.count, nil) else {
        throw BuilderError.message("Failed to create APNG destination at \(url.path)")
    }
    let fileProps: [CFString: Any] = [
        kCGImagePropertyPNGDictionary: [
            kCGImagePropertyAPNGLoopCount: 0
        ]
    ]
    CGImageDestinationSetProperties(dest, fileProps as CFDictionary)
    for (pixels, durationMs) in frames {
        let cg = try makeCGImage(from: RGBAImage(width: size, height: size, pixels: pixels), colorSpace: colorSpace)
        let frameProps: [CFString: Any] = [
            kCGImagePropertyPNGDictionary: [
                kCGImagePropertyAPNGDelayTime: Double(durationMs) / 1000.0
            ]
        ]
        CGImageDestinationAddImage(dest, cg, frameProps as CFDictionary)
    }
    guard CGImageDestinationFinalize(dest) else {
        throw BuilderError.message("Failed to finalize APNG at \(url.path)")
    }
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 1.0 }
    let s = values.sorted()
    let m = s.count / 2
    return s.count % 2 == 0 ? (s[m - 1] + s[m]) * 0.5 : s[m]
}

let names = ["idle", "running-right", "running-left", "jumping", "waiting", "running",
             "review", "waving", "failed", "dragged", "petted", "sleeping", "startled",
             "stretching", "drinking", "listening", "peeking", "sitting"]

struct Options {
    let source: URL
    let output: URL
    let format: String
    let size: Int
    let selected: Set<String>
    let dark: URL?
    let light: URL?
    static let repoAssets = URL(fileURLWithPath: #filePath).standardizedFileURL.deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("Assets")

    init(_ arguments: [String]) throws {
        let usage = "swift Scripts/build_miko_30fps_assets.swift --source-dir DIR [--output-dir Assets] [--format png|heic] [--frame-size 384] [--states idle,running-right] [--preview-dark DIR] [--preview-light DIR]"
        if arguments.contains("--help") { print(usage); exit(0) }
        var values: [String: String] = [:]
        var args = arguments.makeIterator()
        while let flag = args.next() {
            guard ["--source-dir", "--output-dir", "--format", "--frame-size", "--states", "--preview-dark", "--preview-light"].contains(flag),
                  let value = args.next(), !value.hasPrefix("--"), !value.isEmpty else { throw BuilderError.message(usage) }
            values[flag] = value
        }
        guard let path = values["--source-dir"] else { throw BuilderError.message(usage) }
        source = URL(fileURLWithPath: path)
        output = values["--output-dir"].map { URL(fileURLWithPath: $0) } ?? Self.repoAssets
        dark = values["--preview-dark"].map { URL(fileURLWithPath: $0) }
        light = values["--preview-light"].map { URL(fileURLWithPath: $0) }
        format = values["--format"] ?? "png"
        selected = values["--states"].map { Set($0.components(separatedBy: ",")) } ?? Set(names)
        guard ["png", "heic"].contains(format), selected.isSubset(of: Set(names)),
              let size = Int(values["--frame-size"] ?? "384"), (32...1024).contains(size) else { throw BuilderError.message(usage) }
        self.size = size
    }
}

func durations(for name: String) -> [Int] {
    let normal = ["running-right": 36, "running-left": 36, "dragged": 36, "waving": 40, "startled": 34,
                  "jumping": 36, "petted": 44, "listening": 44, "stretching": 52, "failed": 52, "running": 50,
                  "idle": 80, "waiting": 85, "review": 80, "sleeping": 110, "drinking": 90, "peeking": 75, "sitting": 65]
    let base = normal[name]!
    var result = Array(repeating: base, count: 30)
    if ["idle", "waiting", "review", "sleeping", "drinking", "peeking", "sitting"].contains(name) {
        for i in result.indices {
            result[i] += Int((12 * cos(Double(i) * 2 * .pi / 30)).rounded())
        }
        if name == "idle" || name == "peeking" {
            let blink = name == "idle" ? 4...8 : 10...12
            for i in blink { result[i] = 35 }
            result[0] += 55
            result[28] += 45
        }
    }
    result[29] = ["jumping": 6000, "startled": 120, "stretching": 180, "failed": 300][name] ?? result[29]
    return result
}

func readPage(_ stem: String, source: URL) throws -> [ExtractedFrame] {
    guard let url = ["jpg", "png"].map({ source.appendingPathComponent(stem + "." + $0) })
        .first(where: { FileManager.default.fileExists(atPath: $0.path) }) else {
        throw BuilderError.message("Missing \(stem).jpg or .png in \(source.path)")
    }
    let image = try loadRGBADecoded(at: url)
    guard image.width >= 64, image.height >= 32 else { throw BuilderError.message("Invalid 4×2 grid in \(stem)") }
    let bg = estimateCornerBG(of: image)
    let radius = min(24, image.width / 16)
    let xs = [0] + (1..<4).map { findBestSeamX(in: image, nominalX: $0 * image.width / 4, searchRadius: radius, bg: bg) } + [image.width]
    let ys = [0, findBestSeamY(in: image, nominalY: image.height / 2, searchRadius: min(24, image.height / 8), bg: bg), image.height]
    return try (0..<8).map { index in
        let x = index % 4, y = index / 4
        let cell = image.cropped(x: xs[x], y: ys[y], w: xs[x+1] - xs[x], h: ys[y+1] - ys[y])
        return try extractTransparentFrame(from: cell, label: "\(stem)[\(index)]")
    }
}

func alignedFrames(name: String, number: Int, options: Options, space: CGColorSpace) throws -> [[UInt8]] {
    let prefix = String(format: "%02d_%@", number, name)
    let pages = try (1...2).map { try readPage("\(prefix)_p\($0)", source: options.source) }
    let size = Double(options.size)
    let margin = max(3, size * 0.028)
    let airborne = name == "jumping" || name == "startled"
    let seated = ["running", "sleeping", "drinking"].contains(name)
    // A common head size keeps seated and suspended poses in proportion to standing Miko.
    func headSpan(_ frame: ExtractedFrame) -> Double {
        let box = frame.mainBodyBBox
        let y = box.minY + box.height / 3
        var left = box.maxX, right = box.minX
        for x in box.minX...box.maxX where frame.image.pixels[(y * frame.image.width + x) * 4 + 3] > 100 {
            left = min(left, x); right = max(right, x)
        }
        return Double(max(1, right - left + 1))
    }
    let scales = pages.map { page in size * 0.55 / median(page.map(headSpan)) }
    let fit = min(1, pages.enumerated().flatMap { page, frames in
        frames.map { (size - 2 * margin) / (Double(max($0.fullBBox.width, $0.fullBBox.height)) * scales[page]) }
    }.min() ?? 1)
    var placed: [[UInt8]] = []
    for (p, page) in pages.enumerated() {
        let scale = scales[p] * fit
        let restFoot = pages[1][7].mainBodyBottomY / Double(pages[1][7].image.height)
        for frame in page {
            let box = frame.fullBBox
            let center = seated ? Double(box.minX + box.maxX) / 2 : frame.headCenterX
            let x = size / 2 - (center - Double(box.minX)) * scale
            let foot = frame.mainBodyBottomY
            var y = size * 0.94 - (foot - Double(box.minY)) * scale
            if airborne { y -= max(0, restFoot * Double(frame.image.height) - foot) * scale }
            if name == "dragged" { y = size * 0.11 - (frame.headTopY - Double(box.minY)) * scale }
            placed.append(try renderPlacedFrame(frame, scale: scale,
                offsetX: max(margin, min(x, size - margin - Double(box.width) * scale)),
                offsetY: max(margin, min(y, size - margin - Double(box.height) * scale)),
                canvasSize: options.size, colorSpace: space))
        }
    }
    let handoff = difference(placed[7], placed[8])
    // Nearest samples of 0...15 at 15 evenly spaced times also skip index 7 at the central tie.
    let drop = handoff.iou > 0.93 && handoff.mad < 24 ? 8 : 7
    placed.remove(at: drop)
    guard Set(placed).count == 15 else {
        throw BuilderError.message("\(name) has duplicate keyframes after normalizing the page handoff")
    }
    print(String(format: "%@ handoff IoU %.3f, foreground MAD %.1f; omitted input %d; page scales %.3f/%.3f",
                 name, handoff.iou, handoff.mad, drop, scales[0] * fit, scales[1] * fit))
    return placed
}

func difference(_ a: [UInt8], _ b: [UInt8]) -> (iou: Double, mad: Double) {
    var both = 0, either = 0, difference = 0
    for i in stride(from: 0, to: a.count, by: 4) {
        let inA = a[i+3] >= 128, inB = b[i+3] >= 128
        if inA || inB { either += 1 }
        if inA && inB {
            both += 1
            for c in 0..<3 { difference += abs(Int(a[i+c]) - Int(b[i+c])) }
        }
    }
    return (Double(both) / Double(max(1, either)), Double(difference) / Double(max(1, both * 3)))
}

// Double contours increase the area occupied by a partially transparent outline.
func softOutlinePixels(_ pixels: [UInt8]) -> Int {
    var count = 0
    for i in stride(from: 3, to: pixels.count, by: 4) where (30...220).contains(pixels[i]) { count += 1 }
    return count
}

@available(macOS 15.4, *)
final class FineStep {
    let size: Int
    let flow = VTFrameProcessor()
    let conversion = VTFrameProcessor()
    let flowConfig: VTOpticalFlowConfiguration
    let convertConfig: VTFrameRateConversionConfiguration

    init(size: Int) throws {
        self.size = size
        // The native estimator is calibrated for standard video rasters. Padding (without scaling)
        // preserves drawn pixels and prevents double contours on small square inputs.
        let height = [480, 720, 1080].first { $0 >= size } ?? size
        let width = height * 4 / 3
        guard let flowConfig = VTOpticalFlowConfiguration(frameWidth: width, frameHeight: height,
                        qualityPrioritization: .quality, revision: VTOpticalFlowConfiguration.defaultRevision),
              let convertConfig = VTFrameRateConversionConfiguration(frameWidth: width, frameHeight: height,
                        usePrecomputedFlow: true, qualityPrioritization: .quality, revision: VTFrameRateConversionConfiguration.defaultRevision) else {
            throw BuilderError.message("VideoToolbox quality optical flow unavailable at \(size)×\(size)")
        }
        self.flowConfig = flowConfig
        self.convertConfig = convertConfig
        try flow.startSession(configuration: flowConfig)
        try conversion.startSession(configuration: convertConfig)
    }

    deinit { flow.endSession(); conversion.endSession() }

    func buffer(_ attributes: [String: Any], format: OSType) throws -> CVPixelBuffer {
        guard let width = attributes[kCVPixelBufferWidthKey as String] as? Int,
              let height = attributes[kCVPixelBufferHeightKey as String] as? Int else {
            throw BuilderError.message("Missing VT buffer dimensions")
        }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, format, attributes as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else { throw BuilderError.message("VT buffer allocation failed (\(status))") }
        return buffer
    }

    func frame(_ rgba: [UInt8]?, alphaOnly: Bool = false, time: Int64) throws -> VTFrameProcessorFrame {
        let pb = try buffer(rgba == nil ? convertConfig.destinationPixelBufferAttributes : convertConfig.sourcePixelBufferAttributes,
                            format: kCVPixelFormatType_64RGBAHalf)
        if let rgba {
            CVPixelBufferLockBaseAddress(pb, [])
            defer { CVPixelBufferUnlockBaseAddress(pb, []) }
            let dst = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: Float16.self)
            let stride = CVPixelBufferGetBytesPerRow(pb) / 2
            memset(dst, 0, CVPixelBufferGetDataSize(pb))
            let inset = offset(in: pb)
            for y in 0..<size {
                for x in 0..<size {
                    let i = (y * size + x) * 4, j = inset + y * stride + x * 4
                    let a = Float(rgba[i+3]) / 255
                    for c in 0..<3 {
                        // Composite over black: the color pass is premultiplied RGB.
                        dst[j+c] = Float16(alphaOnly ? a : Float(rgba[i+c]) / 255 * a)
                    }
                    dst[j+3] = 1
                }
            }
        }
        guard let frame = VTFrameProcessorFrame(buffer: pb, presentationTimeStamp: CMTime(value: time, timescale: 30)) else {
            throw BuilderError.message("Invalid VT frame")
        }
        return frame
    }

    private func offset(in buffer: CVPixelBuffer) -> Int {
        let rows = (CVPixelBufferGetHeight(buffer) - size) / 2
        let cols = (CVPixelBufferGetWidth(buffer) - size) / 2
        return rows * (CVPixelBufferGetBytesPerRow(buffer) / 2) + cols * 4
    }

    func convert(_ a: VTFrameProcessorFrame, _ b: VTFrameProcessorFrame, using vectors: VTFrameProcessorOpticalFlow) async throws -> CVPixelBuffer {
        let out = try frame(nil, time: 1)
        guard let params = VTFrameRateConversionParameters(sourceFrame: a, nextFrame: b, opticalFlow: vectors,
                    interpolationPhase: [0.5], submissionMode: .random, destinationFrames: [out]) else {
            throw BuilderError.message("Invalid VT conversion parameters")
        }
        try await conversion.process(parameters: params)
        return out.buffer
    }

    func midpoint(_ a: [UInt8], _ b: [UInt8]) async throws -> [UInt8] {
        let first = try frame(a, time: 0), second = try frame(b, time: 2)
        let attrs = flowConfig.destinationPixelBufferAttributes
        guard let format = attrs[kCVPixelBufferPixelFormatTypeKey as String] as? UInt32,
              let vectors = try VTFrameProcessorOpticalFlow(forwardFlow: buffer(attrs, format: format),
                                                            backwardFlow: buffer(attrs, format: format)),
              let params = VTOpticalFlowParameters(sourceFrame: first, nextFrame: second, submissionMode: .random,
                                                   destinationOpticalFlow: vectors) else {
            throw BuilderError.message("Invalid VT optical flow parameters")
        }
        try await flow.process(parameters: params)
        let rgb = try await convert(first, second, using: vectors)
        let alpha = try await convert(frame(a, alphaOnly: true, time: 0), frame(b, alphaOnly: true, time: 2), using: vectors)
        CVPixelBufferLockBaseAddress(rgb, .readOnly)
        CVPixelBufferLockBaseAddress(alpha, .readOnly)
        defer {
            CVPixelBufferUnlockBaseAddress(rgb, .readOnly)
            CVPixelBufferUnlockBaseAddress(alpha, .readOnly)
        }
        let colors = CVPixelBufferGetBaseAddress(rgb)!.assumingMemoryBound(to: Float16.self)
        let mask = CVPixelBufferGetBaseAddress(alpha)!.assumingMemoryBound(to: Float16.self)
        let rgbStride = CVPixelBufferGetBytesPerRow(rgb) / 2, maskStride = CVPixelBufferGetBytesPerRow(alpha) / 2
        let rgbOffset = offset(in: rgb), maskOffset = offset(in: alpha)
        var out = [UInt8](repeating: 0, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let coverage = Float(mask[maskOffset + y * maskStride + x * 4])
                guard coverage >= 0.04 else { continue }
                let i = (y * size + x) * 4
                out[i+3] = UInt8(clamping: Int((min(1, coverage) * 255).rounded()))
                for c in 0..<3 {
                    let value = Float(colors[rgbOffset + y * rgbStride + x * 4 + c]) / coverage
                    out[i+c] = UInt8(clamping: Int((min(1, max(0, value)) * 255).rounded()))
                }
            }
        }
        return out
    }
}

struct SheetState: Codable, Equatable {
    var row: Int?
    var sheet: String?
    var columns: Int?
    var rows: Int?
    var frameWidth: Int?
    var frameHeight: Int?
    var frames: Int
    var frameDurationsMs: [Int]
    var loop: Bool
    var typingPoseFrames: [Int]?
    var landingHoldFrameIndex: Int?
}

struct SheetManifest: Codable, Equatable {
    var version = 3
    var renderingMode: String? = "smooth"
    var spritesheet: String?
    var columns: Int?
    var rows: Int?
    var frameWidth: Int
    var frameHeight: Int
    var states: [String: SheetState] = [:]

    func validate() throws {
        guard version == 3, frameWidth > 0, frameHeight > 0, Set(names).isSubset(of: Set(states.keys)) else {
            throw BuilderError.message("Incomplete v3 manifest")
        }
        var occupiedRows: Set<Int> = []
        for (name, state) in states {
            let validFrames = 0..<max(0, state.frames)
            guard !validFrames.isEmpty, state.frameDurationsMs.count == state.frames,
                  state.frameDurationsMs.allSatisfy({ $0 > 0 }),
                  state.typingPoseFrames.map({ $0.count == 5 && $0.allSatisfy(validFrames.contains) }) ?? true,
                  state.landingHoldFrameIndex.map({ $0 > 0 && validFrames.contains($0) }) ?? true else {
                throw BuilderError.message("Invalid frame metadata for \(name)")
            }
            let width = state.frameWidth ?? frameWidth, height = state.frameHeight ?? frameHeight
            let own = state.sheet != nil
            guard let cols = own ? state.columns : columns, let rows = own ? state.rows : rows,
                  cols > 0, rows > 0, width > 0, height > 0,
                  !width.multipliedReportingOverflow(by: cols).overflow,
                  !height.multipliedReportingOverflow(by: rows).overflow,
                  !cols.multipliedReportingOverflow(by: rows).overflow,
                  state.frames <= (own ? cols * rows : cols) else {
                throw BuilderError.message("Invalid sheet geometry for \(name)")
            }
            if !own {
                guard spritesheet != nil, let row = state.row, (0..<rows).contains(row),
                      width <= frameWidth, height <= frameHeight, occupiedRows.insert(row).inserted else {
                    throw BuilderError.message("Invalid shared row for \(name)")
                }
            }
        }
    }
}

func writeImage(_ image: CGImage, to url: URL, format: String) throws {
    let type: UTType = format == "heic" ? .heic : .png
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
        throw BuilderError.message("Cannot create \(url.path)")
    }
    let quality = [kCGImageDestinationLossyCompressionQuality: 0.96] as CFDictionary
    CGImageDestinationAddImage(dest, image, format == "heic" ? quality : nil)
    guard CGImageDestinationFinalize(dest) else { throw BuilderError.message("Failed to encode \(url.path)") }
}

func pack(_ frames: [[UInt8]], size: Int) -> RGBAImage {
    let width = 6 * size, height = 5 * size
    var sheet = [UInt8](repeating: 0, count: width * height * 4)
    for (index, frame) in frames.enumerated() {
        for row in 0..<size {
            let start = ((index / 6 * size + row) * width + index % 6 * size) * 4
            let src = row * size * 4
            sheet.replaceSubrange(start..<start+size*4, with: frame[src..<src+size*4])
        }
    }
    return RGBAImage(width: width, height: height, pixels: sheet)
}

func verifySheet(_ url: URL, size: Int) throws -> RGBAImage {
    let start = ProcessInfo.processInfo.systemUptime
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
          image.width == 6 * size, image.height == 5 * size else {
        throw BuilderError.message("Invalid sheet dimensions in \(url.path)")
    }
    let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
    let sheet = try rgbaImage(from: image)
    for index in 0..<30 {
        var foreground = 0
        for y in 0..<size {
            for x in 0..<size {
                let p = ((index / 6 * size + y) * sheet.width + index % 6 * size + x) * 4
                let alpha = sheet.pixels[p + 3]
                if alpha > 0, x == 0 || x == size-1 || y == 0 || y == size-1 {
                    throw BuilderError.message("\(url.lastPathComponent) frame \(index) clips at \(x),\(y) (alpha \(alpha))")
                }
                if alpha >= 128 { foreground += 1 }
            }
        }
        guard foreground > size * size / 100 else { throw BuilderError.message("Empty frame \(index) in \(url.path)") }
    }
    let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
    print(String(format: "%@ %d×%d, %d bytes, ImageIO eager decode %.1f ms, 30/30 occupied, 0 border pixels",
                 url.lastPathComponent, sheet.width, sheet.height, bytes, elapsed))
    return sheet
}

func writePreview(_ image: CGImage, color: [CGFloat], directory: URL, name: String, space: CGColorSpace) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    guard let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                              bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let background = CGColor(colorSpace: space, components: color) else { throw BuilderError.message("Preview allocation failed") }
    ctx.setFillColor(background)
    ctx.fill(rect)
    ctx.draw(image, in: rect)
    guard let preview = ctx.makeImage() else { throw BuilderError.message("Preview rendering failed") }
    try writeImage(preview, to: directory.appendingPathComponent(name + ".png"), format: "png")
}

@available(macOS 15.4, *)
func run(_ options: Options) async throws {
    let fm = FileManager.default
    let manifestName = "miko-animations.json"
    let vt = try FineStep(size: options.size)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    try fm.createDirectory(at: options.output, withIntermediateDirectories: true)
    // Filtered builds can target the same directory as another build. Serialize baseline reads and publication.
    let directoryFD = open(options.output.path, O_RDONLY | O_DIRECTORY)
    guard directoryFD >= 0 else { throw BuilderError.message("Cannot open output directory") }
    defer { close(directoryFD) }
    guard flock(directoryFD, LOCK_EX) == 0 else { throw BuilderError.message("Cannot lock output directory") }
    let stage = options.output.appendingPathComponent(".miko-\(UUID().uuidString)")
    try fm.createDirectory(at: stage.appendingPathComponent("states"), withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: stage) }
    var manifest = SheetManifest(frameWidth: options.size, frameHeight: options.size)
    var files: [String] = []

    // A filtered build overlays the destination (or bundled baseline) so all 18 states remain usable.
    if options.selected.count < names.count {
        let base = fm.fileExists(atPath: options.output.appendingPathComponent(manifestName).path) ? options.output : Options.repoAssets
        let data = try Data(contentsOf: base.appendingPathComponent(manifestName))
        manifest = try JSONDecoder().decode(SheetManifest.self, from: data)
        manifest.version = 3
        let retained = manifest.states.filter { !options.selected.contains($0.key) }
        var paths = Set(retained.values.compactMap(\.sheet))
        if retained.values.contains(where: { $0.sheet == nil }), let shared = manifest.spritesheet { paths.insert(shared) }
        for path in paths.sorted() {
            let root = base.resolvingSymlinksInPath().standardizedFileURL
            let url = root.appendingPathComponent(path).resolvingSymlinksInPath().standardizedFileURL
            guard !path.isEmpty, !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\\"),
                  !path.split(separator: "/").contains(".."), url.pathComponents.starts(with: root.pathComponents),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw BuilderError.message("Invalid baseline sheet \(path)")
            }
            if base.standardizedFileURL != options.output.standardizedFileURL {
                let target = stage.appendingPathComponent(path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: url, to: target)
                files.append(path)
            }
        }
    }

    for (number, name) in names.enumerated() where options.selected.contains(name) {
        let keyframes = try alignedFrames(name: name, number: number, options: options, space: space)
        let loop = !["jumping", "waving", "failed", "startled", "stretching"].contains(name)
        let softEdges = keyframes.map(softOutlinePixels)
        var frames: [[UInt8]] = [], interpolated = 0, guarded = 0
        for i in keyframes.indices {
            let a = keyframes[i], b = keyframes[(i+1) % keyframes.count]
            frames.append(a)
            if i == 14 && !loop { frames.append(a); continue }
            let change = difference(a, b)
            if change.iou < 0.78 || change.mad > 35 {
                frames.append(a)
                guarded += 1
            } else {
                let mid = try await vt.midpoint(a, b)
                let edgeBudget = max(softEdges[i], softEdges[(i+1) % keyframes.count])
                if softOutlinePixels(mid) > max(16, edgeBudget * 7 / 5) {
                    frames.append(a)
                    guarded += 1
                } else {
                    frames.append(mid)
                    interpolated += 1
                }
            }
        }
        print("\(name): \(interpolated) interpolated, \(guarded) guarded, \(loop ? 0 : 1) final hold")
        let path = "states/\(name).\(options.format)"
        let url = stage.appendingPathComponent(path)
        let sheet = pack(frames, size: options.size)
        try writeImage(makeCGImage(from: sheet, colorSpace: space), to: url, format: options.format)
        let decoded = try verifySheet(url, size: options.size)
        let times = durations(for: name)
        manifest.states[name] = SheetState(sheet: path, columns: 6, rows: 5,
            frameWidth: manifest.frameWidth == options.size ? nil : options.size,
            frameHeight: manifest.frameHeight == options.size ? nil : options.size,
            frames: 30, frameDurationsMs: times, loop: loop,
            typingPoseFrames: name == "running" ? [0, 6, 10, 12, 22] : nil,
            landingHoldFrameIndex: name == "jumping" ? 29 : nil)
        files.append(path)
        if name == "idle" {
            let apng = "miko-fox-animated.png"
            let url = stage.appendingPathComponent(apng)
            try writeAnimatedPNG(frames: Array(zip(frames, times)), size: options.size, colorSpace: space, to: url)
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) == 30 else {
                throw BuilderError.message("Invalid 30-frame idle APNG")
            }
            files.append(apng)
        }
        if options.dark != nil || options.light != nil {
            let image = try makeCGImage(from: decoded, colorSpace: space)
            if let dir = options.dark { try writePreview(image, color: [24/255, 28/255, 36/255, 1], directory: dir, name: name, space: space) }
            if let dir = options.light { try writePreview(image, color: [244/255, 246/255, 250/255, 1], directory: dir, name: name, space: space) }
        }
    }

    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let json = stage.appendingPathComponent(manifestName)
    try encoder.encode(manifest).write(to: json)
    try manifest.validate()
    guard try JSONDecoder().decode(SheetManifest.self, from: Data(contentsOf: json)) == manifest else {
        throw BuilderError.message("Manifest round-trip failed")
    }
    for path in files + [manifestName] {
        let from = stage.appendingPathComponent(path), to = options.output.appendingPathComponent(path)
        try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: to.path) { _ = try fm.replaceItemAt(to, withItemAt: from) }
        else { try fm.moveItem(at: from, to: to) }
    }
    print("Verified v3 manifest round-trip with \(manifest.states.count) states; wrote \(options.selected.count) state sheets.")
}

do {
    let options = try Options(Array(CommandLine.arguments.dropFirst()))
    guard #available(macOS 15.4, *) else { throw BuilderError.message("Requires macOS 15.4+ VideoToolbox") }
    try await run(options)
} catch {
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
