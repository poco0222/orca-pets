import Foundation

public struct DirectorStep: Equatable, Sendable {
    public let animation: PetStateName
    public let duration: TimeInterval?
    public let endsOnLandingHold: Bool
    public let allowsReviewBase: Bool

    public init(animation: PetStateName, duration: TimeInterval? = nil, endsOnLandingHold: Bool = false,
                allowsReviewBase: Bool = false) {
        self.animation = animation
        self.duration = duration
        self.endsOnLandingHold = endsOnLandingHold
        self.allowsReviewBase = allowsReviewBase
    }
}

public enum DirectorSequenceKind: Equatable, Sendable {
    case comebackReview, reunionGreeting, dailyGreeting, highConcurrencyPostWork, sustainedPostWork
    case repeatedFailureWarmth, unreadBasketCleared, orcaLaunched, orcaQuit, drowsyWake, typingPausePeek, powerRecovered

    fileprivate var priority: Int {
        switch self {
        case .comebackReview: 4
        case .reunionGreeting, .dailyGreeting, .highConcurrencyPostWork, .sustainedPostWork: 3
        case .repeatedFailureWarmth, .unreadBasketCleared: 2
        case .orcaLaunched, .orcaQuit, .drowsyWake: 1
        case .typingPausePeek, .powerRecovered: 0
        }
    }
}

public struct PetDirector: Equatable, Sendable {
    public private(set) var activeSequence: DirectorSequenceKind?
    public private(set) var pendingDrowsyWakeAt: TimeInterval?
    public var currentStep: DirectorStep? { steps.first }
    public var hasActiveOrPendingSequence: Bool { activeSequence != nil || pendingDrowsyWakeAt != nil }

    private var lastObservedOrcaRunning: Bool?
    private var steps: [DirectorStep] = []
    private var stepEndTime: TimeInterval?
    private var workStartTime: TimeInterval?
    private var sawHighConcurrencyInWorkSession = false
    private var typingSessionStartTime: TimeInterval?
    private var typingLastTapTime: TimeInterval?
    private var typingTapCount = 0
    private var typingSawBurst = false
    private var generator: SeededGenerator
    private let postWorkStretchThreshold: TimeInterval
    private let sustainedPostWorkFollowUpProbability: Double
    private let drowsyWakeDelay: TimeInterval
    private let drowsyWakeDuration: TimeInterval
    private let sustainedTypingDuration: TimeInterval
    private let sustainedTypingMaxGap: TimeInterval
    private let sustainedTypingMinRate: Double
    private let sustainedTypingMinTaps: Int
    private let typingPeekDuration: TimeInterval

    public init(seed: UInt64 = 0, postWorkStretchThreshold: TimeInterval = 10,
                sustainedPostWorkFollowUpProbability: Double = 0.70, drowsyWakeDelay: TimeInterval = 3,
                drowsyWakeDuration: TimeInterval = 6, sustainedTypingDuration: TimeInterval = 8,
                sustainedTypingMinTaps: Int = 16, typingPeekDuration: TimeInterval = 6.5,
                sustainedTypingMaxGap: TimeInterval = TypingRhythmEngine.defaultBurstWindow, sustainedTypingMinRate: Double = 2.5) {
        generator = SeededGenerator(state: seed)
        self.postWorkStretchThreshold = postWorkStretchThreshold
        self.sustainedPostWorkFollowUpProbability = sustainedPostWorkFollowUpProbability
        self.drowsyWakeDelay = drowsyWakeDelay
        self.drowsyWakeDuration = drowsyWakeDuration
        self.sustainedTypingDuration = sustainedTypingDuration
        self.sustainedTypingMaxGap = sustainedTypingMaxGap
        self.sustainedTypingMinRate = sustainedTypingMinRate
        self.sustainedTypingMinTaps = sustainedTypingMinTaps
        self.typingPeekDuration = typingPeekDuration
    }

