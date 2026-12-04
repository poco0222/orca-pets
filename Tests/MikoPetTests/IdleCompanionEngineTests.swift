import CoreGraphics
import Foundation
import MikoPetCore
import Testing

@Suite("IdleCompanionEngine")
struct IdleCompanionEngineTests {
    @Test("Schedules cozy micro-activities in desktop mode and sleeps after extended quiet idle")
    func desktopActivitiesAndSleepTransition() {
        var engine = IdleCompanionEngine(
            sleepAfterIdle: 120,
            postWorkStretchThreshold: 10,
            activityGapRange: 20...20, seed: 33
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

        // This seed draws a stroll third. Direction is sampled separately.
        let third = engine.advance(now: 74.5, displayMode: .alwaysOnDesktop)
        #expect(third?.animation == .runningLeft || third?.animation == .runningRight)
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
        var engine = IdleCompanionEngine(sleepAfterIdle: 500, activityGapRange: 10...10)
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
        var desktop = IdleCompanionEngine(sleepAfterIdle: 500, activityGapRange: 10...10, seed: 4)
        desktop.advance(now: 0, displayMode: .alwaysOnDesktop)
        let startedStroll = desktop.advance(now: 10, displayMode: .alwaysOnDesktop)
        #expect(startedStroll?.animation == .runningLeft || startedStroll?.animation == .runningRight)
        let cancelledStroll = desktop.advance(now: 10.1, displayMode: .dockToOrca)
        #expect(cancelledStroll == nil)
    }

    @Test("Sustained Orca running triggers a one-shot post-work stretch on return to idle")
    func postWorkStretchAfterSustainedWork() {
        var engine = IdleCompanionEngine(postWorkStretchThreshold: 10, activityGapRange: 20...20)
        let night = IdleScheduleContext(localHourOfDay: 23)

        // Short burst (< 10s) does not trigger stretch.
        let s1 = engine.noteBaseStateChanged(from: .idle, to: .running, now: 0)
        #expect(s1 == nil)
        let s2 = engine.noteBaseStateChanged(from: .running, to: .idle, now: 5)
        #expect(s2 == nil)

        // Sustained work (>= 10s) triggers one-shot stretching and clears cleanly on finish.
        let s3 = engine.noteBaseStateChanged(from: .idle, to: .running, now: 15, context: night)
        #expect(s3 == nil)
        let s4 = engine.noteBaseStateChanged(from: .running, to: .idle, now: 25, context: night)
        #expect(s4 == .stretching)
        #expect(engine.recentActivityKinds == [.stretching])
        let base = IdleCompanionEngine().candidateWeights(for: .alwaysOnDesktop)
        #expect(engine.candidateWeights(for: .alwaysOnDesktop)[.stretching] == (base[.stretching] ?? 0) * 0.10)
        #expect(engine.nextDeadline(now: 25) == nil)

        engine.noteOneShotActivityFinished(now: 27)
        #expect(engine.currentActivity == nil)
        #expect(engine.nextDeadline(now: 27) == 47)
    }

    @Test("Clearing a long-lived Orca status starts a fresh late-night idle window",
          arguments: [PetStateName.waiting, .review, .failed])
    func freshIdleWindowAfterWorkStatus(_ status: PetStateName) throws {
        let night = IdleScheduleContext(localHourOfDay: 23)
        var engine = IdleCompanionEngine(seed: 33)
        engine.noteBaseStateChanged(from: .idle, to: status, now: 0, context: night)
        engine.noteBaseStateChanged(from: status, to: .idle, now: 100, context: night)
        let deadline = try #require(engine.nextDeadline(now: 100, context: night))
        #expect((120...150).contains(deadline))
        let firstTick = engine.advance(now: 100.05, displayMode: .alwaysOnDesktop, context: night)
        #expect(firstTick == nil)
        let beforeRepeat = engine
        engine.noteBaseStateChanged(from: .idle, to: .idle, now: 101, context: night)
        #expect(engine == beforeRepeat)
        let atThreshold = engine.advance(now: 190, displayMode: .alwaysOnDesktop, context: night)
        #expect(atThreshold == .sleeping)
    }

    @Test("Seeds replay intervals, activity choices and directions across idle windows")
    func replayIdleWindows() throws {
        struct Window: Equatable { let gap: Double; let activity: PetIdleActivity }
        func windows(seed: UInt64) throws -> [Window] {
            var engine = IdleCompanionEngine(seed: seed)
            return try (0..<64).map { i in
                let now = Double(i) * 200
                engine.advance(now: now, displayMode: .alwaysOnDesktop)
                let deadline = try #require(engine.nextDeadline(now: now))
                engine.advance(now: deadline, displayMode: .alwaysOnDesktop)
                let activity = try #require(engine.currentActivity)
                let history = engine.recentActivityKinds
                engine.reset()
                #expect(engine.recentActivityKinds == history)
                #expect(engine.currentActivity == nil && engine.nextDeadline(now: deadline) == nil)
                return Window(gap: deadline - now, activity: activity)
            }
        }
        let first = try windows(seed: 0), second = try windows(seed: 1)
        #expect(try windows(seed: 0) == first)
        #expect(first.map(\.activity) != second.map(\.activity))
        #expect(first.map(\.gap) != second.map(\.gap))
        #expect(Set(first.map(\.gap)).count > 60)
        #expect(Set(first.map { $0.activity.animation }).count == 9)
    }

    @Test("Gaps use a triangular daylight distribution that lengthens at dusk and overnight")
    func jitterAndTimeOfDay() throws {
        func gaps(hour: Double) throws -> [Double] {
            let context = IdleScheduleContext(localHourOfDay: hour)
            var engine = IdleCompanionEngine(seed: 72)
            return try (0..<1024).map { _ in
                engine.noteUserOrAgentActivity(now: 0, context: context)
                return try #require(engine.nextDeadline(now: 0, context: context))
            }
        }
        let day = try gaps(hour: 14), dusk = try gaps(hour: 20), night = try gaps(hour: 2)
        #expect(day.allSatisfy { (16...40).contains($0) })
        #expect(night.allSatisfy { (20...50).contains($0) })
        #expect(dusk == day.map { $0 * 1.125 })
        #expect(night == day.map { $0 * 1.25 })
        #expect(abs(day.reduce(0, +) / Double(day.count) - 28) < 0.5)
        #expect(day.filter((22...34).contains).count > 700)
        var fixed = IdleCompanionEngine(activityGapRange: 20...20)
        fixed.noteUserOrAgentActivity(now: 0, context: IdleScheduleContext(localHourOfDay: 0))
        #expect(fixed.nextDeadline(now: 0) == 20)
    }

    @Test("Phase weights and the last two activities affect the next draw in both display modes")
    func phaseWeightsAndCooldown() throws {
        var engine = IdleCompanionEngine(activityGapRange: 1...1, seed: 33)
        let day = engine.candidateWeights(for: .alwaysOnDesktop)
        let morning = engine.candidateWeights(for: .alwaysOnDesktop, context: .init(localHourOfDay: 8))
        let evening = engine.candidateWeights(for: .alwaysOnDesktop, context: .init(localHourOfDay: 20))
        let night = engine.candidateWeights(for: .alwaysOnDesktop, context: .init(localHourOfDay: 2))
        #expect(try #require(morning[.stretching]) > #require(day[.stretching]))
        #expect(try #require(evening[.drinking]) > #require(day[.drinking]))
        #expect(try #require(night[.sitting]) > #require(day[.sitting]))
        #expect(try #require(night[.strolling]) < #require(day[.strolling]) / 4)

        var history: [IdleActivityKind] = []
        var seen: Set<PetStateName> = []
        var repeats = 0
        for i in 0..<256 {
            let mode: DisplayMode = i.isMultiple(of: 2) ? .alwaysOnDesktop : .dockToOrca
            let weights = engine.candidateWeights(for: mode)
            #expect((weights[.strolling] == nil) == (mode == .dockToOrca))
            for (kind, value) in weights {
                var expected = try #require(day[kind])
                if history.count == 2 && history.first == kind { expected *= 0.35 }
                if history.last == kind { expected *= 0.10 }
                #expect(value == expected)
            }

            let now = Double(i * 15)
            engine.noteUserOrAgentActivity(now: now - 1)
            engine.advance(now: now, displayMode: mode)
            let activity = try #require(engine.currentActivity)
            let kind = try #require(engine.recentActivityKinds.last)
            // Independently map the rendered state back to its cooldown category.
            let observedKind: IdleActivityKind?
            if activity.isHorizontalMove { observedKind = .strolling }
            else if activity == .tailGrooming { observedKind = .tailGrooming }
            else if activity == .sneakSnack { observedKind = .sneakSnack }
            else { observedKind = IdleActivityKind(rawValue: activity.animation.rawValue) }
            #expect(kind == observedKind)
            if history.last == kind { repeats += 1 }
            history = Array((history + [kind]).suffix(2))
            #expect(engine.recentActivityKinds == history)

            seen.insert(activity.animation)
            let duration: Double? = switch activity {
            case .peeking: 6.5
            case .drinking: 8
            case .listening: 7
            case .sitting: mode == .dockToOrca ? 9 : 8.5
            case .tailGrooming: 8
            case .sneakSnack: 7
            case .strolling: 3.2
            default: nil
            }
            #expect(engine.nextDeadline(now: now) == duration.map { now + $0 })
        }
        #expect(repeats < 26)
        #expect(seen.count == 9)
    }

    @Test("Sleep thresholds are calculated at scheduling time, including across phase changes")
    func sleepThresholdsAndOneShots() {
        let engine = IdleCompanionEngine(activityGapRange: 200...200)
        let cases: [(Double, TimeOfDayPhase, TimeInterval)] = [
            (6, .morning, 90), (8, .morning, 135), (10, .daytime, 180),
            (14, .daytime, 180), (18, .evening, 180), (20, .evening, 135),
            (22, .lateNight, 90), (2, .lateNight, 90)
        ]
        for (hour, phase, threshold) in cases {
            let context = IdleScheduleContext(localHourOfDay: hour)
            #expect(context.phase == phase && engine.effectiveSleepAfterIdle(for: context) == threshold)
            var scheduled = engine
            scheduled.advance(now: 0, displayMode: .alwaysOnDesktop)
            #expect(scheduled.nextDeadline(now: 1, context: context) == threshold)
            #expect(scheduled.advance(now: threshold - 0.1, displayMode: .alwaysOnDesktop, context: context) == nil)
            #expect(scheduled.advance(now: threshold, displayMode: .alwaysOnDesktop, context: context) == .sleeping)
            #expect(scheduled.nextDeadline(now: threshold, context: context) == nil)
        }
        let night = IdleScheduleContext(localHourOfDay: 0)
        var active = IdleCompanionEngine(activityGapRange: 85...85, seed: 3)
        active.advance(now: 0, displayMode: .alwaysOnDesktop)
        #expect(active.advance(now: 85, displayMode: .alwaysOnDesktop) == .peeking)
        #expect(active.nextDeadline(now: 85) == 91.5)
        #expect(active.nextDeadline(now: 85, context: night) == 90)
        #expect(active.advance(now: 90, displayMode: .alwaysOnDesktop, context: night) == .sleeping)

        var stretch = engine
        stretch.noteBaseStateChanged(from: .idle, to: .running, now: 0)
        stretch.noteBaseStateChanged(from: .running, to: .idle, now: 10)
        #expect(stretch.advance(now: 100, displayMode: .alwaysOnDesktop, context: night) == .stretching)
        #expect(stretch.nextDeadline(now: 100, context: night) == nil)
        stretch.noteOneShotActivityFinished(now: 100, context: night)
        #expect(stretch.currentActivity == .sleeping && stretch.nextDeadline(now: 100) == nil)
    }

    @Test("Local hours normalize safely and use the injected calendar's time zone")
    func localScheduleContext() throws {
        #expect(IdleScheduleContext(localHourOfDay: -1.5).localHourOfDay == 22.5)
        #expect(IdleScheduleContext(localHourOfDay: 49).localHourOfDay == 1)
        for hour in [Double.nan, .infinity, -.infinity] {
            #expect(IdleScheduleContext(localHourOfDay: hour) == .defaultDaytime)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 8 * 3600))
        let hour = IdleScheduleContext.current(date: Date(timeIntervalSince1970: 1800), calendar: calendar)
        #expect(hour.localHourOfDay == 8.5 && hour.phase == .morning)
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

extension IdleCompanionEngineTests {
    @Test func lowBatteryDaytimeRestAndAudioWeightsUseDeviceContext() throws {
        let day = IdleScheduleContext.defaultDaytime
        let low = IdleScheduleContext(localHourOfDay: 14, isLowPower: true)
        var engine = IdleCompanionEngine(seed: 42)
        var copy = engine
        engine.noteUserOrAgentActivity(now: 0, context: day)
        copy.noteUserOrAgentActivity(now: 0, context: low)
        #expect(try copy.nextDeadline(now: 0, context: low) == #require(engine.nextDeadline(now: 0)) * 1.25)
        var fixed = IdleCompanionEngine(activityGapRange: 20...20)
        fixed.noteUserOrAgentActivity(now: 0, context: low)
        #expect(fixed.nextDeadline(now: 0, context: low) == 25)
        #expect(engine.effectiveSleepAfterIdle(for: low) == 90)
        #expect(copy.advance(now: 90, displayMode: .alwaysOnDesktop, context: low) == .sleeping)
        let original = engine.candidateWeights(for: .alwaysOnDesktop, context: day)
        let weights = engine.candidateWeights(for: .alwaysOnDesktop, context: low)
        for kind in [IdleActivityKind.sitting, .drinking] {
            #expect(try #require(weights[kind]) > #require(original[kind]))
        }
        for kind in [IdleActivityKind.peeking, .strolling] {
            #expect(try #require(weights[kind]) < #require(original[kind]))
        }

        var tracker = AudioActivityTracker()
        tracker.update(isRunningSomewhere: true, now: 0)
        let short = IdleScheduleContext(localHourOfDay: 14, isSustainedAudioActive: tracker.isSustainedActive(now: 9.99))
        let sustained = IdleScheduleContext(localHourOfDay: 14, isSustainedAudioActive: tracker.isSustainedActive(now: 10))
        #expect(engine.candidateWeights(for: .alwaysOnDesktop, context: short) == original)
        #expect(engine.candidateWeights(for: .alwaysOnDesktop, context: sustained)[.listening] == 6.4)
        var cooldown = Set<Int>()
        for i in 0..<128 {
            let now = Double(i) * 100
            engine.noteUserOrAgentActivity(now: now, context: sustained)
            let deadline = try #require(engine.nextDeadline(now: now, context: sustained))
            engine.advance(now: deadline, displayMode: .alwaysOnDesktop, context: sustained)
            let history = engine.recentActivityKinds
            var expected = 6.4
            if history.count == 2 && history.first == .listening { expected *= 0.35; cooldown.insert(2) }
            if history.last == .listening { expected *= 0.10; cooldown.insert(1) }
            #expect(engine.candidateWeights(for: .alwaysOnDesktop, context: sustained)[.listening] == expected)
        }
        #expect(cooldown == [1, 2])
    }

    @Test func frontmostOrcaCancelsActiveDesktopStrollAndRestoresCandidatesAfterFocusLeaves() throws {
        var engine = IdleCompanionEngine(activityGapRange: 1...1)
        let foreground = IdleScheduleContext(localHourOfDay: 14, isOrcaFrontmost: true)
        for i in 0..<64 {
            let start = Double(i) * 20
            engine.noteUserOrAgentActivity(now: start)
            engine.advance(now: start + 1, displayMode: .alwaysOnDesktop)
            if case .strolling = engine.currentActivity {
                #expect(engine.advance(now: start + 1.01, displayMode: .alwaysOnDesktop, context: foreground) == nil)
                #expect(engine.nextDeadline(now: start + 1.01) == (start + 1.01) + 1)
                #expect(engine.candidateWeights(for: .alwaysOnDesktop, context: foreground)[.strolling] == nil)
                #expect(engine.candidateWeights(for: .alwaysOnDesktop)[.strolling] != nil)
                return
            }
        }
        Issue.record("The seeded sequence should include a desktop stroll")
    }
}
