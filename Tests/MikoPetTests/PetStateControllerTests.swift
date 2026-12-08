import Foundation
import MikoPetCore
import Testing

@Suite("PetStateController")
struct PetStateControllerTests {
    @Test("Mouse actions use petted on hover and dragged on drag, then restore the base state")
    func mouseOverWorkingState() {
        var controller = PetStateController(baseState: .running)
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
        controller.endDrag()
        #expect(controller.currentAnimation == .running)

        controller.handleSingleClick()
        controller.setBaseState(.review)
        let finished = controller.handleAnimationFinished()
        #expect(finished)
        #expect(controller.currentAnimation == .review)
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
