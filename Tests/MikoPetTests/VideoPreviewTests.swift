import Foundation
import MikoVideoCore
import Testing

struct VideoPreviewTests {
    @Test func builtInCatalogAndFixedLoops() throws {
        let root = MikoVideoFixture.repo.appendingPathComponent("Assets/VideoPack")
        let manifest = try VideoPackManifest.load(in: root)
        let entries = VideoPreviewCatalog(slots: manifest.slots).items
        #expect(entries.count == 16 && Set(entries.map(\.id)).count == 16)
        var counts = [0, 0, 0], files = Set<String>()
        for item in entries {
            var state = VideoPreviewPlaybackState(item: item, tempo: .lively, rates: manifest.playbackRates)
            #expect(item.name(chinese: true) != item.name(chinese: false))
            switch item.mode {
            case .loop:
                counts[0] += 1
                for _ in 0..<3 {
                    let next = state.finished(state.command)
                    #expect(next == nil && state.phase == .looping && state.command.clipPath == item.path)
                }
            case .oneShot:
                counts[1] += 1
                let next = state.finished(state.command)
                #expect(next == nil && state.phase == .finished && !state.canEnd)
            case let .relay(relay):
                counts[2] += 1
                if let start = relay.start {
                    #expect(state.command.clipPath == start && state.successor?.clipPath == relay.loop)
                    let loop = state.finished(state.command)
                    #expect(loop?.clipPath == relay.loop && loop?.crossfadeMs == 0 && state.phase == .looping)
                    files.insert(start)
                }
                if let end = relay.end {
                    #expect(state.canEnd)
                    let ending = state.end()
                    #expect(ending?.clipPath == end && ending?.crossfadeMs == 0 && state.phase == .outro)
                    let next = state.finished(state.command)
                    #expect(next == nil && state.phase == .finished)
                    files.insert(end)
                } else { #expect(!state.canEnd) }
            }
            files.insert(item.path)
        }
        #expect(counts == [3, 6, 7] && files == Set(manifest.paths) && files.count == 24)
        let all = try #require(FileManager.default.enumerator(atPath: root.path)?.allObjects as? [String])
        #expect(Set(all.filter { $0 != "clips" }) == files.union(["manifest.json"]))
    }

    @Test func partialRelaysReusePathsAndQueueEndWithoutRepeatingIntro() throws {
        var slots = VideoSlots()
        slots.relays["working"] = [.init(start: "start.mov", loop: "shared.mov", end: "end.mov"),
                                   .init(loop: "shared.mov", end: "end.mov"), .init(start: "start.mov", loop: "shared.mov")]
        slots.loops["idle"] = ["shared.mov"]
        let items = VideoPreviewCatalog(slots: slots).items
        #expect(items.count == 4 && Set(items.map(\.id)).count == 4)
        #expect(items.allSatisfy { $0.name(chinese: true).contains("shared.mov") })
        let rates = VideoPlaybackRates(transitions: 1.4, slots: ["working": 1.2], clips: ["end.mov": 2])
        var state = VideoPreviewPlaybackState(item: items[0], tempo: .lively, rates: rates)
        let intro = state.command
        #expect(intro.playbackRate == 1.4 && state.successor?.playbackRate == 1.2)
        let queued = state.end()
        #expect(queued == nil && state.phase == .intro && !state.canEnd)
        #expect(state.successor?.clipPath == "end.mov" && state.successor?.playbackRate == 2)
        state.setTempo(.brisk)
        #expect(state.command.playbackRate == 1.65 && state.successor?.playbackRate == 2.36)
        let stale = state.finished(intro)
        #expect(stale == nil && state.phase == .intro)
        let end = state.finished(state.command)
        #expect(end?.clipPath == "end.mov" && state.phase == .outro)
        let done = state.finished(state.command)
        #expect(done == nil && state.phase == .finished)
        let noIntro = VideoPreviewPlaybackState(item: items[1], tempo: .original, rates: rates)
        #expect(noIntro.phase == .looping && noIntro.canEnd && noIntro.command.playbackRate == 1)
        var noEnd = VideoPreviewPlaybackState(item: items[2], tempo: .lively, rates: nil)
        #expect(!noEnd.canEnd && noEnd.phase == .intro)
        _ = noEnd.finished(noEnd.command)
        #expect(noEnd.phase == .looping && !noEnd.canEnd)
    }

    @Test func resolverHonorsLaunchBoundariesAndReportsInvalidExternal() async throws {
        let bundle = URL(fileURLWithPath: "/mock/Test.app/Contents/Resources/VideoPack")
        let dev = URL(fileURLWithPath: "/mock/work/Assets/VideoPack")
        let custom = URL(fileURLWithPath: "/mock/custom"), cli = URL(fileURLWithPath: "/mock/cli")
        let saved = URL(fileURLWithPath: "/mock/missing")
        let search = [URL(fileURLWithPath: "/mock/work/build")]
        @Sendable func load(_ url: URL, _ source: VideoPackSource) async throws -> VideoPackManifest {
            guard [bundle.path, custom.path, cli.path, dev.path].contains(url.path) else { throw VideoError("missing") }
            return VideoPackManifest(name: url.lastPathComponent)
        }
        let app = VideoPackResolver(bundled: bundle, packaged: true, searchFrom: search)
        #expect(try await app.resolve(cli: nil, saved: nil, load: load).source == .bundled)
        #expect(try await app.resolve(cli: nil, saved: custom, load: load).source == .customExternal)
        #expect(try await app.resolve(cli: cli, saved: custom, load: load).source == .cliOverride)
        let fallback = try await app.resolve(cli: nil, saved: saved, load: load)
        #expect(fallback.root == bundle && fallback.diagnostic?.contains(saved.path) == true)
        let broken = VideoPackResolver(bundled: saved, packaged: true, searchFrom: search)
        await #expect(throws: VideoError.self) { try await broken.resolve(cli: nil, saved: nil, load: load) }
        let development = VideoPackResolver(bundled: nil, packaged: false, searchFrom: search)
        let pack = try await development.resolve(cli: nil, saved: nil, load: load)
        #expect(pack.source == .devAssets && pack.root.path == dev.path)
    }

    @Test func drinkingMarkerIsOptionalAndComparedInMediaTime() throws {
        var manifest = videoTestManifest()
        #expect(manifest.drinkingFirstSipSeconds == nil && !manifest.isBeforeFirstSip(clip: "idle.mov", seconds: 0))
        manifest.slots.oneShots["idleVignette"] = ["drinking-tea.mov", "sneak-snack.mov"]
        for invalid in [0, -1, Double.nan, .infinity] {
            manifest.drinkingFirstSipSeconds = invalid
            #expect(throws: VideoError.self) { try manifest.validate() }
        }
        manifest.drinkingFirstSipSeconds = 76.0 / 24
        #expect(manifest.isBeforeFirstSip(clip: "drinking-tea.mov", seconds: 75.0 / 24))
        #expect(!manifest.isBeforeFirstSip(clip: "drinking-tea.mov", seconds: 76.0 / 24))
        #expect(!manifest.isBeforeFirstSip(clip: "sneak-snack.mov", seconds: 0))
    }
}
