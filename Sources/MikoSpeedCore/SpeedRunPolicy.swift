public struct SpeedMonitorContext: Equatable, Sendable {
    public var isEnabled: Bool
    public var isScreenLocked: Bool
    public var isSystemAsleep: Bool

    public init(isEnabled: Bool, isScreenLocked: Bool, isSystemAsleep: Bool) {
        self.isEnabled = isEnabled
        self.isScreenLocked = isScreenLocked
        self.isSystemAsleep = isSystemAsleep
    }
}

public enum SpeedRunPolicy {
    public static let activeRefreshIntervalMs: Int64 = 500

    public static func shouldRun(for context: SpeedMonitorContext) -> Bool {
        context.isEnabled && !context.isScreenLocked && !context.isSystemAsleep
    }

    public static func nextRefreshDelayMs(for snapshot: SpeedSnapshot, nowMs: Int64) -> Int64? {
        if snapshot.generatingCount > 0 || snapshot.liveOutputRate > 0 {
            return activeRefreshIntervalMs
        }
        guard snapshot.holdRemainingMs > 0 else { return nil }
        let (elapsed, overflow) = nowMs.subtractingReportingOverflow(snapshot.timestampMs)
        let remaining = overflow && nowMs > snapshot.timestampMs ? 0 : snapshot.holdRemainingMs - max(0, elapsed)
        return remaining > 0 ? max(50, remaining) : nil
    }
}
