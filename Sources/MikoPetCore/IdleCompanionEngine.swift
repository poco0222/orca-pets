import CoreGraphics
import Foundation

/// SplitMix64. The high 53 bits give a reproducible Double in [0, 1).
struct SeededGenerator: Equatable, Sendable {
    var state: UInt64

    mutating func unitInterval() -> Double {
        state &+= 0x9E3779B97F4A7C15
        var bits = state
        bits = (bits ^ (bits >> 30)) &* 0xBF58476D1CE4E5B9
        bits = (bits ^ (bits >> 27)) &* 0x94D049BB133111EB
        return Double((bits ^ (bits >> 31)) >> 11) * 0x1p-53
    }
}

public enum TimeOfDayPhase: String, CaseIterable, Equatable, Sendable {
    case morning, daytime, evening, lateNight
}

public struct IdleScheduleContext: Equatable, Sendable {
    public static let defaultDaytime = Self(localHourOfDay: 14)
    public let localHourOfDay: Double

    public let isLowPower: Bool
    public let isSustainedAudioActive: Bool
    public let isOrcaFrontmost: Bool

    public init(localHourOfDay: Double, isLowPower: Bool = false,
                isSustainedAudioActive: Bool = false, isOrcaFrontmost: Bool = false) {
        self.isLowPower = isLowPower
        self.isSustainedAudioActive = isSustainedAudioActive
        self.isOrcaFrontmost = isOrcaFrontmost
        let hour = localHourOfDay.isFinite ? localHourOfDay.truncatingRemainder(dividingBy: 24) : 14
        self.localHourOfDay = hour < 0 ? (hour + 24).truncatingRemainder(dividingBy: 24) : hour
    }

    public init(date: Date, calendar: Calendar = .current, isLowPower: Bool = false,
                isSustainedAudioActive: Bool = false, isOrcaFrontmost: Bool = false) {
        let time = calendar.dateComponents([.hour, .minute, .second], from: date)
        self.init(localHourOfDay: Double(time.hour ?? 14) + Double(time.minute ?? 0) / 60 + Double(time.second ?? 0) / 3600,
                  isLowPower: isLowPower, isSustainedAudioActive: isSustainedAudioActive, isOrcaFrontmost: isOrcaFrontmost)
    }

    public static func current(date: Date = Date(), calendar: Calendar = .current, isLowPower: Bool = false,
                               isSustainedAudioActive: Bool = false, isOrcaFrontmost: Bool = false) -> Self {
        Self(date: date, calendar: calendar, isLowPower: isLowPower,
             isSustainedAudioActive: isSustainedAudioActive, isOrcaFrontmost: isOrcaFrontmost)
    }

    public var phase: TimeOfDayPhase {
        switch localHourOfDay {
        case 6..<10: .morning
        case 10..<18: .daytime
        case 18..<22: .evening
        default: .lateNight
        }
    }

    public var restFactor: Double { max(nightFactor, isLowPower ? 1 : 0) }

    private var nightFactor: Double {
        switch phase {
        case .morning: (10 - localHourOfDay) / 4
        case .daytime: 0
        case .evening: (localHourOfDay - 18) / 4
        case .lateNight: 1
        }
    }
}

public enum IdleActivityKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case peeking, drinking, strolling, listening, sitting, stretching, tailGrooming, sneakSnack
}

/// The app supplies local time for the schedule and monotonic seconds for elapsed activity.
public struct IdleCompanionEngine: Equatable, Sendable {
    public static let defaultSleepAfterIdle: TimeInterval = 180.0
    public static let defaultPostWorkStretchThreshold: TimeInterval = 10.0
    public static let defaultStrollSpeedPointsPerSecond: Double = 26.0
    public static let defaultTiptoeSpeedPointsPerSecond = 16.0
    public static let defaultActivityGapRange: ClosedRange<TimeInterval> = 16...40
    public static let defaultLateNightGapMultiplier = 1.25

    public let sleepAfterIdle: TimeInterval
    public let lateNightSleepAfterIdle: TimeInterval
    public let postWorkStretchThreshold: TimeInterval
    public let strollSpeedPointsPerSecond: Double
    public let tiptoeSpeedPointsPerSecond: Double
    private let activityGapRange: ClosedRange<TimeInterval>
    private let lateNightGapMultiplier: Double
    private var generator: SeededGenerator

