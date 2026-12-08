import CoreGraphics
import Foundation

public enum BreakReminderHiddenBehavior: String, CaseIterable, Codable, Equatable, Sendable {
    case peekMiko
    case cardOnly
    case menuBarOnly
}

public struct BreakReminderConfig: Codable, Equatable, Sendable {
    public static let minIntervalMinutes = 15
    public static let maxIntervalMinutes = 180
    public static let defaultIntervalMinutes = 60
    public static let presetIntervalMinutes = [30, 45, 60, 90]
    public static let minSnoozeMinutes = 5
    public static let maxSnoozeMinutes = 30
    public static let defaultSnoozeMinutes = 10

    public var isEnabled: Bool
    public var intervalMinutes: Int
    public var snoozeMinutes: Int
    public var soundEnabled: Bool
    public var hiddenBehavior: BreakReminderHiddenBehavior
    public var useOrcaBreakpoint: Bool
    public var emptyRoomGuardEnabled: Bool

    public init(
        isEnabled: Bool = true,
        intervalMinutes: Int = defaultIntervalMinutes,
        snoozeMinutes: Int = defaultSnoozeMinutes,
        soundEnabled: Bool = true,
        hiddenBehavior: BreakReminderHiddenBehavior = .peekMiko,
        useOrcaBreakpoint: Bool = true,
        emptyRoomGuardEnabled: Bool = true
    ) {
        self.isEnabled = isEnabled
        self.intervalMinutes = intervalMinutes
        self.snoozeMinutes = snoozeMinutes
        self.soundEnabled = soundEnabled
        self.hiddenBehavior = hiddenBehavior
        self.useOrcaBreakpoint = useOrcaBreakpoint
        self.emptyRoomGuardEnabled = emptyRoomGuardEnabled
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? Self.defaultIntervalMinutes
        snoozeMinutes = try c.decodeIfPresent(Int.self, forKey: .snoozeMinutes) ?? Self.defaultSnoozeMinutes
        soundEnabled = try c.decodeIfPresent(Bool.self, forKey: .soundEnabled) ?? true
        hiddenBehavior = try c.decodeIfPresent(BreakReminderHiddenBehavior.self, forKey: .hiddenBehavior) ?? .peekMiko
        useOrcaBreakpoint = try c.decodeIfPresent(Bool.self, forKey: .useOrcaBreakpoint) ?? true
        emptyRoomGuardEnabled = try c.decodeIfPresent(Bool.self, forKey: .emptyRoomGuardEnabled) ?? true
    }

    public var clampedIntervalMinutes: Int {
        min(max(intervalMinutes, Self.minIntervalMinutes), Self.maxIntervalMinutes)
    }

    public var clampedSnoozeMinutes: Int {
        min(max(snoozeMinutes, Self.minSnoozeMinutes), Self.maxSnoozeMinutes)
    }

    public var intervalSeconds: TimeInterval {
        TimeInterval(clampedIntervalMinutes * 60)
    }

    public var snoozeSeconds: TimeInterval {
        TimeInterval(clampedSnoozeMinutes * 60)
    }

    /// Opportunistic Orca breakpoint lead window before the scheduled deadline.
    public var leadWindowSeconds: TimeInterval {
        min(300, intervalSeconds * 0.15)
    }
}

public enum BreakVisualCue: String, Equatable, Sendable {
    case water
    case stand
}

public struct BreakPromptState: Equatable, Sendable {
    public let id: UInt64
    public let cue: BreakVisualCue
    public let promptedAt: TimeInterval
    public let beckonCount: Int
    public let nextBeckonAt: TimeInterval?
    public let autoMinimizeAt: TimeInterval
    public let isPreview: Bool
}

public enum BreakReminderPhase: Equatable, Sendable {
    case disabled
    case counting(dueAt: TimeInterval)
    case deferred(maxDeadline: TimeInterval?)
    case prompting(BreakPromptState)
    case quietBadge(since: TimeInterval, nextAutoPromptAt: TimeInterval)
    case snoozed(until: TimeInterval)
}

