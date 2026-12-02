#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Configuration & State Specs

enum AnchorMode {
    case groundedHeadCenter        // Standing/grounded: align bottom to groundY, X by head-band center (immune to tail swing)
    case groundedBBoxCenter        // Curled/seated asymmetric (sleeping, drinking, running): align bottom to groundY, X by full bbox center
    case airborneRelative(restFrame: Int) // Jumping/startled: preserve vertical hop relative to restFrame's foot baseline
    case suspendedHeadAnchor       // Dragged mid-air: center body smoothly in frame, anchor head Y consistently
}

enum ScaleMode {
    case matchStandingBody(targetHeight: Double)          // Scale by median main-body height of all frames
    case matchRestFrameBody(frameIndex: Int, targetHeight: Double) // Scale by specific settled-standing frame's body height
    case matchGridBaseline(multiplier: Double)            // Use median scale of same-grid standing sheets (for sitting/sleeping/dragged)
}

struct StateBuildSpec {
    let row: Int
    let state: String
    let filename: String
    let gridCols: Int
    let gridRows: Int
    let frames: Int
    let loop: Bool
    let durationsMs: [Int]
    let scaleMode: ScaleMode
    let anchorMode: AnchorMode
}

let allStateSpecs: [StateBuildSpec] = [
    .init(row: 0,  state: "idle",          filename: "00_idle.jpg",          gridCols: 3, gridRows: 2, frames: 6, loop: true,  durationsMs: [3600, 150, 3200, 950, 3000, 1100], scaleMode: .matchStandingBody(targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 1,  state: "running-right", filename: "01_running_right.jpg", gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [150, 150, 150, 150],                 scaleMode: .matchStandingBody(targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 2,  state: "running-left",  filename: "02_running_left.jpg",  gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [150, 150, 150, 150],                 scaleMode: .matchStandingBody(targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 3,  state: "jumping",       filename: "03_jumping.jpg",       gridCols: 3, gridRows: 2, frames: 6, loop: false, durationsMs: [180, 130, 210, 260, 220, 6000],      scaleMode: .matchRestFrameBody(frameIndex: 5, targetHeight: 416), anchorMode: .airborneRelative(restFrame: 5)),
    .init(row: 4,  state: "waiting",       filename: "04_waiting.jpg",       gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [3600, 900, 3200, 1000],              scaleMode: .matchStandingBody(targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 5,  state: "running",       filename: "05_running.jpg",       gridCols: 3, gridRows: 2, frames: 6, loop: true,  durationsMs: [2400, 320, 320, 320, 4200, 850],     scaleMode: .matchGridBaseline(multiplier: 1.02),  anchorMode: .groundedBBoxCenter),
    .init(row: 6,  state: "review",        filename: "06_review.jpg",        gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [3400, 750, 3000, 900],               scaleMode: .matchStandingBody(targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 7,  state: "waving",        filename: "07_waving.jpg",        gridCols: 3, gridRows: 2, frames: 6, loop: false, durationsMs: [190, 170, 170, 170, 230, 190],       scaleMode: .matchStandingBody(targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 8,  state: "failed",        filename: "08_failed.jpg",        gridCols: 2, gridRows: 2, frames: 4, loop: false, durationsMs: [340, 320, 360, 560],                 scaleMode: .matchRestFrameBody(frameIndex: 0, targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 9,  state: "dragged",       filename: "09_dragged.jpg",       gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [150, 150, 150, 150],                 scaleMode: .matchGridBaseline(multiplier: 0.98),  anchorMode: .suspendedHeadAnchor),
    .init(row: 10, state: "petted",        filename: "10_petted.jpg",        gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [280, 280, 280, 280],                 scaleMode: .matchStandingBody(targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 11, state: "sleeping",      filename: "11_sleeping.jpg",      gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [900, 900, 900, 900],                 scaleMode: .matchGridBaseline(multiplier: 0.98),  anchorMode: .groundedBBoxCenter),
    .init(row: 12, state: "startled",      filename: "12_startled.jpg",      gridCols: 2, gridRows: 2, frames: 4, loop: false, durationsMs: [140, 170, 200, 240],                 scaleMode: .matchRestFrameBody(frameIndex: 3, targetHeight: 416), anchorMode: .airborneRelative(restFrame: 3)),
    .init(row: 13, state: "stretching",    filename: "13_stretching.jpg",    gridCols: 2, gridRows: 2, frames: 4, loop: false, durationsMs: [320, 520, 420, 280],                 scaleMode: .matchRestFrameBody(frameIndex: 3, targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 14, state: "drinking",      filename: "14_drinking.jpg",      gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [950, 550, 850, 550],                 scaleMode: .matchGridBaseline(multiplier: 1.0),   anchorMode: .groundedBBoxCenter),
    .init(row: 15, state: "listening",     filename: "15_listening.jpg",     gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [280, 280, 280, 280],                 scaleMode: .matchStandingBody(targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 16, state: "peeking",       filename: "16_peeking.jpg",       gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [1400, 180, 1200, 500],               scaleMode: .matchStandingBody(targetHeight: 416), anchorMode: .groundedHeadCenter),
    .init(row: 17, state: "sitting",       filename: "17_sitting.jpg",       gridCols: 2, gridRows: 2, frames: 4, loop: true,  durationsMs: [700, 350, 700, 350],                 scaleMode: .matchGridBaseline(multiplier: 1.0),   anchorMode: .groundedHeadCenter),
]

struct Config {
    var sourceDir: URL
    var outputDir: URL
    var previewDarkPath: URL?
    var previewLightPath: URL?

    static func parse(arguments: [String], scriptPath: String) throws -> Config {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let resolvedScript = URL(fileURLWithPath: scriptPath, relativeTo: cwd).standardizedFileURL
        let repoRoot = resolvedScript.deletingLastPathComponent().deletingLastPathComponent()

        var sourceDir: URL?
        var outputDir = repoRoot.appendingPathComponent("Assets", isDirectory: true)
        var previewDarkPath: URL?
        var previewLightPath: URL?

        var idx = 1
        while idx < arguments.count {
            let arg = arguments[idx]
            switch arg {
            case "-h", "--help":
                print("""
                Usage: swift Scripts/build_miko_spritesheet.swift --source-dir <dir> [options]

                Extracts, alpha-mattes, aligns, and packs 18 Scheme-C Miko state sheets into:
                  - Assets/miko-spritesheet.png (3072x9216, 6x18 @ 512x512 straight-RGBA8)
                  - Assets/miko-animations.json (schema v2, smooth renderingMode)
                  - Assets/miko-fox-animated.png (transparent idle APNG reference)

                Options:
                  --source-dir <dir>     Required directory containing 00_idle.jpg .. 17_sitting.jpg
                  --output-dir <dir>     Output directory (default: <repo>/Assets)
                  --preview-dark <file>  Optional dark-mode contact sheet PNG for visual edge inspection
                  --preview-light <file> Optional light-mode contact sheet PNG for visual edge inspection
                """)
                exit(0)
            case "--source-dir":
                sourceDir = try nextURL(arguments, &idx, flag: arg, isDirectory: true)
            case "--output-dir":
                outputDir = try nextURL(arguments, &idx, flag: arg, isDirectory: true)
            case "--preview-dark":
                previewDarkPath = try nextURL(arguments, &idx, flag: arg, isDirectory: false)
            case "--preview-light":
                previewLightPath = try nextURL(arguments, &idx, flag: arg, isDirectory: false)
            default:
                throw BuilderError.message("Unknown argument: \(arg)")
            }
            idx += 1
        }

        guard let sourceDir else {
            throw BuilderError.message("Missing required --source-dir <dir>")
        }
        return Config(
            sourceDir: sourceDir,
            outputDir: outputDir,
            previewDarkPath: previewDarkPath,
            previewLightPath: previewLightPath
        )
    }

    private static func nextURL(_ args: [String], _ idx: inout Int, flag: String, isDirectory: Bool) throws -> URL {
        idx += 1
        guard idx < args.count else {
            throw BuilderError.message("Missing value for \(flag)")
        }
        return URL(fileURLWithPath: args[idx], isDirectory: isDirectory).standardizedFileURL
    }
}

enum BuilderError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}

struct OutputAnimationManifest: Codable, Equatable {
    struct State: Codable, Equatable {
        let row: Int
        let frames: Int
        let frameDurationsMs: [Int]
        let loop: Bool
    }

    let version: Int
    let spritesheet: String
    let renderingMode: String
    let frameWidth: Int
    let frameHeight: Int
    let columns: Int
    let rows: Int
    let states: [String: State]
}

// MARK: - Pixel Buffer Utilities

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
        throw BuilderError.message("Failed to render decoded image \(url.path)")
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

/// Renders an extracted transparent frame into a 512x512 straight-RGBA8 buffer at exact scale and position.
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
        throw BuilderError.message("Failed to draw placed frame into 512x512 canvas")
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

func writeStraightRGBA8PNG(_ pixels: [UInt8], width: Int, height: Int, colorSpace: CGColorSpace, to url: URL) throws {
    let cg = try makeCGImage(from: RGBAImage(width: width, height: height, pixels: pixels), colorSpace: colorSpace)
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw BuilderError.message("Failed to create PNG destination at \(url.path)")
    }
    CGImageDestinationAddImage(dest, cg, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw BuilderError.message("Failed to write PNG at \(url.path)")
    }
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

/// Renders a compact visual inspection sheet compositing all 18 rows over a solid dark or light background.
func writeInspectionPreview(
    sheetPixels: [UInt8],
    sheetWidth: Int,
    sheetHeight: Int,
    bgRGB: (UInt8, UInt8, UInt8),
    scaleDivisor: Int,
    colorSpace: CGColorSpace,
    to url: URL
) throws {
    let outW = sheetWidth / scaleDivisor
    let outH = sheetHeight / scaleDivisor
    var buf = [UInt8](repeating: 255, count: outW * outH * 4)
    let srcCG = try makeCGImage(from: RGBAImage(width: sheetWidth, height: sheetHeight, pixels: sheetPixels), colorSpace: colorSpace)

    let ok = buf.withUnsafeMutableBytes { raw -> Bool in
        guard let ctx = CGContext(
            data: raw.baseAddress,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        ctx.setFillColor(red: CGFloat(bgRGB.0) / 255.0, green: CGFloat(bgRGB.1) / 255.0, blue: CGFloat(bgRGB.2) / 255.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
        // Draw faint row separator guides
        ctx.setStrokeColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 0.25)
        ctx.setLineWidth(1.0)
        let rowStep = CGFloat(outH) / CGFloat(allStateSpecs.count)
        for r in 1..<allStateSpecs.count {
            let y = CGFloat(r) * rowStep
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: CGFloat(outW), y: y))
        }
        ctx.strokePath()
        ctx.interpolationQuality = .high
        ctx.draw(srcCG, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        return true
    }
    guard ok else {
        throw BuilderError.message("Failed to render preview image")
    }
    try writeStraightRGBA8PNG(buf, width: outW, height: outH, colorSpace: colorSpace, to: url)
}

func median(_ values: [Double]) -> Double {
    guard !values.isEmpty else { return 1.0 }
    let s = values.sorted()
    let m = s.count / 2
    return s.count % 2 == 0 ? (s[m - 1] + s[m]) * 0.5 : s[m]
}

// MARK: - Main Pipeline

func run() throws {
    let config = try Config.parse(arguments: CommandLine.arguments, scriptPath: #filePath)
    let fm = FileManager.default
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
        throw BuilderError.message("Failed to create sRGB color space")
    }

    let frameSize = 512
    let columns = 6
    let rows = allStateSpecs.count
    let sheetWidth = columns * frameSize
    let sheetHeight = rows * frameSize
    let groundBaselineY = 482.0
    let horizontalCenterX = 256.0
    let safeMargin = 14.0

    // Pass 1: Slice and matte every frame of all 18 states
    var extractedByRow: [[ExtractedFrame]] = []
    var standingScale6: [Double] = []
    var standingScale4: [Double] = []

    print("Pass 1: Extracting & alpha-matting 18 state sheets from \(config.sourceDir.path)...")
    for spec in allStateSpecs {
        let imgURL = config.sourceDir.appendingPathComponent(spec.filename)
        let full = try loadRGBADecoded(at: imgURL)
        let bg = estimateCornerBG(of: full)

        // Compute quiet seam coordinates
        var xSplits = [0]
        for c in 1..<spec.gridCols {
            let nominal = Int(round(Double(full.width) * Double(c) / Double(spec.gridCols)))
            xSplits.append(findBestSeamX(in: full, nominalX: nominal, searchRadius: 16, bg: bg))
        }
        xSplits.append(full.width)

        var ySplits = [0]
        for r in 1..<spec.gridRows {
            let nominal = Int(round(Double(full.height) * Double(r) / Double(spec.gridRows)))
            ySplits.append(findBestSeamY(in: full, nominalY: nominal, searchRadius: 16, bg: bg))
        }
        ySplits.append(full.height)

        var frames = [ExtractedFrame]()
        for idx in 0..<spec.frames {
            let gr = idx / spec.gridCols
            let gc = idx % spec.gridCols
            let cell = full.cropped(
                x: xSplits[gc],
                y: ySplits[gr],
                w: xSplits[gc + 1] - xSplits[gc],
                h: ySplits[gr + 1] - ySplits[gr]
            )
            let extracted = try extractTransparentFrame(from: cell, label: "\(spec.state)[\(idx)]")
            frames.append(extracted)
        }
        extractedByRow.append(frames)

        // Collect baseline standing scales for 6-frame (2x3) and 4-frame (2x2) sheets
        switch spec.scaleMode {
        case let .matchStandingBody(targetHeight):
            let medH = median(frames.map { Double($0.mainBodyBBox.height) })
            let s = targetHeight / max(1.0, medH)
            if spec.gridCols == 3 { standingScale6.append(s) } else { standingScale4.append(s) }
        case let .matchRestFrameBody(frameIndex, targetHeight):
            let restH = Double(frames[frameIndex].mainBodyBBox.height)
            let s = targetHeight / max(1.0, restH)
            if spec.gridCols == 3 { standingScale6.append(s) } else { standingScale4.append(s) }
        case .matchGridBaseline:
            break
        }
    }

    let baselineScale6 = median(standingScale6)
    let baselineScale4 = median(standingScale4)
    print(String(format: "Computed uniform standing scales: 6-frame(2x3)=%.4f, 4-frame(2x2)=%.4f", baselineScale6, baselineScale4))

    // Pass 2: Scale, anchor, and pack all 18 rows into 3072x9216 straight-RGBA8 spritesheet
    var sheetPixels = [UInt8](repeating: 0, count: sheetWidth * sheetHeight * 4)
    var outputStates: [String: OutputAnimationManifest.State] = [:]
    var idleAPNGFrames: [([UInt8], Int)] = []

    print("Pass 2: Aligning & packing into \(sheetWidth)x\(sheetHeight) straight-RGBA8 spritesheet...")
    for (rowIdx, spec) in allStateSpecs.enumerated() {
        let frames = extractedByRow[rowIdx]

        // 1. Determine raw uniform sheet scale
        var scale: Double
        switch spec.scaleMode {
        case let .matchStandingBody(targetHeight):
            let medH = median(frames.map { Double($0.mainBodyBBox.height) })
            scale = targetHeight / max(1.0, medH)
        case let .matchRestFrameBody(frameIndex, targetHeight):
            scale = targetHeight / max(1.0, Double(frames[frameIndex].mainBodyBBox.height))
        case let .matchGridBaseline(multiplier):
            scale = (spec.gridCols == 3 ? baselineScale6 : baselineScale4) * multiplier
        }

        // Clamp uniform sheet scale so NO frame in this row overflows 512x512 safe margin
        let maxAllowedSpan = Double(frameSize) - safeMargin * 2.0
        for f in frames {
            let maxDim = Double(max(f.fullBBox.width, f.fullBBox.height))
            if maxDim * scale > maxAllowedSpan {
                scale = min(scale, maxAllowedSpan / maxDim)
            }
        }

        // For airborne states, determine restFrame's ground baseline in source cell coordinates
        let restBottomY: Double?
        let suspendedMeanHeadTopY: Double?
        switch spec.anchorMode {
        case let .airborneRelative(restFrame):
            restBottomY = frames[restFrame].mainBodyBottomY
            suspendedMeanHeadTopY = nil
        case .suspendedHeadAnchor:
            restBottomY = nil
            suspendedMeanHeadTopY = median(frames.map(\.headTopY))
        case .groundedHeadCenter, .groundedBBoxCenter:
            restBottomY = nil
            suspendedMeanHeadTopY = nil
        }

        var holesSum = 0
        for (colIdx, f) in frames.enumerated() {
            holesSum += f.enclosedHolesRemoved
            let scaledW = Double(f.fullBBox.width) * scale
            let scaledH = Double(f.fullBBox.height) * scale

            // Horizontal placement
            var offsetX: Double
            switch spec.anchorMode {
            case .groundedHeadCenter, .airborneRelative, .suspendedHeadAnchor:
                let localHeadX = (f.headCenterX - Double(f.fullBBox.minX)) * scale
                offsetX = horizontalCenterX - localHeadX
            case .groundedBBoxCenter:
                offsetX = horizontalCenterX - scaledW * 0.5
            }
            // Clamp X inside safe margin so nothing ever clips at frame border
            offsetX = max(safeMargin, min(Double(frameSize) - safeMargin - scaledW, offsetX))

            // Vertical placement
            var offsetY: Double
            switch spec.anchorMode {
            case .groundedHeadCenter, .groundedBBoxCenter:
                let localBodyBottom = (f.mainBodyBottomY - Double(f.fullBBox.minY)) * scale
                offsetY = groundBaselineY - localBodyBottom
            case .airborneRelative:
                let refBottom = restBottomY ?? f.mainBodyBottomY
                let deltaUp = max(0.0, refBottom - f.mainBodyBottomY) * scale
                let localBodyBottom = (f.mainBodyBottomY - Double(f.fullBBox.minY)) * scale
                offsetY = (groundBaselineY - deltaUp) - localBodyBottom
            case .suspendedHeadAnchor:
                let targetHeadTop = 58.0
                let localHeadDelta = (f.headTopY - Double(f.fullBBox.minY)) * scale
                let drift = ((f.headTopY - (suspendedMeanHeadTopY ?? f.headTopY)) * 0.25) * scale
                offsetY = targetHeadTop + drift - localHeadDelta
            }
            // Clamp Y inside safe margin
            offsetY = max(safeMargin, min(Double(frameSize) - safeMargin - scaledH, offsetY))

            let placed = try renderPlacedFrame(
                f,
                scale: scale,
                offsetX: offsetX,
                offsetY: offsetY,
                canvasSize: frameSize,
                colorSpace: srgb
            )

            // Verify zero opaque border clipping on all 4 edges
            var borderHits = 0
            for i in 0..<frameSize {
                if placed[(0 * frameSize + i) * 4 + 3] > 20 { borderHits += 1 }
                if placed[((frameSize - 1) * frameSize + i) * 4 + 3] > 20 { borderHits += 1 }
                if placed[(i * frameSize + 0) * 4 + 3] > 20 { borderHits += 1 }
                if placed[(i * frameSize + (frameSize - 1)) * 4 + 3] > 20 { borderHits += 1 }
            }
            if borderHits > 0 {
                throw BuilderError.message("Clipping detected in \(spec.state)[\(colIdx)]: \(borderHits) opaque edge pixels")
            }

            // Copy 512x512 frame into full spritesheet
            let baseY = spec.row * frameSize
            let baseX = colIdx * frameSize
            for ly in 0..<frameSize {
                let dstStart = ((baseY + ly) * sheetWidth + baseX) * 4
                let srcStart = ly * frameSize * 4
                sheetPixels.replaceSubrange(dstStart..<(dstStart + frameSize * 4), with: placed[srcStart..<(srcStart + frameSize * 4)])
            }

            if spec.state == "idle" {
                idleAPNGFrames.append((placed, spec.durationsMs[colIdx]))
            }
        }

        outputStates[spec.state] = OutputAnimationManifest.State(
            row: spec.row,
            frames: spec.frames,
            frameDurationsMs: spec.durationsMs,
            loop: spec.loop
        )
        let paddedName = spec.state.padding(toLength: 14, withPad: " ", startingAt: 0)
        print(String(
            format: "  row %2d %@ frames=%d scale=%.3f enclosedHolesRemoved=%d",
            spec.row, paddedName as NSString, spec.frames, scale, holesSum
        ))
    }

    // Pass 3: Atomic staging, write PNG + JSON + APNG, verify round-trip
    try fm.createDirectory(at: config.outputDir, withIntermediateDirectories: true)
    let stagingDir = config.outputDir.appendingPathComponent(".build-staging-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: stagingDir, withIntermediateDirectories: false)
    defer { try? fm.removeItem(at: stagingDir) }

    let stagedSheet = stagingDir.appendingPathComponent("miko-spritesheet.png")
    let stagedManifest = stagingDir.appendingPathComponent("miko-animations.json")
    let stagedAPNG = stagingDir.appendingPathComponent("miko-fox-animated.png")

    try writeStraightRGBA8PNG(sheetPixels, width: sheetWidth, height: sheetHeight, colorSpace: srgb, to: stagedSheet)

    let manifest = OutputAnimationManifest(
        version: 2,
        spritesheet: "miko-spritesheet.png",
        renderingMode: "smooth",
        frameWidth: frameSize,
        frameHeight: frameSize,
        columns: columns,
        rows: rows,
        states: outputStates
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var jsonData = try encoder.encode(manifest)
    jsonData.append(0x0A)
    try jsonData.write(to: stagedManifest, options: .atomic)

    try writeAnimatedPNG(frames: idleAPNGFrames, size: frameSize, colorSpace: srgb, to: stagedAPNG)

    // Verify staged PNG dimensions & occupancy
    guard let src = CGImageSourceCreateWithURL(stagedSheet as CFURL, nil),
          let verifyCG = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
        throw BuilderError.message("Failed to reload staged spritesheet")
    }
    guard verifyCG.width == sheetWidth && verifyCG.height == sheetHeight else {
        throw BuilderError.message("Reloaded dimensions \(verifyCG.width)x\(verifyCG.height) != \(sheetWidth)x\(sheetHeight)")
    }

    // Verify frame occupancy across all 18 rows
    for spec in allStateSpecs {
        for col in 0..<columns {
            var opaqueCount = 0
            let y0 = spec.row * frameSize
            let x0 = col * frameSize
            for ly in 0..<frameSize {
                let rowOff = ((y0 + ly) * sheetWidth + x0) * 4
                for lx in 0..<frameSize {
                    if sheetPixels[rowOff + lx * 4 + 3] > 20 {
                        opaqueCount += 1
                    }
                }
            }
            if col < spec.frames {
                guard opaqueCount > 5000 else {
                    throw BuilderError.message("Row \(spec.row) (\(spec.state)) col \(col) unexpectedly sparse (\(opaqueCount) opaque px)")
                }
            } else {
                guard opaqueCount == 0 else {
                    throw BuilderError.message("Unused slot row \(spec.row) col \(col) is not empty (\(opaqueCount) px)")
                }
            }
        }
    }

    // Commit staged files atomically
    let destinations = [
        (stagedSheet, config.outputDir.appendingPathComponent("miko-spritesheet.png")),
        (stagedManifest, config.outputDir.appendingPathComponent("miko-animations.json")),
        (stagedAPNG, config.outputDir.appendingPathComponent("miko-fox-animated.png")),
    ]
    for (srcURL, dstURL) in destinations {
        if fm.fileExists(atPath: dstURL.path) {
            _ = try fm.replaceItemAt(dstURL, withItemAt: srcURL)
        } else {
            try fm.moveItem(at: srcURL, to: dstURL)
        }
    }

    if let darkURL = config.previewDarkPath {
        try writeInspectionPreview(sheetPixels: sheetPixels, sheetWidth: sheetWidth, sheetHeight: sheetHeight, bgRGB: (24, 28, 36), scaleDivisor: 4, colorSpace: srgb, to: darkURL)
        print("Wrote dark-mode inspection sheet: \(darkURL.path)")
    }
    if let lightURL = config.previewLightPath {
        try writeInspectionPreview(sheetPixels: sheetPixels, sheetWidth: sheetWidth, sheetHeight: sheetHeight, bgRGB: (248, 249, 252), scaleDivisor: 4, colorSpace: srgb, to: lightURL)
        print("Wrote light-mode inspection sheet: \(lightURL.path)")
    }

    let reloadedManifest = try JSONDecoder().decode(OutputAnimationManifest.self, from: Data(contentsOf: config.outputDir.appendingPathComponent("miko-animations.json")))
    guard reloadedManifest == manifest else {
        throw BuilderError.message("Round-trip manifest mismatch")
    }

    print("SUCCESS: Built 18-state Scheme-C Miko assets (\(sheetWidth)x\(sheetHeight) straight-RGBA8 PNG, v2 smooth manifest, APNG) and passed all self-checks!")
}

do {
    try run()
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
