import Foundation

public struct PowerSourceSnapshot: Equatable, Sendable {
    public let hasBattery: Bool
    public let isOnACPower: Bool?
    public let batteryPercent: Int?
    public static let neutral = Self(hasBattery: false, isOnACPower: nil, batteryPercent: nil)

    public init(hasBattery: Bool, isOnACPower: Bool?, batteryPercent: Int?) {
        self.hasBattery = hasBattery
        self.isOnACPower = isOnACPower
        self.batteryPercent = batteryPercent
    }

    public var isLowBattery: Bool {
        guard hasBattery, isOnACPower == false, let batteryPercent else { return false }
        return batteryPercent < 20
    }
}

public struct PowerSignalTracker: Equatable, Sendable {
    public private(set) var current: PowerSourceSnapshot = .neutral

    public init() {}

    @discardableResult
    public mutating func update(_ next: PowerSourceSnapshot) -> Bool {
        defer { current = next }
        return current.isLowBattery && next.hasBattery && next.isOnACPower == true
    }
}

public struct AudioActivityTracker: Equatable, Sendable {
    public static let defaultSustainedThreshold: TimeInterval = 10
    private let sustainedThreshold: TimeInterval
    public private(set) var isEnabled: Bool
    public private(set) var isRunningSomewhere = false
    public private(set) var activeSince: TimeInterval?

    public init(isEnabled: Bool = true, sustainedThreshold: TimeInterval = defaultSustainedThreshold) {
        self.isEnabled = isEnabled
        self.sustainedThreshold = sustainedThreshold
    }

    public mutating func setEnabled(_ enabled: Bool) {
        isEnabled = enabled
        if !enabled { reset() }
    }

    public mutating func update(isRunningSomewhere running: Bool, now: TimeInterval) {
        guard isEnabled, running != isRunningSomewhere else { return }
        isRunningSomewhere = running
        activeSince = running ? now : nil
    }

    public func isSustainedActive(now: TimeInterval) -> Bool {
        guard isEnabled, isRunningSomewhere, let activeSince else { return false }
        return now - activeSince >= sustainedThreshold
    }

    public mutating func reset() {
        activeSince = nil
        isRunningSomewhere = false
    }
}

public enum PresenceGreeting: Equatable, Sendable {
    case none, dailyGreeting, reunion
}

public enum PresenceGreetingEvaluator: Equatable, Sendable {
    public static let defaultReunionInterval: TimeInterval = 48 * 3600

    public static func evaluate(
        lastVisibleTimestamp: TimeInterval?, lastVisibleDayKey: String? = nil, now: Date,
        calendar: Calendar = .current, reunionInterval: TimeInterval = defaultReunionInterval
    ) -> PresenceGreeting {
        guard let lastVisibleTimestamp else {
            return lastVisibleDayKey == localDayKey(for: now, calendar: calendar) ? .none : .dailyGreeting
        }
        let last = Date(timeIntervalSince1970: lastVisibleTimestamp)
        guard now >= last else { return .none }
        if now.timeIntervalSince(last) >= reunionInterval { return .reunion }
        return calendar.isDate(last, inSameDayAs: now) ? .none : .dailyGreeting
    }

    public static func localDayKey(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
