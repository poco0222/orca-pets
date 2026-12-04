import Foundation
import ImageIO
@testable import MikoPet
import MikoPetCore
import Testing

@Suite("M9 asset packs")
struct M9ManifestTests {
    private func writePNG(to url: URL, width: Int, height: Int) throws {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let dest = try #require(CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(context.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
    }

    @MainActor @Test(arguments: [1, 2, 3, 4])
    func resolutionAndPackaging(version: Int) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let names = version == 1 ? PetStateName.v1CoreCases : PetStateName.coreCases + (version == 4 ? [.notice] : [])
        let shared = version < 3
        var states: [String: AnimationState] = [:]
        for (row, name) in names.enumerated() {
            let w = row % 6 + 2, h = row % 5 + 1
            let sheet = "\(name.rawValue).png"
            states[name.rawValue] = AnimationState(row: shared ? row : nil, sheet: shared ? nil : sheet,
                columns: shared ? nil : 2, rows: shared ? nil : 1, frameWidth: w, frameHeight: h,
                frames: 2, frameDurationsMs: [40, 45], loop: name != .notice)
            if !shared { try writePNG(to: root.appendingPathComponent(sheet), width: 2*w, height: h) }
        }
        if shared { try writePNG(to: root.appendingPathComponent("shared.png"), width: 16, height: names.count * 6) }
        let manifest = AnimationManifest(version: version, spritesheet: shared ? "shared.png" : nil, frameWidth: 8,
            frameHeight: 6, columns: shared ? 2 : nil, rows: shared ? names.count : nil, states: states)
        try manifest.validate()
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent(AnimationManifest.defaultFilename))
        let output = root.appendingPathComponent("package")
        try AssetResolver.packageAssets(from: root, to: output)
        let assets = try AssetResolver.loadAssets(in: output)
        let sheet = try SpriteSheet(assets: assets)
        try sheet.verifyDeclaredAssets()
        #expect(manifest.declaredSupportedStates == names)
        #expect(assets.declaredSheetURLs.count == names.count)
        let sitting: PetStateName = version == 1 ? .idle : .sitting
        let mapping: [(PetStateName, PetStateName)] = [
            (.workIntense, .running), (.landing, .idle), (.pouting, sitting), (.drowsySit, sitting),
            (.notice, version == 4 ? .notice : .idle), (.startled, version == 1 ? .waving : .startled)]
        for (request, expected) in mapping {
            #expect(manifest.resolvedStateName(for: request) == expected)
            #expect(assets.resolvedSheetURL(for: request) == assets.stateSheetURLs[expected])
            #expect(manifest.resolvedHeadHitRegion(for: request) == .fallback(for: expected))
            let frames = try sheet.loadFrames(for: request)
            let actual = try sheet.loadFrames(for: expected)
            #expect(frames.count == states[expected.rawValue]?.frames)
            #expect(frames[0] === actual[0])
            #expect(frames[0].width == manifest.resolvedFrameWidth(for: request))
            #expect(frames[0].height == manifest.resolvedFrameHeight(for: request))
        }
        var player = SpriteAnimator(manifest: manifest)
        player.setState(.workIntense, allowStandingNotice: true)
        #expect(player.isShowingNotice == (version == 4))
        #expect(manifest.resolvedFirstSipCompleteFrame() == 0)
        if version == 4 {
            let url = try #require(assets.resolvedSheetURL(for: .notice))
            let bytes = try Data(contentsOf: url)
            try bytes.dropLast(12).write(to: url)
            #expect(throws: SpriteSheetError.self) { try sheet.verifyDeclaredAssets() }
            try FileManager.default.removeItem(at: url)
            #expect(throws: AssetResolverError.self) { try AssetResolver.loadAssets(in: output) }
        }
    }

    private var repoManifest: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Assets/\(AnimationManifest.defaultFilename)")
    }

    @Test func historicalV1IdleCannotBeInterruptedAsDrinking() throws {
        // c9c9628:Assets/miko-animations.json, compacted for checkouts without Git history.
        let json = """
        {"version":1,"columns":6,"rows":9,"frameHeight":512,"frameWidth":512,"spritesheet":"miko-spritesheet.png",
         "states":{
           "idle":{"row":0,"frames":6,"frameDurationsMs":[4200,160,3800,1150,3400,1150],"loop":true},
           "running-right":{"row":1,"frames":4,"frameDurationsMs":[145,145,145,145],"loop":true},
           "running-left":{"row":2,"frames":4,"frameDurationsMs":[145,145,145,145],"loop":true},
           "jumping":{"row":3,"frames":6,"frameDurationsMs":[220,130,220,300,240,6000],"loop":false},
           "waiting":{"row":4,"frames":4,"frameDurationsMs":[4800,1100,3600,1300],"loop":true},
           "running":{"row":5,"frames":6,"frameDurationsMs":[2600,360,360,360,5600,900],"loop":true},
           "review":{"row":6,"frames":4,"frameDurationsMs":[4600,750,4000,1050],"loop":true},
           "waving":{"row":7,"frames":6,"frameDurationsMs":[220,200,200,190,280,200],"loop":false},
           "failed":{"row":8,"frames":4,"frameDurationsMs":[380,340,380,560],"loop":false}}}
        """
        let m = try AnimationManifest.decode(from: Data(json.utf8))
        try m.validate()
        #expect(m.resolvedStateName(for: .drinking) == .idle && m.resolvedFirstSipCompleteFrame() == 0)
        var pet = PetStateController()
        var player = SpriteAnimator(manifest: m)
        var grumpiness = GrumpinessEngine()
        for click in 0..<2 {
            pet.setIdleActivity(.drinking)
            pet.applyPresentation(to: &player, allowStandingNotice: true)
            #expect(player.currentAnimation.frames == 6 && !player.isInPreFirstSipDrinking)
            grumpiness.noteInterruption(preFirstSip: player.isInPreFirstSipDrinking, dragging: false,
                                        eligible: true, now: Double(click))
            pet.handleSingleClick()
            pet.applyPresentation(to: &player)
            pet.handleAnimationFinished()
        }
        #expect(!grumpiness.pendingPouting)
    }

    private func pack(replacing name: PetStateName, loop: Bool, slices: [String: AnimationSlice]? = nil) throws -> AnimationManifest {
        let source = try AnimationManifest.load(from: repoManifest)
        var states = source.states
        states[name.rawValue] = AnimationState(sheet: "\(name.rawValue).heic", columns: 8, rows: 1, frames: 8,
                                               frameDurationsMs: Array(repeating: 33, count: 8), loop: loop, slices: slices)
        return AnimationManifest(version: 4, frameWidth: source.frameWidth, frameHeight: source.frameHeight, states: states)
    }

    @Test func stitchedSlicesMustBeContiguousAndReachTheEnd() throws {
        let first = AnimationSlice(startFrame: 2, frames: 2, clip: "first")
        let adjacent = AnimationSlice(startFrame: 4, frames: 4)
        let gap = AnimationSlice(startFrame: 5, frames: 3)
        let shortTail = AnimationSlice(startFrame: 4, frames: 3)
        try pack(replacing: .notice, loop: false, slices: ["second": adjacent, "first": first]).validate()
        for invalid in [gap, shortTail] {
            let manifest = try pack(replacing: .notice, loop: false, slices: ["second": invalid, "first": first])
            #expect(throws: AnimationManifest.ValidationError.self) { try manifest.validate() }
        }
        try pack(replacing: .notice, loop: false, slices: [
            "a": AnimationSlice(startFrame: 1, frames: 1), "b": shortTail]).validate()
    }

    @Test(arguments: [PetStateName.landing, .notice, .cheerJump, .rainShelter])
    func loopingOneShotsAreRejectedAndStopEvenWithoutValidation(name: PetStateName) throws {
        let m = try pack(replacing: name, loop: true)
        #expect(throws: AnimationManifest.ValidationError.self) { try m.validate() }
        var player = SpriteAnimator(manifest: m, initialState: name)
        for frame in 1..<8 { #expect(player.advanceFrame() == .frameChanged(frame)) }
        #expect(player.advanceFrame() == .finished)
        #expect(player.isOnLastFrame && player.frameIndex == 7 && player.currentFrameDurationMs == nil)
        #expect(player.advanceFrame() == .unchanged)
    }

    @Test func invalidDeclaredMetadata() throws {
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: repoManifest)) as? [String: Any])
        let existing = try #require(json["states"] as? [String: [String: Any]])
        func rejects(_ name: String, _ key: String, _ value: Any) throws {
            var states = existing
            states[name, default: existing["notice"]!][key] = value
            json["states"] = states
            let m = try AnimationManifest.decode(from: JSONSerialization.data(withJSONObject: json))
            #expect(throws: AnimationManifest.ValidationError.self) { try m.validate() }
        }
        func slice(_ start: Int, _ frames: Int) -> [String: Int] { ["startFrame": start, "frames": frames] }
        for (key, value) in [("", slice(0, 1)), ("x", slice(-1, 1)), ("x", slice(0, 0)),
                             ("x", slice(Int.max, 2)), ("x", slice(2, Int.max))] {
            try rejects("notice", "slices", [key: value])
        }
        try rejects("future", "slices", ["a": slice(0, 2), "b": slice(1, 2)])
        try rejects("notice", "slices", ["a": ["startFrame": 0, "frames": 1, "clip": " "]])
        try rejects("idle", "slices", ["a": slice(26, 1)])
        let valid = try #require(existing["notice"]?["headHitRegion"] as? [String: Double])
        for (key, value) in [("radiusX", 0.0), ("radiusY", -0.1), ("radiusX", 1.01), ("centerY", -0.1),
                             ("centerX", 1.1), ("maxY", -0.1), ("earMinX", 0.9), ("earMaxY", 1.1)] {
            try rejects("notice", "headHitRegion", valid.merging([key: value]) { _, v in v })
        }
        try rejects("future", "headHitRegion", valid.filter { $0.key != "earMaxX" })
        try rejects("notice", "firstSipCompleteFrame", 0)
        try rejects("drinking", "firstSipCompleteFrame", -1)
        try rejects("drinking", "firstSipCompleteFrame", 30)
    }

    @Test func deliveredHitProbesAndLegacyBoundaries() throws {
        let m = try AnimationManifest.load(from: repoManifest)
        #expect(m.declaredSupportedStates == PetStateName.allCases && m.states.count == 31)
        let probes: [(PetStateName, [(Int, Int)])] = [
            (.idle, [(178,144),(118,71),(223,54)]), (.notice, [(170,149),(114,74),(226,71)]),
            (.workIntense, [(165,185),(86,134),(217,104)]), (.drowsySit, [(179,186),(123,109),(246,101)]),
            (.pouting, [(189,131),(146,61),(242,61)]), (.landing, [(178,150),(114,83),(230,66)])]
        for (state, points) in probes {
            let region = try #require(m.state(for: state)?.headHitRegion)
            #expect(m.resolvedHeadHitRegion(for: state) == region)
            for (x,y) in points {
                #expect(region.contains(normalizedPoint: CGPoint(x: Double(x)/384, y: Double(y)/384)))
            }
            #expect(!region.contains(normalizedPoint: CGPoint(x: region.centerX, y: region.maxY.nextUp)))
        }
        for state in PetStateName.allCases {
            let chin: Double = switch state {
            case .running, .workIntense, .waiting, .review, .failed, .rainShelter: 0.625
            case .sleeping, .startled: 0.59
            case .sitting, .drinking, .drowsySit: 0.565
            default: 0.52
            }
            let region = HeadHitRegion.fallback(for: state)
            #expect(region.maxY == chin && region.centerY == chin - 0.22)
            #expect(region == HeadHitRegion(centerX: 0.48, centerY: chin - 0.22, radiusX: 0.28,
                radiusY: 0.23, maxY: chin, earMinX: 0.24, earMaxX: 0.65, earMaxY: chin - 0.24))
        }
        let exact = HeadHitRegion(centerX: 0.5, centerY: 0.5, radiusX: 0.25, radiusY: 0.25,
                                  maxY: 0.7, earMinX: 0.125, earMaxX: 0.75, earMaxY: 0.25)
        #expect(exact.contains(normalizedPoint: CGPoint(x: 0.125, y: 0.125)))
        #expect(!exact.contains(normalizedPoint: CGPoint(x: 0.125, y: 0.25)))
        #expect(!exact.contains(normalizedPoint: CGPoint(x: 0.75, y: 0.5)))
        #expect(!exact.contains(normalizedPoint: CGPoint(x: CGFloat.nan, y: 0.1)))
    }
}