    public mutating func noteBaseStateTransition(
        from oldState: PetStateName, to newState: PetStateName, hasActiveWorking: Bool,
        highConcurrencyActive: Bool, isSnapshotTruncated: Bool, fromBaselineReset: Bool,
        displayMode: DisplayMode, now: TimeInterval, canStartIdleSequence: Bool
    ) {
        if fromBaselineReset { resetAll(); return }
        if oldState != newState { cancelAll() }
        if hasActiveWorking {
            if workStartTime == nil { workStartTime = now }
            if highConcurrencyActive { noteHighConcurrencyObserved() }
            return
        }
        guard !isSnapshotTruncated, let startedAt = workStartTime else { return }
        let duration = max(0, now - startedAt)
        let highConcurrency = sawHighConcurrencyInWorkSession
        workStartTime = nil
        sawHighConcurrencyInWorkSession = false
        guard newState == .idle, duration >= postWorkStretchThreshold, canStartIdleSequence else { return }
        start(highConcurrency ? .highConcurrencyPostWork : .sustainedPostWork, displayMode: displayMode, now: now)
    }

    public mutating func noteHighConcurrencyObserved() {
        if workStartTime != nil { sawHighConcurrencyInWorkSession = true }
    }

    public mutating func handleOrcaEvent(_ event: OrcaNarrativeEvent, baseState: PetStateName,
                                         displayMode: DisplayMode, canStartSequence: Bool, now: TimeInterval) {
        guard canStartSequence else { return }
        switch (event, baseState) {
        case (.comebackReview, .review): start(.comebackReview, displayMode: displayMode, now: now)
        case (.repeatedFailureWarmth, .idle): start(.repeatedFailureWarmth, displayMode: displayMode, now: now)
        case (.unreadBasketCleared, .idle): start(.unreadBasketCleared, displayMode: displayMode, now: now)
        default: break
        }
    }

    /// Re-establish the observation on launch and wake; a change while suspended has no observed edge.
    @discardableResult
    public mutating func observeOrcaProcess(isRunning: Bool, establishesBaseline: Bool = false) -> Bool {
        defer { lastObservedOrcaRunning = isRunning }
        guard let previous = lastObservedOrcaRunning, !establishesBaseline else { return false }
        return previous != isRunning
    }

    public mutating func noteOrcaProcessEdge(isRunning: Bool, wasSleeping: Bool, displayMode: DisplayMode,
                                             baseState: PetStateName, canStartIdleSequence: Bool, now: TimeInterval) {
        guard displayMode == .alwaysOnDesktop, baseState == .idle, canStartIdleSequence else { return }
        if isRunning { start(.orcaLaunched, now: now) }
        else if !wasSleeping { start(.orcaQuit, now: now) }
    }

    public mutating func noteStartledWakeFinished(baseState: PetStateName, canStartIdleSequence: Bool, now: TimeInterval) {
        guard baseState == .idle, canStartIdleSequence, canStart(.drowsyWake) else { return }
        cancelAll()
        pendingDrowsyWakeAt = now + drowsyWakeDelay
    }

    public mutating func noteTypingTap(now: TimeInterval, isBurst: Bool) {
        cancelAll()
        if let last = typingLastTapTime, now - last > sustainedTypingMaxGap { noteTypingCancelled() }
        if typingSessionStartTime == nil { typingSessionStartTime = now }
        typingLastTapTime = now
        typingTapCount += 1
        typingSawBurst = typingSawBurst || isBurst
    }

    public mutating func noteTypingEndedNaturally(baseState: PetStateName, canStartIdleSequence: Bool, now: TimeInterval) {
        defer { noteTypingCancelled() }
        guard baseState == .idle, canStartIdleSequence,
              let first = typingSessionStartTime, let last = typingLastTapTime else { return }
        let span = last - first
        guard span > 0, span >= sustainedTypingDuration, Double(typingTapCount) / span >= sustainedTypingMinRate,
              typingSawBurst || typingTapCount >= sustainedTypingMinTaps else { return }
        start(.typingPausePeek, now: now)
    }

