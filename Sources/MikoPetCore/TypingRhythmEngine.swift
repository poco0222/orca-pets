import Foundation

public struct TypingRhythmEngine: Equatable, Sendable {
    public static let defaultMinStepInterval = 0.08
    public static let defaultIdlePoseDelay = 0.35
    public static let defaultHoldDuration = 1.8
    public static let defaultBurstWindow = 0.8
    public static let defaultBurstThreshold = 5

    private let minStepInterval: TimeInterval
    private let idlePoseDelay: TimeInterval
    private let holdDuration: TimeInterval
    private let burstWindow: TimeInterval
    private let burstThreshold: Int

    private var lastTapTime: TimeInterval?
    private var lastStepTime: TimeInterval?
    private var acceptedStepTimes: [TimeInterval] = []
    public enum Activity: Equatable, Sendable { case active, burst, resting }
    public private(set) var activity: Activity?
    public var isActive: Bool { activity != nil }

    public init(
        minStepInterval: TimeInterval = Self.defaultMinStepInterval,
        idlePoseDelay: TimeInterval = Self.defaultIdlePoseDelay,
        holdDuration: TimeInterval = Self.defaultHoldDuration,
        burstWindow: TimeInterval = Self.defaultBurstWindow,
        burstThreshold: Int = Self.defaultBurstThreshold
    ) {
        precondition(minStepInterval >= 0 && idlePoseDelay > 0 && holdDuration > idlePoseDelay)
        precondition(burstWindow >= 0 && burstThreshold > 0)
        self.minStepInterval = minStepInterval
        self.idlePoseDelay = idlePoseDelay
        self.holdDuration = holdDuration
        self.burstWindow = burstWindow
        self.burstThreshold = burstThreshold
    }

    @discardableResult
    public mutating func registerTap(now: TimeInterval) -> Activity {
        advance(now: now)
        let startsStroke = !isActive || activity == .resting
        lastTapTime = now
        if !startsStroke, let lastStepTime, now < lastStepTime + minStepInterval, let activity {
            return activity
        }

        lastStepTime = now
        acceptedStepTimes.removeAll { $0 < now - burstWindow }
        if acceptedStepTimes.count == burstThreshold { acceptedStepTimes.removeFirst() }
        acceptedStepTimes.append(now)
        let burst = !startsStroke && activity != .burst && acceptedStepTimes.count == burstThreshold
        if burst { acceptedStepTimes.removeAll(keepingCapacity: true) }
        let result: Activity = burst ? .burst : .active
        activity = result
        return result
    }

    @discardableResult
    public mutating func advance(now: TimeInterval) -> Activity? {
        guard let lastTapTime else { return nil }
        if now >= lastTapTime + holdDuration {
            reset()
        } else if now >= lastTapTime + idlePoseDelay {
            activity = .resting
        }
        return activity
    }

    public func nextDeadline(now: TimeInterval) -> TimeInterval? {
        guard let lastTapTime else { return nil }
        let end = lastTapTime + holdDuration
        if now >= end { return now }
        return activity == .resting ? end : lastTapTime + idlePoseDelay
    }

    public mutating func reset() {
        lastTapTime = nil
        lastStepTime = nil
        acceptedStepTimes.removeAll(keepingCapacity: true)
        activity = nil
    }
}
