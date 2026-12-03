import CoreGraphics
import Foundation

/// Pure deterministic scheduler for Miko's autonomous idle desktop-pet behaviors:
/// occasional cozy micro-activities (peeking, drinking, listening, sitting, stretching, gentle desktop stroll),
/// post-work stretch after sustained Orca coding, and sleeping after extended quiet idle.
public struct IdleCompanionEngine: Equatable, Sendable {
    public static let defaultSleepAfterIdle: TimeInterval = 180.0
    public static let defaultPostWorkStretchThreshold: TimeInterval = 10.0
    public static let defaultStrollSpeedPointsPerSecond: Double = 26.0
    public static let defaultActivityGaps: [TimeInterval] = [24.0, 30.0, 26.0, 34.0]

    public let sleepAfterIdle: TimeInterval
    public let postWorkStretchThreshold: TimeInterval
    public let strollSpeedPointsPerSecond: Double
    private let activityGaps: [TimeInterval]

    public private(set) var currentActivity: PetIdleActivity?
    private var lastActiveTime: TimeInterval?
    private var nextActivityTime: TimeInterval?
    private var activityEndTime: TimeInterval?
    private var workStartTime: TimeInterval?
    private var sequenceIndex: Int = 0
    private var gapIndex: Int = 0

    public init(
        sleepAfterIdle: TimeInterval = defaultSleepAfterIdle,
        postWorkStretchThreshold: TimeInterval = defaultPostWorkStretchThreshold,
        strollSpeedPointsPerSecond: Double = defaultStrollSpeedPointsPerSecond,
        activityGaps: [TimeInterval] = defaultActivityGaps
    ) {
        precondition(sleepAfterIdle > 0 && postWorkStretchThreshold > 0 && strollSpeedPointsPerSecond > 0)
        precondition(!activityGaps.isEmpty && activityGaps.allSatisfy { $0 > 0 })
        self.sleepAfterIdle = sleepAfterIdle
        self.postWorkStretchThreshold = postWorkStretchThreshold
        self.strollSpeedPointsPerSecond = strollSpeedPointsPerSecond
        self.activityGaps = activityGaps
    }

    public mutating func noteUserOrAgentActivity(now: TimeInterval) {
        lastActiveTime = now
        currentActivity = nil
        activityEndTime = nil
        nextActivityTime = now + consumeGap()
    }

    @discardableResult
    public mutating func noteBaseStateChanged(
        from oldState: PetStateName,
        to newState: PetStateName,
        now: TimeInterval
    ) -> PetIdleActivity? {
        if newState == .running {
            if workStartTime == nil {
                workStartTime = now
            }
            noteUserOrAgentActivity(now: now)
            return nil
        }

        if oldState == .running, newState == .idle {
            let workedDuration = workStartTime.map { max(0, now - $0) } ?? 0
            workStartTime = nil
            if workedDuration >= postWorkStretchThreshold {
                lastActiveTime = now
                currentActivity = .stretching
                activityEndTime = nil
                nextActivityTime = nil
                return .stretching
            }
            noteUserOrAgentActivity(now: now)
            return nil
        }

        workStartTime = nil
        if newState != .idle {
            noteUserOrAgentActivity(now: now)
            return nil
        }

        if lastActiveTime == nil {
            lastActiveTime = now
        }
        if currentActivity == nil && nextActivityTime == nil {
            nextActivityTime = now + consumeGap()
        }
        return currentActivity
    }

    public mutating func noteOneShotActivityFinished(now: TimeInterval) {
        guard let currentActivity, currentActivity.isOneShot else { return }
        self.currentActivity = nil
        self.activityEndTime = nil
        if let lastActiveTime, now - lastActiveTime >= sleepAfterIdle {
            self.currentActivity = .sleeping
            self.nextActivityTime = nil
        } else {
            self.nextActivityTime = now + consumeGap()
        }
    }

    public mutating func setStrollDirection(_ direction: PetIdleActivity.StrollDirection) {
        guard case .strolling = currentActivity else { return }
        currentActivity = .strolling(direction: direction)
    }

    @discardableResult
    public mutating func advance(now: TimeInterval, displayMode: DisplayMode) -> PetIdleActivity? {
        if lastActiveTime == nil {
            lastActiveTime = now
            nextActivityTime = now + consumeGap()
        }
        let anchorTime = lastActiveTime ?? now

        // Never keep desktop stroll active if user switched to Dock to Orca.
        if displayMode == .dockToOrca, case .strolling = currentActivity {
            currentActivity = nil
            activityEndTime = nil
            nextActivityTime = now + consumeGap()
        }

        if currentActivity == .sleeping {
            return .sleeping
        }

        if let active = currentActivity, active.isOneShot {
            return active
        }

        if let end = activityEndTime {
            if now >= end {
                currentActivity = nil
                activityEndTime = nil
                if now - anchorTime >= sleepAfterIdle {
                    currentActivity = .sleeping
                    nextActivityTime = nil
                    return .sleeping
                }
                nextActivityTime = now + consumeGap()
            } else {
                return currentActivity
            }
        }

        if now - anchorTime >= sleepAfterIdle {
            currentActivity = .sleeping
            activityEndTime = nil
            nextActivityTime = nil
            return .sleeping
        }

        if let start = nextActivityTime, now >= start {
            let (picked, duration) = nextPlannedActivity(for: displayMode)
            currentActivity = picked
            nextActivityTime = nil
            if let duration {
                let cappedEnd = min(now + duration, anchorTime + sleepAfterIdle)
                activityEndTime = max(now + 0.5, cappedEnd)
            } else {
                activityEndTime = nil
            }
        }

        return currentActivity
    }

    public func nextDeadline(now: TimeInterval) -> TimeInterval? {
        guard let lastActiveTime else { return nil }
        if currentActivity == .sleeping {
            return nil
        }
        if let currentActivity, currentActivity.isOneShot {
            return nil
        }
        if let end = activityEndTime {
            return max(now, end)
        }
        let sleepAt = lastActiveTime + sleepAfterIdle
        if let next = nextActivityTime {
            return max(now, min(next, sleepAt))
        }
        return max(now, sleepAt)
    }

    public mutating func reset() {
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

    private mutating func consumeGap() -> TimeInterval {
        let value = activityGaps[gapIndex % activityGaps.count]
        gapIndex += 1
        return value
    }

    private mutating func nextPlannedActivity(
        for displayMode: DisplayMode
    ) -> (activity: PetIdleActivity, duration: TimeInterval?) {
        let playlist: [(PetIdleActivity, TimeInterval?)]
        switch displayMode {
        case .alwaysOnDesktop:
            playlist = [
                (.peeking, 6.5),
                (.drinking, 8.0),
                (.strolling(direction: .right), 3.2),
                (.listening, 7.0),
                (.sitting, 8.5),
                (.stretching, nil),
                (.strolling(direction: .left), 3.2),
            ]
        case .dockToOrca:
            playlist = [
                (.sitting, 9.0),
                (.peeking, 6.5),
                (.drinking, 8.0),
                (.listening, 7.0),
                (.stretching, nil),
            ]
        }
        let item = playlist[sequenceIndex % playlist.count]
        sequenceIndex += 1
        return item
    }
}
