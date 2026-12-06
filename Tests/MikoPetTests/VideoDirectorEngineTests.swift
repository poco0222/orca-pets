import MikoVideoCore
import Testing

struct VideoDirectorEngineTests {
    @Test func relayUpdatesRequestedDuringOutroAndImmediateDrag() {
        var engine = VideoDirectorEngine(manifest: videoTestManifest(), seed: 24)
        #expect(engine.request(.idle)?.shouldLoop == true)
        #expect(engine.request(.working)?.clipPath == "work-start.mov")
        #expect(engine.finished()?.clipPath == "work-loop.mov")
        #expect(engine.command?.shouldLoop == true)
        #expect(engine.request(.clickWave)?.clipPath == "work-end.mov")
        #expect(engine.request(.idle) == nil)
        #expect(engine.finished()?.clipPath == "idle.mov")
        #expect(engine.request(.working)?.clipPath == "work-start.mov")
        #expect(engine.request(.dragged, interrupt: true)?.crossfadeMs == 120)
        #expect(engine.command?.reason == .dragged && engine.command?.clipPath == "idle.mov")
        #expect(engine.request(.clickWave)?.shouldLoop == false)
        #expect(engine.finished()?.reason == .idle)
        #expect(engine.request(.failed)?.clipPath == "idle.mov")
    }

    @Test func candidateCooldownAndSeedReplay() {
        var manifest = videoTestManifest()
        manifest.slots.oneShots["cheer"] = ["a.mov", "b.mov", "c.mov", "d.mov"]
        func sample(_ seed: UInt64) -> [String] {
            var engine = VideoDirectorEngine(manifest: manifest, seed: seed)
            return (0..<24).compactMap { _ in engine.request(.cheer, restart: true)?.clipPath }
        }
        let names = sample(42)
        #expect(sample(42) == names && sample(43) != names)
        for i in 2..<names.count { #expect(!names[(i-2)..<i].contains(names[i])) }
    }
}
