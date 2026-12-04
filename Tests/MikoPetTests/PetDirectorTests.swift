import Foundation
import MikoPetCore
import Testing

@Suite("Cross-state pet director")
struct PetDirectorTests {
    private func transition(_ director: inout PetDirector, _ from: PetStateName, _ to: PetStateName,
                            at now: TimeInterval, high: Bool = false, reset: Bool = false,
                            allowed: Bool = true, mode: DisplayMode = .alwaysOnDesktop) {
        director.noteBaseStateTransition(from: from, to: to, hasActiveWorking: to == .running,
            highConcurrencyActive: high, isSnapshotTruncated: false, fromBaselineReset: reset,
            displayMode: mode, now: now, canStartIdleSequence: allowed)
    }

    @Test func highConcurrencyObservedLaterGuaranteesADrinkOnlyAfterTenSeconds() {
        var director = PetDirector(sustainedPostWorkFollowUpProbability: 0)
        transition(&director, .idle, .running, at: 100)
        director.noteHighConcurrencyObserved()
        director.cancelAll() // P1 takes the screen but does not end the work session.
        transition(&director, .running, .idle, at: 110)
        #expect(director.activeSequence == .highConcurrencyPostWork)
        #expect(director.currentStep?.animation == .stretching && director.nextDeadline(now: 110) == nil)
        #expect(director.advance(now: 120) == false)
        #expect(director.noteCurrentStepFinished(now: 121) == true)
        #expect(director.currentStep == .init(animation: .drinking, duration: 8))
        #expect(director.nextDeadline(now: 121) == 129)
        #expect(director.noteCurrentStepFinished(now: 122) == false)
        #expect(director.advance(now: 128.999) == false)
        #expect(director.advance(now: 129) == true)
        #expect(!director.hasActiveOrPendingSequence && director.nextDeadline(now: 130) == nil)
        transition(&director, .idle, .running, at: 140, high: true)
        transition(&director, .running, .idle, at: 149.99)
        #expect(director.activeSequence == nil)
    }

    @Test func ordinaryPostWorkIsSeededAndRespectsDockedSittingDuration() {
        for mode in [DisplayMode.alwaysOnDesktop, .dockToOrca] {
            var sawFollowUp: [Bool] = []
            for seed in 0..<32 {
                var director = PetDirector(seed: UInt64(seed))
                transition(&director, .idle, .running, at: 0)
                transition(&director, .running, .idle, at: 12, mode: mode)
                #expect(director.activeSequence == .sustainedPostWork)
                director.noteCurrentStepFinished(now: 15)
                sawFollowUp.append(director.currentStep != nil)
                if director.currentStep != nil {
                    #expect(director.currentStep == .init(animation: .drinking, duration: 8))
                    director.advance(now: 23)
                    #expect(director.currentStep == .init(animation: .sitting, duration: mode == .dockToOrca ? 9 : 8.5))
                    director.advance(now: 32)
                }
                #expect(!director.hasActiveOrPendingSequence)
            }
            #expect(Set(sawFollowUp) == [true, false])
            #expect(sawFollowUp.filter { $0 }.count > 16)
        }
    }

    @Test func baselineAndStrongStatesInterruptWithoutDeferredSequences() {
        for state in [PetStateName.waiting, .running, .failed, .review] {
            var director = PetDirector()
            director.handlePresenceGreeting(.reunion, baseState: .idle, canStartIdleSequence: true, now: 0)
            transition(&director, .idle, state, at: 1)
            #expect(!director.hasActiveOrPendingSequence)
            for event in [OrcaNarrativeEvent.repeatedFailureWarmth, .unreadBasketCleared] {
                director.handleOrcaEvent(event, baseState: state, displayMode: .alwaysOnDesktop, canStartSequence: true, now: 2)
            }
            #expect(director.activeSequence == nil)
            transition(&director, state, .idle, at: 50, reset: true)
            #expect(!director.hasActiveOrPendingSequence && director.nextDeadline(now: 50) == nil)
        }
        var director = PetDirector()
        transition(&director, .idle, .running, at: 0, high: true)
        transition(&director, .running, .idle, at: 20, allowed: false)
        #expect(director.activeSequence == nil)
    }

