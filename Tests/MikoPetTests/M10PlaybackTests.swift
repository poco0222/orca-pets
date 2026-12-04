import MikoPetCore
import Testing

struct M10PlaybackTests {
    @Test func rainShelterKeepsAlertIdentityAndTheLastKeyContact() throws {
        let m = try AnimationManifest.load(fromAssetDirectory: m10Assets)
        var pet = PetStateController(baseState: .running)
        var player = SpriteAnimator(manifest: m, initialState: .running)
        pet.setTypingFrame(3)
        pet.applyPresentation(to: &player)
        let contact = player.displayedFrameIndex
        pet.setBaseState(.rainShelter)
        #expect(pet.presentation.badge == .failed)
        pet.setTypingFrame(nil)
        pet.applyPresentation(to: &player, failureAlertID: .live(2))
        #expect(player.displayedState == .running && player.displayedFrameIndex == contact)
        for _ in 0..<7 { player.advanceFrame() }
        #expect(player.displayedState == .rainShelter && player.frameIndex == 7)
        pet.handleHoverEnter(now: 1)
        pet.applyPresentation(to: &player, failureAlertID: .live(2))
        #expect(pet.presentation.badge == .failed && player.displayedState == .petted)
        pet.handleHoverExit()
        pet.applyPresentation(to: &player, failureAlertID: .live(2))
        #expect(player.frameIndex == 7)
        pet.setTypingFrame(1)
        pet.applyPresentation(to: &player, failureAlertID: .live(2))
        pet.setTypingFrame(nil)
        pet.applyPresentation(to: &player, failureAlertID: .live(2))
        #expect(player.frameIndex == 7)
        pet.applyPresentation(to: &player, failureAlertID: .live(3))
        #expect(player.frameIndex == 0 && player.displayedState == .rainShelter)
        for _ in 0..<30 { player.advanceFrame() }
        #expect(player.isFinished && player.currentFrameDurationMs == nil)
    }

    @Test(arguments: [true, false])
    func comebackSitsAndResumesCoveredEntry(declared: Bool) throws {
        let source = try AnimationManifest.load(fromAssetDirectory: m10Assets)
        var states = source.states
        if !declared { states["cheer-jump"] = nil }
        let m = AnimationManifest(version: 4, frameWidth: 384, frameHeight: 384, states: states)
        try m.validate()
        #expect(m.resolvedStateName(for: .cheerJump) == (declared ? .cheerJump : .jumping))
        var director = PetDirector()
        director.handleOrcaEvent(.comebackReview, baseState: .review, displayMode: .alwaysOnDesktop, canStartSequence: true, now: 0)
        var pet = PetStateController(baseState: .review)
        var player = SpriteAnimator(manifest: m)
        pet.setDirectorStep(director.currentStep)
        pet.applyPresentation(to: &player)
        for _ in 1..<player.currentAnimation.frames { player.advanceFrame() }
        #expect(m.isLandingHoldFrame(state: player.state, frameIndex: player.frameIndex, durationMs: player.currentFrameDurationMs))
        let landed = pet.handleFrameAdvanced(reachedLandingHold: true)
        #expect(landed)
        pet.applyPresentation(to: &player)
        for frame in 24..<30 {
            #expect(player.displayedState == .running && player.frameIndex == frame)
            if frame == 27 {
                pet.handleSingleClick()
                pet.applyPresentation(to: &player)
                #expect(player.displayedState == .waving && pet.presentation.badge == .review)
                pet.handleAnimationFinished()
                pet.applyPresentation(to: &player)
                #expect(player.displayedState == .running && player.frameIndex == frame)
            }
            player.advanceFrame()
        }
        #expect(player.displayedState == .review && player.frameIndex == 0)
        #expect(player.advanceFrame() == .frameChanged(1))
    }