    public mutating func noteTypingCancelled() {
        typingSessionStartTime = nil
        typingLastTapTime = nil
        typingTapCount = 0
        typingSawBurst = false
    }

    public mutating func handlePresenceGreeting(_ greeting: PresenceGreeting, baseState: PetStateName,
                                               canStartIdleSequence: Bool, now: TimeInterval) {
        guard baseState == .idle, canStartIdleSequence else { return }
        switch greeting {
        case .dailyGreeting: start(.dailyGreeting, now: now)
        case .reunion: start(.reunionGreeting, now: now)
        case .none: break
        }
    }

    public mutating func handlePowerRecovered(baseState: PetStateName, wasSleeping: Bool,
                                             canStartIdleSequence: Bool, now: TimeInterval) {
        if baseState == .idle && !wasSleeping && canStartIdleSequence { start(.powerRecovered, now: now) }
    }

    private func canStart(_ kind: DirectorSequenceKind) -> Bool {
        let priority = activeSequence?.priority ?? (pendingDrowsyWakeAt == nil ? -1 : DirectorSequenceKind.drowsyWake.priority)
        return kind.priority >= priority
    }

    private mutating func start(_ kind: DirectorSequenceKind, displayMode: DisplayMode = .alwaysOnDesktop, now: TimeInterval) {
        guard canStart(kind) else { return }
        activeSequence = kind
        pendingDrowsyWakeAt = nil
        let stretch = DirectorStep(animation: .stretching)
        let wave = DirectorStep(animation: .waving)
        let drink = DirectorStep(animation: .drinking, duration: 8)
        switch kind {
        case .comebackReview: steps = [.init(animation: .cheerJump, endsOnLandingHold: true, allowsReviewBase: true)]
        case .reunionGreeting: steps = [.init(animation: .jumping, endsOnLandingHold: true), wave]
        case .dailyGreeting: steps = [stretch, wave]
        case .highConcurrencyPostWork: steps = [stretch, drink]
        case .sustainedPostWork:
            steps = [stretch]
            if generator.unitInterval() < sustainedPostWorkFollowUpProbability {
                steps += [drink, .init(animation: .sitting, duration: displayMode == .dockToOrca ? 9 : 8.5)]
            }
        case .repeatedFailureWarmth: steps = [drink]
        case .unreadBasketCleared, .orcaLaunched: steps = [wave]
        case .orcaQuit, .powerRecovered: steps = [stretch]
        case .drowsyWake: steps = [.init(animation: .drowsySit, duration: drowsyWakeDuration)]
        case .typingPausePeek: steps = [.init(animation: .peeking, duration: typingPeekDuration)]
        }
        stepEndTime = currentStep?.duration.map { now + $0 }
    }

    public func nextDeadline(now: TimeInterval) -> TimeInterval? {
        (stepEndTime ?? pendingDrowsyWakeAt).map { max(now, $0) }
    }

    @discardableResult
    public mutating func advance(now: TimeInterval) -> Bool {
        if let pendingDrowsyWakeAt, now >= pendingDrowsyWakeAt {
            start(.drowsyWake, now: now)
        } else if let stepEndTime, now >= stepEndTime {
            finishStep(now: now)
        } else { return false }
        return true
    }

    @discardableResult
    public mutating func noteCurrentStepFinished(now: TimeInterval) -> Bool {
        guard let currentStep, currentStep.duration == nil else { return false }
        finishStep(now: now)
        return true
    }

    private mutating func finishStep(now: TimeInterval) {
        steps.removeFirst()
        if steps.isEmpty { activeSequence = nil }
        stepEndTime = currentStep?.duration.map { now + $0 }
    }

    public mutating func cancelAll() {
        activeSequence = nil
        steps.removeAll()
        stepEndTime = nil
        pendingDrowsyWakeAt = nil
    }

    public mutating func resetAll() {
        cancelAll()
        noteTypingCancelled()
        workStartTime = nil
        sawHighConcurrencyInWorkSession = false
    }
}
