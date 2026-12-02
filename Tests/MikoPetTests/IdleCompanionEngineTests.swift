import CoreGraphics
import Foundation
import MikoPetCore
import Testing

@Suite("IdleCompanionEngine")
struct IdleCompanionEngineTests {
    @Test("Rotates cozy micro-activities in desktop mode and sleeps after extended quiet idle")
    func desktopActivitiesAndSleepTransition() {
        var engine = IdleCompanionEngine(
            sleepAfterIdle: 120,
            postWorkStretchThreshold: 10,
            activityGaps: [20, 20]
        )

        let t0 = engine.advance(now: 0, displayMode: .alwaysOnDesktop)
        #expect(t0 == nil)
        #expect(engine.nextDeadline(now: 0) == 20)

        // First scheduled micro-activity starts at t = 20s (peeking for 6.5s).
        let first = engine.advance(now: 20, displayMode: .alwaysOnDesktop)
        #expect(first == .peeking)
        #expect(engine.nextDeadline(now: 20) == 26.5)

        // Ends back to idle at t = 26.5s.
        let afterFirst = engine.advance(now: 26.5, displayMode: .alwaysOnDesktop)
        #expect(afterFirst == nil)

        // Next micro-activity starts at t = 46.5s (drinking for 8.0s).
        let second = engine.advance(now: 46.5, displayMode: .alwaysOnDesktop)
        #expect(second == .drinking)
        let afterSecond = engine.advance(now: 54.5, displayMode: .alwaysOnDesktop)
        #expect(afterSecond == nil)

        // Third micro-activity in desktop mode is a right stroll.
        let third = engine.advance(now: 74.5, displayMode: .alwaysOnDesktop)
        #expect(third == .strolling(direction: .right))
        let afterThird = engine.advance(now: 77.7, displayMode: .alwaysOnDesktop)
        #expect(afterThird == nil)

        // Reaching 120s without user or Orca activity enters sleeping with no further timer wakeups.
        let asleep = engine.advance(now: 120, displayMode: .alwaysOnDesktop)
        #expect(asleep == .sleeping)
        #expect(engine.nextDeadline(now: 120) == nil)

        // User activity wakes immediately and reschedules from the new anchor time.
        engine.noteUserOrAgentActivity(now: 150)
        #expect(engine.currentActivity == nil)
        #expect(engine.nextDeadline(now: 150) == 170)
    }

    @Test("Dock to Orca never starts a desktop stroll and cancels an in-flight stroll immediately")
    func dockModeNeverStrolls() {
        var engine = IdleCompanionEngine(sleepAfterIdle: 500, activityGaps: [10])
        _ = engine.advance(now: 0, displayMode: .dockToOrca)

        var t: TimeInterval = 10
        for _ in 0..<8 {
            let act = engine.advance(now: t, displayMode: .dockToOrca)
            if case .strolling = act {
                Issue.record("Dock to Orca must never schedule strolling")
            }
            if let act, act.isOneShot {
                engine.noteOneShotActivityFinished(now: t + 2)
                t += 12
            } else if let end = engine.nextDeadline(now: t) {
                _ = engine.advance(now: end, displayMode: .dockToOrca)
                t = end + 10
            }
        }

        // Switching to Dock to Orca mid-stroll immediately cancels stroll.
        var desktop = IdleCompanionEngine(sleepAfterIdle: 500, activityGaps: [10])
        _ = desktop.advance(now: 0, displayMode: .alwaysOnDesktop)
        _ = desktop.advance(now: 10, displayMode: .alwaysOnDesktop) // peeking
        _ = desktop.advance(now: 16.5, displayMode: .alwaysOnDesktop)
        _ = desktop.advance(now: 26.5, displayMode: .alwaysOnDesktop) // drinking
        _ = desktop.advance(now: 34.5, displayMode: .alwaysOnDesktop)
        let startedStroll = desktop.advance(now: 44.5, displayMode: .alwaysOnDesktop)
        #expect(startedStroll == .strolling(direction: .right))
        let cancelledStroll = desktop.advance(now: 45.0, displayMode: .dockToOrca)
        #expect(cancelledStroll == nil)
    }

    @Test("Sustained Orca running triggers a one-shot post-work stretch on return to idle")
    func postWorkStretchAfterSustainedWork() {
        var engine = IdleCompanionEngine(postWorkStretchThreshold: 10, activityGaps: [20])

        // Short burst (< 10s) does not trigger stretch.
        let s1 = engine.noteBaseStateChanged(from: .idle, to: .running, now: 0)
        #expect(s1 == nil)
        let s2 = engine.noteBaseStateChanged(from: .running, to: .idle, now: 5)
        #expect(s2 == nil)

        // Sustained work (>= 10s) triggers one-shot stretching and clears cleanly on finish.
        let s3 = engine.noteBaseStateChanged(from: .idle, to: .running, now: 10)
        #expect(s3 == nil)
        let s4 = engine.noteBaseStateChanged(from: .running, to: .idle, now: 25)
        #expect(s4 == .stretching)
        #expect(engine.nextDeadline(now: 25) == nil)

        engine.noteOneShotActivityFinished(now: 27)
        #expect(engine.currentActivity == nil)
        #expect(engine.nextDeadline(now: 27) == 47)
    }

    @Test("Desktop stroll clamps strictly within screen visible frame and turns around at edges")
    func strollClampsAndReversesAtScreenEdges() {
        let visible = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 128, height: 128)

        let rightStep = IdleCompanionEngine.stepStrollOrigin(
            currentOrigin: CGPoint(x: 850, y: 120),
            size: size,
            direction: .right,
            deltaSeconds: 1.0,
            speedPointsPerSecond: 30,
            screenVisibleFrame: visible,
            edgeInset: 16
        )
        #expect(rightStep.origin == CGPoint(x: 856, y: 120))
        #expect(rightStep.direction == .left)

        let leftStep = IdleCompanionEngine.stepStrollOrigin(
            currentOrigin: CGPoint(x: 20, y: 120),
            size: size,
            direction: .left,
            deltaSeconds: 1.0,
            speedPointsPerSecond: 30,
            screenVisibleFrame: visible,
            edgeInset: 16
        )
        #expect(leftStep.origin == CGPoint(x: 16, y: 120))
        #expect(leftStep.direction == .right)
    }
}
