import AVFoundation
import Foundation
import ImageIO
@testable import MikoPet
@testable import MikoVideo
import MikoVideoCore
import Testing

enum MikoVideoFixture {
    static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static let idleImage = Task {
        let asset = AVURLAsset(url: repo.appendingPathComponent("Assets/VideoPack/clips/idle-breathe.mov"))
        return try await AVAssetImageGenerator(asset: asset).image(at: .zero).image
    }

    static func source(_ key: VideoKey, index: Int = 0, count: Int = 7, side: Int = 384) async throws -> ChromaFrame {
        let image = try await idleImage.value
        var frame = ChromaFrame(width: side, height: side)
        let phase = sin(Double(index) * 2 * .pi / Double(count-1))
        let size = Double(side) * (1.0 + phase * 0.012)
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
            let frame = try await source(key, index: index, count: frames, side: side)
            try await writer.append(frame, at: CMTime(value: Int64(index), timescale: 12))
        }
        try await writer.finish(at: CMTime(value: Int64(frames), timescale: 12))
    }
}

@Suite(.serialized)
struct VideoChromaIngestorTests {
    @Test(arguments: [VideoKey.magenta, .green, .blue])
    func protectedCostumeAndEyes(_ key: VideoKey) async throws {
        let ref = try await MikoVideoFixture.source(.alpha)
        var frame = try await MikoVideoFixture.source(key)
        #expect(try frame.detectedKey() == key)
        frame.matte(key: key, trimCorners: false)
        #expect(frame.bytes[3] == 0)
        // All opaque source pixels in the eyes and hoodie, including the green-on-green contours.
        for (xs, ys) in [(142..<194, 157..<176), (148..<191, 217..<257)] {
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
        var sealed = try await MikoVideoFixture.source(key)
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

    @Test(arguments: [VideoKey.green, .blue])
    func sealedScreenBetweenShoes(_ key: VideoKey) async throws {
        let reference = try await MikoVideoFixture.source(.alpha)
        var frame = try await MikoVideoFixture.source(key)
        // Close the thin exit between the shoes, as a compressed frame can do.
        for x in 165...185 {
            let i = (344 * frame.width + x) * 4
            frame.bytes.replaceSubrange(i..<i+4, with: [80, 80, 80, 255])
        }
        frame.matte(key: key, trimCorners: false)
        var screenPixels = 0, residual = 0, softEdges = 0, spill = 0
        for y in 295..<344 {
            for x in 165...185 {
                let i = (y * frame.width + x) * 4
                if reference.bytes[i+3] == 0 {
                    screenPixels += 1
                    if frame.bytes[i+3] != 0 { residual += 1 }
                }
                if (1..<255).contains(frame.bytes[i+3]) {
                    softEdges += 1
                    let b = Int(frame.bytes[i]), g = Int(frame.bytes[i+1]), r = Int(frame.bytes[i+2])
                    spill = max(spill, key == .green ? g - max(r, b) : b - max(r, g))
                }
            }
        }
        print("\(key.rawValue) sealed shoe gap: \(screenPixels) screen pixels, \(residual) residual, \(softEdges) soft edges, spill=\(spill)")
        #expect(screenPixels >= 12 && residual == 0)
        #expect(softEdges > 0 && spill == 0)
        for (x, y) in [(182, 169), (166, 249)] {
            let i = (y * frame.width + x) * 4
            #expect(frame.bytes[i..<i+4] == reference.bytes[i..<i+4])
            #expect(frame.bytes[i+3] == 255)
        }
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
        let anchor = try await MikoVideoFixture.source(.alpha).primaryAnchor()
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
            let ref = try await MikoVideoFixture.source(.alpha, index: index).normalized(anchor: anchor, width: 512, height: 512, baseline: 0.9, ratio: 0.74).frame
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
        var original = try await MikoVideoFixture.source(.alpha)
        original = try original.normalized(anchor: anchor, width: 512, height: 512, baseline: 0.9, ratio: 0.74).frame
        let bottom = try decoded.primaryAnchor().bottom
        #expect(abs(bottom - 512 * 0.9) <= 2 && decoded.bytes[3] == 0)
        let scale = 512 * 0.74 / anchor.height
        for (name, sourcePoint) in [("eye", CGPoint(x: 180, y: 170)), ("hoodie", CGPoint(x: 166, y: 249))] {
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
        #expect(report.chromaQuality?.passedGate == true)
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

extension VideoChromaIngestorTests {
    @Test func sealedHoleEdgeCostumeAndFloatingWhiteProp() {
        var frame = ChromaFrame(width: 96, height: 80)
        let screen: [UInt8] = [232, 14, 246, 255]
        func paint(_ xs: Range<Int>, _ ys: Range<Int>, _ color: [UInt8]) {
            for y in ys { for x in xs {
                let i = (y*frame.width+x)*4
                frame.bytes.replaceSubrange(i..<i+4, with: color)
            } }
        }
        func pixel(_ x: Int, _ y: Int) -> [UInt8] {
            let i = (y*frame.width+x)*4
            return Array(frame.bytes[i..<i+4])
        }
        paint(0..<96, 0..<80, screen)
        paint(8..<56, 8..<72, [75, 76, 75, 255])
        let cheek: [UInt8] = [210, 178, 241, 255], mint: [UInt8] = [176, 212, 135, 255]
        let orange: [UInt8] = [59, 139, 231, 255], white: [UInt8] = [249, 249, 249, 255]
        for (x, color) in [(10, cheek),(13, mint),(16, orange),(19, white)] { paint(x..<x+2, 8..<10, color) }
        paint(25..<35, 22..<30, [205, 109, 217, 255])
        paint(26..<34, 23..<29, screen)
        paint(19..<20, 40..<41, screen)
        paint(68..<84, 12..<28, [244, 135, 251, 255]) // White at ~50% opacity over the measured screen.
        let k = frame.estimateScreenColor(for: .magenta)
        #expect(k.b == 232 && k.g == 14 && k.r == 246)
        frame.matte(key: .magenta, trimCorners: false, screenColor: k)
        for y in 23..<29 { for x in 26..<34 { #expect(pixel(x,y) == [0,0,0,0]) } }
        #expect(pixel(19,40) == screen)
        let edge = pixel(25,25), prop = pixel(76,20)
        #expect(edge[3] > 0 && edge[3] < 255 && min(edge[0],edge[2]) <= edge[1])
        #expect((90...150).contains(prop[3]) && prop.prefix(3).allSatisfy { abs(Int($0)-Int(prop[3])) <= 2 })
        for (x, color) in [(10, cheek),(13, mint),(16, orange),(19, white)] { #expect(pixel(x,8) == color) }
    }

    @Test func strictGateRejectsBeforePublishingAndOldReportDecodes() async throws {
        let fm = FileManager.default, dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("idle.mp4"), out = dir.appendingPathComponent("out.mov")
        let writer = try await MovieWriter(url: source, width: 128, height: 128, fps: 12, codec: .h264)
        var f = ChromaFrame(width: 128, height: 128)
        try f.draw {
            $0.setFillColor(red: 0, green: 1, blue: 0, alpha: 1); $0.fill(CGRect(x: 0,y: 0,width: 128,height: 128))
            $0.setFillColor(gray: 0.7, alpha: 1); $0.fill(CGRect(x: 20,y: 16,width: 88,height: 96))
            // Strong enough to fail inspection, below the purity required to remove a sealed hole.
            $0.setFillColor(red: 0.45, green: 1, blue: 0.45, alpha: 1); $0.fill(CGRect(x: 48,y: 48,width: 32,height: 32))
        }
        try await writer.append(f, at: .zero)
        try await writer.finish(at: CMTime(value: 1,timescale: 12))
        var opts = VideoIngestOptions()
        opts.width = 128; opts.height = 128
        let report = try await VideoChromaIngestor.ingest(source, to: out, options: opts)
        let stats = try #require(report.chromaQuality)
        #expect(!stats.passedGate && stats.maxInteriorResidualPixels > 12 && stats.worstFrameIndex == 0)
        #expect(stats.meanInteriorResidualPixels == Double(stats.maxInteriorResidualPixels))
        let original = try Data(contentsOf: out)
        await #expect(throws: VideoError.self) {
            try await VideoCommands.run(["--ingest-video", source.path, out.path, "--size", "128", "--strict-quality"])
        }
        #expect(try Data(contentsOf: out) == original)
        var json = try #require(JSONSerialization.jsonObject(with: VideoChromaIngestor.json(report)) as? [String: Any])
        json.removeValue(forKey: "chromaQuality")
        let legacy = try JSONDecoder().decode(IngestReport.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(legacy.chromaQuality == nil && legacy.frames == 1)
        opts.enforceQualityGate = true
        opts.qualityGate = .init(maxInteriorResidualPixels: stats.maxInteriorResidualPixels, maxEdgeSpillPixels: stats.maxEdgeSpillPixels)
        #expect(try await VideoChromaIngestor.ingest(source, to: out, options: opts).chromaQuality?.passedGate == true)
    }

    @Test func packUsesReferenceGeometryAcrossPosturesAndImports() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let input = dir.appendingPathComponent("input"), pack = dir.appendingPathComponent("pack")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func make(_ name: String, width: Int = 128, standing: Bool, offsetX: Int = 0) async throws -> URL {
            let url = input.appendingPathComponent(name + ".mov")
            var frame = ChromaFrame(width: width, height: 128)
            try frame.draw {
                $0.setFillColor(gray: 0.8, alpha: 1)
                $0.fill(CGRect(x: width/2-10+offsetX, y: 16, width: 20, height: standing ? 92 : 46))
            }
            let writer = try await MovieWriter(url: url, width: width, height: 128, fps: 12)
            try await writer.append(frame, at: .zero)
            try await writer.finish(at: CMTime(value: 1, timescale: 12))
            return url
        }
        _ = try await make("idle-a", standing: false)
        let standing = try await make("idle-breathe", standing: true)
        var options = VideoIngestOptions()
        options.width = 128; options.height = 128
        _ = try await VideoPackLibrary.batch(input, to: pack, options: options)
        let measured = try await VideoChromaIngestor.measureReferenceAnchor(from: standing)
        #expect(try VideoPackManifest.load(in: pack).referenceAnchor == measured)
        let seated = try await make("click-wave", standing: false)
        try await VideoPackLibrary.importClip(seated, to: pack)
        func anchor(_ name: String) async throws -> ChromaFrame.Anchor {
            let reader = try await VideoReader(pack.appendingPathComponent("clips/" + name + ".mov"))
            return try #require(try await reader.next()).pixels.primaryAnchor()
        }
        let a = try await anchor("idle-breathe"), b = try await anchor("click-wave")
        #expect(abs(a.height/2-b.height) <= 2 && abs(a.bottom-b.bottom) <= 1)
        let wide = try await make("cheer", width: 256, standing: false)
        try await VideoPackLibrary.importClip(wide, to: pack)
        let fallback = try await anchor("cheer")
        #expect(abs(fallback.height-a.height) <= 2)
        let explicit = dir.appendingPathComponent("explicit")
        try await VideoCommands.run(["--ingest-batch",input.path,explicit.path,"--reference-clip",seated.path,"--strict-quality","--size","128"])
        #expect(try VideoPackManifest.load(in: explicit).referenceAnchor?.sourceClip == seated.lastPathComponent)

        let ear = try await make("idle-ear-play", standing: false, offsetX: 12)
        let partial = dir.appendingPathComponent("partial")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: false)
        try FileManager.default.linkItem(at: ear, to: partial.appendingPathComponent(ear.lastPathComponent))
        func expectOriginalGeometry() async throws {
            #expect(try VideoPackManifest.load(in: pack).referenceAnchor == measured)
            let pose = try await anchor("idle-ear-play")
            #expect(abs(pose.height-b.height) <= 2 && abs(pose.bottom-b.bottom) <= 1)
            #expect(pose.centerX > a.centerX + 10)
        }
        try await VideoPackLibrary.importClip(ear, to: pack)
        try await expectOriginalGeometry()
        _ = try await VideoPackLibrary.batch(partial, to: pack, options: options)
        try await expectOriginalGeometry()

        let earReference = try await VideoChromaIngestor.measureReferenceAnchor(from: ear)
        var override = options
        override.referenceAnchor = earReference
        _ = try await VideoPackLibrary.batch(partial, to: pack, options: override)
        #expect(try VideoPackManifest.load(in: pack).referenceAnchor == earReference)
        let centered = try await anchor("idle-ear-play")
        #expect(abs(centered.height-a.height) <= 2 && abs(centered.centerX-a.centerX) <= 1)
        _ = try await VideoPackLibrary.batch(input, to: pack, options: options)
        try await expectOriginalGeometry()
    }
}

extension VideoChromaIngestorTests {
    @Test(arguments: [VideoKey.green, .blue])
    func compressedExteriorSeamsAreDespilledButSealedColorSurvives(_ key: VideoKey) {
        var f = ChromaFrame(width: 96, height: 64)
        let plate: [UInt8] = key == .green ? [0,255,0,255] : [255,0,0,255]
        let seam: [UInt8] = key == .green ? [30,180,35,255] : [180,30,35,255]
        for y in 0..<64 {
            for x in 0..<96 {
                let i = (y*96+x)*4
                let isBody = (10..<86).contains(x) && (6..<58).contains(y)
                let color = !isBody ? plate : ((y == 30 && x < 58 || x == 54 && y == 40) ? seam : [95,95,95,255])
                f.bytes.replaceSubrange(i..<i+4, with: color)
            }
        }
        f.matte(key: key, trimCorners: false)
        let i = (30*96+54)*4
        #expect(f.bytes[i+3] > 0 && f.bytes[i+3] < 255)
        #expect(f.bytes[i+(key == .green ? 1 : 0)] <= max(f.bytes[i+2],f.bytes[i+(key == .green ? 0 : 1)]))
        let sealed = (40*96+54)*4
        #expect(Array(f.bytes[sealed..<sealed+4]) == seam)
    }
}