public struct BreakReminderContext: Equatable, Sendable {
    public let isSuspended: Bool
    public let isOrcaWorking: Bool
    public let isOrcaBlockingAlert: Bool
    public let isUserTyping: Bool
    public let isDraggingPet: Bool
    public let systemIdleSeconds: TimeInterval?

    public init(
        isSuspended: Bool = false,
        isOrcaWorking: Bool = false,
        isOrcaBlockingAlert: Bool = false,
        isUserTyping: Bool = false,
        isDraggingPet: Bool = false,
        systemIdleSeconds: TimeInterval? = nil
    ) {
        self.isSuspended = isSuspended
        self.isOrcaWorking = isOrcaWorking
        self.isOrcaBlockingAlert = isOrcaBlockingAlert
        self.isUserTyping = isUserTyping
        self.isDraggingPet = isDraggingPet
        self.systemIdleSeconds = systemIdleSeconds
    }
}

public enum BreakReminderEffect: Equatable, Sendable {
    case none
    case beckon(prompt: BreakPromptState, playSound: Bool)
    case minimizedToQuietBadge
    case celebrateConfirm(recordJournal: Bool)
    case dismissed
}

/// Pure value-type state machine for merged "起来接杯水" (water + stand-up) break reminders.
/// Expects a continuous clock (such as `mach_continuous_time`) that keeps advancing across sleep.
public struct BreakReminderEngine: Equatable, Sendable {
    public static let defaultAwayResetThreshold: TimeInterval = 300
    public static let defaultFollowUpBeckonDelay: TimeInterval = 45
    public static let defaultAutoMinimizeDelay: TimeInterval = 120
    public static let defaultMaxTypingDefer: TimeInterval = 300

    public private(set) var config: BreakReminderConfig
    public private(set) var phase: BreakReminderPhase
    public private(set) var nextCue: BreakVisualCue = .water

    private let awayResetThreshold: TimeInterval
    private let followUpBeckonDelay: TimeInterval
    private let autoMinimizeDelay: TimeInterval
    private let maxTypingDefer: TimeInterval

    private var nextPromptID: UInt64 = 1
    private var suspendedSince: TimeInterval?
    private var savedPhaseBeforePreview: BreakReminderPhase?
    private var lastOrcaWorking = false

    public init(
        config: BreakReminderConfig = .init(),
        now: TimeInterval = 0,
        awayResetThreshold: TimeInterval = defaultAwayResetThreshold,
        followUpBeckonDelay: TimeInterval = defaultFollowUpBeckonDelay,
        autoMinimizeDelay: TimeInterval = defaultAutoMinimizeDelay,
        maxTypingDefer: TimeInterval = defaultMaxTypingDefer
    ) {
        self.config = config
        self.awayResetThreshold = max(1, awayResetThreshold)
        self.followUpBeckonDelay = max(1, followUpBeckonDelay)
        self.autoMinimizeDelay = max(followUpBeckonDelay + 1, autoMinimizeDelay)
        self.maxTypingDefer = max(1, maxTypingDefer)
        self.phase = config.isEnabled ? .counting(dueAt: now + config.intervalSeconds) : .disabled
    }

    public var activePrompt: BreakPromptState? {
        if case let .prompting(prompt) = phase { return prompt }
        return nil
    }

    public var isQuietBadgeActive: Bool {
        if case .quietBadge = phase { return true }
        return false
    }

    public var isPromptOrBadgeActive: Bool {
        activePrompt != nil || isQuietBadgeActive
    }

    /// True when the engine is within its opportunistic lead window or due/overdue and ready to check system idle time.
    public func shouldQueryIdleTime(now: TimeInterval, orcaEnteredWorking: Bool = false) -> Bool {
        guard config.isEnabled, config.emptyRoomGuardEnabled, suspendedSince == nil else { return false }
        switch phase {
        case let .counting(dueAt):
            if now >= dueAt { return true }
            if config.useOrcaBreakpoint && orcaEnteredWorking && now >= dueAt - config.leadWindowSeconds {
                return true
            }
            return false
        case .deferred:
            return true
        case let .snoozed(until):
            return now >= until
        case let .quietBadge(_, nextAutoPromptAt):
            return now >= nextAutoPromptAt
        case .disabled, .prompting:
            return false
        }
    }

