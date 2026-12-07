@testable import MikoPet
import MikoPetCore
import MikoVideoCore
import Testing

struct VideoDirectorEngineTests {
    @Test(arguments: VideoPlaybackTempo.allCases)
    func semanticPlaybackRates(_ tempo: VideoPlaybackTempo) {
        func expected(_ lively: Double, _ brisk: Double) -> Double {
            switch tempo { case .original: 1; case .lively: lively; case .brisk: brisk }
        }
        var m = videoTestManifest()
        m.slots.loops["idle"] = ["idle-ear-play.mov"]
        m.slots.relays["sleeping"] = [.init(start: "sleep-start.mov", loop: "sleep-loop.mov", end: "sleep-end.mov")]
        var engine = VideoDirectorEngine(manifest: m, seed: 1, tempo: tempo)
        for slot: VideoSlot in [.clickWave, .pokeBody, .touchTail, .cheer] {
            #expect(engine.request(slot, interrupt: true)?.playbackRate == expected(1.45, 1.7))
        }
        for slot: VideoSlot in [.idle, .idleVignette] {
            #expect(engine.request(slot, interrupt: true)?.playbackRate == expected(1.15, 1.3))
        }
        let stretch = VideoActivityRequest(animation: .stretching)
        let stretching = engine.request(stretch.slot, interrupt: true, preferredClipHint: stretch.preferredClipHint, forceOneShot: stretch.forceOneShot)
        #expect(stretching?.shouldLoop == false && stretching?.playbackRate == expected(1.15, 1.3))
        for slot: VideoSlot in [.petted, .pouting, .dragged, .review, .failed, .waiting] {
            #expect(engine.request(slot, interrupt: true)?.playbackRate == expected(1.3, 1.5))
        }
        let start = engine.request(.working, interrupt: true)
        #expect(start?.clipPath == "work-start.mov" && start?.playbackRate == expected(1.6, 1.9))
        let loop = engine.finished()
        #expect(loop?.clipPath == "work-loop.mov" && loop?.playbackRate == expected(1.3, 1.5))
        let end = engine.request(.sleeping)
        #expect(end?.clipPath == "work-end.mov" && end?.playbackRate == expected(1.6, 1.9))
        #expect(engine.finished()?.playbackRate == expected(1.6, 1.9))
        #expect(engine.finished()?.playbackRate == expected(1, 1.1))
        let startled = VideoActivityRequest(animation: .startled)
        let wake = engine.request(startled.slot, preferredClipHint: startled.preferredClipHint, forceOneShot: startled.forceOneShot)
        #expect(wake?.clipPath == "sleep-end.mov" && engine.isPlayingOneShot && wake?.playbackRate == expected(1.6, 1.9))
    }

    @Test func rateOverridePrecedenceScalingAndOriginalSpeed() {
        var manifest = videoTestManifest()
        manifest.playbackRates = .init(transitions: 2.35, slots: ["working": 1.6], clips: ["work-start.mov": 3.9])
        for (tempo, rates): (VideoPlaybackTempo, [Double]) in [
            (.original, [1, 1, 1, 1]), (.lively, [3.9, 1.6, 2.35, 1.45]), (.brisk, [4, 1.89, 2.77, 1.7])
        ] {
            var engine = VideoDirectorEngine(manifest: manifest, seed: 1, tempo: tempo)
            let actual = [engine.request(.working), engine.finished(), engine.request(.clickWave), engine.finished()]
            #expect(actual.compactMap { $0?.playbackRate } == rates)
        }
    }

