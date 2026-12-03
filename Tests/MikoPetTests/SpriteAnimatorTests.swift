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

        let expectedDurations = try #require(manifest.state(for: .idle)?.frameDurationsMs)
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

        for stateName in [PetStateName.jumping, .waving, .failed, .startled, .stretching] {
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

    @Test("Supports switching across all 18 manifest states and respects resetIfSame")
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

        for stateName in PetStateName.allCases {
            _ = animator.setState(stateName, resetIfSame: true)
            let expected = try #require(manifest.state(for: stateName))
            #expect(animator.state == stateName)
            #expect(animator.frameIndex == 0)
            #expect(animator.currentFrameDurationMs == expected.frameDurationsMs.first)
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
        #expect(!animator.setTypingPose(typing.registerTap(now: 0.25)))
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

    @Test("Breaths can wrap with open eyes and later include a short blink")
    func blinkCadence() throws {
        var animator = SpriteAnimator(manifest: try loadRepoManifest())
        var lengths: [Int] = []
        for _ in 0..<6 {
            var frames = 0
            repeat {
                animator.advanceFrame()
                frames += 1
            } while animator.displayedFrameIndex != 0 && frames <= 30
            lengths.append(frames)
        }
        #expect(lengths == [30, 27, 30, 27, 27, 30])
    }
}
