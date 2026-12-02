import Foundation
import MikoPetCore
import Testing

@Suite("PetStateController")
struct PetStateControllerTests {
    @Test("Typing uses manual running frames and live alerts without taking ownership of the base state")
    func typingBadgesAndClockHandoff() {
        var controller = PetStateController()
        controller.setTypingFrame(3)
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

    @Test("Mouse actions cover typing and resume only a still-active typing pose")
    func mouseOverTyping() {
        var controller = PetStateController(baseState: .running)
        controller.setTypingFrame(1)
        let hovered = controller.handleHoverEnter(now: 0)
        #expect(hovered)
        #expect(controller.presentation == PetPresentation(animation: .jumping, badge: .running))
        controller.handleSingleClick()
        #expect(controller.presentation == PetPresentation(animation: .waving, badge: .running))
        controller.handleDoubleClick()
        #expect(controller.presentation == PetPresentation(animation: .jumping, badge: .running))
        controller.beginDrag(deltaX: -8)
        controller.handleSingleClick()
        #expect(controller.presentation == PetPresentation(animation: .runningLeft, badge: .running))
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

    @Test("Click triggers waving, double-click triggers jumping, and both return to base state")
    func clickAndDoubleClickTransitions() {
        var controller = PetStateController(baseState: .idle)
        #expect(controller.presentation == PetPresentation(animation: .idle, badge: nil))

        controller.handleSingleClick()
        #expect(controller.presentation == PetPresentation(animation: .waving, badge: nil))

        // Double-click immediately overrides single-click without delay.
        controller.handleDoubleClick()
        #expect(controller.presentation == PetPresentation(animation: .jumping, badge: nil))

        // Reaching jumping's 6000ms idle landing frame seamlessly ends double-click.
        let endedDoubleClick = controller.handleFrameAdvanced(reachedFinalFrame: true, currentFrameDurationMs: 6000)
        #expect(endedDoubleClick)
        #expect(controller.presentation == PetPresentation(animation: .idle, badge: nil))

        // Single-click waving finishes after its last frame completes (does not cut short on 200ms frame).
        controller.handleSingleClick()
        let cutShort = controller.handleFrameAdvanced(reachedFinalFrame: true, currentFrameDurationMs: 200)
        #expect(!cutShort)
        let finishedWaving = controller.handleAnimationFinished()
        #expect(finishedWaving)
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
            #expect(controller.presentation == PetPresentation(animation: .runningRight, badge: expectedBadge))

            controller.endDrag()
            #expect(controller.presentation == PetPresentation(animation: base, badge: nil))
        }
    }

    @Test("Drag direction uses deadzone hysteresis and remembers facing direction")
    func dragDirectionHysteresis() {
        var controller = PetStateController(baseState: .idle, directionDeadzone: 2.0)

        controller.beginDrag(deltaX: -6.0)
        #expect(controller.presentation.animation == .runningLeft)

        // Small vertical/jitter movement preserves running-left instead of flickering.
        controller.updateDrag(deltaX: 0.5)
        #expect(controller.presentation.animation == .runningLeft)

        // Movement past positive deadzone switches to running-right.
        controller.updateDrag(deltaX: 3.5)
        #expect(controller.presentation.animation == .runningRight)

        controller.endDrag()
        #expect(!controller.isDragging)
        #expect(controller.presentation.animation == .idle)
    }

    @Test("Hover respects cooldown and exits cleanly without waiting 6s after cursor leaves")
    func hoverCooldownAndExit() {
        var controller = PetStateController(baseState: .waiting, hoverCooldown: 2.5)

        let triggeredFirst = controller.handleHoverEnter(now: 10.0)
        #expect(triggeredFirst)
        #expect(controller.presentation == PetPresentation(animation: .jumping, badge: .waiting))

        // Cursor leaves mid-jump: keeps jumping until reaching landing frame, then ends cleanly.
        let exitedImmediately = controller.handleHoverExit(isOnFinalFrame: false)
        #expect(!exitedImmediately)
        #expect(controller.presentation.animation == .jumping)
        let exitedOnLanding = controller.handleFrameAdvanced(reachedFinalFrame: true, currentFrameDurationMs: 6000)
        #expect(exitedOnLanding)
        #expect(controller.presentation == PetPresentation(animation: .waiting, badge: nil))

        // Within cooldown: does not re-trigger.
        let triggeredInCooldown = controller.handleHoverEnter(now: 11.5)
        #expect(!triggeredInCooldown)

        // Past cooldown: triggers again; exiting while already resting on final frame ends immediately.
        let triggeredAfterCooldown = controller.handleHoverEnter(now: 13.0)
        #expect(triggeredAfterCooldown)
        let exitedFromRest = controller.handleHoverExit(isOnFinalFrame: true)
        #expect(exitedFromRest)
        #expect(controller.presentation == PetPresentation(animation: .waiting, badge: nil))
    }
}