    @Test func tempoChangePreservesCommandAndLoopForecast() throws {
        var manifest = videoTestManifest()
        manifest.slots.loops["idle"] = ["idle.mov", "ear.mov"]
        var engine = VideoDirectorEngine(manifest: manifest, seed: 1)
        #expect(engine.tempo == .lively && engine.setTempo(.original) == nil)
        let request = engine.request(.idle, preferredClipHint: "ear")
        let before = try #require(request)
        let forecast = try #require(engine.peekNextLoopCommand())
        let updated = engine.setTempo(.brisk)
        let after = try #require(updated)
        #expect(engine.command == after && after.playbackRate == 1.3 && before.playbackRate == 1)
        #expect(after.clipPath == before.clipPath && after.shouldLoop == before.shouldLoop && after.reason == before.reason)
        #expect(after.speechCue == before.speechCue && after.crossfadeMs == before.crossfadeMs)
        let next = try #require(engine.peekNextLoopCommand())
        #expect(next.clipPath == forecast.clipPath && next.playbackRate == 1.3 && forecast.playbackRate == 1)
        #expect(engine.loopCompleted() == next)
    }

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

extension VideoDirectorEngineTests {
    @Test func idleRotationBoundaryPreviewsAreDeterministic() throws {
        var m = videoTestManifest()
        m.slots.loops["idle"] = ["idle-breathe.mov","idle-ear-play.mov"]
        m.slots.oneShots["idleVignette"] = ["drinking-tea.mov"]
        func trace(_ seed: UInt64) throws -> [VideoPlaybackCommand] {
            var e = VideoDirectorEngine(manifest: m, seed: seed), result: [VideoPlaybackCommand] = []
            _ = e.request(.idle, preferredClipHint: "idle-breathe")
            for _ in 0..<100 {
                let playing = try #require(e.command)
                if playing.shouldLoop {
                    var waited = 0
                    while true {
                        let forecast = e.peekNextLoopCommand(), next = e.loopCompleted()
                        #expect(forecast == next)
                        waited += 1
                        if let next {
                            #expect(next.crossfadeMs == 0)
                            if playing.clipPath == "idle-ear-play.mov" { #expect(waited == 1 && next.clipPath == "idle-breathe.mov") }
                            else { #expect((2...4).contains(waited)) }
                            result.append(next)
                            break
                        }
                        try #require(waited < 4)
                    }
                } else {
                    let finished = e.finished()
                    let next = try #require(finished)
                    #expect(next.reason == .idle && next.shouldLoop)
                }
            }
            return result
        }
        let t = try trace(17)
        #expect(try trace(17) == t)
        #expect(t.contains { $0.reason == .idleVignette } && t.contains { $0.clipPath == "idle-ear-play.mov" })
        var stable = VideoDirectorEngine(manifest: videoTestManifest(), seed: 9)
        _ = stable.request(.idle)
        for _ in 0..<12 { #expect(stable.loopCompleted() == nil && stable.peekNextLoopCommand() == nil) }
    }

    @Test(arguments: [VideoSlot.idle, .idleVignette])
    func typingDeadlineAndMinimumLoopBothRequired(_ fallback: VideoSlot) {
        var e = VideoDirectorEngine(manifest: videoTestManifest(), seed: 13)
        #expect(e.request(.working, isTypingDriven: true, now: 1)?.clipPath == "work-start.mov")
        #expect(e.request(fallback, now: 2) == nil && e.nextDeadline(now: 2) == 3.5)
        #expect(e.advance(now: 4) == nil && e.nextDeadline(now: 4) == nil)
        #expect(e.finished(now: 5)?.clipPath == "work-loop.mov" && e.command?.crossfadeMs == 0)
        #expect(e.advance(now: 6) == nil)
        #expect(e.loopCompleted(now: 7)?.clipPath == "work-end.mov" && e.command?.crossfadeMs == 0)
        #expect(e.finished(now: 8)?.reason == fallback)
        _ = e.request(.working, isTypingDriven: true, now: 9)
        _ = e.finished(now: 10)
        #expect(e.loopCompleted(now: 11) == nil)
        #expect(e.request(fallback, now: 12) == nil && e.advance(now: 13) == nil)
        #expect(e.request(.working, isTypingDriven: true, now: 13) == nil && e.nextDeadline(now: 13) == nil)
        #expect(e.advance(now: 14) == nil && e.command?.clipPath == "work-loop.mov")
        #expect(e.request(fallback, now: 15) == nil && e.advance(now: 16.49) == nil)
        #expect(e.advance(now: 16.5)?.clipPath == "work-end.mov")
    }

    @Test(arguments: [VideoSlot.clickWave, .pokeBody, .touchTail, .cheer, .petted, .waiting, .review, .failed, .sleeping, .pouting],
          [false, true])
    func typingLoopYieldsToInteractionsAndStatus(_ slot: VideoSlot, _ pendingIdle: Bool) {
        var engine = VideoDirectorEngine(manifest: videoTestManifest(), seed: 13)
        _ = engine.request(.working, isTypingDriven: true, now: 0)
        #expect(engine.finished(now: 1)?.clipPath == "work-loop.mov")
        if pendingIdle {
            #expect(engine.request(.idle, now: 1.1) == nil)
            #expect(engine.nextDeadline(now: 1.1) != nil)
        }
        let end = engine.request(slot, now: 1.2)
        #expect(end?.clipPath == "work-end.mov" && end?.crossfadeMs == 0)
        #expect(engine.nextDeadline(now: 1.2) == nil)
        #expect(engine.finished(now: 2)?.reason == slot)
    }

    @Test(arguments: [false, true])
    func typingIntroQueuesClickWithoutInsertingWorkLoop(_ pendingIdle: Bool) {
        var engine = VideoDirectorEngine(manifest: videoTestManifest(), seed: 13)
        #expect(engine.request(.working, isTypingDriven: true)?.clipPath == "work-start.mov")
        if pendingIdle { #expect(engine.request(.idle, now: 0.1) == nil) }
        #expect(engine.request(.clickWave, now: 0.2) == nil)
        #expect(engine.command?.clipPath == "work-start.mov" && engine.nextDeadline(now: 0.2) == nil)
        let end = engine.finished(now: 1)
        #expect(end?.clipPath == "work-end.mov" && end?.crossfadeMs == 0)
        #expect(engine.finished(now: 2)?.reason == .clickWave)
    }

    @Test func introQueuesInteractionAndOnlyDragCutsImmediately() {
        var e = VideoDirectorEngine(manifest: videoTestManifest(), seed: 1)
        #expect(e.request(.working)?.crossfadeMs == 150)
        #expect(e.request(.clickWave) == nil)
        #expect(e.finished()?.clipPath == "work-end.mov" && e.command?.crossfadeMs == 0)
        #expect(e.finished()?.reason == .clickWave && e.command?.crossfadeMs == 150)
        _ = e.request(.working, isTypingDriven: true)
        #expect(e.request(.idle) == nil)
        #expect(e.request(.dragged, interrupt: true)?.crossfadeMs == 120 && e.nextDeadline(now: 0) == nil)
    }

    @Test func clipsFollowActivitiesIncludingSameSlotAndSingleWake() {
        var m = videoTestManifest()
        m.slots.loops["idle"] = ["idle.mov","idle-ear-play.mov"]
        m.slots.oneShots["idleVignette"] = ["sneak-snack.mov","drinking-tea.mov"]
        m.slots.relays["sleeping"] = [.init(start: "sleep-start.mov", loop: "sleep-loop.mov", end: "sleep-end.mov")]
        var e = VideoDirectorEngine(manifest: m, seed: 2)
        func play(_ animation: PetStateName) -> VideoPlaybackCommand? {
            let a = VideoActivityRequest(animation: animation)
            return e.request(a.slot, restart: true, preferredClipHint: a.preferredClipHint, forceOneShot: a.forceOneShot)
        }
        #expect(play(.drinking)?.clipPath == "drinking-tea.mov")
        #expect(play(.sneakSnack)?.clipPath == "sneak-snack.mov")
        for animation: PetStateName in [.peeking,.listening,.tailGrooming] {
            #expect(play(animation)?.clipPath == "idle-ear-play.mov" && e.command?.shouldLoop == true)
        }
        #expect(play(.stretching)?.shouldLoop == false && e.finished()?.reason == .idle)
        #expect(play(.sleeping)?.clipPath == "sleep-start.mov")
        #expect(play(.startled) == nil)
        #expect(e.finished()?.clipPath == "sleep-end.mov" && e.isPlayingOneShot)
        #expect(e.finished()?.reason == .idle)
        for state: PetStateName in [.runningRight,.runningLeft,.tiptoeLeft,.tiptoeRight,.edgePeekLeft,.edgePeekRight] {
            #expect(VideoActivityRequest(animation: state).slot == .idle)
        }
        var fallback = VideoDirectorEngine(manifest: videoTestManifest(), seed: 1)
        #expect(fallback.request(.sleeping, preferredClipHint: "sleep-end", forceOneShot: true)?.shouldLoop == false)
        #expect(fallback.finished()?.reason == .idle)
    }

    @Test func everyBubbleSlotRotatesWithoutRepeats() {
        for slot in VideoSlot.allCases {
            var a = VideoSpeechBubble(seed: 23), b = a
            let words = (0..<40).map { _ in a.next(for: slot) }
            #expect(words == (0..<40).map { _ in b.next(for: slot) })
            #expect(Set(words).count >= 3 && zip(words, words.dropFirst()).allSatisfy { $0 != $1 })
        }
    }
}