    public private(set) var currentActivity: PetIdleActivity?
    public private(set) var recentActivityKinds: [IdleActivityKind] = []
    private var lastActiveTime: TimeInterval?
    private var nextActivityTime: TimeInterval?
    private var activityEndTime: TimeInterval?
    private var workStartTime: TimeInterval?

    public init(
        sleepAfterIdle: TimeInterval = defaultSleepAfterIdle,
        lateNightSleepAfterIdle: TimeInterval? = nil,
        postWorkStretchThreshold: TimeInterval = defaultPostWorkStretchThreshold,
        strollSpeedPointsPerSecond: Double = defaultStrollSpeedPointsPerSecond,
        tiptoeSpeedPointsPerSecond: Double = defaultTiptoeSpeedPointsPerSecond,
        activityGapRange: ClosedRange<TimeInterval> = defaultActivityGapRange,
        lateNightGapMultiplier: Double = defaultLateNightGapMultiplier,
        seed: UInt64 = 0
    ) {
        let nightSleep = lateNightSleepAfterIdle ?? sleepAfterIdle * 0.5
        precondition(sleepAfterIdle > 0 && nightSleep > 0 && postWorkStretchThreshold > 0 && strollSpeedPointsPerSecond > 0)
        precondition(activityGapRange.lowerBound > 0 && activityGapRange.upperBound.isFinite && lateNightGapMultiplier >= 1)
        self.sleepAfterIdle = sleepAfterIdle
        self.lateNightSleepAfterIdle = nightSleep
        self.postWorkStretchThreshold = postWorkStretchThreshold
        self.strollSpeedPointsPerSecond = strollSpeedPointsPerSecond
        precondition(tiptoeSpeedPointsPerSecond > 0)
        self.tiptoeSpeedPointsPerSecond = tiptoeSpeedPointsPerSecond
        self.activityGapRange = activityGapRange
        self.lateNightGapMultiplier = lateNightGapMultiplier
        self.generator = SeededGenerator(state: seed)
    }

    public func effectiveSleepAfterIdle(for context: IdleScheduleContext = .defaultDaytime) -> TimeInterval {
        sleepAfterIdle + (lateNightSleepAfterIdle - sleepAfterIdle) * context.restFactor
    }

    public mutating func noteUserOrAgentActivity(now: TimeInterval, context: IdleScheduleContext = .defaultDaytime) {
        lastActiveTime = now
        currentActivity = nil
        activityEndTime = nil
        nextActivityTime = now + consumeGap(context)
    }

    @discardableResult
    public mutating func noteBaseStateChanged(
        from oldState: PetStateName, to newState: PetStateName,
        now: TimeInterval, context: IdleScheduleContext = .defaultDaytime
    ) -> PetIdleActivity? {
        if newState.isSeatedWork {
            if workStartTime == nil { workStartTime = now }
            noteUserOrAgentActivity(now: now, context: context)
            return nil
        }

        let workedDuration = workStartTime.map { max(0, now - $0) } ?? 0
        workStartTime = nil
        if oldState.isSeatedWork && newState == .idle && workedDuration >= postWorkStretchThreshold {
            lastActiveTime = now
            startActivity(.stretching, displayMode: .alwaysOnDesktop, now: now)
        } else if oldState != .idle || newState != .idle || lastActiveTime == nil {
            noteUserOrAgentActivity(now: now, context: context)
        }
        return currentActivity
    }

    public mutating func noteOneShotActivityFinished(now: TimeInterval, context: IdleScheduleContext = .defaultDaytime) {
        guard currentActivity?.isOneShot == true else { return }
        if let lastActiveTime, now - lastActiveTime >= effectiveSleepAfterIdle(for: context) {
            currentActivity = .sleeping
        } else {
            currentActivity = nil
            nextActivityTime = now + consumeGap(context)
        }
    }

    public mutating func setStrollDirection(_ direction: PetIdleActivity.StrollDirection, context _: IdleScheduleContext = .defaultDaytime) {
        guard let activity = currentActivity, activity.isHorizontalMove else { return }
        currentActivity = activity.animation.isTiptoe ? .tiptoeing(direction: direction) : .strolling(direction: direction)
    }