    @Test(arguments: [7, 29], [false, true])
    func comebackFromExistingReviewStartsFresh(oldFrame: Int, reviewAlreadyCovered: Bool) throws {
        let manifest = try AnimationManifest.load(fromAssetDirectory: m10Assets)
        var pet = PetStateController(baseState: .review)
        var player = SpriteAnimator(manifest: manifest, initialState: .review)
        for _ in 0..<oldFrame { player.advanceFrame() }
        if oldFrame == 29 { #expect(player.advanceFrame() == .finished) }
        #expect(player.displayedFrameIndex == oldFrame)
        if reviewAlreadyCovered {
            pet.setTypingFrame(1)
            pet.applyPresentation(to: &player)
            #expect(player.displayedState == .running)
            pet.setTypingFrame(nil)
        }

        var director = PetDirector()
        director.handleOrcaEvent(.comebackReview, baseState: .review, displayMode: .alwaysOnDesktop, canStartSequence: true, now: 0)
        pet.setDirectorStep(director.currentStep)
        pet.applyPresentation(to: &player)
        try #require(player.displayedState == .cheerJump)
        let landing = try #require(player.currentAnimation.landingHoldFrameIndex)
        for _ in 0..<landing { player.advanceFrame() }
        let reached = manifest.isLandingHoldFrame(state: player.state, frameIndex: player.frameIndex, durationMs: player.currentFrameDurationMs)
        let ended = pet.handleFrameAdvanced(reachedLandingHold: reached)
        try #require(ended)
        pet.applyPresentation(to: &player)

        for frame in 24...29 {
            try #require(player.displayedState == .running && player.displayedFrameIndex == frame)
            for typing in [false, true] {
                var covered = pet, resumed = player
                if typing { covered.setTypingFrame(1) } else { covered.handleSingleClick() }
                covered.applyPresentation(to: &resumed)
                #expect(resumed.displayedState == (typing ? .running : .waving))
                resumed.advanceFrame()
                if typing { covered.setTypingFrame(nil) } else { covered.handleAnimationFinished() }
                covered.applyPresentation(to: &resumed)
                for remaining in frame...29 {
                    #expect(resumed.displayedState == .running && resumed.displayedFrameIndex == remaining)
                    resumed.advanceFrame()
                }
                #expect(resumed.displayedState == .review && resumed.displayedFrameIndex == 0 && !resumed.isFinished)
            }
            player.advanceFrame()
        }
        #expect(player.displayedState == .review && player.displayedFrameIndex == 0 && !player.isFinished)
    }

    @Test func yawnThenIntroThenOnlyBreathing() throws {
        let m = try AnimationManifest.load(fromAssetDirectory: m10Assets)
        var player = SpriteAnimator(manifest: m, initialState: .sleeping)
        for frame in Array(30..<42) + Array(0..<21) + Array(repeating: Array(21..<30), count: 5).flatMap({ $0 }) {
            #expect(player.frameIndex == frame && player.displayedState == .sleeping)
            player.advanceFrame()
        }
        let sleep = try #require(m.state(for: .sleeping))
        let legacy = AnimationState(frames: 30, frameDurationsMs: Array(sleep.frameDurationsMs.prefix(30)), loop: true, loopStartFrame: 21)
        let old = AnimationManifest(version: 3, frameWidth: 384, frameHeight: 384, states: ["sleeping": legacy])
        var previous = SpriteAnimator(manifest: old, initialState: .sleeping)
        for frame in Array(0..<30) + Array(21..<30) {
            #expect(previous.frameIndex == frame)
            previous.advanceFrame()
        }
    }

    @Test(arguments: [PetStateName.tailGrooming, .edgePeekLeft, .edgePeekRight, .sneakSnack])
    func entryAndNaturalRelease(state: PetStateName) throws {
        var player = SpriteAnimator(manifest: try AnimationManifest.load(fromAssetDirectory: m10Assets), initialState: state)
        let count = state == .sneakSnack ? 28 : 30
        for frame in Array(0..<count) + Array(9..<count) {
            #expect(player.frameIndex == frame && player.isDisplayingEdgePeek == state.isEdgePeek)
            player.advanceFrame()
        }
        player.setState(.idle)
        for frame in (1...8).reversed() {
            #expect(player.frameIndex == frame && player.displayedState == state && player.isDisplayingEdgePeek == state.isEdgePeek)
            player.advanceFrame()
        }
        #expect(player.frameIndex == 0 && player.displayedState == .idle)
    }

    @Test func snackCaughtUsesHideOnlyOnceAndCanBeInterrupted() throws {
        let m = try AnimationManifest.load(fromAssetDirectory: m10Assets)
        var pet = PetStateController()
        var player = SpriteAnimator(manifest: m)
        pet.setIdleActivity(.sneakSnack)
        pet.applyPresentation(to: &player)
        for _ in 0..<15 { player.advanceFrame() }
        pet.triggerSneakSnackHide()
        pet.applyPresentation(to: &player)
        for frame in 28..<36 {
            #expect(player.frameIndex == frame && player.displayedState == .sneakSnack && player.currentFrameDurationMs == 40)
            for target in [PetStateName.waving, .jumping, .dragged, .petted, .running, .waiting] {
                var interrupted = player
                interrupted.setState(target)
                #expect(interrupted.displayedState != .sneakSnack && interrupted.state == target)
            }
            pet.applyPresentation(to: &player)
            player.advanceFrame()
        }
        #expect(player.frameIndex == 0 && player.displayedState == .idle)
        var states = m.states
        states["sneak-snack"] = nil
        var old = SpriteAnimator(manifest: .init(version: 3, frameWidth: 384, frameHeight: 384, states: states), initialState: .sneakSnack)
        let start = try #require(old.currentAnimation.loopStartFrame)
        for _ in 0...start { old.advanceFrame() }
        old.setState(.idle, useSneakSnackHide: true)
        #expect(old.frameIndex == start - 1 && old.advanceFrame() == .frameChanged(start - 2))
    }
}