    /// Next continuous-clock deadline for scheduling a single one-shot Timer. Nil means zero wakeups needed.
    public func nextDeadline(now: TimeInterval) -> TimeInterval? {
        guard suspendedSince == nil else { return nil }
        switch phase {
        case .disabled:
            return nil
        case let .counting(dueAt):
            return max(now, dueAt)
        case let .deferred(maxDeadline):
            return maxDeadline.map { max(now, $0) }
        case let .prompting(prompt):
            if let nextBeckonAt = prompt.nextBeckonAt {
                return max(now, min(nextBeckonAt, prompt.autoMinimizeAt))
            }
            return max(now, prompt.autoMinimizeAt)
        case let .quietBadge(_, nextAutoPromptAt):
            return max(now, nextAutoPromptAt)
        case let .snoozed(until):
            return max(now, until)
        }
    }

    /// Remaining seconds until the next break, for UI display in Settings/menu.
    public func remainingSeconds(now: TimeInterval) -> TimeInterval? {
        guard config.isEnabled else { return nil }
        switch phase {
        case let .counting(dueAt):
            return max(0, dueAt - now)
        case let .snoozed(until):
            return max(0, until - now)
        case .deferred, .prompting, .quietBadge:
            return 0
        case .disabled:
            return nil
        }
    }

    @discardableResult
    public mutating func updateConfig(_ next: BreakReminderConfig, now: TimeInterval) -> BreakReminderEffect {
        let old = config
        config = next

        // Keep an active preview unaffected except toggling enabled/interval updates the restored phase.
        if case let .prompting(prompt) = phase, prompt.isPreview {
            if !next.isEnabled {
                savedPhaseBeforePreview = .disabled
            } else if old.intervalSeconds != next.intervalSeconds || !old.isEnabled {
                savedPhaseBeforePreview = .counting(dueAt: now + next.intervalSeconds)
            }
            return .none
        }

        if !next.isEnabled {
            let hadUI = isPromptOrBadgeActive
            savedPhaseBeforePreview = nil
            phase = .disabled
            return hadUI ? .dismissed : .none
        }

        if !old.isEnabled {
            phase = .counting(dueAt: now + next.intervalSeconds)
            return .none
        }

        if old.intervalSeconds != next.intervalSeconds {
            let delta = next.intervalSeconds - old.intervalSeconds
            switch phase {
            case let .counting(dueAt):
                // Preserve elapsed sitting time while honoring the new interval cleanly.
                let adjusted = max(now + 1, dueAt + delta)
                phase = .counting(dueAt: min(now + next.intervalSeconds, adjusted))
            case let .quietBadge(since, nextAutoPromptAt):
                let adjusted = max(now + 1, nextAutoPromptAt + delta)
                phase = .quietBadge(since: since, nextAutoPromptAt: min(now + next.intervalSeconds, adjusted))
            default:
                break
            }
        }
        return .none
    }

    @discardableResult
    public mutating func setSuspended(_ suspended: Bool, now: TimeInterval) -> BreakReminderEffect {
        if suspended {
            guard suspendedSince == nil else { return .none }
            suspendedSince = now
            lastOrcaWorking = false
            if case let .prompting(prompt) = phase {
                if prompt.isPreview {
                    phase = restoredPhaseAfterPreview(now: now)
                    if case let .prompting(real) = phase, !real.isPreview {
                        phase = .deferred(maxDeadline: nil)
                    }
                    return .dismissed
                }
                phase = .deferred(maxDeadline: nil)
                return .dismissed
            }
            return .none
        }

        guard let start = suspendedSince else { return .none }
        suspendedSince = nil
        let away = max(0, now - start)

        guard config.isEnabled else {
            phase = .disabled
            return .none
        }

        if away >= awayResetThreshold {
            // User was locked/asleep long enough to count as an organic break.
            let hadBadge = isQuietBadgeActive
            phase = .counting(dueAt: now + config.intervalSeconds)
            return hadBadge ? .dismissed : .none
        }

        // Short lock/sleep (< 5 min): pause the sitting clock during the brief away interval.
        switch phase {
        case let .counting(dueAt):
            phase = .counting(dueAt: dueAt + away)
        case let .snoozed(until):
            phase = .snoozed(until: until + away)
        case let .quietBadge(since, nextAutoPromptAt):
            phase = .quietBadge(since: since, nextAutoPromptAt: nextAutoPromptAt + away)
        case let .deferred(maxDeadline):
            phase = .deferred(maxDeadline: maxDeadline.map { $0 + away })
        case .disabled, .prompting:
            break
        }
        return .none
    }

