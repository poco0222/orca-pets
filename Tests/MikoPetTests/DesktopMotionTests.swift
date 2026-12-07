import Foundation
import MikoMotion
import MikoPetCore
import Testing

@Suite("Desktop movement-driven poses")
struct DesktopMotionTests {
    @Test func reversingCrossesNeutralAndAHeldPointerComesToRest() {
        var s = MikoSway()
        for _ in 0..<45 { miko_sway_step(&s, 4, 1, 0.017, 128) }
        #expect(s.lean < -0.95)
        miko_sway_step(&s, -4, -1, 0.017, 128)
        #expect(s.lean < -0.035)
        for _ in 0..<45 { miko_sway_step(&s, -4, -1, 0.017, 128) }
        #expect(s.lean > 0.95)
        var leftNeutral = false
        var rebounds = 0
        for _ in 0..<120 {
            miko_sway_step(&s, 0, -1, 0.017, 128)
            let left = s.lean < -0.035
            if left && !leftNeutral { rebounds += 1 }
            leftNeutral = left
        }
        #expect(rebounds == 1)
        #expect(s.lean == 0 && s.velocity == 0)
    }

}
