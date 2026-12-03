import Foundation
import MikoPetCore
import Testing

@Suite("PetStateController")
struct PetStateControllerTests {
    @Test("Typing uses manual running frames and live alerts without taking ownership of the base state")
    func typingBadgesAndClockHandoff() {
        var controller = PetStateController()
        controller.setIdleActivity(.drinking)
        #expect(controller.presentation == PetPresentation(animation: .drinking, badge: nil))

        controller.setTypingFrame(3)
        #expect(controller.idleActivity == nil)
        let badges: [(PetStateName, PetBadge?)] = [(.waiting, .waiting), (.failed, .failed), (.review, .review),
                                                   (.idle, nil), (.running, nil)]
        for (state, badge) in badges {
            controller.setBaseState(state)
            #expect(controller.presentation == PetPresentation(animation: .running, badge: badge, manualFrameIndex: 3))
        }
        let manual = controller.presentation
        controller.cancelTyping()
        #expect(!controller.isTyping)
        #expect(controller.presentation == PetPresentation(animation: .running, badge: nil))
        #expect(controller.presentation != manual)
    }

    @Test("Mouse actions cover typing, use petted on hover and dragged on drag, and resume active typing")
    func mouseOverTyping() {
        var controller = PetStateController(baseState: .running)
        controller.setTypingFrame(1)
        let hovered = controller.handleHoverEnter(now: 0)
        #expect(hovered)
        #expect(controller.presentation == PetPresentation(animation: .petted, badge: .running))
        controller.handleSingleClick()
        #expect(controller.presentation == PetPresentation(animation: .waving, badge: .running))
        controller.handleDoubleClick()
        #expect(controller.presentation == PetPresentation(animation: .jumping, badge: .running))
        controller.beginDrag(deltaX: -8)
        controller.handleSingleClick()
        #expect(controller.presentation == PetPresentation(animation: .dragged, badge: .running))
        controller.setTypingFrame(5)
        controller.endDrag()
        #expect(controller.presentation.manualFrameIndex == 5)

        controller.handleSingleClick()
        controller.setTypingFrame(nil)
        controller.setBaseState(.review)
        let finished = controller.handleAnimationFinished()
        #expect(finished)
        #expect(controller.presentation == PetPresentation(animation: .review, badge: nil))
    }