    @discardableResult
    public mutating func triggerPreview(now: TimeInterval) -> BreakReminderEffect {
        guard suspendedSince == nil else { return .none }
        if case let .prompting(existing) = phase, existing.isPreview {
            let refreshed = makePrompt(now: now, isPreview: true)
            phase = .prompting(refreshed)
            return .beckon(prompt: refreshed, playSound: config.soundEnabled)
        }
        savedPhaseBeforePreview = phase
        let prompt = makePrompt(now: now, isPreview: true)
        phase = .prompting(prompt)
        return .beckon(prompt: prompt, playSound: config.soundEnabled)
    }

    @discardableResult
    public mutating func confirmBreak(now: TimeInterval) -> BreakReminderEffect {
        guard isPromptOrBadgeActive else { return .none }
        let isPreview = activePrompt?.isPreview ?? false
        if isPreview {
            phase = restoredPhaseAfterPreview(now: now)
        } else if config.isEnabled {
            phase = .counting(dueAt: now + config.intervalSeconds)
        } else {
            phase = .disabled
        }
        return .celebrateConfirm(recordJournal: !isPreview)
    }

    @discardableResult
    public mutating func snooze(now: TimeInterval) -> BreakReminderEffect {
        guard isPromptOrBadgeActive else { return .none }
        if activePrompt?.isPreview == true {
            phase = restoredPhaseAfterPreview(now: now)
            return .dismissed
        }
        guard config.isEnabled else {
            phase = .disabled
            return .dismissed
        }
        phase = .snoozed(until: now + config.snoozeSeconds)
        return .dismissed
    }

    @discardableResult
    public mutating func skip(now: TimeInterval) -> BreakReminderEffect {
        guard isPromptOrBadgeActive else { return .none }
        if activePrompt?.isPreview == true {
            phase = restoredPhaseAfterPreview(now: now)
            return .dismissed
        }
        guard config.isEnabled else {
            phase = .disabled
            return .dismissed
        }
        phase = .counting(dueAt: now + config.intervalSeconds)
        return .dismissed
    }

