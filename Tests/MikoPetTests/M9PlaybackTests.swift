import Foundation
import MikoPetCore
import Testing

@Suite("M9 playback and arbitration")
struct M9PlaybackTests {
    private func pack() throws -> AnimationManifest {
        try AnimationManifest.load(fromAssetDirectory: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Assets"))
    }

    @Test func blinkSlicesReturnToBreathing() throws {
        let manifest = try pack()
        var counts: [Int: Int] = [:]
        for seed in [1, 8, 19, 423] {
            var player = SpriteAnimator(manifest: manifest, blinkSeed: UInt64(seed))
            for frame in 0..<30 {
                #expect(player.frameIndex == frame)
                player.advanceFrame()
            }
            #expect(player.frameIndex == 0)
            var last = 0
            for _ in 0..<30000 {
                player.advanceFrame()
                let frame = player.frameIndex
                if last == 26 { counts[frame, default: 0] += 1 }
                if [29,36,41].contains(last) { #expect(frame == 0) }
                if [27,30,37].contains(frame) { #expect(last == 26) }
                last = frame
            }
        }
        let samples = Double([27,30,37].reduce(0) { $0 + counts[$1, default: 0] })
        for (frame, weight) in [(27, 0.58), (30, 0.22), (37, 0.20)] {
            #expect(abs(Double(counts[frame, default: 0])/samples - weight) < 0.05)
        }
    }

    @Test func noticeWhitelistAndSitHandoff() throws {
        let m = try pack()
        let targets: Set<PetStateName> = [.running, .workIntense, .waiting, .review, .failed, .waving, .stretching,
                                          .peeking, .drinking, .listening, .sitting, .runningLeft, .runningRight, .jumping,
                                          .cheerJump, .rainShelter, .tailGrooming, .sneakSnack, .tiptoeLeft, .tiptoeRight]
        for state in PetStateName.allCases {
            var player = SpriteAnimator(manifest: m)
            player.setState(state, allowStandingNotice: true)
            #expect(player.isShowingNotice == targets.contains(state))
            if !targets.contains(state) { continue }
            var elapsed = 0
            for frame in 0..<8 {
                #expect(player.displayedState == .notice && player.displayedFrameIndex == frame)
                elapsed += try #require(player.currentFrameDurationMs)
                player.advanceFrame()
            }
            #expect(elapsed == 264 && !player.isShowingNotice)
            if state.isSeatedWork {
                for frame in 24..<30 {
                    #expect(player.displayedState == .running && player.frameIndex == frame)
                    player.advanceFrame()
                }
            }
            #expect(player.displayedState == state && player.frameIndex == 0)
        }
        for leaving in [PetStateName.pouting, .drowsySit] {
            var player = SpriteAnimator(manifest: m, initialState: leaving)
            let start = try #require(m.state(for: leaving)?.loopStartFrame)
            for _ in 0..<(start + 1) { player.advanceFrame() }
            player.setState(.idle)
            for frame in (1..<start).reversed() {
                #expect(player.displayedState == leaving && player.frameIndex == frame)
                player.advanceFrame()
            }
            #expect(player.displayedState == .idle && player.frameIndex == 0)
        }
    }

    @Test(arguments: [PetStateName.running, .workIntense], [4, 10, 26])
    func naturalTypingReleaseResumesOnlySeatedWork(base: PetStateName, ticks: Int) throws {
        var pet = PetStateController(baseState: base)
        var player = SpriteAnimator(manifest: try pack())
        pet.applyPresentation(to: &player, allowStandingNotice: true)
        for _ in 0..<ticks { player.advanceFrame() }
        // Eight notice frames, six sit frames, then the seated loop.
        let settled = ticks == 26
        if ticks == 4 { #expect(player.isShowingNotice && player.displayedFrameIndex == 4) }
        if ticks == 10 { #expect(player.isInWorkTransition && player.displayedFrameIndex == 26) }
        if settled { #expect(player.displayedState == base && player.displayedFrameIndex == 12) }
        var typing = TypingRhythmEngine()
        pet.setTypingFrame(typing.registerTap(now: 0))
        pet.applyPresentation(to: &player)
        if !settled {
            var duration = 0
            for index in (ticks == 4 ? 24 : 26)..<30 {
                #expect(player.displayedState == .running && player.displayedFrameIndex == index)
                duration += try #require(player.currentFrameDurationMs)
                player.advanceFrame()
            }
            if ticks == 4 { #expect(duration == 191) }
        }
        pet.setTypingFrame(typing.advance(now: 0.35))
        pet.applyPresentation(to: &player)
        #expect(player.displayedState == .running && player.displayedFrameIndex == 0)
        pet.setTypingFrame(typing.advance(now: 1.8))
        pet.applyPresentation(to: &player, allowStandingNotice: true)
        let resume = settled ? 12 : 0
        #expect(!pet.isTyping && player.displayedState == base && player.displayedFrameIndex == resume)
        #expect(player.advanceFrame() == .frameChanged(resume + 1))
    }

    @Test func blinkDrawJustBelowEightyPercentUsesDoubleBlink() throws {
        var player = SpriteAnimator(manifest: try pack(), blinkSeed: 15)
        // This seed schedules three breaths after the first blink, then draws 0.78015.
        for _ in 0..<(30 + 3 * 27) { player.advanceFrame() }
        #expect(player.frameIndex == 30)
    }

    private func checkPointerResume(_ manifest: AnimationManifest, base: PetStateName, overlay: PetStateName,
                                    ticks: Int, resume: Int) throws {
        var player = SpriteAnimator(manifest: manifest)
        var pet = PetStateController(baseState: base)
        pet.applyPresentation(to: &player, allowStandingNotice: true)
        for _ in 0..<ticks { player.advanceFrame() }
        if player.isShowingNotice {
            #expect(player.displayedState == .notice && player.displayedFrameIndex == 4 && resume == 24)
        } else {
            #expect(player.displayedFrameIndex == resume)
        }
        switch overlay {
        case .waving: pet.handleSingleClick()
        case .petted: pet.handleHoverEnter(now: 0)
        case .dragged: pet.beginDrag(deltaX: 5)
        default: Issue.record("Unexpected pointer overlay"); return
        }
        pet.applyPresentation(to: &player)
        #expect(player.displayedState == overlay && !player.isShowingNotice)
        switch overlay {
        case .waving:
            for _ in 1..<player.currentAnimation.frames { player.advanceFrame() }
            #expect(player.advanceFrame() == .finished)
            pet.handleAnimationFinished()
        case .petted: pet.handleHoverExit()
        default: pet.endDrag()
        }
        pet.applyPresentation(to: &player, allowStandingNotice: true)
        try #require(player.displayedFrameIndex == resume && !player.isShowingNotice)
        if resume == 12 {
            #expect(player.displayedState == base && player.advanceFrame() == .frameChanged(13))
        } else {
            for frame in resume..<30 {
                #expect(player.displayedState == .running && player.displayedFrameIndex == frame)
                player.advanceFrame()
            }
            #expect(player.displayedState == base && player.displayedFrameIndex == 0)
        }
    }

    @Test(arguments: [PetStateName.running, .workIntense], [PetStateName.waving, .petted, .dragged])
    func factoryPointerReleaseResumesWork(base: PetStateName, overlay: PetStateName) throws {
        let manifest = try pack()
        let noticeFrames = manifest.states["notice"]?.frames ?? 0
        if noticeFrames > 0 {
            try checkPointerResume(manifest, base: base, overlay: overlay, ticks: 4, resume: 24)
        }
        try checkPointerResume(manifest, base: base, overlay: overlay, ticks: noticeFrames + 2, resume: 26)
        try checkPointerResume(manifest, base: base, overlay: overlay, ticks: noticeFrames + 6 + 12, resume: 12)
    }

    @Test(arguments: [PetStateName.running, .workIntense])
    func clickThenTypingKeepsTheSeatedPlaybackOnRelease(base: PetStateName) throws {
        var pet = PetStateController(baseState: base)
        var player = SpriteAnimator(manifest: try pack())
        pet.applyPresentation(to: &player)
        for _ in 0..<2 { player.advanceFrame() }
        #expect(player.displayedFrameIndex == 26)
        pet.handleSingleClick()
        pet.applyPresentation(to: &player)
        for _ in 1..<player.currentAnimation.frames { player.advanceFrame() }
        var typing = TypingRhythmEngine()
        pet.setTypingFrame(typing.registerTap(now: 0))
        pet.applyPresentation(to: &player)
        #expect(player.displayedState == .waving && player.advanceFrame() == .finished)
        pet.handleAnimationFinished()
        pet.applyPresentation(to: &player)
        #expect(player.displayedState == .running && !player.isInWorkTransition)
        pet.setTypingFrame(typing.advance(now: 0.35))
        pet.applyPresentation(to: &player)
        #expect(player.displayedFrameIndex == 0)
        pet.setTypingFrame(typing.advance(now: 1.8))
        pet.applyPresentation(to: &player, allowStandingNotice: true)
        #expect(player.displayedState == base && player.displayedFrameIndex == 0)
        #expect(player.advanceFrame() == .frameChanged(1))
    }

    @Test(arguments: [PetStateName.running, .workIntense])
    func typingEndingDuringSitKeepsItsProgress(base: PetStateName) throws {
        var pet = PetStateController(baseState: base)
        var player = SpriteAnimator(manifest: try pack())
        pet.applyPresentation(to: &player)
        for _ in 0..<2 { player.advanceFrame() }
        pet.setTypingFrame(1)
        pet.applyPresentation(to: &player)
        #expect(player.advanceFrame() == .frameChanged(27))
        pet.setTypingFrame(nil)
        pet.applyPresentation(to: &player, allowStandingNotice: true)
        #expect(player.displayedState == .running && player.displayedFrameIndex == 27)
        for _ in 27..<30 { player.advanceFrame() }
        #expect(player.displayedState == base && player.displayedFrameIndex == 0)
    }

    @Test func thirtyFrameLegacyBlinkAndSeatedFallback() throws {
        let source = try pack()
        var states = source.states.filter { key, _ in PetStateName.coreCases.contains { $0.rawValue == key } }
        // The v3 fixture predates the two tiptoe pickup maps.
        let drag = try #require(states["dragged"])
        states["dragged"] = AnimationState(sheet: drag.sheet, columns: drag.columns, rows: drag.rows, frames: drag.frames,
            frameDurationsMs: drag.frameDurationsMs, loop: drag.loop, dragNeutralFrame: drag.dragNeutralFrame,
            dragGripOffsets: drag.dragGripOffsets, dragPickupOffsets: drag.dragPickupOffsets?.filter { states[$0.key] != nil })
        let idle = try #require(source.state(for: .idle))
        states["idle"] = AnimationState(sheet: idle.sheet, columns: 6, rows: 5, frames: 30,
            frameDurationsMs: Array(idle.frameDurationsMs.prefix(30)), loop: true, idleBlinkStartFrame: 27)
        let m = AnimationManifest(version: 3, frameWidth: source.frameWidth, frameHeight: source.frameHeight, states: states)
        try m.validate()
        try checkPointerResume(m, base: .running, overlay: .waving, ticks: 2, resume: 26)
        var p = SpriteAnimator(manifest: m, blinkSeed: 17)
        for index in 0..<30 {
            #expect(p.frameIndex == index)
            p.advanceFrame()
        }
        #expect(p.frameIndex == 0)
        for _ in 0..<500 {
            let prev = p.frameIndex
            p.advanceFrame()
            #expect(p.frameIndex < 30)
            if prev == 29 { #expect(p.frameIndex == 0) }
        }
        p.setState(.workIntense, allowStandingNotice: true)
        #expect(!p.isShowingNotice && p.displayedState == .running && p.displayedFrameIndex == 24)
        p.advanceFrame()
        p.setState(.running, allowStandingNotice: true)
        #expect(!p.isShowingNotice && p.displayedFrameIndex == 25)
        p.setState(.waiting)
        #expect(p.displayedState == .running && p.displayedFrameIndex == 25)
    }

    @Test func directActionsInterruptNoticeWithoutCostingTheStatusAFrame() throws {
        let m = try pack()
        for status in [PetStateName.waiting, .review, .failed] {
            var player = SpriteAnimator(manifest: m)
            let id: SpriteAnimator.FailurePlaybackID? = status == .failed ? .live(3) : nil
            player.setState(status, failureAlertID: id, allowStandingNotice: true)
            for _ in 0..<5 { player.advanceFrame() }
            for overlay in [PetStateName.waving, .jumping, .petted, .dragged, .running] {
                var interrupted = player
                interrupted.setState(overlay, baseState: status, failureAlertID: id)
                #expect(!interrupted.isShowingNotice)
                #expect(interrupted.displayedState == overlay)
                interrupted.setState(status, baseState: status, failureAlertID: id, allowStandingNotice: true)
                #expect(!interrupted.isShowingNotice && interrupted.displayedState == status && interrupted.frameIndex == 0)
            }
        }
        var player = SpriteAnimator(manifest: m)
        player.setState(.running, allowStandingNotice: true)
        var same = player
        #expect(same.setState(.running) && !same.isShowingNotice && same.frameIndex == 24)
        #expect(player.setTypingPose(3) && !player.isShowingNotice && player.frameIndex == 24)
        for _ in 24..<30 { player.advanceFrame() }
        #expect(player.displayedFrameIndex == m.resolvedTypingFrameIndex(forLegacyFrame: 3))
        var pet = PetStateController()
        pet.setIdleActivity(.drinking)
        player = SpriteAnimator(manifest: m)
        pet.applyPresentation(to: &player, allowStandingNotice: true)
        pet.handleSingleClick()
        pet.applyPresentation(to: &player)
        #expect(!player.isShowingNotice && player.displayedState == .waving && player.frameIndex == 0)
    }

    @Test func seatedWorkHoldsVisibleFramesAndResumesUnderOverlays() throws {
        let m = try pack()
        var player = SpriteAnimator(manifest: m, initialState: .running)
        for target in [PetStateName.workIntense, .running, .workIntense] {
            player.setState(target, allowStandingNotice: true)
            #expect(!player.isShowingNotice && player.displayedState == target && player.frameIndex == 0)
            for _ in 0..<7 { player.advanceFrame() }
            for status in [PetStateName.waiting, .review, .failed] {
                var hold = player
                hold.setState(status, allowStandingNotice: true)
                #expect(!hold.isShowingNotice && hold.displayedState == target && hold.displayedFrameIndex == 7)
                hold.advanceFrame()
                #expect(hold.displayedState == status && hold.frameIndex == 1)
            }
        }
        var pet = PetStateController(baseState: .workIntense)
        pet.applyPresentation(to: &player)
        pet.setTypingFrame(3)
        pet.applyPresentation(to: &player)
        #expect(pet.presentation.badge == nil && player.displayedState == .running)
        pet.beginDrag(deltaX: 4)
        pet.applyPresentation(to: &player)
        #expect(pet.presentation.badge == .running)
        pet.endDrag()
        pet.cancelTyping()
        pet.applyPresentation(to: &player)
        #expect(player.displayedState == .workIntense && player.frameIndex == 7)
        pet.setBaseState(.idle)
        pet.applyPresentation(to: &player)
        for frame in (24..<30).reversed() {
            #expect(player.displayedState == .running && player.displayedFrameIndex == frame)
            player.advanceFrame()
        }
        #expect(player.displayedState == .idle)
    }

    @Test func landingPlaysExactlyOneSliceAndYieldsToDirectInput() throws {
        let m = try pack()
        var stumbles = 0
        for seed in 0..<160 {
            for preview in [false, true] {
                var player = SpriteAnimator(manifest: m, initialState: .dragged, blinkSeed: UInt64(seed))
                player.setState(.landing, allowLandingStumble: !preview)
                let stumbled = player.frameIndex == 12
                if stumbled { stumbles += 1 }
                #expect(!preview || !stumbled)
                let range = stumbled ? 12..<30 : 0..<12
                for frame in range {
                    #expect(player.frameIndex == frame && player.isOnLastFrame == (frame == range.last))
                    let next = player.advanceFrame()
                    #expect(next == (frame == range.last ? .finished : .frameChanged(frame+1)))
                }
                #expect(player.isOnLastFrame && player.currentFrameDurationMs == nil)
                #expect(player.advanceFrame() == .unchanged)
            }
        }
        #expect((10...40).contains(stumbles))
        var pet = PetStateController()
        pet.beginDrag(deltaX: 5)
        pet.endDrag(playLanding: true)
        #expect(pet.interaction == .landing)
        var other = pet
        other.setTypingFrame(1)
        #expect(other.interaction == nil && other.presentation.manualFrameIndex == 1)
        other = pet
        other.handleSingleClick()
        #expect(other.interaction == .clicking)
        other = pet
        other.handleDoubleClick()
        #expect(other.interaction == .doubleClicking)
        other = pet
        other.beginDrag(deltaX: 5)
        #expect(other.isDragging)
        #expect(pet.handleAnimationFinished() && pet.interaction == nil)
    }

    @Test func firstSipTracksActualFramesAndWrap() throws {
        let m = try pack()
        #expect(m.resolvedFirstSipCompleteFrame() == 26)
        var p = SpriteAnimator(manifest: m)
        p.setState(.drinking, allowStandingNotice: true)
        #expect(!p.isInPreFirstSipDrinking)
        while p.isShowingNotice { p.advanceFrame() }
        for frame in 0..<30 {
            #expect(p.frameIndex == frame && p.isInPreFirstSipDrinking == (frame < 26))
            p.advanceFrame()
        }
        #expect(p.frameIndex == 9 && p.hasCompletedFirstSip)
        p.setState(.idle)
        #expect(!p.isInPreFirstSipDrinking)
        p.setState(.drinking)
        #expect(p.isInPreFirstSipDrinking)
    }
}