    @discardableResult
    public mutating func handleHorizontalEdgeReached(nextDirection: PetIdleActivity.StrollDirection, now: TimeInterval,
                                                     displayMode: DisplayMode) -> PetIdleActivity? {
        guard currentActivity?.isHorizontalMove == true else { return currentActivity }
        if displayMode == .alwaysOnDesktop && generator.unitInterval() < 0.65 {
            setStrollDirection(nextDirection)
        } else {
            currentActivity = .sitting
            nextActivityTime = nil
            activityEndTime = now + (displayMode == .dockToOrca ? 9 : 8.5)
        }
        return currentActivity
    }

    public mutating func startEdgePeek(side: ScreenEdgeSide, now: TimeInterval, duration: TimeInterval = 10) {
        startAtEdge(.edgePeeking(side: side), now: now, duration: duration)
    }

    public mutating func startDegradedEdgeSitting(now: TimeInterval, duration: TimeInterval = 8.5) {
        startAtEdge(.sitting, now: now, duration: duration)
    }

    private mutating func startAtEdge(_ activity: PetIdleActivity, now: TimeInterval, duration: TimeInterval) {
        currentActivity = activity
        lastActiveTime = now
        nextActivityTime = nil
        activityEndTime = now + duration
    }

    public mutating func triggerSneakSnackHide(now: TimeInterval, context: IdleScheduleContext) -> Bool {
        guard currentActivity == .sneakSnack else { return false }
        noteUserOrAgentActivity(now: now, context: context)
        return true
    }

    @discardableResult
    public mutating func advance(
        now: TimeInterval, displayMode: DisplayMode, context: IdleScheduleContext = .defaultDaytime
    ) -> PetIdleActivity? {
        guard let lastActiveTime else {
            noteUserOrAgentActivity(now: now, context: context)
            return nil
        }
        if currentActivity == .sleeping || currentActivity?.isOneShot == true { return currentActivity }
        if currentActivity?.isHorizontalMove == true, displayMode == .dockToOrca || context.isOrcaFrontmost {
            currentActivity = nil
            activityEndTime = nil
            nextActivityTime = now + consumeGap(context)
            return nil
        }
        if now - lastActiveTime >= effectiveSleepAfterIdle(for: context) {
            currentActivity = .sleeping
            activityEndTime = nil
            nextActivityTime = nil
        } else if let end = activityEndTime {
            if now >= end {
                currentActivity = nil
                activityEndTime = nil
                nextActivityTime = now + consumeGap(context)
            }
        } else if let start = nextActivityTime, now >= start {
            let kind = pickActivity(for: displayMode, context: context)
            startActivity(kind, displayMode: displayMode, now: now, context: context)
        }
        return currentActivity
    }

    public func nextDeadline(now: TimeInterval, context: IdleScheduleContext = .defaultDaytime) -> TimeInterval? {
        guard let lastActiveTime, currentActivity != .sleeping, currentActivity?.isOneShot != true else { return nil }
        let sleepAt = lastActiveTime + effectiveSleepAfterIdle(for: context)
        return max(now, min(activityEndTime ?? nextActivityTime ?? sleepAt, sleepAt))
    }

    public mutating func reset(context _: IdleScheduleContext = .defaultDaytime) {
        currentActivity = nil
        lastActiveTime = nil
        nextActivityTime = nil
        activityEndTime = nil
        workStartTime = nil
    }

    public static func strollBounds(width: CGFloat, screen: CGRect, inset: CGFloat = 16) -> ClosedRange<CGFloat> {
        let left = screen.minX + inset
        return left...max(left, screen.maxX - width - inset)
    }

    public static func stepStrollOrigin(
        currentOrigin: CGPoint,
        size: CGSize,
        direction: PetIdleActivity.StrollDirection,
        deltaSeconds: TimeInterval,
        speedPointsPerSecond: Double = defaultStrollSpeedPointsPerSecond,
        screenVisibleFrame: CGRect,
        edgeInset: CGFloat = 16
    ) -> (origin: CGPoint, direction: PetIdleActivity.StrollDirection) {
        let bounds = strollBounds(width: size.width, screen: screenVisibleFrame, inset: edgeInset)
        let minX = bounds.lowerBound
        let maxX = bounds.upperBound
        let step = CGFloat(max(0, deltaSeconds) * speedPointsPerSecond)
        let rawX = direction == .right ? (currentOrigin.x + step) : (currentOrigin.x - step)

        var nextDirection = direction
        let clampedX: CGFloat
        if rawX >= maxX {
            clampedX = maxX
            nextDirection = .left
        } else if rawX <= minX {
            clampedX = minX
            nextDirection = .right
        } else {
            clampedX = rawX
        }
        return (CGPoint(x: clampedX, y: currentOrigin.y), nextDirection)
    }