    @discardableResult
    public mutating func advance(now: TimeInterval, context: BreakReminderContext) -> BreakReminderEffect {
        if context.isSuspended {
            return setSuspended(true, now: now)
        }
        if suspendedSince != nil {
            let wakeEffect = setSuspended(false, now: now)
            if wakeEffect != .none {
                lastOrcaWorking = context.isOrcaWorking
                return wakeEffect
            }
        }

        let orcaEnteredWorking = context.isOrcaWorking && !lastOrcaWorking
        lastOrcaWorking = context.isOrcaWorking

        switch phase {
        case .disabled:
            return .none

        case let .prompting(prompt):
            if !prompt.isPreview, context.isOrcaBlockingAlert {
                // Yield immediately to urgent Orca waiting/failed alerts without losing the pending break.
                phase = .deferred(maxDeadline: nil)
                return .dismissed
            }
            if now >= prompt.autoMinimizeAt {
                if prompt.isPreview {
                    phase = restoredPhaseAfterPreview(now: now)
                    return .dismissed
                }
                phase = .quietBadge(since: now, nextAutoPromptAt: now + config.intervalSeconds)
                return .minimizedToQuietBadge
            }
            if let nextBeckonAt = prompt.nextBeckonAt, now >= nextBeckonAt {
                let updated = BreakPromptState(
                    id: prompt.id,
                    cue: prompt.cue,
                    promptedAt: prompt.promptedAt,
                    beckonCount: prompt.beckonCount + 1,
                    nextBeckonAt: nil,
                    autoMinimizeAt: prompt.autoMinimizeAt,
                    isPreview: prompt.isPreview
                )
                phase = .prompting(updated)
                return .beckon(prompt: updated, playSound: false)
            }
            return .none

        case let .counting(dueAt):
            guard config.isEnabled else {
                phase = .disabled
                return .none
            }
            let isDue = now >= dueAt
            let isOpportunistic = config.useOrcaBreakpoint && orcaEnteredWorking && now >= dueAt - config.leadWindowSeconds
            guard isDue || isOpportunistic else { return .none }
            return attemptTrigger(now: now, context: context, allowTypingDefer: true)

        case let .deferred(maxDeadline):
            guard config.isEnabled else {
                phase = .disabled
                return .none
            }
            if context.isOrcaBlockingAlert || context.isDraggingPet {
                if maxDeadline != nil { phase = .deferred(maxDeadline: nil) }
                return .none
            }
            if context.isUserTyping {
                if let maxDeadline, now < maxDeadline { return .none }
                if maxDeadline == nil {
                    phase = .deferred(maxDeadline: now + maxTypingDefer)
                    return .none
                }
            }
            return attemptTrigger(now: now, context: context, allowTypingDefer: false)

        case let .snoozed(until):
            guard config.isEnabled else {
                phase = .disabled
                return .none
            }
            guard now >= until else { return .none }
            return attemptTrigger(now: now, context: context, allowTypingDefer: true)

        case let .quietBadge(_, nextAutoPromptAt):
            guard config.isEnabled else {
                phase = .disabled
                return .dismissed
            }
            guard now >= nextAutoPromptAt else { return .none }
            return attemptTrigger(now: now, context: context, allowTypingDefer: true)
        }
    }

    private mutating func attemptTrigger(
        now: TimeInterval,
        context: BreakReminderContext,
        allowTypingDefer: Bool
    ) -> BreakReminderEffect {
        // Empty-room guard: if the Mac has been idle for >= 5 min, count it as an organic break.
        if config.emptyRoomGuardEnabled,
           let idle = context.systemIdleSeconds,
           idle >= awayResetThreshold {
            let hadBadge = isQuietBadgeActive
            phase = .counting(dueAt: now + config.intervalSeconds)
            return hadBadge ? .dismissed : .none
        }

        // Never interrupt urgent Orca approval/failure alerts or an active drag gesture.
        if context.isOrcaBlockingAlert || context.isDraggingPet {
            phase = .deferred(maxDeadline: nil)
            return .none
        }

        // Defer briefly while the user is actively typing (bounded to maxTypingDefer).
        if allowTypingDefer && context.isUserTyping {
            phase = .deferred(maxDeadline: now + maxTypingDefer)
            return .none
        }

        let prompt = makePrompt(now: now, isPreview: false)
        phase = .prompting(prompt)
        return .beckon(prompt: prompt, playSound: config.soundEnabled)
    }

    private mutating func makePrompt(now: TimeInterval, isPreview: Bool) -> BreakPromptState {
        let id = nextPromptID
        nextPromptID &+= 1
        let cue = nextCue
        if !isPreview {
            nextCue = (cue == .water) ? .stand : .water
        }
        return BreakPromptState(
            id: id,
            cue: cue,
            promptedAt: now,
            beckonCount: 1,
            nextBeckonAt: now + followUpBeckonDelay,
            autoMinimizeAt: now + autoMinimizeDelay,
            isPreview: isPreview
        )
    }

    private mutating func restoredPhaseAfterPreview(now: TimeInterval) -> BreakReminderPhase {
        let restored = savedPhaseBeforePreview
        savedPhaseBeforePreview = nil
        guard config.isEnabled else { return .disabled }
        if case let .prompting(real) = restored, now >= real.autoMinimizeAt {
            return .quietBadge(since: now, nextAutoPromptAt: now + config.intervalSeconds)
        }
        return restored ?? .counting(dueAt: now + config.intervalSeconds)
    }
}

