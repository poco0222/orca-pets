import AVFoundation
import Foundation
import ImageIO
@testable import MikoVideo
import MikoVideoCore
import Testing

enum MikoVideoFixture {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func source(_ key: VideoKey, index: Int = 0, count: Int = 7, side: Int = 384) throws -> ChromaFrame {
        let url = repo.appendingPathComponent("Art/Sources/master-v3-3q/master-standing-3q.png")
        let src = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(src, 0, nil))
        var frame = ChromaFrame(width: side, height: side)
        let phase = sin(Double(index) * 2 * .pi / Double(count-1))
        let size = Double(side) * (0.93 + phase * 0.012)
        let rect = CGRect(x: (Double(side)-size)/2 + 3*phase, y: (Double(side)-size)/2 + 2*phase, width: size, height: size)
        try frame.draw { ctx in
            if key != .alpha {
                ctx.setFillColor(red: key == .magenta ? 1 : 0, green: key == .green ? 1 : 0, blue: key == .green ? 0 : 1, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            }
            ctx.draw(image, in: rect)
        }
        return frame
    }

    static func write(_ url: URL, key: VideoKey, side: Int = 384, frames: Int = 7) async throws {
        let writer = try await MovieWriter(url: url, width: side, height: side, fps: 12, codec: key == .alpha ? .hevcWithAlpha : .h264)
        for index in 0..<frames {
            let frame = try source(key, index: index, count: frames, side: side)
            try await writer.append(frame, at: CMTime(value: Int64(index), timescale: 12))
        }
        try await writer.finish(at: CMTime(value: Int64(frames), timescale: 12))
    }
}

struct VideoChromaIngestorTests {
    @Test(arguments: [VideoKey.magenta, .green, .blue])
    func protectedCostumeAndEyes(_ key: VideoKey) throws {
        let ref = try MikoVideoFixture.source(.alpha)
        var frame = try MikoVideoFixture.source(key)
        #expect(try frame.detectedKey() == key)
        frame.matte(key: key, trimCorners: false)
        #expect(frame.bytes[3] == 0)
        // All opaque source pixels in the eyes and hoodie, including the green-on-green contours.
        for (xs, ys) in [(142..<194, 146..<164), (148..<191, 217..<257)] {
            var green = 0
            for y in ys {
                for x in xs {
                    let i = (y * ref.width + x) * 4
                    if ref.bytes[i+3] == 255 && ref.bytes[i+1] > ref.bytes[i+2] && ref.bytes[i+1] > ref.bytes[i] {
                        green += 1
                        #expect(frame.bytes[i+3] == 255)
                    }
                }
            }
            #expect(green > 8)
        }
        // An enclosed patch exactly equal to the screen must remain opaque.
        var sealed = try MikoVideoFixture.source(key)
        let pixel = Array(sealed.bytes.prefix(4))
        let i = (230 * sealed.width + 165) * 4
        sealed.bytes.replaceSubrange(i..<i+4, with: pixel)
        sealed.matte(key: key, trimCorners: false)
        #expect(sealed.bytes[i+3] == 255)
        var edges = 0, spill = 0
        for i in stride(from: 0, to: frame.bytes.count, by: 4) where frame.bytes[i+3] > 0 && frame.bytes[i+3] < 250 {
            edges += 1
            let b = Int(frame.bytes[i]), g = Int(frame.bytes[i+1]), r = Int(frame.bytes[i+2])
            spill = max(spill, key == .magenta ? min(b,r)-g : (key == .green ? g-max(r,b) : b-max(r,g)))
        }
        #expect(edges > 0 && spill == 0)
        let norm = try frame.normalized(anchor: frame.primaryAnchor(), width: 512, height: 512, baseline: 0.9, ratio: 0.74).frame
        #expect(abs(try norm.primaryAnchor().bottom - 512 * 0.9) <= 2)
    }

