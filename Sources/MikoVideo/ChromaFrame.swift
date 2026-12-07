import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import MikoVideoCore

public enum VideoKey: String, Codable, CaseIterable, Sendable { case auto, magenta, green, blue, alpha }

struct ScreenKeyColor {
    let b, g, r: Int
}

/// Top-down rows of premultiplied BGRA, shared by the decoder, matte, preview and encoder.
struct ChromaFrame {
    let width, height: Int
    var bytes: [UInt8]
    static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    static let bitmap = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        bytes = .init(repeating: 0, count: width * height * 4)
    }

    init(buffer: CVPixelBuffer) throws {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        guard w > 0, h > 0, w <= 16384, h <= 16384, w * h <= 40_000_000,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw VideoError("Unsupported source frame") }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { throw VideoError("Unreadable frame") }
        self.init(width: w, height: h)
        bytes.withUnsafeMutableBytes { destination in
            for y in 0..<h {
                memcpy(destination.baseAddress! + y * w * 4, base + y * CVPixelBufferGetBytesPerRow(buffer), w * 4)
            }
        }
    }

    func pixelBuffer() throws -> CVPixelBuffer {
        var result: CVPixelBuffer?
        let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &result)
        guard status == kCVReturnSuccess, let result, CVPixelBufferLockBaseAddress(result, []) == kCVReturnSuccess else {
            throw VideoError("Cannot allocate BGRA buffer (\(status))")
        }
        defer { CVPixelBufferUnlockBaseAddress(result, []) }
        guard let target = CVPixelBufferGetBaseAddress(result) else { throw VideoError("No BGRA storage") }
        bytes.withUnsafeBytes { source in
            for y in 0..<height {
                memcpy(target + y * CVPixelBufferGetBytesPerRow(result), source.baseAddress! + y * width * 4, width * 4)
            }
        }
        CVBufferSetAttachment(result, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(result, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(result, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(result, kCVImageBufferAlphaChannelModeKey, kCVImageBufferAlphaChannelMode_PremultipliedAlpha, .shouldPropagate)
        return result
    }

    func image() throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: Self.colorSpace, bitmapInfo: .init(rawValue: Self.bitmap),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else {
            throw VideoError("Cannot construct frame image")
        }
        return image
    }

    func writePNG(to url: URL) throws {
        let data = NSMutableData()
        guard let dst = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { throw VideoError("Cannot create preview") }
        CGImageDestinationAddImage(dst, try image(), nil)
        guard CGImageDestinationFinalize(dst) else { throw VideoError("Cannot encode preview") }
        try (data as Data).write(to: url, options: .atomic)
    }

    mutating func draw(_ body: (CGContext) -> Void) throws {
        let w = width, h = height
        try bytes.withUnsafeMutableBytes { storage in
            guard let context = CGContext(data: storage.baseAddress, width: w, height: h, bitsPerComponent: 8,
                bytesPerRow: w * 4, space: Self.colorSpace, bitmapInfo: Self.bitmap) else { throw VideoError("Invalid canvas") }
            context.interpolationQuality = .high
            body(context)
        }
    }

    func oriented(_ t: CGAffineTransform) throws -> Self {
        guard !t.isIdentity else { return self }
        let src = CGRect(x: 0, y: 0, width: width, height: height)
        let box = src.applying(t).standardized.integral
        guard box.width >= 1, box.height >= 1, box.width * box.height <= 40_000_000 else { throw VideoError("Invalid track transform") }
        var output = Self(width: Int(box.width), height: Int(box.height))
        let image = try image()
        try output.draw {
            $0.translateBy(x: -box.minX, y: box.maxY)
            $0.scaleBy(x: 1, y: -1)
            $0.concatenate(t)
            $0.translateBy(x: 0, y: src.height)
            $0.scaleBy(x: 1, y: -1)
            $0.draw(image, in: src)
        }
        return output
    }

    var hasTransparency: Bool {
        stride(from: 3, to: bytes.count, by: 4).contains { bytes[$0] < 255 }
    }
    func detectedKey() throws -> VideoKey {
        if hasTransparency { return .alpha }
        let side = min(12, max(1, min(width, height) / 16))
        var colors = [[Int]](repeating: [], count: 3)
        for y in 0..<side {
            for x in 0..<side {
                for py in [y, height - 1 - y] {
                    for px in [x, width - 1 - x] {
                        let i = (py * width + px) * 4
                        for c in 0..<3 { colors[c].append(Int(bytes[i + c])) }
                    }
                }
            }
        }
        let rgb = colors.map { $0.sorted()[$0.count / 2] }
        let candidates: [VideoKey] = [.magenta, .green, .blue]
        let scored = candidates.map { ($0, $0.excess(b: rgb[0], g: rgb[1], r: rgb[2])) }
        guard let best = scored.max(by: { $0.1 < $1.1 }), best.1 >= 60 else {
            throw VideoError("Corner samples do not identify a magenta, green or blue screen")
        }
        return best.0
    }

    func estimateScreenColor(for key: VideoKey) -> ScreenKeyColor {
        let band = max(4, min(width, height) / 40)
        var hist = Array(repeating: Array(repeating: 0, count: 256), count: 3)
        var samples = 0
        for y in 0..<height {
            for x in 0..<width where y < band || y >= height-band || x < band || x >= width-band {
                let i = (y*width+x)*4
                guard bytes[i+3] != 0, key.excess(b: Int(bytes[i]), g: Int(bytes[i+1]), r: Int(bytes[i+2])) >= 40 else { continue }
                for c in 0..<3 { hist[c][Int(bytes[i+c])] += 1 }
                samples += 1
            }
        }
        guard samples >= 16 else {
            return ScreenKeyColor(b: key == .green ? 0 : 255, g: key == .green ? 255 : 0, r: key == .magenta ? 255 : 0)
        }
        func median(_ channel: Int) -> Int {
            var n = 0
            for i in 0..<256 {
                n += hist[channel][i]
                if n > samples/2 { return i }
            }
            return 255
        }
        return ScreenKeyColor(b: median(0), g: median(1), r: median(2))
    }

    // The queue can start with a whole border or a single component seed. Each pixel is enqueued once.
    private func flood(_ mask: inout [UInt8], queue: inout [Int32], from start: Int = 0) {
        var cursor = start
        let count = mask.count
        func visit(_ p: Int) {
            if mask[p] == 1 { mask[p] = 2; queue.append(Int32(p)) }
        }
        while cursor < queue.count {
            let p = Int(queue[cursor])
            cursor += 1
            if p % width > 0 { visit(p-1) }
            if p % width + 1 < width { visit(p+1) }
            if p >= width { visit(p-width) }
            if p+width < count { visit(p+width) }
        }
    }

    mutating func matte(key: VideoKey, trimCorners: Bool, screenColor: ScreenKeyColor? = nil) {
        defer { if trimCorners { trimCornerIslands() } }
        guard key != .alpha else { return }
        let screen = screenColor ?? estimateScreenColor(for: key)
        let kex = max(60, key.excess(b: screen.b, g: screen.g, r: screen.r))
        let lo = 36, hi = max(lo + 40, Int((Double(kex)*0.85).rounded()))
        let count = width * height
        var mask = [UInt8](repeating: 0, count: count)
        var bg = mask, holes = mask
        var queue: [Int32] = []
        for p in 0..<count {
            let i = p*4, b = Int(bytes[i]), g = Int(bytes[i+1]), r = Int(bytes[i+2])
            let excess = key.excess(b: b, g: g, r: r)
            let balanced = key == .magenta && excess >= 110 && abs(r-b)*100 <= 35*max(r,b)
            if bytes[i+3] == 0 || excess >= hi || balanced && g*100 <= 35*min(r,b) { bg[p] = 2 }
            if balanced && g*100 <= 45*min(r,b) { holes[p] = 1 }
            let weak = key == .magenta ? (r+b)/2-g : excess
            if bytes[i+3] == 0 || weak >= 4 {
                if p < width || p >= count-width || p % width == 0 || p % width == width-1 {
                    mask[p] = 2; queue.append(Int32(p))
                } else { mask[p] = 1 }
            }
        }
        flood(&mask, queue: &queue)
        for p in 0..<count {
            if mask[p] != 2 {
                bg[p] = 0
                if key == .green || key == .blue {
                    let i = p*4, b = Int(bytes[i]), g = Int(bytes[i+1]), r = Int(bytes[i+2])
                    let pure = key == .green ? max(r, b) * 100 <= 35 * g : max(r, g) * 100 <= 35 * b
                    if pure && key.excess(b: b, g: g, r: r) >= 130 { holes[p] = 1 }
                }
            }
            if bg[p] == 2 { holes[p] = 0 }
        }
        for p in 0..<count where holes[p] == 1 {
            queue.removeAll(keepingCapacity: true)
            holes[p] = 2; queue.append(Int32(p))
            flood(&holes, queue: &queue)
            if queue.count >= 12 { for pixel in queue { bg[Int(pixel)] = 2 } }
        }
        let radius = max(4, Int((Double(width)*0.006).rounded()))
        var edge = dilated(&bg, size: vImagePixelCount(2*radius+1))
        for p in 0..<count {
            // Subsampled green/blue seams can remain connected to the border beyond the dilation radius.
            if key != .magenta && mask[p] == 2 && bg[p] != 2 {
                let i = p*4
                if key.excess(b: Int(bytes[i]), g: Int(bytes[i+1]), r: Int(bytes[i+2])) >= 96 { edge[p] = 2 }
            }
            mask[p] = bg[p] == 2 ? 0 : 1
        }
        var components: [Range<Int>] = []
        queue.removeAll(keepingCapacity: true)
        for p in 0..<count where mask[p] == 1 {
            let start = queue.count
            mask[p] = 2; queue.append(Int32(p))
            flood(&mask, queue: &queue, from: start)
            components.append(start..<queue.count)
        }
        if let primary = components.max(by: { $0.count < $1.count }) {
            for range in components where range != primary && range.count < max(4000, primary.count/10) {
                for pixel in queue[range] { mask[Int(pixel)] = 1 }
            }
        }
        for p in 0..<count {
            let i = p*4
            if bg[p] == 2 {
                bytes[i] = 0; bytes[i+1] = 0; bytes[i+2] = 0; bytes[i+3] = 0
                continue
            }
            let floating = mask[p] == 1
            guard edge[p] == 2 || floating else { continue }
            let b = Int(bytes[i]), g = Int(bytes[i+1]), r = Int(bytes[i+2])
            let excess = key.excess(b: b, g: g, r: r), pixelLo = floating ? 12 : lo
            guard excess > pixelLo else { continue }
            let alpha = max(0, Int((255 * Double(hi-excess) / Double(hi-pixelLo)).rounded()))
            guard alpha > 2 else {
                bytes[i] = 0; bytes[i+1] = 0; bytes[i+2] = 0; bytes[i+3] = 0
                continue
            }
            let a = Double(alpha)/255
            func unmix(_ c: Int, _ k: Int) -> Double { min(255, max(0, (Double(c)-(1-a)*Double(k))/a)) }
            let fb = unmix(b, screen.b), fg = unmix(g, screen.g), fr = unmix(r, screen.r)
            let spill = max(0, key.excess(b: fb, g: fg, r: fr))
            var pb = Int(((fb - (key != .green ? spill : 0))*a).rounded())
            var pg = Int(((fg - (key == .green ? spill : 0))*a).rounded())
            var pr = Int(((fr - (key == .magenta ? spill : 0))*a).rounded())
            let roundingSpill = max(0, key.excess(b: pb, g: pg, r: pr))
            if key != .green { pb -= roundingSpill }
            if key == .green { pg -= roundingSpill }
            if key == .magenta { pr -= roundingSpill }
            bytes[i] = UInt8(clamping: pb); bytes[i+1] = UInt8(clamping: pg)
            bytes[i+2] = UInt8(clamping: pr); bytes[i+3] = UInt8(alpha)
        }
    }

    func chromaResidualMetrics(for key: VideoKey) -> (interiorResidual: Int, edgeSpill: Int) {
        guard key != .alpha else { return (0, 0) }
        var transparent = [UInt8](repeating: 0, count: width*height)
        for p in transparent.indices where bytes[p*4+3] <= 8 { transparent[p] = 1 }
        let nearClear = dilated(&transparent, size: 5)
        var interior = 0, edge = 0
        for p in transparent.indices {
            let i = p*4, a = Int(bytes[i+3])
            guard a >= 20 else { continue }
            func straight(_ c: Int) -> Int { min(255, (Int(bytes[i+c])*255 + a/2)/a) }
            let b = straight(0), g = straight(1), r = straight(2)
            let ex = key.excess(b: b, g: g, r: r)
            if a >= 200 && ex >= 110 && (key != .magenta || abs(r-b)*100 <= 35*max(r,b) && g*100 <= 45*min(r,b)) { interior += 1 }
            if a < 245 && ex >= 45 || a >= 245 && nearClear[p] != 0 && ex >= 60 && (key != .magenta || abs(r-b)*100 <= 45*max(r,b)) { edge += 1 }
        }
        return (interior, edge)
    }

    private mutating func trimCornerIslands() {
        let w = max(1, width/25), h = max(1, height/25)
        for y0 in [0, height-h] {
            for x0 in [0, width-w] {
                var seen = Set<Int>()
                for y in y0..<y0+h {
                    for x in x0..<x0+w {
                        let seed = y*width+x
                        guard bytes[seed*4+3] > 0, seen.insert(seed).inserted else { continue }
                        var island = [seed], cursor = 0, staysInCorner = true
                        while cursor < island.count {
                            let p = island[cursor], px = p % width, py = p / width
                            cursor += 1
                            for ny in max(0,py-1)...min(height-1,py+1) {
                                for nx in max(0,px-1)...min(width-1,px+1) {
                                    let neighbor = ny*width+nx
                                    guard bytes[neighbor*4+3] > 0 else { continue }
                                    if !(x0..<x0+w).contains(nx) || !(y0..<y0+h).contains(ny) { staysInCorner = false }
                                    else if seen.insert(neighbor).inserted { island.append(neighbor) }
                                }
                            }
                        }
                        if staysInCorner {
                            for p in island { for c in 0..<4 { bytes[p*4+c] = 0 } }
                        }
                    }
                }
            }
        }
    }

    private func dilated(_ mask: inout [UInt8], size: vImagePixelCount) -> [UInt8] {
        var result = [UInt8](repeating: 0, count: mask.count)
        mask.withUnsafeMutableBytes { source in
            result.withUnsafeMutableBytes { target in
                var src = vImage_Buffer(data: source.baseAddress!, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                var dst = vImage_Buffer(data: target.baseAddress!, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: width)
                vImageMax_Planar8(&src, &dst, nil, 0, 0, size, size, vImage_Flags(kvImageEdgeExtend))
            }
        }
        return result
    }

    struct Anchor {
        let centerX, bottom, height: Double
    }

    func primaryAnchor() throws -> Anchor {
        var mask = [UInt8](repeating: 0, count: width * height)
        for p in mask.indices { mask[p] = bytes[p*4+3] >= 128 ? 1 : 0 }
        var largest = 0, anchor: Anchor?
        var points: [Int32] = []
        func visit(_ p: Int) {
            if mask[p] == 1 { mask[p] = 0; points.append(Int32(p)) }
        }
        for seed in mask.indices where mask[seed] == 1 {
            points.removeAll(keepingCapacity: true)
            visit(seed)
            var cursor = 0, minY = height, maxY = 0
            while cursor < points.count {
                let p = Int(points[cursor]), x = p % width, y = p / width
                cursor += 1; minY = min(minY, y); maxY = max(maxY, y)
                if x > 0 { visit(p-1) }
                if x+1 < width { visit(p+1) }
                if y > 0 { visit(p-width) }
                if y+1 < height { visit(p+width) }
            }
            if points.count > largest {
                largest = points.count
                let h = Double(maxY-minY+1)
                var sumX = 0, torso = 0
                for pixel in points {
                    let p = Int(pixel), y = Double(p / width - minY) + 0.5
                    if y >= 0.25*h && y <= 0.75*h { torso += 1; sumX += p % width }
                }
                anchor = Anchor(centerX: Double(sumX) / Double(torso) + 0.5, bottom: Double(maxY+1), height: Double(maxY-minY+1))
            }
        }
        guard let anchor else { throw VideoError("No opaque subject in reference frame") }
        return anchor
    }

    func normalized(anchor: Anchor, width w: Int, height h: Int, baseline: Double, ratio: Double) throws -> (frame: Self, clipped: Bool) {
        let scale = Double(h) * ratio / anchor.height
        guard scale > 0, scale.isFinite else { throw VideoError("Invalid normalization scale") }
        let x = Double(w) * 0.5 - scale * anchor.centerX
        let y = Double(h) * baseline - scale * anchor.bottom
        let rect = CGRect(x: x, y: Double(h) - y - Double(height)*scale, width: Double(width)*scale, height: Double(height)*scale)
        // Only source pixels strictly inside both canvas edges survive uncut.
        let left = Int(min(Double(width), max(0, floor(-x / scale) + 1)))
        let right = Int(min(Double(width), max(Double(left), ceil((Double(w) - x) / scale) - 1)))
        let top = Int(min(Double(height), max(0, floor(-y / scale) + 1)))
        let bottom = Int(min(Double(height), max(Double(top), ceil((Double(h) - y) / scale) - 1)))
        let clipped = bytes.withUnsafeBufferPointer { pixels in
            for row in 0..<height {
                let start = row * width
                if row < top || row >= bottom {
                    for col in 0..<width where pixels[(start + col)*4 + 3] > 0 { return true }
                } else {
                    for col in 0..<left where pixels[(start + col)*4 + 3] > 0 { return true }
                    for col in right..<width where pixels[(start + col)*4 + 3] > 0 { return true }
                }
            }
            return false
        }
        let image = try image()
        var result = Self(width: w, height: h)
        try result.draw { $0.draw(image, in: rect) }
        return (result, clipped || result.touchesBorder)
    }

    private var touchesBorder: Bool {
        for x in 0..<width where bytes[x*4+3] > 0 || bytes[((height-1)*width+x)*4+3] > 0 { return true }
        for y in 0..<height where bytes[y*width*4+3] > 0 || bytes[((y+1)*width-1)*4+3] > 0 { return true }
        return false
    }

    func mae(to other: Self) -> Double {
        var sum: UInt64 = 0
        for i in bytes.indices { sum += UInt64(abs(Int(bytes[i]) - Int(other.bytes[i]))) }
        return Double(sum) / Double(bytes.count)
    }
}

private extension VideoKey {
    func excess<T: SignedNumeric & Comparable>(b: T, g: T, r: T) -> T {
        switch self {
        case .magenta: min(r, b) - g
        case .green: g - max(r, b)
        case .blue: b - max(r, g)
        default: 0
        }
    }
}
