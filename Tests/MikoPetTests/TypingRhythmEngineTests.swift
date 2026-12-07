import Foundation
import MikoPetCore
import Testing

@Suite("Typing rhythm")
struct TypingRhythmEngineTests {
    @Test("A sub-80ms tap prolongs the pose without advancing the stroke")
    func timingBoundaries() {
        var engine = TypingRhythmEngine()
        #expect(!engine.isActive)
        #expect(engine.nextDeadline(now: 0) == nil)
        #expect(engine.registerTap(now: 0) == .active)
        #expect(engine.registerTap(now: 0.079) == .active)
        #expect(engine.nextDeadline(now: 0.079) == 0.079 + 0.35)
        #expect(engine.registerTap(now: 0.08) == .active)
        #expect(engine.advance(now: 0.08 + 0.349) == .active)
        #expect(engine.advance(now: 0.08 + 0.35) == .resting)
        #expect(engine.nextDeadline(now: 1) == 0.08 + 1.8)
        #expect(engine.advance(now: 0.08 + 1.799) == .resting)
        #expect(engine.nextDeadline(now: 3) == 3)
        #expect(engine.advance(now: 0.08 + 1.8) == nil)
        #expect(!engine.isActive)
    }

    @Test("Only accepted strokes count toward a burst, and successive bursts rearm")
    func burstAndReset() {
        var engine = TypingRhythmEngine()
        let expected: [TypingRhythmEngine.Activity] = [.active, .active, .active, .active, .burst, .active, .active, .active, .active, .burst]
        for (index, frame) in expected.enumerated() {
            let time = Double(index) / 10
            #expect(engine.registerTap(now: time) == frame)
            #expect(engine.registerTap(now: time + 0.01) == frame)
        }
        engine.reset()
        #expect(engine.activity == nil)
        #expect(engine.registerTap(now: 1) == .active)
    }

    @Test("The burst window includes its leading edge and discards older strokes")
    func burstWindowBoundary() {
        for (last, expected) in [(0.8, TypingRhythmEngine.Activity.burst), (0.801, .active)] {
            var engine = TypingRhythmEngine()
            for t in [0, 0.2, 0.4, 0.6] { engine.registerTap(now: t) }
            #expect(engine.registerTap(now: last) == expected)
        }
    }

    @Test("Input and delayed timers resolve from the latest tap even if no ready/expiry timer ran")
    func lateTimerAndNewStroke() {
        var engine = TypingRhythmEngine()
        engine.registerTap(now: 0)
        engine.registerTap(now: 0.1)
        #expect(engine.registerTap(now: 0.46) == .active)
        #expect(engine.advance(now: 0.46 + 0.35) == .resting)
        #expect(engine.registerTap(now: 0.82) == .active)
        #expect(engine.registerTap(now: 0.82 + 1.8) == .active)
        #expect(engine.advance(now: 10) == nil)
        #expect(engine.nextDeadline(now: 10) == nil)
    }
}
