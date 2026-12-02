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
}
