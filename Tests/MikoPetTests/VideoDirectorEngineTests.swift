@testable import MikoPet
import MikoPetCore
import MikoVideoCore
import Testing

struct VideoDirectorEngineTests {
    @Test(arguments: [false, true])
    func workingRelayStaysActiveAcrossPhasesWhenItsLoopIsAllowed(_ alreadyLooping: Bool) throws {
        var engine = VideoDirectorEngine(manifest: videoTestManifest(), seed: 1)
        _ = engine.request(.working, timePhase: .morning)
        if alreadyLooping { _ = engine.finished() }
        let current = try #require(engine.command)
        #expect(engine.request(.working, timePhase: .daytime) == nil)
        #expect(engine.command == current)
        #expect(engine.peekNextLoopCommand() == nil && engine.loopCompleted() == nil)
        if !alreadyLooping { #expect(engine.finished()?.clipPath == "work-loop.mov") }
    }

    @Test(arguments: [false, true])
    func workingRelayChangesAcrossPhasesWhenItsLoopIsExcluded(_ alreadyLooping: Bool) {
        var manifest = videoTestManifest()
        manifest.slots.relays["working"]?.append(.init(start: "day-start.mov", loop: "day-loop.mov", end: "day-end.mov"))
        manifest.clipTimePhases = ["work-loop.mov": ["morning"], "day-loop.mov": ["daytime"]]
        var engine = VideoDirectorEngine(manifest: manifest, seed: 1)
        #expect(engine.request(.working, timePhase: .morning)?.clipPath == "work-start.mov")
        if alreadyLooping { #expect(engine.finished()?.clipPath == "work-loop.mov") }
        let change = engine.request(.working, timePhase: .daytime)
        #expect(engine.peekNextLoopCommand() == nil && engine.loopCompleted() == nil)
        if alreadyLooping {
            #expect(change?.clipPath == "work-end.mov")
        } else {
            #expect(change == nil)
            var prefetch = engine
            let expected = prefetch.finished()
            #expect(expected?.clipPath == "work-end.mov" && engine.finished() == expected)
        }
        var prefetch = engine
        let expected = prefetch.finished()
        #expect(expected?.clipPath == "day-start.mov" && engine.finished() == expected)
        #expect(engine.finished()?.clipPath == "day-loop.mov")
    }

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
        let request = engine.request(.idle)
        let before = try #require(request)
        for _ in 0..<3 where engine.peekNextLoopCommand() == nil { _ = engine.loopCompleted() }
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
            _ = e.request(.idle)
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
        #expect(t.allSatisfy { $0.reason == .idle } && t.contains { $0.clipPath == "idle-ear-play.mov" })
        var stable = VideoDirectorEngine(manifest: videoTestManifest(), seed: 9)
        _ = stable.request(.idle)
        for _ in 0..<12 { #expect(stable.loopCompleted() == nil && stable.peekNextLoopCommand() == nil) }
    }

    @Test func introQueuesInteractionAndOnlyDragCutsImmediately() {
        var e = VideoDirectorEngine(manifest: videoTestManifest(), seed: 1)
        #expect(e.request(.working)?.crossfadeMs == 150)
        #expect(e.request(.clickWave) == nil)
        #expect(e.finished()?.clipPath == "work-end.mov" && e.command?.crossfadeMs == 0)
        #expect(e.finished()?.reason == .clickWave && e.command?.crossfadeMs == 150)
        _ = e.request(.working)
        #expect(e.request(.idle) == nil)
        #expect(e.request(.dragged, interrupt: true)?.crossfadeMs == 120)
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
        var fallback = VideoDirectorEngine(manifest: videoTestManifest(), seed: 1)
        #expect(fallback.request(.sleeping, preferredClipHint: "sleep-end", forceOneShot: true)?.shouldLoop == true)
        #expect(fallback.command?.reason == .idle && fallback.finished() == nil)
    }

    @Test func everyBubbleSlotRotatesWithoutRepeats() {
        let phasedSlots: Set<VideoSlot> = [.idle, .working, .sleeping, .clickWave, .cheer, .idleVignette, .remindWater, .remindStand]
        for slot in VideoSlot.allCases {
            var localizedWords: Set<String> = []
            for language: VideoSpeechLanguage in [.zhHans, .en] {
                var sameLanguage: Set<String> = []
                for phase in VideoTimePhase.allCases {
                    var a = VideoSpeechBubble(seed: 23), b = a
                    let words = (0..<40).map { _ in a.next(for: slot, language: language, phase: phase) }
                    #expect(words == (0..<40).map { _ in b.next(for: slot, language: language, phase: phase) })
                    #expect(Set(words).count >= 3 && zip(words, words.dropFirst()).allSatisfy { $0 != $1 })
                    if phasedSlots.contains(slot) { #expect(sameLanguage.isDisjoint(with: words)) }
                    sameLanguage.formUnion(words)
                }
                #expect(localizedWords.isDisjoint(with: sameLanguage))
                localizedWords.formUnion(sameLanguage)
            }
        }
    }

    @Test func exactStemsAndPhaseFallbackMatchThePrefetchedSuccessor() {
        var manifest = videoTestManifest()
        manifest.slots.oneShots["idleVignette"] = ["tea/drinking-tea-deluxe.mov", "tea/Drinking-Tea.MOV", "sneak-snack.mov"]
        manifest.clipTimePhases = [
            "tea/drinking-tea-deluxe.mov": ["morning"], "tea/Drinking-Tea.MOV": ["evening"], "sneak-snack.mov": ["morning"]
        ]
        var engine = VideoDirectorEngine(manifest: manifest, seed: 2)
        #expect(engine.request(.idleVignette, preferredClipHint: "DRINKING-TEA", timePhase: .morning)?.clipPath == "tea/Drinking-Tea.MOV")
        var forecast = engine
        let missing = forecast.finished(returningTo: .idleVignette, preferredClipHint: "tea")
        #expect(missing?.reason == .idle && missing?.clipPath == "idle.mov" && missing?.shouldLoop == true)
        #expect(engine.finished(returningTo: .idleVignette, preferredClipHint: "tea") == missing)
        #expect(engine.request(.idleVignette, timePhase: .evening)?.clipPath == "tea/Drinking-Tea.MOV")
        forecast = engine
        let phaseFiltered = forecast.finished(returningTo: .idleVignette, timePhase: .lateNight)
        #expect(phaseFiltered?.reason == .idle && phaseFiltered?.shouldLoop == true)
        #expect(engine.finished(returningTo: .idleVignette, timePhase: .lateNight) == phaseFiltered)
        #expect(engine.request(.idleVignette, preferredClipHint: "tea/drinking-tea")?.reason == .idle)
    }
}