    @Test(arguments: [VideoKey.magenta, .green])
    func realMovieRoundTrip(_ key: VideoKey) async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let name = key == .magenta ? "idle-magenta" : "click-wave-green"
        let src = root.appendingPathComponent(name + ".mp4"), out = root.appendingPathComponent("decoded.mov")
        try await MikoVideoFixture.write(src, key: key)
        if let dir = ProcessInfo.processInfo.environment["MIKO_VIDEO_FIXTURE_DIR"] {
            let destination = URL(fileURLWithPath: dir).appendingPathComponent(src.lastPathComponent)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: src).write(to: destination, options: .atomic)
        }
        let report = try await VideoChromaIngestor.ingest(src, to: out)
        #expect(report.key == key && report.inspection.hasAlpha && report.frames == 7 && report.clippedFrameCount == 0)
        // Inspect the encoded pixels on every frame, including the narrow gaps between the shoes and under the ponytail.
        let scan = try await VideoReader(out)
        let anchor = try MikoVideoFixture.source(.alpha).primaryAnchor()
        var index = 0
        while let sample = try await scan.next() {
            let pixels = sample.pixels
            var corePlatePixels = 0
            for i in stride(from: 0, to: pixels.bytes.count, by: 4) where pixels.bytes[i+3] >= 128 {
                let b = Int(pixels.bytes[i]), g = Int(pixels.bytes[i+1]), r = Int(pixels.bytes[i+2])
                if (key == .magenta ? min(b,r)-g : g-max(r,b)) > 120 { corePlatePixels += 1 }
            }
            print("Decoded \(key.rawValue) frame \(index) strong screen-colored pixels=\(corePlatePixels)")
            #expect(corePlatePixels == 0)
            let ref = try MikoVideoFixture.source(.alpha, index: index).normalized(anchor: anchor, width: 512, height: 512, baseline: 0.9, ratio: 0.74).frame
            for (feature, xs, ys) in [("eyes", 185..<258, 206..<239), ("hoodie", 176..<285, 286..<346)] {
                var protected = 0, holes = 0
                for y in ys {
                    for x in xs {
                        let i = (y*512+x)*4
                        let green = Int(ref.bytes[i+1])
                        guard green > max(Int(ref.bytes[i]), Int(ref.bytes[i+2])) + 4,
                              [-5,0,5].allSatisfy({ dy in [-5,0,5].allSatisfy { dx in ref.bytes[i+(dy*512+dx)*4+3] == 255 } }) else { continue }
                        protected += 1
                        if pixels.bytes[i+3] != 255 { holes += 1 }
                    }
                }
                print("\(key.rawValue) frame \(index) \(feature): \(protected) opaque reference pixels, \(holes) alpha mismatches")
                #expect(protected > 30 && holes == 0)
            }
            index += 1
        }
        let reader = try await VideoReader(out)
        let decoded = try #require(try await reader.next()?.pixels)
        var original = try MikoVideoFixture.source(.alpha)
        original = try original.normalized(anchor: anchor, width: 512, height: 512, baseline: 0.9, ratio: 0.74).frame
        let bottom = try decoded.primaryAnchor().bottom
        #expect(abs(bottom - 512 * 0.9) <= 2 && decoded.bytes[3] == 0)
        let scale = 512 * 0.74 / anchor.height
        for (name, sourcePoint) in [("eye", CGPoint(x: 184, y: 152)), ("hoodie", CGPoint(x: 166, y: 246))] {
            let px = Int(256 + (sourcePoint.x - anchor.centerX) * scale)
            let py = Int(512 * 0.9 + (sourcePoint.y - anchor.bottom) * scale)
            let i = (py*512+px)*4
            #expect(original.bytes[i+1] > original.bytes[i+2] && original.bytes[i+1] > original.bytes[i])
            print("Miko \(key.rawValue) \(name) at (\(px),\(py)) alpha=\(decoded.bytes[i+3]); background=\(decoded.bytes[3]); foot=\(bottom)")
            #expect(decoded.bytes[i+3] == 255)
        }
    }
}

extension VideoChromaIngestorTests {
    @Test func proResAlphaAndFpsOverridePreserveDuration() async throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("transparent.mov")
        let writer = try await MovieWriter(url: source, width: 192, height: 192, fps: 12, codec: .proRes4444)
        for i in 0..<4 {
            try await writer.append(MikoVideoFixture.source(.alpha, index: i, count: 4, side: 192), at: CMTime(value: Int64(i), timescale: 12))
        }
        try await writer.finish(at: CMTime(value: 4, timescale: 12))
        var options = VideoIngestOptions()
        options.fps = 24
        let output = dir.appendingPathComponent("out.mov")
        let report = try await VideoChromaIngestor.ingest(source, to: output, options: options)
        #expect(report.key == .alpha && report.frames == 8 && report.inspection.hasAlpha)
        #expect(try await abs(VideoReader(output).duration.seconds - 4.0 / 12) < 0.001)
    }

    @Test func packUpdatesAndRejectedImportLeavePlayablePreviousPack() async throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let input = dir.appendingPathComponent("source"), pack = dir.appendingPathComponent("pack")
        try fm.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let base = input.appendingPathComponent("idle.mov")
        try await MikoVideoFixture.write(base, key: .alpha, side: 128, frames: 3)
        var options = VideoIngestOptions()
        options.width = 128; options.height = 128
        let first = try await VideoPackLibrary.batch(input, to: pack, options: options)
        #expect(first.count == 1)
        for name in ["work-start", "work-loop", "work-end", "drinking-tea"] {
            try fm.copyItem(at: base, to: input.appendingPathComponent(name + ".mov"))
        }
        _ = try await VideoPackLibrary.batch(input, to: pack, options: options)
        let manifest = try VideoPackManifest.load(in: pack)
        #expect(manifest.slots.relays["working"] == [.init(start: "clips/work-start.mov", loop: "clips/work-loop.mov", end: "clips/work-end.mov")])
        #expect(manifest.slots.oneShots["idleVignette"] == ["clips/drinking-tea.mov"])
        let path = pack.appendingPathComponent("clips/idle.mov")
        let before = try Data(contentsOf: path)
        let broken = input.appendingPathComponent("cheer.mov")
        try Data("broken".utf8).write(to: broken)
        await #expect(throws: (any Error).self) { try await VideoPackLibrary.importClip(broken, to: pack) }
        #expect(try Data(contentsOf: path) == before)
        #expect(try await VideoPackLibrary.verify(pack).count == 5)
        try Data().write(to: path)
        await #expect(throws: (any Error).self) { try await VideoPackLibrary.verify(pack) }
    }
}
