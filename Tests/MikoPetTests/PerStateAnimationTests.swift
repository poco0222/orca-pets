import Foundation
import MikoPetCore
import Testing

@Suite("Per-state animation packs")
struct PerStateAnimationTests {
    private func sheet(_ path: String = "states/idle.png", columns: Int? = 6, rows: Int? = 5,
                       durations: [Int] = Array(repeating: 33, count: 30), poses: [Int]? = nil,
                       hold: Int? = nil) -> AnimationState {
        AnimationState(sheet: path, columns: columns, rows: rows, frameWidth: 192,
                       frames: 30, frameDurationsMs: durations, loop: true,
                       typingPoseFrames: poses, landingHoldFrameIndex: hold)
    }

    private func pack(running: AnimationState? = nil, jump: AnimationState? = nil,
                      shared: Bool = false, badges: [String: String]? = nil) -> AnimationManifest {
        var states = Dictionary(uniqueKeysWithValues: PetStateName.coreCases.map { ($0.rawValue, sheet("states/\($0.rawValue).png")) })
        if let running { states["running"] = running }
        if let jump { states["jumping"] = jump }
        if shared { states["waiting"] = AnimationState(row: 0, frames: 1, frameDurationsMs: [200], loop: true) }
        return AnimationManifest(version: 3, spritesheet: shared ? "shared.png" : nil,
                                 frameWidth: 384, frameHeight: 384, columns: shared ? 1 : nil,
                                 rows: shared ? 1 : nil, states: states, badges: badges)
    }

    @Test func pureAndMixedSheetsRoundTrip() throws {
        for shared in [false, true] {
            let manifest = try AnimationManifest.decode(from: JSONEncoder().encode(pack(shared: shared)))
            try manifest.validate()
            #expect(manifest.effectiveRenderingMode == .smooth)
            #expect(manifest.resolvedFrameWidth(for: .idle) == 192)
            #expect(manifest.resolvedFrameHeight(for: .idle) == 384)
            #expect(manifest.resolvedFrameWidth(for: .waiting) == (shared ? 384 : 192))
        }
    }

    @Test func invalidLayoutsAreRejected() {
        let paths = ["", "  ", "/outside.png", "~user/a", "states\\idle.png", "../a", "states/../../a", "states/../idle"]
        let invalid = paths.map { sheet($0) } + [
            sheet(columns: 0), sheet(rows: nil), sheet(rows: 4), sheet(columns: .max),
            sheet(durations: [33]), sheet(durations: [0] + Array(repeating: 33, count: 29)),
            sheet(poses: [0]), sheet(poses: [0, 2, 4, 6, 30]), sheet(hold: -1), sheet(hold: 30),
            AnimationState(frames: 1, frameDurationsMs: [33], loop: false)
        ]
        for state in invalid {
            #expect(throws: AnimationManifest.ValidationError.self) { try pack(running: state).validate() }
        }
    }

