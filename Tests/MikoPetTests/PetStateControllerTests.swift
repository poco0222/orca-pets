import Foundation
import MikoPetCore
import Testing

@Suite("PetStateController")
struct PetStateControllerTests {
    @Test("Typing presents work without taking ownership of the base state")
    func typingBadgesAndClockHandoff() {
        var controller = PetStateController()
        controller.setIdleActivity(.drinking)
        #expect(controller.currentAnimation == .drinking)

        controller.setTyping(true)
        #expect(controller.idleActivity == nil)
        for state: PetStateName in [.waiting, .failed, .review, .idle, .running] {
            controller.setBaseState(state)
            #expect(controller.isTyping && controller.currentAnimation == .running && controller.baseState == state)
        }
        controller.cancelTyping()
        #expect(!controller.isTyping && controller.currentAnimation == .running)
    }

    @Test("Mouse actions cover typing, use petted on hover and dragged on drag, and resume active typing")
    func mouseOverTyping() {
        var controller = PetStateController(baseState: .running)
        controller.setTyping(true)
        let hovered = controller.handleHoverEnter(now: 0)
        #expect(hovered)
        #expect(controller.currentAnimation == .petted)
        controller.handleSingleClick()
        #expect(controller.currentAnimation == .waving)
        controller.handleDoubleClick()
        #expect(controller.currentAnimation == .jumping)
        controller.beginDrag()
        controller.handleSingleClick()
        #expect(controller.currentAnimation == .dragged)
        controller.setTyping(true)
        controller.endDrag()
        #expect(controller.isTyping && controller.currentAnimation == .running)

        controller.handleSingleClick()
        controller.setTyping(false)
        controller.setBaseState(.review)
        let finished = controller.handleAnimationFinished()
        #expect(finished)
        #expect(controller.currentAnimation == .review)
    }

    @Test("Live failure survives typing and expires after seven seconds while typing remains active")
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
            rhythm.registerTap(now: Double(i))
            pet.setTyping(rhythm.isActive)
            #expect(pet.baseState == .failed && pet.currentAnimation == .running && agent.activeFailureAlert?.id == alert.id)
        }
        let expired = agent.expireFailureAlertIfNeeded(now: 8, expectedAlertID: alert.id)
        #expect(expired)
        pet.setBaseState(agent.currentState)
        #expect(pet.isTyping && pet.baseState == .idle)
        pet.setTyping(rhythm.advance(now: 9) != nil)
        #expect(pet.currentAnimation == .idle && !pet.isTyping)
    }

    @Test("Click triggers waving, click while sleeping triggers startled, double-click triggers jumping")
    func clickSleepingWakeAndDoubleClickTransitions() {
        var controller = PetStateController(baseState: .idle)
        #expect(controller.currentAnimation == .idle)

        controller.setIdleActivity(.sleeping)
        #expect(controller.isSleeping)
        #expect(controller.currentAnimation == .sleeping)

        // Moving onto the head before mouse-up must leave the sleeping activity in place.
        let pettedInSleep = controller.handleHoverEnter(now: 1)
        #expect(!pettedInSleep && controller.isSleeping)
        controller.handleSingleClick()
        #expect(!controller.isSleeping)
        #expect(controller.currentAnimation == .startled)
        let finishedStartled = controller.handleAnimationFinished()
        #expect(finishedStartled)
        #expect(controller.currentAnimation == .idle)

        // Normal awake single-click triggers waving.
        controller.handleSingleClick()
        #expect(controller.currentAnimation == .waving)

        // Double-click immediately overrides single-click without delay.
        controller.handleDoubleClick()
        #expect(controller.currentAnimation == .jumping)

        let endedDoubleClick = controller.handleAnimationFinished()
        #expect(endedDoubleClick)
        #expect(controller.currentAnimation == .idle)
    }

    @Test("Releasing an interaction restores the live state")
    func interactionsRestoreBaseState() {
        for base: PetStateName in [.waiting, .failed, .review, .running] {
            var controller = PetStateController(baseState: base)
            #expect(controller.currentAnimation == base)

            controller.handleSingleClick()
            #expect(controller.currentAnimation == .waving)

            controller.beginDrag()
            #expect(controller.currentAnimation == .dragged)

            controller.endDrag()
            #expect(controller.currentAnimation == base)
        }
    }

    @Test("Hover triggers petted with cooldown and exits immediately on cursor leave")
    func hoverTriggersPettedAndExitsImmediately() {
        var controller = PetStateController(baseState: .waiting, hoverCooldown: 2.5)

        let triggeredFirst = controller.handleHoverEnter(now: 10.0)
        #expect(triggeredFirst)
        #expect(controller.currentAnimation == .petted)

        let exited = controller.handleHoverExit()
        #expect(exited)
        #expect(controller.currentAnimation == .waiting)

        let triggeredInCooldown = controller.handleHoverEnter(now: 11.5)
        #expect(!triggeredInCooldown)

        let triggeredAfterCooldown = controller.handleHoverEnter(now: 13.0)
        #expect(triggeredAfterCooldown)
        #expect(controller.currentAnimation == .petted)
    }

    @Test("One-shot stretching idle activity clears automatically on finish and on non-idle Orca base state")
    func idleActivitiesAndOneShotCompletion() {
        var controller = PetStateController(baseState: .idle)
        controller.setIdleActivity(.stretching)
        #expect(controller.currentAnimation == .stretching)
        let finishedStartled = controller.handleAnimationFinished()
        #expect(finishedStartled)
        #expect(controller.currentAnimation == .idle)

        controller.setIdleActivity(.peeking)
        #expect(controller.currentAnimation == .peeking)
        controller.setBaseState(.waiting)
        #expect(controller.idleActivity == nil)
        #expect(controller.currentAnimation == .waiting)

        // Idle activity cannot override an active Orca base state.
        controller.setIdleActivity(.sleeping)
        #expect(controller.idleActivity == nil)
        #expect(controller.currentAnimation == .waiting)
    }
}