    @Test func comeBackLandingHandsOffToReviewAndCoveredWorkFramesResume() throws {
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Assets")
        let manifest = try AssetResolver.loadAssets(overrideDirectory: assets).manifest
        var director = PetDirector()
        director.handleOrcaEvent(.comebackReview, baseState: .review, displayMode: .dockToOrca, canStartSequence: true, now: 0)
        var pet = PetStateController(baseState: .review)
        pet.setDirectorStep(director.currentStep)
        #expect(pet.presentation == .init(animation: .cheerJump, badge: .review))
        var animator = SpriteAnimator(manifest: manifest, initialState: .review)
        animator.setState(pet.presentation.animation, baseState: pet.baseState)
        let count = try #require(manifest.state(for: .cheerJump)).frames
        for _ in 1..<count {
            animator.advanceFrame()
            let hold = manifest.isLandingHoldFrame(state: animator.state, frameIndex: animator.frameIndex,
                                                   durationMs: animator.currentFrameDurationMs)
            if pet.handleFrameAdvanced(reachedLandingHold: hold) {
                #expect(animator.currentFrameDurationMs == 6000 && !animator.isFinished)
                director.noteCurrentStepFinished(now: 1)
                break
            }
        }
        #expect(director.currentStep == nil && pet.presentation == .init(animation: .review, badge: nil))

        for state in [PetStateName.review, .waiting, .failed, .running] {
            pet.setBaseState(state)
            let id: SpriteAnimator.FailurePlaybackID? = state == .failed ? .live(2) : nil
            pet.applyPresentation(to: &animator, failureAlertID: id)
            animator.advanceFrame()
            animator.advanceFrame()
            let saved = animator.frameIndex
            pet.handleSingleClick()
            pet.applyPresentation(to: &animator, failureAlertID: id)
            pet.setTypingFrame(5)
            pet.handleAnimationFinished()
            pet.applyPresentation(to: &animator, failureAlertID: id)
            pet.cancelTyping()
            pet.applyPresentation(to: &animator, failureAlertID: id)
            #expect(animator.state == state && animator.frameIndex == saved)
            pet.setTypingFrame(5)
            pet.applyPresentation(to: &animator, failureAlertID: id)
            pet.cancelTyping()
            pet.applyPresentation(to: &animator, failureAlertID: id)
            #expect(animator.state == state && animator.frameIndex == saved)
        }
    }

    @Test func mouseTypingAndBaseChangesImmediatelyClearDirectorSteps() {
        let step = DirectorStep(animation: .peeking, duration: 6.5)
        for reaction in ["click", "double click", "hover", "drag", "typing", "running", "failed", "waiting"] {
            var pet = PetStateController()
            pet.setIdleActivity(.sleeping)
            pet.setDirectorStep(step)
            pet.setIdleActivity(.sleeping)
            #expect(!pet.isSleeping && pet.idleActivity == nil && pet.presentation.animation == .peeking)
            let expected: PetStateName
            switch reaction {
            case "click": pet.handleSingleClick(); expected = .waving
            case "double click": pet.handleDoubleClick(); expected = .jumping
            case "hover": _ = pet.handleHoverEnter(now: 1); expected = .petted
            case "drag": pet.beginDrag(deltaX: -5); expected = .dragged
            case "typing": pet.setTypingFrame(5); expected = .running
            case "running": pet.setBaseState(.running); expected = .running
            case "waiting": pet.setBaseState(.waiting); expected = .waiting
            default: pet.setBaseState(.failed); expected = .failed
            }
            pet.setDirectorStep(step)
            #expect(pet.directorStep == nil && pet.presentation.animation == expected)
        }

        var cooling = PetStateController(hoverCooldown: 3)
        cooling.handleHoverEnter(now: 0)
        cooling.handleHoverExit()
        cooling.setDirectorStep(step)
        #expect(cooling.handleHoverEnter(now: 1) == false)
        #expect(cooling.directorStep == step)
    }

    @Test func drowsyWakeWaitCanBeComfortedAndTimedStepsDoNotUseFrameCompletions() {
        var director = PetDirector()
        var pet = PetStateController()
        pet.setIdleActivity(.sleeping)
        pet.handleSingleClick()
        #expect(pet.interaction == .wakingStartled)
        pet.handleAnimationFinished()
        director.noteStartledWakeFinished(baseState: .idle, canStartIdleSequence: true, now: 10)
        #expect(director.currentStep == nil && director.nextDeadline(now: 10) == 13)
        #expect(director.advance(now: 12.99) == false)
        var comforted = director
        if pet.handleHoverEnter(now: 12.99) { comforted.cancelAll() }
        #expect(comforted.advance(now: 13) == false && comforted.nextDeadline(now: 13) == nil)
        director.advance(now: 13)
        #expect(director.currentStep == .init(animation: .drowsySit, duration: 6))
        #expect(director.nextDeadline(now: 13) == 19)
        #expect(director.advance(now: 19) == true && !director.hasActiveOrPendingSequence)
    }

    @Test func typingPauseUsesTapSpanAndBurstOrCountAndOnlyNaturalEnd() {
        for (count, duration, burst, cancelled, allowed, expected) in [
            (20, 8.0, false, false, true, true), (20, 8.001, true, false, true, false),
            (24, 7.99, true, false, true, false), (16, 8, false, false, true, false),
            (24, 8, true, true, true, false), (24, 8, true, false, false, false)
        ] {
            var director = PetDirector()
            director.handlePresenceGreeting(.reunion, baseState: .idle, canStartIdleSequence: true, now: 0)
            for i in 0..<count {
                director.noteTypingTap(now: Double(i) * duration / Double(count - 1), isBurst: burst && i == 7)
            }
            #expect(!director.hasActiveOrPendingSequence)
            if cancelled { director.noteTypingCancelled() }
            director.noteTypingEndedNaturally(baseState: .idle, canStartIdleSequence: allowed, now: duration + 1.8)
            #expect(director.currentStep == (expected ? .init(animation: .peeking, duration: 6.5) : nil))
            director.cancelAll()
            director.noteTypingEndedNaturally(baseState: .idle, canStartIdleSequence: true, now: 100)
            #expect(director.activeSequence == nil)
        }
    }

