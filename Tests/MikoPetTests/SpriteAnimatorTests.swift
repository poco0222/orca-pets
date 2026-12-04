import Foundation
import MikoPetCore
import Testing

@Suite("SpriteAnimator")
struct SpriteAnimatorTests {
    private var repoAssetsDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MikoPetTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
            .appendingPathComponent("Assets", isDirectory: true)
    }

    private func loadRepoManifest() throws -> AnimationManifest {
        try AssetResolver.loadAssets(overrideDirectory: repoAssetsDirectory).manifest
    }

    @Test("Loops through every frame duration for looping states like idle and running-right")
    func loopingStateWrapsWithExactManifestDurations() throws {
        let manifest = try loadRepoManifest()
        var animator = SpriteAnimator(manifest: manifest, initialState: .idle)

        let idle = try #require(manifest.state(for: .idle))
        let primaryEnd = idle.slices?.values.map(\.startFrame).min() ?? idle.frames
        let expectedDurations = idle.frameDurationsMs.prefix(primaryEnd)
        #expect(expectedDurations.count == (manifest.state(for: .idle)?.sheet == nil ? 6 : 30))

        for index in 0..<expectedDurations.count {
            #expect(animator.frameIndex == index)
            #expect(animator.currentFrameDurationMs == expectedDurations[index])
            #expect(!animator.isFinished)
            let result = animator.advanceFrame()
            let expectedNext = (index + 1) % expectedDurations.count
            #expect(result == .frameChanged(expectedNext))
        }

        #expect(animator.frameIndex == 0)
        #expect(!animator.isFinished)
    }

    @Test("Non-looping states (jumping, waving, failed, startled, stretching) stop on final frame and report finished")
    func nonLoopingStatesFinishAndHoldLastFrame() throws {
        let manifest = try loadRepoManifest()

        for stateName in [PetStateName.jumping, .waving, .review, .failed, .startled, .stretching] {
            var animator = SpriteAnimator(manifest: manifest, initialState: stateName)
            let state = try #require(manifest.state(for: stateName))
            #expect(!state.loop)

            for idx in 0..<(state.frames - 1) {
                #expect(animator.currentFrameDurationMs == state.frameDurationsMs[idx])
                let step = animator.advanceFrame()
                #expect(step == .frameChanged(idx + 1))
            }

            #expect(animator.isOnLastFrame)
            #expect(animator.currentFrameDurationMs == state.frameDurationsMs.last)
            let finishStep = animator.advanceFrame()
            #expect(finishStep == .finished)
            #expect(animator.isFinished)
            #expect(animator.frameIndex == state.frames - 1)
            #expect(animator.currentFrameDurationMs == nil)
            let afterFinishStep = animator.advanceFrame()
            #expect(afterFinishStep == .unchanged)
        }
    }

    @Test("Supports switching across all declared manifest states and respects resetIfSame")
    func supportsAllStatesAndResetFlag() throws {
        let manifest = try loadRepoManifest()
        var animator = SpriteAnimator(manifest: manifest, initialState: .idle)

        _ = animator.advanceFrame()
        #expect(animator.frameIndex == 1)

        let keptFrame = animator.setState(.idle, resetIfSame: false)
        #expect(!keptFrame)
        #expect(animator.frameIndex == 1)

        let resetFrame = animator.setState(.idle, resetIfSame: true)
        #expect(resetFrame)
        #expect(animator.frameIndex == 0)

        for stateName in manifest.declaredSupportedStates {
            _ = animator.setState(stateName, resetIfSame: true, allowLandingStumble: false)
            let expected = try #require(manifest.state(for: stateName))
            #expect(animator.state == stateName)
            let first = expected.dragNeutralFrame ?? expected.slices?["yawn"]?.startFrame ?? 0
            #expect(animator.frameIndex == first)
            #expect(animator.currentFrameDurationMs == (expected.dragNeutralFrame == nil ? expected.frameDurationsMs[first] : nil))
        }
    }

    @Test("Work statuses keep the visible contact or recoil for the receiving clip's first beat")
    func handoffFromWork() throws {
        let manifest = try loadRepoManifest()
        for state in [PetStateName.waiting, .review, .failed] {
            for recoil in [false, true] {
                var animator = SpriteAnimator(manifest: manifest, initialState: .running)
                animator.setTypingPose(1)
                if recoil { animator.advanceFrame() }
                let outgoing = animator.displayedFrameIndex
                animator.setState(state)
                #expect(animator.displayedState == .running && animator.displayedFrameIndex == outgoing)
                #expect(animator.currentFrameDurationMs == manifest.state(for: state)?.frameDurationsMs.first)
                #expect(animator.advanceFrame() == .frameChanged(1))
                #expect(animator.displayedState == state && animator.displayedFrameIndex == 1)
            }
        }
    }

    @Test("Waiting looks up once and repeats only its seated pause and blink")
    func waitingSkipsEntranceOnWrap() throws {
        var animator = SpriteAnimator(manifest: try loadRepoManifest(), initialState: .waiting)
        for i in 1..<30 { #expect(animator.advanceFrame() == .frameChanged(i)) }
        for _ in 0..<3 {
            for i in 15..<30 { #expect(animator.advanceFrame() == .frameChanged(i)) }
        }
    }

    @Test("A hover over unread work or waiting input preserves its quiet pose until the base changes")
    func persistentStatusCanBeCovered() throws {
        for state in [PetStateName.waiting, .review] {
            var animator = SpriteAnimator(manifest: try loadRepoManifest(), initialState: state)
            for _ in 0..<29 { animator.advanceFrame() }
            animator.setState(.petted, baseState: state)
            animator.setState(state, baseState: state)
            #expect(animator.frameIndex == 29)
            animator.setState(.petted, baseState: state)
            animator.setState(.petted, baseState: .idle)
            animator.setState(state, baseState: state)
            #expect(animator.frameIndex == 0)
        }
    }

    @Test("A covered failure resumes once per event, even when waiting takes priority")
    func failurePlaybackIdentity() throws {
        var animator = SpriteAnimator(manifest: try loadRepoManifest())
        for id in [SpriteAnimator.FailurePlaybackID.live(1), .preview(UUID())] {
            animator.setState(.failed, failureAlertID: id)
            #expect(animator.frameIndex == 0)
            for _ in 0..<8 { animator.advanceFrame() }
            animator.setState(.waiting)
            animator.setState(.failed, resetIfSame: true, failureAlertID: id)
            #expect(animator.frameIndex == 8)
            let sameFailureReapplied = animator.setState(.failed, failureAlertID: id)
            #expect(!sameFailureReapplied)
            for _ in 8..<30 { animator.advanceFrame() }
            animator.setState(.petted)
            animator.setState(.failed, failureAlertID: id)
            #expect(animator.isFinished && animator.displayedFrameIndex == 29)
            #expect(animator.currentFrameDurationMs == nil)
        }
        let nextFailureApplied = animator.setState(.failed, failureAlertID: .live(2))
        #expect(nextFailureApplied)
        #expect(animator.frameIndex == 0 && !animator.isFinished)
    }

    @Test("Hiding and restoring a finished failure preserves final frame without replaying")
    func finishedFailurePreservedAcrossHideRestore() throws {
        var animator = SpriteAnimator(manifest: try loadRepoManifest())
        for id in [SpriteAnimator.FailurePlaybackID.preview(UUID()), .live(7)] {
            animator.setState(.failed, baseState: .failed, failureAlertID: id)
            for _ in 0..<30 { animator.advanceFrame() }
            #expect(animator.isFinished && animator.displayedFrameIndex == 29)
            #expect(animator.currentFrameDurationMs == nil)

            // Matches hidePanel() re-syncing without interaction while keeping baseState and failureAlertID.
            let changedOnHide = animator.setState(.failed, resetIfSame: false, baseState: .failed, failureAlertID: id)
            #expect(!changedOnHide)
            #expect(animator.isFinished && animator.displayedFrameIndex == 29)
            #expect(animator.currentFrameDurationMs == nil)

            // Matches hidePanel() cancelling a covering hover interaction back to the finished failure.
            animator.setState(.petted, baseState: .failed, failureAlertID: id)
            let restoredOnHide = animator.setState(.failed, resetIfSame: false, baseState: .failed, failureAlertID: id)
            #expect(restoredOnHide)
            #expect(animator.isFinished && animator.displayedFrameIndex == 29)
            #expect(animator.currentFrameDurationMs == nil)
        }
    }

    @Test("The first tap sits down, shows the requested contact, recoils, waits, then stands")
    func singleTapFromIdle() throws {
        let manifest = try loadRepoManifest()
        var animator = SpriteAnimator(manifest: manifest)
        var typing = TypingRhythmEngine()
        animator.setState(.running)
        animator.setTypingPose(typing.registerTap(now: 0))
        var elapsed = 0
        for index in 24..<30 {
            #expect(animator.displayedState == .running)
            #expect(animator.displayedFrameIndex == index)
            let duration = try #require(animator.currentFrameDurationMs)
            elapsed += duration
            animator.advanceFrame()
        }
        #expect(elapsed == 191)
        #expect(animator.displayedFrameIndex == 6)
        #expect(animator.advanceFrame() == .frameChanged(8))
        #expect(animator.currentFrameDurationMs == nil)
        animator.setTypingPose(typing.advance(now: 0.35))
        #expect(animator.displayedFrameIndex == 0)
        #expect(animator.currentFrameDurationMs == nil)
        #expect(typing.advance(now: 1.8) == nil)
        animator.setState(.idle)
        for index in (24..<30).reversed() {
            #expect(animator.displayedState == .running)
            #expect(animator.displayedFrameIndex == index)
            animator.advanceFrame()
        }
        #expect(animator.displayedState == .idle && animator.displayedFrameIndex == 0)
    }

    @Test("Taps update the target during entry, including the burst and a rapid repeat")
    func bufferedTypingAndBurst() throws {
        var animator = SpriteAnimator(manifest: try loadRepoManifest())
        var typing = TypingRhythmEngine()
        animator.setState(.running)
        animator.setTypingPose(typing.registerTap(now: 0))
        animator.advanceFrame()
        animator.setTypingPose(typing.registerTap(now: 0.09))
        #expect(animator.displayedFrameIndex == 25)
        for _ in 25..<30 { animator.advanceFrame() }
        #expect(animator.displayedFrameIndex == 10)
        animator.setTypingPose(typing.registerTap(now: 0.20))
        #expect(animator.displayedFrameIndex == 12)
        #expect(animator.advanceFrame() == .frameChanged(14))
        let repeatedTapChanged = animator.setTypingPose(typing.registerTap(now: 0.25))
        #expect(!repeatedTapChanged)
        #expect(animator.displayedFrameIndex == 14)
        animator.setTypingPose(typing.registerTap(now: 0.30))
        #expect(animator.displayedFrameIndex == 0)
        animator.setTypingPose(typing.registerTap(now: 0.40))
        #expect(animator.displayedFrameIndex == 22)
    }

    @Test("Returning to the keyboard reverses an exit in place and other interactions interrupt it")
    func reversibleWorkTransition() throws {
        var animator = SpriteAnimator(manifest: try loadRepoManifest(), initialState: .running)
        for index in 0..<48 {
            #expect(animator.displayedFrameIndex == index % 24)
            animator.advanceFrame()
        }
        animator.setState(.idle)
        animator.advanceFrame()
        animator.advanceFrame()
        #expect(animator.displayedFrameIndex == 27)
        animator.setState(.running)
        animator.setTypingPose(1)
        #expect(animator.displayedFrameIndex == 27)
        #expect(animator.advanceFrame() == .frameChanged(28))
        animator.setState(.jumping)
        #expect(animator.displayedState == .jumping && animator.displayedFrameIndex == 0)
    }

    @Test("Held poses skip their entry on wrap, release immediately and can be interrupted")
    func heldPoses() throws {
        let manifest = try loadRepoManifest()
        for name in [PetStateName.petted, .peeking, .sitting] {
            let anim = try #require(manifest.state(for: name))
            let start = try #require(anim.loopStartFrame)
            var player = SpriteAnimator(manifest: manifest, initialState: name)
            for _ in 0..<30 { player.advanceFrame() }
            #expect(player.frameIndex == start)
            for _ in start..<30 { player.advanceFrame() }
            #expect(player.frameIndex == start)
            player.setState(.idle)
            #expect(player.state == .idle && player.displayedState == name)
            #expect(player.displayedFrameIndex == start - 1)
            let duration = anim.frameDurationsMs[start - 1]
            #expect(player.currentFrameDurationMs == (name == .petted ? duration / 2 : duration))
            player.advanceFrame()
            player.setState(name)
            #expect(player.displayedFrameIndex == start - 2)
            player.setState(.idle)
            player.setState(.waving)
            #expect(player.displayedState == .waving && player.displayedFrameIndex == 0)
        }
    }

    @Test("A quiet tea timeout lowers the cup, puts it away and stands up")
    func finishingTea() throws {
        let manifest = try loadRepoManifest()
        let clip = try #require(manifest.state(for: .drinking))
        let start = try #require(clip.loopStartFrame)
        var player = SpriteAnimator(manifest: manifest, initialState: .drinking)
        for _ in 0..<clip.frames { player.advanceFrame() }
        #expect(player.frameIndex == start)
        for _ in start..<19 { player.advanceFrame() }
        player.setState(.idle)
        for frame in 20..<clip.frames {
            #expect(player.displayedState == .drinking && player.displayedFrameIndex == frame)
            player.advanceFrame()
        }
        for frame in (1..<start).reversed() {
            #expect(player.displayedState == .drinking && player.displayedFrameIndex == frame)
            player.advanceFrame()
        }
        #expect(player.displayedState == .idle && player.displayedFrameIndex == 0)
        player.setState(.drinking)
        for _ in 0..<19 { player.advanceFrame() }
        player.setState(.idle)
        player.setState(.waving)
        #expect(player.displayedState == .waving && player.frameIndex == 0)
    }

    @Test("A click during the third sleeping breath plays the wake once and restores idle", arguments: [21, 25, 29])
    func wakeDuringSleepLoop(at clickFrame: Int) throws {
        let manifest = try loadRepoManifest()
        var pet = PetStateController()
        var player = SpriteAnimator(manifest: manifest)
        pet.setIdleActivity(.sleeping)
        player.setState(pet.presentation.animation)
        let sleep = try #require(manifest.state(for: .sleeping))
        let start = try #require(sleep.loopStartFrame)
        for _ in 0..<(sleep.slices?["yawn"]?.frames ?? 0) { player.advanceFrame() }
        for _ in 0..<start { player.advanceFrame() }
        for _ in 0..<2 {
            for frame in start..<sleep.primaryFrameCount {
                #expect(player.frameIndex == frame)
                player.advanceFrame()
            }
        }
        for _ in start..<clickFrame { player.advanceFrame() }
        #expect(player.frameIndex == clickFrame)
        let hover = pet.handleHoverEnter(now: 8)
        #expect(!hover)
        pet.handleSingleClick()
        player.setState(pet.presentation.animation)
        #expect(player.displayedState == .startled && player.displayedFrameIndex == 0)
        let wake = try #require(manifest.state(for: .startled))
        for frame in 1..<wake.frames { #expect(player.advanceFrame() == .frameChanged(frame)) }
        #expect(player.advanceFrame() == .finished)
        let restored = pet.handleAnimationFinished()
        #expect(restored)
        player.setState(pet.presentation.animation)
        #expect(player.displayedState == .idle && player.displayedFrameIndex == 0)
    }

    @Test("Leaving the head partway through entry restores idle or the live work cue")
    func headExitDuringEntry() throws {
        let manifest = try loadRepoManifest()
        for exit in [0, 1, 3, 12, 29] {
            var player = SpriteAnimator(manifest: manifest, initialState: .petted)
            for _ in 0..<exit { player.advanceFrame() }
            player.setState(.idle)
            for _ in 0..<max(0, min(exit - 1, 6)) { player.advanceFrame() }
            #expect(player.displayedState == .idle && player.displayedFrameIndex == 0)
            player.setState(.petted)
            player.advanceFrame()
            player.setState(.waiting)
            #expect(player.displayedState == .waiting && player.displayedFrameIndex == 0)
        }
    }

    @Test("Seeded blinks span one to five breaths and favor intervals of two or three")
    func blinkCadence() throws {
        let manifest = try loadRepoManifest()
        func intervals(seed: UInt64, count: Int) -> [Int] {
            var animator = SpriteAnimator(manifest: manifest, blinkSeed: seed)
            var gaps: [Int] = []
            let blinkEntries = Set([27] + (manifest.state(for: .idle)?.slices?.values.map(\.startFrame) ?? []))
            var breaths = 0
            // Bound the loop so a missing blink fails the test without hanging it.
            for _ in 0..<(count * 5 * 30) {
                animator.advanceFrame()
                if animator.displayedFrameIndex == 26 { breaths += 1 }
                if blinkEntries.contains(animator.displayedFrameIndex) {
                    gaps.append(breaths)
                    breaths = 0
                    if gaps.count == count { break }
                }
            }
            return gaps
        }
        let gaps = intervals(seed: 17, count: 2001)
        #expect(gaps.first == 1 && gaps.count == 2001)
        #expect(Array(gaps.prefix(50)) == intervals(seed: 17, count: 50))
        #expect(Array(gaps.prefix(50)) != intervals(seed: 42, count: 50))
        #expect(Set(gaps) == Set(1...5))
        for (i, target) in [0.12, 0.34, 0.30, 0.16, 0.08].enumerated() {
            let frequency = Double(gaps.dropFirst().filter { $0 == i + 1 }.count) / 2000
            #expect(abs(frequency - target) < 0.04)
        }
    }
}