    @Test func invalidBadgeDeclarationsAreRejected() {
        #expect(throws: AnimationManifest.ValidationError.invalidLayout("Unknown badge 'idle'.")) {
            try pack(badges: ["idle": "badges/idle.png"]).validate()
        }
        for path in ["", "  ", "/outside.png", "~user/a", "badges\\a", "badges/\0.png", "../a", "badges/../a"] {
            #expect(throws: AnimationManifest.ValidationError.self) {
                try pack(badges: ["review": path]).validate()
            }
        }
    }

    @Test func missingBadgeAndEscapingSymlinkReportTheDeclaredBadge() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = temp.appendingPathComponent("pack")
        try fm.createDirectory(at: source.appendingPathComponent("states"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let manifest = pack(badges: ["review": "review.png"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent(AnimationManifest.defaultFilename))
        for path in manifest.states.values.compactMap(\.sheet) {
            try Data().write(to: source.appendingPathComponent(path))
        }
        let badge = source.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent("review.png")
        let error = AssetResolverError.missingBadgeImage(badge: "review", expectedURL: badge)
        #expect(throws: error) { try AssetResolver.loadAssets(in: source) }
        try fm.createDirectory(at: badge, withIntermediateDirectories: false)
        let directoryURL = badge.deletingLastPathComponent().appendingPathComponent("review.png", isDirectory: true)
        #expect(throws: AssetResolverError.missingBadgeImage(badge: "review", expectedURL: directoryURL)) {
            try AssetResolver.loadAssets(in: source)
        }
        try fm.removeItem(at: badge)
        let outside = temp.appendingPathComponent("outside.png")
        try Data().write(to: outside)
        try fm.createSymbolicLink(at: badge, withDestinationURL: outside)
        #expect(throws: error) { try AssetResolver.loadAssets(in: source) }
        #expect(throws: error) { try AssetResolver.packageAssets(from: source, to: temp.appendingPathComponent("result")) }
    }

    @Test func resolverChecksAllFilesAndRejectsEscapingSymlinksWithoutDecoding() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = temp.appendingPathComponent("pack")
        try fm.createDirectory(at: dir.appendingPathComponent("states"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let manifest = pack(shared: true)
        try JSONEncoder().encode(manifest).write(to: dir.appendingPathComponent(AnimationManifest.defaultFilename))
        for state in manifest.states.values {
            try Data([1]).write(to: dir.appendingPathComponent(state.sheet ?? "shared.png"))
        }
        let resolved = try AssetResolver.loadAssets(in: dir)
        #expect(resolved.stateSheetURLs.count == 18)
        #expect(resolved.stateSheetURLs[.waiting] == resolved.spritesheetURL)
        let url = try #require(resolved.stateSheetURLs[.sitting])
        try fm.removeItem(at: url)
        #expect(throws: AssetResolverError.self) { try AssetResolver.loadAssets(in: dir) }
        let external = temp.appendingPathComponent("outside")
        try Data().write(to: external)
        try fm.createSymbolicLink(at: url, withDestinationURL: external)
        #expect(throws: AssetResolverError.self) { try AssetResolver.loadAssets(in: dir) }
    }

    @Test func manifestMustResolveInsidePackBeforeDecoding() throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let dir = temp.appendingPathComponent("pack")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        let external = temp.appendingPathComponent("invalid.json")
        try Data("invalid JSON".utf8).write(to: external)
        let manifest = dir.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(AnimationManifest.defaultFilename)
        try fm.createSymbolicLink(at: manifest, withDestinationURL: external)
        #expect(throws: AssetResolverError.invalidManifestFile(expectedURL: manifest)) {
            try AssetResolver.loadAssets(in: dir)
        }
    }

    @Test(arguments: [false, true])
    func packagingCopiesOnlyTheVerifiedManifestAndReferencedSheets(withBadge: Bool) throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = temp.appendingPathComponent("pack")
        let output = temp.appendingPathComponent("Resources")
        try fm.createDirectory(at: source.appendingPathComponent("states"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }

        let badgePath = "badges/review.png"
        try fm.createDirectory(at: source.appendingPathComponent("badges"), withIntermediateDirectories: true)
        let manifest = pack(shared: true, badges: withBadge ? ["review": badgePath] : nil)
        let data = try JSONEncoder().encode(manifest)
        let original = source.appendingPathComponent("original.json")
        try data.write(to: original)
        let filename = AnimationManifest.defaultFilename
        try fm.createSymbolicLink(at: source.appendingPathComponent(filename), withDestinationURL: original)
        let sheets = Set(manifest.states.values.compactMap(\.sheet)).union(["shared.png"])
        for path in sheets.union([badgePath, "badges/unused.png", "states/idle.heic", "states/.DS_Store", "miko-spritesheet.png"]) {
            try Data(path.utf8).write(to: source.appendingPathComponent(path))
        }
        try AssetResolver.packageAssets(from: source, to: output)
        let expected = sheets.union(["states", filename]).union(withBadge ? ["badges", badgePath] : [])
        #expect(Set(try fm.subpathsOfDirectory(atPath: output.path)) == expected)
        try fm.removeItem(at: original)
        #expect(try Data(contentsOf: output.appendingPathComponent(filename)) == data)
        let packaged = try AssetResolver.loadAssets(in: output)
        #expect(packaged.manifest == manifest)
        #expect(packaged.badgeURLs.count == (withBadge ? 1 : 0))
    }

    @Test func fourFrameLegacyTypingClampsBurstToLastFrame() throws {
        let states = Dictionary(uniqueKeysWithValues: PetStateName.coreCases.enumerated().map { row, name in
            (name.rawValue, AnimationState(row: row, frames: 4, frameDurationsMs: [50, 50, 50, 50], loop: true))
        })
        let manifest = AnimationManifest(version: 2, spritesheet: "legacy.png", frameWidth: 512, frameHeight: 512,
                                         columns: 4, rows: states.count, states: states)
        try manifest.validate()
        #expect([1, 2, 3, 0, 5].map(manifest.resolvedTypingFrameIndex) == [1, 2, 3, 0, 3])
    }

    @Test func originalNineRowV1AndSixFrameV2PreserveKeyboardRhythm() throws {
        for version in [1, 2] {
            let names = version == 1 ? PetStateName.v1CoreCases : PetStateName.coreCases
            let states = Dictionary(uniqueKeysWithValues: names.enumerated().map {
                ($1.rawValue, AnimationState(row: $0, frames: 6, frameDurationsMs: Array(repeating: 150, count: 6), loop: $1 != .waving))
            })
            let m = AnimationManifest(version: version, spritesheet: "legacy.png", frameWidth: 512, frameHeight: 512,
                                      columns: 6, rows: names.count, states: states)
            try m.validate()
            let fm = FileManager.default
            let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            let output = temp.appendingPathComponent("output")
            try fm.createDirectory(at: temp, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: temp) }
            try JSONEncoder().encode(m).write(to: temp.appendingPathComponent(AnimationManifest.defaultFilename))
            try Data().write(to: temp.appendingPathComponent("legacy.png"))
            #expect(try AssetResolver.loadAssets(in: temp).badgeURLs.isEmpty)
            try AssetResolver.packageAssets(from: temp, to: output)
            let legacy = try AssetResolver.loadAssets(in: output)
            #expect(legacy.manifest == m && legacy.badgeURLs.isEmpty)
            #expect(Set(try fm.subpathsOfDirectory(atPath: output.path)) == [AnimationManifest.defaultFilename, "legacy.png"])
            #expect(m.effectiveRenderingMode == (version == 1 ? .pixelated : .smooth))
            #expect(m.isLandingHoldFrame(state: .jumping, frameIndex: 5, durationMs: 6000))
            #expect(!m.isLandingHoldFrame(state: .jumping, frameIndex: 4, durationMs: 6000))
            var engine = TypingRhythmEngine()
            for i in 0..<5 {
                let pose = engine.registerTap(now: Double(i) / 10)
                #expect(m.resolvedTypingFrameIndex(forLegacyFrame: pose) == pose)
            }
            if version == 1 {
                #expect(m.state(for: .startled) == m.state(for: .waving))
                #expect(m.state(for: .petted) == m.state(for: .idle))
            }
        }
    }

    @Test func thirtyFrameRunningMapsRestStrokesAndBurst() {
        let m = pack(running: sheet(poses: [0, 6, 10, 16, 26]))
        var engine = TypingRhythmEngine()
        var output: [Int] = []
        for i in 0..<5 { output.append(m.resolvedTypingFrameIndex(forLegacyFrame: engine.registerTap(now: Double(i) / 10))) }
        #expect(output == [6, 10, 16, 0, 26])
        #expect(engine.advance(now: 0.8).map(m.resolvedTypingFrameIndex) == 0)
        #expect([-1, 1, 2, 3, 5, 9].map(pack().resolvedTypingFrameIndex) == [0, 6, 12, 17, 29, 29])
    }

    @Test func legacyPackHoldsEachKeyUntilTheNextInput() throws {
        let manifest = pack(running: sheet(poses: [0, 6, 10, 12, 22]))
        try manifest.validate()
        var animator = SpriteAnimator(manifest: manifest)
        animator.setState(.running)
        animator.setTypingPose(1)
        #expect(animator.displayedFrameIndex == 6)
        #expect(animator.currentFrameDurationMs == nil)
        #expect(animator.advanceFrame() == .unchanged)
        animator.setTypingPose(nil)
        #expect(animator.currentFrameDurationMs == 33)
    }

    @Test func explicitLandingHoldTakesPriorityOverFinalFrameDuration() {
        var controller = PetStateController(baseState: .idle)
        controller.handleDoubleClick()
        let explicit = pack(jump: sheet(hold: 24))
        #expect(!explicit.isLandingHoldFrame(state: .jumping, frameIndex: 29, durationMs: 6000))
        let hold = explicit.isLandingHoldFrame(state: .jumping, frameIndex: 24, durationMs: 33)
        let ended = controller.handleFrameAdvanced(reachedLandingHold: hold)
        #expect(ended && controller.presentation.animation == .idle)
        #expect(!explicit.isLandingHoldFrame(state: .idle, frameIndex: 24, durationMs: 6000))
        let legacy = pack()
        #expect(!legacy.isLandingHoldFrame(state: .jumping, frameIndex: 28, durationMs: 6000))
        #expect(!legacy.isLandingHoldFrame(state: .jumping, frameIndex: 29, durationMs: 999))
        #expect(legacy.isLandingHoldFrame(state: .jumping, frameIndex: 29, durationMs: 1000))
    }

    @Test func landingHoldMustFollowTheFirstFrame() throws {
        #expect(throws: AnimationManifest.ValidationError.invalidLayout("landingHoldFrameIndex for 'jumping' must be in 1..<30 (got 0).")) {
            try pack(jump: sheet(hold: 0)).validate()
        }
        try pack(jump: sheet(hold: 1)).validate()
    }

    @Test func frameClockCompensatesForJitterAndRestartsAfterSleep() {
        var clock = FrameClock()
        var now = 0.0
        for i in 1...30 {
            let ms = i % 3 == 0 ? 34 : 33
            let timing = clock.schedule(now: now, frameDurationMs: ms)
            #expect(abs(timing.tolerance - Double(ms) / 10000) < 0.000001)
            now += timing.interval + 0.002
        }
        #expect(abs((clock.nextDeadline ?? 0) - 1) < 0.000001)
        let late = clock.schedule(now: 1.09, frameDurationMs: 33)
        #expect(late.interval == 0.004)
        let wake = clock.schedule(now: 10, frameDurationMs: 33)
        #expect(abs(wake.interval - 0.033) < 0.000001)
        clock.reset()
        #expect(clock.nextDeadline == nil)
        let long = clock.schedule(now: 40, frameDurationMs: 6000)
        #expect(long.interval == 6 && long.tolerance == 0.005)
        let longJitter = clock.schedule(now: 46.5, frameDurationMs: 1000)
        #expect(longJitter.interval == 0.5)
        let longDelay = clock.schedule(now: 50, frameDurationMs: 1000)
        #expect(longDelay.interval == 1)
    }

    @Test func evictionFollowsUseAndReleasesItsBackingObject() {
        final class Frames {}
        var cache = StateFrameCache<Frames>(capacity: 2)
        cache.insert(Frames(), for: .idle)
        cache.insert(Frames(), for: .petted)
        let isPettedAlive = { [weak frames = cache.frames(for: .petted)] in frames != nil }
        let idle = cache.frames(for: .idle)
        cache.insert(Frames(), for: .waving)
        #expect(!isPettedAlive())
        #expect(!cache.contains(.petted) && cache.count == 2)
        #expect(cache.frames(for: .idle) === idle)
        cache.insert(Frames(), for: .idle)
        #expect(cache.count == 2)
    }
}