    @Test func processEdgesMustBeObservedAndOnlyPlayWhereVisible() {
        var director = PetDirector()
        #expect(director.observeOrcaProcess(isRunning: true) == false)
        #expect(director.observeOrcaProcess(isRunning: true) == false)
        #expect(director.observeOrcaProcess(isRunning: false, establishesBaseline: true) == false)
        #expect(director.observeOrcaProcess(isRunning: true) == true)
        for mode in [DisplayMode.dockToOrca, .alwaysOnDesktop] {
            for running in [false, true] {
                for sleeping in [false, true] {
                    director.noteOrcaProcessEdge(isRunning: running, wasSleeping: sleeping, displayMode: mode,
                                                 baseState: .idle, canStartIdleSequence: true, now: 0)
                    let expected: DirectorSequenceKind? = mode == .dockToOrca ? nil : running ? .orcaLaunched : sleeping ? nil : .orcaQuit
                    #expect(director.activeSequence == expected)
                    director.cancelAll()
                }
            }
        }
    }

    @Test func greetingsAndNarrativesRespectEligibilityAndPriority() {
        var director = PetDirector()
        for (greeting, first) in [(PresenceGreeting.reunion, PetStateName.jumping), (.dailyGreeting, .stretching)] {
            director.handlePresenceGreeting(greeting, baseState: .running, canStartIdleSequence: true, now: 0)
            director.handlePresenceGreeting(greeting, baseState: .idle, canStartIdleSequence: false, now: 0)
            #expect(!director.hasActiveOrPendingSequence)
            director.handlePresenceGreeting(greeting, baseState: .idle, canStartIdleSequence: true, now: 1)
            director.handlePowerRecovered(baseState: .idle, wasSleeping: false, canStartIdleSequence: true, now: 2)
            #expect(director.currentStep?.animation == first)
            director.noteCurrentStepFinished(now: 3)
            #expect(director.currentStep?.animation == .waving && director.nextDeadline(now: 3) == nil)
            director.noteCurrentStepFinished(now: 4)
        }
        director.handlePowerRecovered(baseState: .idle, wasSleeping: true, canStartIdleSequence: true, now: 4)
        #expect(director.activeSequence == nil)
        director.handlePowerRecovered(baseState: .idle, wasSleeping: false, canStartIdleSequence: true, now: 5)
        #expect(director.activeSequence == .powerRecovered)
        director.handleOrcaEvent(.repeatedFailureWarmth, baseState: .idle, displayMode: .alwaysOnDesktop, canStartSequence: true, now: 6)
        #expect(director.currentStep == .init(animation: .drinking, duration: 8))
        director.handleOrcaEvent(.unreadBasketCleared, baseState: .idle, displayMode: .alwaysOnDesktop, canStartSequence: true, now: 7)
        #expect(director.currentStep == .init(animation: .waving))
        director.resetAll()
        #expect(!director.hasActiveOrPendingSequence && director.nextDeadline(now: 10) == nil)
    }
}

extension PetDirectorTests {
    @Test func naturalTypingPauseRequiresAContinuousFastFinalSegment() throws {
        let shortBurst = (0...4).map { Double($0) * 0.1 }
        let slow = (0..<16).map { Double($0) * 1.7 }
        let shortBurstThenSlow = shortBurst + (1...5).map { 0.4 + Double($0) * 1.7 }
        let steadyButSparse = (0...16).map { Double($0) * 0.75 }
        let fast: [Double] = (0...34).map { (i: Int) in
            let pairStart = Double(i / 2) * 0.5
            return i.isMultiple(of: 2) ? pairStart : pairStart + 0.15
        }
        let interrupted = fast + [try #require(fast.last) + 0.81]
        let resumed = shortBurst + fast.map { $0 + 2 }
        let cases: [([Double], Bool)] = [(slow, false), (shortBurstThenSlow, false), (steadyButSparse, false),
                                          (fast, true), (interrupted, false), (resumed, true)]
        for (taps, qualifies) in cases {
            var rhythm = TypingRhythmEngine()
            var director = PetDirector()
            for t in taps {
                director.noteTypingTap(now: t, isBurst: rhythm.registerTap(now: t) == 5)
            }
            let end = try #require(taps.last) + TypingRhythmEngine.defaultHoldDuration
            #expect(rhythm.advance(now: end) == nil)
            director.noteTypingEndedNaturally(baseState: .idle, canStartIdleSequence: true, now: end)
            #expect(director.activeSequence == (qualifies ? .typingPausePeek : nil))
        }
    }
}