public enum BreakReminderPlacement {
    public static func activeScreen(screens: [ScreenMetrics], mouseLocation: CGPoint?) -> ScreenMetrics? {
        if let mouseLocation, let matching = screens.first(where: { $0.frame.contains(mouseLocation) }) {
            return matching
        }
        return screens.first(where: \.isPrimary) ?? screens.first
    }

    public static func activeCornerOrigin(
        size: CGSize,
        screens: [ScreenMetrics],
        mouseLocation: CGPoint?,
        margin: CGSize = WindowPlacement.defaultDesktopMargin
    ) -> CGPoint {
        guard let screen = activeScreen(screens: screens, mouseLocation: mouseLocation) else {
            return .zero
        }
        let bounds = screen.visibleFrame
        let raw = CGPoint(
            x: bounds.maxX - size.width - margin.width,
            y: bounds.minY + margin.height
        )
        return clamp(origin: raw, size: size, within: bounds)
    }

    public static func cardOrigin(
        besidePetFrame petFrame: CGRect?,
        cardSize: CGSize,
        screens: [ScreenMetrics],
        mouseLocation: CGPoint?,
        gap: CGFloat = 10
    ) -> CGPoint {
        guard !screens.isEmpty else { return .zero }
        guard let petFrame else {
            return activeCornerOrigin(size: cardSize, screens: screens, mouseLocation: mouseLocation)
        }

        let hostScreen = bestScreen(for: petFrame, in: screens)
        let bounds = hostScreen.visibleFrame
        let clampedY = clampY(
            petFrame.minY + max(0, (petFrame.height - cardSize.height) * 0.2),
            height: cardSize.height,
            within: bounds
        )

        let leftX = petFrame.minX - gap - cardSize.width
        let rightX = petFrame.maxX + gap
        let fitsLeft = leftX >= bounds.minX
        let fitsRight = rightX + cardSize.width <= bounds.maxX

        if petFrame.midX >= bounds.midX {
            if fitsLeft { return CGPoint(x: leftX, y: clampedY) }
            if fitsRight { return CGPoint(x: rightX, y: clampedY) }
        } else {
            if fitsRight { return CGPoint(x: rightX, y: clampedY) }
            if fitsLeft { return CGPoint(x: leftX, y: clampedY) }
        }

        let centeredX = clampX(petFrame.midX - cardSize.width * 0.5, width: cardSize.width, within: bounds)
        let aboveY = petFrame.maxY + gap
        if aboveY + cardSize.height <= bounds.maxY {
            return CGPoint(x: centeredX, y: aboveY)
        }
        let belowY = petFrame.minY - gap - cardSize.height
        if belowY >= bounds.minY {
            return CGPoint(x: centeredX, y: belowY)
        }

        return clamp(origin: CGPoint(x: centeredX, y: aboveY), size: cardSize, within: bounds)
    }

    private static func bestScreen(for rect: CGRect, in screens: [ScreenMetrics]) -> ScreenMetrics {
        var best = screens[0]
        var bestArea: CGFloat = -1
        for screen in screens {
            let overlap = rect.intersection(screen.frame)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        if bestArea > 0 { return best }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return screens.min { distanceSq($0.frame, center) < distanceSq($1.frame, center) } ?? screens[0]
    }

    private static func distanceSq(_ frame: CGRect, _ point: CGPoint) -> CGFloat {
        let dx = max(frame.minX - point.x, 0, point.x - frame.maxX)
        let dy = max(frame.minY - point.y, 0, point.y - frame.maxY)
        return dx * dx + dy * dy
    }

    private static func clampX(_ x: CGFloat, width: CGFloat, within bounds: CGRect) -> CGFloat {
        min(max(x, bounds.minX), max(bounds.minX, bounds.maxX - width))
    }

    private static func clampY(_ y: CGFloat, height: CGFloat, within bounds: CGRect) -> CGFloat {
        min(max(y, bounds.minY), max(bounds.minY, bounds.maxY - height))
    }

    private static func clamp(origin: CGPoint, size: CGSize, within bounds: CGRect) -> CGPoint {
        CGPoint(x: clampX(origin.x, width: size.width, within: bounds),
                y: clampY(origin.y, height: size.height, within: bounds))
    }
}