    private mutating func consumeGap(_ context: IdleScheduleContext) -> TimeInterval {
        let minimum = activityGapRange.lowerBound
        let span = activityGapRange.upperBound - minimum
        let multiplier = 1 + (lateNightGapMultiplier - 1) * context.restFactor
        guard span > 0 else { return context.isLowPower ? minimum * multiplier : minimum }
        let sample = (generator.unitInterval() + generator.unitInterval()) * 0.5
        return (minimum + span * sample) * multiplier
    }

    public func candidateWeights(
        for displayMode: DisplayMode, context: IdleScheduleContext = .defaultDaytime
    ) -> [IdleActivityKind: Double] {
        var weights: [IdleActivityKind: Double]
        switch context.phase {
        case .morning:
            weights = [.peeking: 4, .drinking: 5, .strolling: 2, .listening: 2, .sitting: 1, .stretching: 5, .tailGrooming: 2, .sneakSnack: 2]
        case .daytime:
            weights = [.peeking: 5, .drinking: 2, .strolling: 5, .listening: 4, .sitting: 2, .stretching: 1, .tailGrooming: 3, .sneakSnack: 3]
        case .evening:
            weights = [.peeking: 2, .drinking: 5, .strolling: 1, .listening: 4, .sitting: 5, .stretching: 2, .tailGrooming: 4, .sneakSnack: 3]
        case .lateNight:
            weights = [.peeking: 1, .drinking: 5, .strolling: 1, .listening: 2, .sitting: 7, .stretching: 1, .tailGrooming: 3, .sneakSnack: 1]
        }
        if context.isLowPower {
            weights[.sitting]? *= 1.8
            weights[.drinking]? *= 1.4
            weights[.strolling]? *= 0.4
            weights[.tailGrooming]? *= 1.1
            weights[.sneakSnack]? *= 0.5
            weights[.peeking]? *= 0.6
        }
        if context.isSustainedAudioActive { weights[.listening]? *= 1.6 }
        if recentActivityKinds.count == 2 { weights[recentActivityKinds[0]]? *= 0.35 }
        if let last = recentActivityKinds.last { weights[last]? *= 0.10 }
        if displayMode == .dockToOrca || context.isOrcaFrontmost { weights[.strolling] = nil }
        return weights
    }

    private mutating func pickActivity(for displayMode: DisplayMode, context: IdleScheduleContext) -> IdleActivityKind {
        let weights = candidateWeights(for: displayMode, context: context)
        // Dictionary iteration order varies between launches. Sum and draw in the same fixed order.
        let kinds = IdleActivityKind.allCases
        let total = kinds.reduce(0) { $0 + (weights[$1] ?? 0) }
        let target = generator.unitInterval() * total
        var cumulative = 0.0
        for kind in kinds {
            cumulative += weights[kind] ?? 0
            if target < cumulative { return kind }
        }
        return .stretching
    }

    private mutating func startActivity(_ kind: IdleActivityKind, displayMode: DisplayMode, now: TimeInterval, context: IdleScheduleContext = .defaultDaytime) {
        if recentActivityKinds.count == 2 { recentActivityKinds.removeFirst() }
        recentActivityKinds.append(kind)
        nextActivityTime = nil
        let duration: TimeInterval?
        switch kind {
        case .peeking: (currentActivity, duration) = (.peeking, 6.5)
        case .drinking: (currentActivity, duration) = (.drinking, 8)
        case .listening: (currentActivity, duration) = (.listening, 7)
        case .sitting: (currentActivity, duration) = (.sitting, displayMode == .dockToOrca ? 9 : 8.5)
        case .tailGrooming: (currentActivity, duration) = (.tailGrooming, 8)
        case .sneakSnack: (currentActivity, duration) = (.sneakSnack, 7)
        case .stretching: (currentActivity, duration) = (.stretching, nil)
        case .strolling:
            let direction: PetIdleActivity.StrollDirection = generator.unitInterval() < 0.5 ? .left : .right
            (currentActivity, duration) = context.phase == .lateNight || context.isLowPower
                ? (.tiptoeing(direction: direction), 4.2) : (.strolling(direction: direction), 3.2)
        }
        activityEndTime = duration.map { now + $0 }
    }
}
