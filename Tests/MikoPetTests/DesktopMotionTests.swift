import Foundation
import MikoMotion
import MikoPetCore
import Testing

@Suite("Desktop movement-driven poses")
struct DesktopMotionTests {
    @Test func arrivingFromEitherSidePlantsBothShoesForTheTurn() {
        for direction: Int32 in [-1, 1] {
            let edge: Double = direction == 1 ? 240 : 16
            var w = miko_walk_begin(edge - Double(direction) * 2.6, 16, 240, direction, 128, 24)
            for _ in 0..<4 {
                miko_walk_step(&w, 1.0 / 30, 26, 16, 240, 128, 24, 6, 0.04)
            }
            #expect(w.direction == -direction)
            #expect(w.x == edge)
            #expect(w.frame == 24)
            for _ in 0..<6 {
                miko_walk_step(&w, 1.0 / 30, 26, 16, 240, 128, 24, 6, 0.04)
                #expect(w.x == edge && (24..<30).contains(w.frame))
            }
            miko_walk_step(&w, 1.0 / 30, 26, 16, 240, 128, 24, 6, 0.04)
            #expect(w.x != edge && w.frame < 24)
        }
    }

    @Test func plantedSoleStaysRegisteredBetweenCellSamples() {
        var w = miko_walk_begin(100, 16, 120.8, 1, 128, 24)
        func shoeX(_ pose: MikoWalk) -> Double {
            // During the first half cycle the support shoe travels one source step backwards per cell.
            pose.x + miko_walk_paint_offset(pose, 24) - Double(pose.frame) * 20.8 / 24
        }
        let contact = shoeX(w)
        for dt in [0.022, 0.048, 0.027, 0.039, 0.018] {
            miko_walk_step(&w, dt, 26, 16, 120.8, 128, 24, 6, 0.04)
            #expect(abs(shoeX(w) - contact) < 0.00001)
        }
    }

    @Test func reversingCrossesNeutralAndAHeldPointerComesToRest() {
        var s = MikoSway()
        for _ in 0..<45 { miko_sway_step(&s, 4, 1, 0.017, 128) }
        #expect(miko_sway_frame(s, 14, 30) == 0)
        miko_sway_step(&s, -4, -1, 0.017, 128)
        #expect(miko_sway_frame(s, 14, 30) < 14)
        for _ in 0..<45 { miko_sway_step(&s, -4, -1, 0.017, 128) }
        #expect(miko_sway_frame(s, 14, 30) == 29)
        var leftNeutral = false
        var rebounds = 0
        for _ in 0..<120 {
            miko_sway_step(&s, 0, -1, 0.017, 128)
            let left = miko_sway_frame(s, 14, 30) < 14
            if left && !leftNeutral { rebounds += 1 }
            leftNeutral = left
        }
        #expect(rebounds == 1)
        #expect(s.lean == 0 && s.velocity == 0)
        #expect(miko_sway_frame(s, 14, 30) == 14)
    }

    @Test func heldMaterialUsesTheGrabLocationAndPanelScale() {
        var grid = Data(repeating: 0, count: 25 * 25 * 4)
        // At the bottom of the pose, the paint moved +12 px horizontally and -6 vertically.
        for x in 0..<25 {
            grid[4 * (24 * 25 + x)] = 12
            grid[4 * (24 * 25 + x) + 2] = 250
            grid[4 * (24 * 25 + x) + 3] = 255
        }
        let state = AnimationState(frames: 1, frameDurationsMs: [33], loop: false, dragGripOffsets: [grid])
        let size = CGSize(width: 128, height: 128)
        #expect(state.gripCompensation(at: .zero, frame: 0, size: size) == .zero)
        #expect(state.gripCompensation(at: CGPoint(x: 0.5, y: 1), frame: 0, size: size) == CGPoint(x: -4, y: -2))
        #expect(state.gripCompensation(at: CGPoint(x: 0.5, y: 1), frame: -1, size: size) == .zero)
        #expect(state.gripCompensation(at: CGPoint(x: 0.5, y: 1), frame: 1, size: size) == .zero)
    }

    @Test func turnFrameClampsAtFloatingPointBoundary() {
        let turnFrameSeconds = 0.173
        let turnFrames: Int32 = 5
        let duration = Double(turnFrames) * turnFrameSeconds
        var w = miko_walk_begin(240, 16, 240, 1, 128, 24)
        w.turnTime = 0
        miko_walk_step(&w, nextafter(duration, 0), 26, 16, 240, 128, 24, turnFrames, turnFrameSeconds)
        #expect(w.turnTime >= 0)
        #expect(w.frame == 24 + turnFrames - 1)
    }
}
