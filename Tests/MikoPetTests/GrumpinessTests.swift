import MikoPetCore
import Testing

@Suite("P4 rough interruptions")
struct GrumpinessTests {
    @Test func reversalThresholdAndRawCursorHysteresis() {
        func events(_ points: [Double], step: Double) -> [Int] {
            var shake = DragShakeDetector()
            shake.beginDrag(cursorX: 0, now: 0)
            return points.enumerated().compactMap { index, x in
                shake.noteCursor(x: x, now: Double(index + 1) * step) ? index : nil
            }
        }
        #expect(events([18, 0, 18, 0, 18, 0, 18], step: 0.1) == [4])
        #expect(events([18, 0, 18, 0], step: 0.1).isEmpty)
        #expect(events([2,0,2,0,2,0,2,0], step: 0.1).isEmpty)
        #expect(events([18,0,18,0,18,0,18,0], step: 0.61).isEmpty)
        #expect(events([18,0,18,0,18,0,18,0], step: 0.58) == [4])
        #expect(events([5,10,15,20,19,18,13,7,2,8,14,20,14,8,2,8,14,20], step: 0.04) == [17])
        #expect(events((1...24).map(Double.init), step: 0.1).isEmpty)
        var detector = DragShakeDetector()
        detector.beginDrag(cursorX: 0, now: 0)
        for (idx,x) in [20,0,20,0].enumerated() {
            #expect(detector.noteCursor(x: Double(x), now: Double(idx + 1)/10) == false)
        }
        #expect(detector.noteCursor(x: 20, now: 2.5) == false)
        #expect(detector.noteCursor(x: 0, now: 2.6) == false)
        detector.endDrag()
        #expect(detector.noteCursor(x: 40, now: 2.7) == false)
    }

    @Test func largeLeanAddsOnlyHeldIntervalsBeforeMouseUp() {
        var detector = DragShakeDetector()
        detector.beginDrag(cursorX: 0, now: 0)
        #expect(detector.noteLean(0.75, now: 0) == false)
        #expect(detector.noteLean(0.9, now: 3) == false)
        #expect(detector.noteLean(0, now: 4) == false)
        #expect(detector.noteLean(-0.8, now: 5) == false)
        #expect(detector.noteLean(-0.8, now: 6) == false)
        #expect(detector.noteLean(0, now: 6.001) == true)
        #expect(detector.noteLean(0.99, now: 10) == false)
        detector.endDrag()
        #expect(detector.noteLean(-1, now: 20) == false)
        detector.beginDrag(cursorX: 100, now: 21)
        #expect(detector.noteLean(1, now: 21) == false)
        detector.endDrag()
        #expect(detector.noteLean(1, now: 25) == false)
    }

    private func pending() -> GrumpinessEngine {
        var engine = GrumpinessEngine()
        for now in [0.0, 5.0] {
            engine.noteInterruption(preFirstSip: true, dragging: false, eligible: true, now: now)
        }
        return engine
    }

    @Test func firstSipSleepAndDragsCountAtMostOncePerGesture() {
        var e = GrumpinessEngine()
        e.noteInterruption(preFirstSip: false, dragging: false, eligible: true, now: 1)
        e.noteInterruption(preFirstSip: true, dragging: false, eligible: false, now: 2)
        e.noteInterruption(preFirstSip: false, shook: true, dragging: false, eligible: true, now: 3)
        e.noteSleeping(true, now: 8)
        e.noteSleeping(true, now: 22)
        #expect(e.sleepStartedAt == 8)
        e.noteInterruption(preFirstSip: false, dragging: false, eligible: true, now: 23)
        e.noteSleeping(false, now: 24)
        e.beginDrag()
        e.noteInterruption(preFirstSip: true, dragging: true, eligible: true, now: 25)
        e.noteInterruption(preFirstSip: false, shook: true, dragging: true, eligible: true, now: 26)
        #expect(!e.pendingPouting)
        e.noteSleeping(true, now: 30)
        e.noteInterruption(preFirstSip: false, dragging: false, eligible: true, now: 44.999)
        #expect(e.pendingPouting && !e.isPouting && e.nextDeadline == nil)
        e.noteSleeping(false, now: 45)
        e.beginDrag()
        #expect(!e.pendingPouting)
        for now in [80.0, 140.01] {
            e.beginDrag()
            e.noteInterruption(preFirstSip: false, shook: true, dragging: true, eligible: true, now: now)
        }
        #expect(!e.pendingPouting)
        e.beginDrag()
        e.noteInterruption(preFirstSip: false, shook: true, dragging: true, eligible: true, now: 200.01)
        #expect(e.pendingPouting)
    }