    @Test("Live failure survives typing and expires after seven seconds while the manual clock keeps ownership")
    func liveFailureWhileTyping() throws {
        let empty = try OrcaWorktreePSParser.decode(Data(#"{"ok":true,"result":{"worktrees":[]}}"#.utf8))
        let failed = try OrcaWorktreePSParser.decode(Data(#"""
        {"ok":true,"result":{"worktrees":[{"worktreeId":"w","agents":[{"paneKey":"p","state":"done","mainAgent":{"outcome":"failure"}}]}]}}
        """#.utf8))
        var agent = OrcaAgentStateTracker()
        var pet = PetStateController()
        var rhythm = TypingRhythmEngine()
        pet.setBaseState(agent.ingest(empty, now: 0))
        pet.setBaseState(agent.ingest(failed, now: 1))
        let alert = try #require(agent.activeFailureAlert)
        for i in 1...7 {
            pet.setTypingFrame(rhythm.registerTap(now: Double(i)))
            #expect(pet.presentation.badge == .failed && agent.activeFailureAlert?.id == alert.id)
        }
        let expired = agent.expireFailureAlertIfNeeded(now: 8, expectedAlertID: alert.id)
        #expect(expired)
        pet.setBaseState(agent.currentState)
        #expect(pet.presentation.manualFrameIndex != nil && pet.presentation.badge == nil)
        pet.setTypingFrame(rhythm.advance(now: 9))
        #expect(pet.presentation.animation == .idle && pet.presentation.manualFrameIndex == nil)
    }

    @Test("Click triggers waving, click while sleeping triggers startled, double-click triggers jumping")
    func clickSleepingWakeAndDoubleClickTransitions() {
        var controller = PetStateController(baseState: .idle)
        #expect(controller.presentation == PetPresentation(animation: .idle, badge: nil))

        controller.setIdleActivity(.sleeping)
        #expect(controller.isSleeping)
        #expect(controller.presentation == PetPresentation(animation: .sleeping, badge: nil))

        // Moving onto the head before mouse-up must leave the sleeping activity in place.
        let pettedInSleep = controller.handleHoverEnter(now: 1)
        #expect(!pettedInSleep && controller.isSleeping)
        controller.handleSingleClick()
        #expect(!controller.isSleeping)
        #expect(controller.presentation == PetPresentation(animation: .startled, badge: nil))
        let finishedStartled = controller.handleAnimationFinished()
        #expect(finishedStartled)
        #expect(controller.presentation == PetPresentation(animation: .idle, badge: nil))

        // Normal awake single-click triggers waving.
        controller.handleSingleClick()
        #expect(controller.presentation == PetPresentation(animation: .waving, badge: nil))

        // Double-click immediately overrides single-click without delay.
        controller.handleDoubleClick()
        #expect(controller.presentation == PetPresentation(animation: .jumping, badge: nil))

        // Reaching jumping's 6000ms idle landing frame seamlessly ends double-click.
        let endedDoubleClick = controller.handleFrameAdvanced(reachedFinalFrame: true, currentFrameDurationMs: 6000)
        #expect(endedDoubleClick)
        #expect(controller.presentation == PetPresentation(animation: .idle, badge: nil))
    }

    @Test("Coexistence badge keeps important agent states visible during mouse interactions")
    func coexistenceBadgesDuringInteractions() {
        let badgedStates: [(PetStateName, PetBadge)] = [
            (.waiting, .waiting),
            (.failed, .failed),
            (.review, .review),
            (.running, .running),
        ]

        for (base, expectedBadge) in badgedStates {
            var controller = PetStateController(baseState: base)
            #expect(controller.presentation == PetPresentation(animation: base, badge: nil))

            controller.handleSingleClick()
            #expect(controller.presentation == PetPresentation(animation: .waving, badge: expectedBadge))

            controller.beginDrag(deltaX: 10)
            #expect(controller.presentation == PetPresentation(animation: .dragged, badge: expectedBadge))

            controller.endDrag()
            #expect(controller.presentation == PetPresentation(animation: base, badge: nil))
        }
    }

    @Test("Hover triggers petted with cooldown and exits immediately on cursor leave")
    func hoverTriggersPettedAndExitsImmediately() {
        var controller = PetStateController(baseState: .waiting, hoverCooldown: 2.5)

        let triggeredFirst = controller.handleHoverEnter(now: 10.0)
        #expect(triggeredFirst)
        #expect(controller.presentation == PetPresentation(animation: .petted, badge: .waiting))

        let exited = controller.handleHoverExit(isOnFinalFrame: false)
        #expect(exited)
        #expect(controller.presentation == PetPresentation(animation: .waiting, badge: nil))

        let triggeredInCooldown = controller.handleHoverEnter(now: 11.5)
        #expect(!triggeredInCooldown)

        let triggeredAfterCooldown = controller.handleHoverEnter(now: 13.0)
        #expect(triggeredAfterCooldown)
        #expect(controller.presentation == PetPresentation(animation: .petted, badge: .waiting))
    }

    @Test("One-shot stretching idle activity clears automatically on finish and on non-idle Orca base state")
    func idleActivitiesAndOneShotCompletion() {
        var controller = PetStateController(baseState: .idle)
        controller.setIdleActivity(.stretching)
        #expect(controller.presentation == PetPresentation(animation: .stretching, badge: nil))
        let finishedStartled = controller.handleAnimationFinished()
        #expect(finishedStartled)
        #expect(controller.presentation == PetPresentation(animation: .idle, badge: nil))

        controller.setIdleActivity(.peeking)
        #expect(controller.presentation == PetPresentation(animation: .peeking, badge: nil))
        controller.setBaseState(.waiting)
        #expect(controller.idleActivity == nil)
        #expect(controller.presentation == PetPresentation(animation: .waiting, badge: nil))

        // Idle activity cannot override an active Orca base state.
        controller.setIdleActivity(.sleeping)
        #expect(controller.idleActivity == nil)
        #expect(controller.presentation == PetPresentation(animation: .waiting, badge: nil))
    }
}