    @Test func activatesAfterP1ThenYieldsToHigherPriority() {
        let initial = pending()
        for interaction in [PetInteraction.wakingStartled, .clicking, .landing, .doubleClicking, .dragging(direction: .left)] {
            var e = initial
            #expect(e.activatePendingPoutingIfEligible(baseState: .idle, interaction: interaction, isTyping: false,
                                                        canPresent: true, now: 6) == false)
            #expect(e.pendingPouting && e.nextDeadline == nil)
            #expect(e.activatePendingPoutingIfEligible(baseState: .idle, interaction: nil, isTyping: false,
                                                       canPresent: true, now: 7) == true)
            #expect(e.nextDeadline == 22)
            for state in [PetStateName.waiting, .failed, .review, .running, .workIntense] {
                for var interrupted in [initial, e] {
                    #expect(interrupted.activatePendingPoutingIfEligible(baseState: state, interaction: nil,
                        isTyping: false, canPresent: true, now: 8) == false)
                    #expect(!interrupted.isPouting && !interrupted.pendingPouting && interrupted.nextDeadline == nil)
                }
                var pet = PetStateController()
                pet.setPouting(true)
                pet.setBaseState(state)
                #expect(!pet.isPouting && pet.presentation.animation == state)
            }
            for var interrupted in [initial, e] {
                _ = interrupted.activatePendingPoutingIfEligible(baseState: .idle, interaction: nil, isTyping: true,
                                                                 canPresent: true, now: 8)
                #expect(!interrupted.isPouting && !interrupted.pendingPouting && interrupted.nextDeadline == nil)
            }
            e.noteHeadHoverEntered(now: 8)
            var hidden = e
            _ = hidden.activatePendingPoutingIfEligible(baseState: .idle, interaction: nil, isTyping: false,
                                                         canPresent: false, now: 9)
            #expect(hidden.nextDeadline == nil && !hidden.pendingPouting)
            e.beginDrag()
            #expect(e.nextDeadline == nil && !e.isPouting)
        }
    }

    @Test func soothingRequiresTwoUnbrokenSecondsAndTimeoutClearsItsTimer() {
        var e = pending()
        e.activatePendingPoutingIfEligible(baseState: .idle, interaction: nil, isTyping: false, canPresent: true, now: 10)
        let fresh = e
        e.noteHeadHoverEntered(now: 11)
        e.noteHeadHoverEntered(now: 12)
        #expect(e.nextDeadline == 13)
        e.noteHeadHoverExited()
        #expect(e.nextDeadline == 25)
        e.noteHeadHoverEntered(now: 14)
        #expect(e.advance(now: 15.999) == nil)
        #expect(e.advance(now: 16) == .soothed)
        #expect(e.nextDeadline == nil)
        e = fresh
        e.noteHeadHoverEntered(now: 24)
        #expect(e.advance(now: 25) == .expired)
        #expect(e.nextDeadline == nil)
        var pet = PetStateController()
        pet.setPouting(true)
        pet.handleSingleClick()
        pet.handleDoubleClick()
        pet.setIdleActivity(.drinking)
        pet.setDirectorStep(.init(animation: .drowsySit))
        #expect(pet.handleHoverEnter(now: 0) == false)
        #expect(pet.presentation.animation == .pouting && pet.directorStep == nil && pet.idleActivity == nil)
        var typing = pet
        typing.setTypingFrame(2)
        #expect(!typing.isPouting && typing.presentation.animation == .running)
        var dragging = pet
        dragging.beginDrag(deltaX: 5)
        #expect(!dragging.isPouting && dragging.presentation.animation == .dragged)
        pet.setPouting(false)
        #expect(pet.handleHoverEnter(now: 2) && pet.presentation.animation == .petted)
    }
}
