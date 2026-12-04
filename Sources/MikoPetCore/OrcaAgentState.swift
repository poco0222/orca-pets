import Foundation

public enum AgentScope: String, CaseIterable, Codable, Equatable, Sendable {
    case allWorkspaces
    case focusedWorkspace
}

public enum OrcaSyncStatus: Equatable, Sendable {
    case live, livePartial, paused, orcaOffline, reconnecting, cliUnavailable
}

public struct OrcaMainAgentSnapshot: Decodable, Equatable, Sendable {
    public let state: String?
    public let outcome: String?
    public let stateStartedAt: Int64?
}

public struct OrcaAgentSnapshot: Decodable, Equatable, Sendable {
    public let paneKey: String?
    public let state: String?
    public let workingMode: String?
    public let interrupted: Bool
    public let mainAgent: OrcaMainAgentSnapshot?
    public let stateStartedAt: Int64?
    public let updatedAt: Int64?

    private enum CodingKeys: CodingKey {
        case paneKey, state, workingMode, interrupted, mainAgent, stateStartedAt, updatedAt
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        paneKey = try fields.decodeIfPresent(String.self, forKey: .paneKey)
        state = try fields.decodeIfPresent(String.self, forKey: .state)
        workingMode = try fields.decodeIfPresent(String.self, forKey: .workingMode)
        interrupted = try fields.decodeIfPresent(Bool.self, forKey: .interrupted) ?? false
        mainAgent = try fields.decodeIfPresent(OrcaMainAgentSnapshot.self, forKey: .mainAgent)
        stateStartedAt = try fields.decodeIfPresent(Int64.self, forKey: .stateStartedAt)
        updatedAt = try fields.decodeIfPresent(Int64.self, forKey: .updatedAt)
    }

    fileprivate var isWaiting: Bool {
        state == "waiting" || state == "blocked" ||
            (state != "done" && (mainAgent?.state == "waiting" || mainAgent?.state == "blocked"))
    }

    fileprivate var isWorking: Bool {
        (state ?? mainAgent?.state) == "working" && workingMode != "monitoring"
    }

    fileprivate var hasFailed: Bool {
        let failedOutcome = mainAgent?.outcome == "failure" || mainAgent?.outcome == "interruption"
        return (mainAgent?.state == "done" && failedOutcome) || (state == "done" && (failedOutcome || interrupted))
    }

    fileprivate var completedSuccessfully: Bool {
        (state == "done" || mainAgent?.state == "done") && !interrupted &&
            (mainAgent?.outcome == nil || mainAgent?.outcome == "success")
    }
}

public struct OrcaWorktreeSnapshot: Decodable, Equatable, Sendable {
    public let worktreeId: String
    public let isActive: Bool
    public let isArchived: Bool
    public let unread: Bool
    public let status: String?
    public let sidebarStatus: String?
    public let agents: [OrcaAgentSnapshot]

    private enum CodingKeys: CodingKey {
        case worktreeId, isActive, isArchived, unread, status, sidebarStatus, agents
    }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        worktreeId = try fields.decode(String.self, forKey: .worktreeId)
        isActive = try fields.decodeIfPresent(Bool.self, forKey: .isActive) ?? false
        isArchived = try fields.decodeIfPresent(Bool.self, forKey: .isArchived) ?? false
        unread = try fields.decodeIfPresent(Bool.self, forKey: .unread) ?? false
        status = try fields.decodeIfPresent(String.self, forKey: .status)
        sidebarStatus = try fields.decodeIfPresent(String.self, forKey: .sidebarStatus)
        agents = try fields.decodeIfPresent([OrcaAgentSnapshot].self, forKey: .agents) ?? []
    }
}

private extension OrcaWorktreeSnapshot {
    var isInReview: Bool {
        unread && (sidebarStatus == "done" || agents.contains(where: \.completedSuccessfully))
    }
}

public struct OrcaWorktreePSSnapshot: Decodable, Equatable, Sendable {
    public let worktrees: [OrcaWorktreeSnapshot]
    public let truncated: Bool

    private enum CodingKeys: CodingKey { case worktrees, truncated }

    public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        guard fields.contains(.worktrees) else { throw OrcaWorktreePSParseError.missingWorktrees }
        worktrees = try fields.decode([OrcaWorktreeSnapshot].self, forKey: .worktrees)
        truncated = try fields.decodeIfPresent(Bool.self, forKey: .truncated) ?? false
    }
}

public enum OrcaWorktreePSParseError: Error, Equatable, Sendable {
    case invalidPayload, requestRejected, missingResult, missingWorktrees
}

public enum OrcaWorktreePSParser {
    private struct Response: Decodable {
        let result: OrcaWorktreePSSnapshot
        private enum CodingKeys: CodingKey { case ok, result }

        init(from decoder: any Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            guard try fields.decode(Bool.self, forKey: .ok) else { throw OrcaWorktreePSParseError.requestRejected }
            guard fields.contains(.result) else { throw OrcaWorktreePSParseError.missingResult }
            result = try fields.decode(OrcaWorktreePSSnapshot.self, forKey: .result)
        }
    }

    public static func decode(_ data: Data) throws -> OrcaWorktreePSSnapshot {
        do {
            return try JSONDecoder().decode(Response.self, from: data).result
        } catch let error as OrcaWorktreePSParseError {
            throw error
        } catch {
            throw OrcaWorktreePSParseError.invalidPayload
        }
    }
}

public enum OrcaNarrativeEvent: Equatable, Sendable {
    case comebackReview, unreadBasketCleared, repeatedFailureWarmth, reviewWitnessed
}

public struct OrcaAgentStateTracker: Equatable, Sendable {
    public static let defaultFailedDisplayDuration: TimeInterval = 7.0

    public static let defaultFailureHistoryTTL: TimeInterval = 600
    public private(set) var pendingNarrativeEvents: [OrcaNarrativeEvent] = []
    public private(set) var activeWorkingWorktreeCount = 0
    public var isHighConcurrencyActive: Bool {
        !isLastSnapshotTruncated && scope == .allWorkspaces && activeWorkingWorktreeCount >= 3
    }

    public struct ActiveFailureAlert: Equatable, Sendable {
        public let id: UInt64
        public let expiresAt: TimeInterval
    }

    public let failedDisplayDuration: TimeInterval
    public private(set) var scope: AgentScope
    public private(set) var currentState: PetStateName = .idle
    public private(set) var activeFailureAlert: ActiveFailureAlert?
    public private(set) var isLastSnapshotTruncated = false

    private struct AgentKey: Hashable, Sendable {
        let worktree: String
        let pane: String
    }

    private enum StateToken: Equatable, Sendable {
        case startedAt(Int64)
        case presenceOnly

        func isNew(after previous: Self?) -> Bool {
            switch (previous, self) {
            case (nil, _): return true
            case let (.startedAt(old), .startedAt(new)): return old != new
            default: return false
            }
        }
    }

    private struct FailureRecord: Equatable, Sendable {
        // Clearing attribution prevents another comeback but retains the failure for global warmth.
        var key: AgentKey?
        let recordedAt: TimeInterval
    }

    private let failureHistoryTTL: TimeInterval
    private var failureHistory: [FailureRecord] = []
    private var hasCompleteReviewBaseline = false
    private var knownReviewWorktrees: Set<String> = []
    private var knownSuccessfulPanes: [AgentKey: StateToken] = [:]
    private var activeAlertQualifiesForWarmth = false
    public var isRepeatedFailureAlertActive: Bool { activeFailureAlert != nil && activeAlertQualifiesForWarmth }
    private var previousUnreadWorktrees: Set<String> = []
    private var hasUnreadBaseline = false
    private var unreadBasketArmed = false
    private var hasBaseline = false
    private var lastSnapshot: OrcaWorktreePSSnapshot?
    private var failures: [AgentKey: StateToken] = [:]
    private var working: Set<AgentKey> = []
    private var workingSidebars: Set<String> = []
    private var focused: Set<String> = []
    private var alertSources: Set<AgentKey> = []
    private var nextAlertID: UInt64 = 1

    public init(
        scope: AgentScope = .allWorkspaces, failedDisplayDuration: TimeInterval = defaultFailedDisplayDuration,
        failureHistoryTTL: TimeInterval = defaultFailureHistoryTTL
    ) {
        self.failureHistoryTTL = failureHistoryTTL
        self.scope = scope
        self.failedDisplayDuration = failedDisplayDuration
    }

    public mutating func resetBaseline(clearState: Bool = true) {
        hasBaseline = false
        resetUnreadBaseline()
        failureHistory.removeAll()
        hasCompleteReviewBaseline = false
        knownReviewWorktrees.removeAll()
        knownSuccessfulPanes.removeAll()
        pendingNarrativeEvents.removeAll()
        activeWorkingWorktreeCount = 0
        clearAlert()
        failures.removeAll()
        working.removeAll()
        workingSidebars.removeAll()
        focused.removeAll()
        if clearState {
            currentState = .idle
            lastSnapshot = nil
            isLastSnapshotTruncated = false
        }
    }

    @discardableResult
    public mutating func ingest(_ snapshot: OrcaWorktreePSSnapshot, now: TimeInterval) -> PetStateName {
        let returnedIDs = Set(snapshot.worktrees.map(\.worktreeId))
        let worktrees = snapshot.worktrees.filter { !$0.isArchived }
        pruneHistory(now: now)
        let liveIDs = Set(worktrees.map(\.worktreeId))
        for index in failureHistory.indices {
            guard let id = failureHistory[index].key?.worktree, !liveIDs.contains(id),
                  !snapshot.truncated || returnedIDs.contains(id) else { continue }
            failureHistory[index].key = nil
        }
        var reviews: Set<String> = []
        var successes: [AgentKey: StateToken] = [:]
        let visibleFocus = Set(worktrees.filter(\.isActive).map(\.worktreeId))
        focused = snapshot.truncated ? focused.subtracting(returnedIDs).union(visibleFocus) : visibleFocus

        // A truncated page is authoritative for the worktrees it contains.
        var nextFailures = snapshot.truncated ? failures.filter { !returnedIDs.contains($0.key.worktree) } : [:]
        var nextWorking: Set<AgentKey> = snapshot.truncated ? working.filter { !returnedIDs.contains($0.worktree) } : []
        var nextWorkingSidebars: Set<String> = snapshot.truncated ? workingSidebars.subtracting(returnedIDs) : []
        var newSources: Set<AgentKey> = []
        var newWorkInScope = false
        for worktree in worktrees {
            let inScope = scope == .allWorkspaces || worktree.isActive
            if worktree.isInReview { reviews.insert(worktree.worktreeId) }
            if worktree.sidebarStatus == "working" {
                nextWorkingSidebars.insert(worktree.worktreeId)
                if inScope && !workingSidebars.contains(worktree.worktreeId) { newWorkInScope = true }
            }
            for agent in worktree.agents {
                guard let pane = agent.paneKey?.trimmingCharacters(in: .whitespacesAndNewlines), !pane.isEmpty else { continue }
                let key = AgentKey(worktree: worktree.worktreeId, pane: pane)
                let startedAt = agent.mainAgent?.stateStartedAt ?? agent.stateStartedAt
                let token = startedAt.map(StateToken.startedAt) ?? .presenceOnly
                if agent.completedSuccessfully && !agent.hasFailed { successes[key] = token }
                if agent.isWorking {
                    nextWorking.insert(key)
                    if inScope && !working.contains(key) { newWorkInScope = true }
                }
                guard agent.hasFailed else { continue }
                nextFailures[key] = token
                if hasBaseline, inScope, token.isNew(after: failures[key]), newSources.insert(key).inserted {
                    failureHistory.append(FailureRecord(key: key, recordedAt: now))
                }
            }
        }
        failures = nextFailures
        working = nextWorking
        workingSidebars = nextWorkingSidebars
        lastSnapshot = snapshot
        isLastSnapshotTruncated = snapshot.truncated

        if !newSources.isEmpty {
            activeAlertQualifiesForWarmth = failureHistory.count >= 2
            activeFailureAlert = ActiveFailureAlert(id: nextAlertID, expiresAt: now + failedDisplayDuration)
            nextAlertID += 1
            alertSources = newSources
        } else if newWorkInScope {
            clearAlert()
        } else {
            pruneAlert()
            if let alert = activeFailureAlert, now >= alert.expiresAt { _ = expireFailureAlertIfNeeded(now: now) }
        }
        _ = recompute()
        let scoped = worktrees.filter { scope == .allWorkspaces || $0.isActive }
        if hasBaseline && currentState == .review {
            recordComeback(in: scoped, successes: successes)
        }
        if hasBaseline && hasCompleteReviewBaseline && !snapshot.truncated {
            let scopedReviews = Set(scoped.filter(\.isInReview).map(\.worktreeId))
            pendingNarrativeEvents += Array(repeating: .reviewWitnessed, count: scopedReviews.subtracting(knownReviewWorktrees).count)
        }
        trackUnread(scoped, truncated: snapshot.truncated)
        if !snapshot.truncated { hasCompleteReviewBaseline = true }
        knownReviewWorktrees = snapshot.truncated ? knownReviewWorktrees.subtracting(returnedIDs).union(reviews) : reviews
        knownSuccessfulPanes = snapshot.truncated
            ? knownSuccessfulPanes.filter { !returnedIDs.contains($0.key.worktree) }.merging(successes) { _, new in new } : successes
        hasBaseline = true
        return currentState
    }

    @discardableResult
    public mutating func setScope(_ newScope: AgentScope, now: TimeInterval) -> PetStateName {
        pruneHistory(now: now)
        resetUnreadBaseline()
        scope = newScope
        pruneAlert()
        if let alert = activeFailureAlert, now >= alert.expiresAt { clearAlert() }
        return recompute()
    }

    @discardableResult
    public mutating func expireFailureAlertIfNeeded(now: TimeInterval, expectedAlertID: UInt64? = nil) -> Bool {
        pruneHistory(now: now)
        guard let alert = activeFailureAlert, expectedAlertID == nil || expectedAlertID == alert.id,
              now >= alert.expiresAt else { return false }
        let qualifies = activeAlertQualifiesForWarmth
        clearAlert()
        if recompute() == .idle && qualifies { pendingNarrativeEvents.append(.repeatedFailureWarmth) }
        return true
    }

    @discardableResult
    public mutating func dismissActiveFailureAlert(now: TimeInterval) -> Bool {
        pruneHistory(now: now)
        guard activeFailureAlert != nil else { return false }
        clearAlert()
        _ = recompute()
        return true
    }

    public mutating func consumeNarrativeEvents() -> [OrcaNarrativeEvent] {
        defer { pendingNarrativeEvents.removeAll() }
        return pendingNarrativeEvents
    }

    private mutating func pruneHistory(now: TimeInterval) {
        failureHistory.removeAll { now - $0.recordedAt >= failureHistoryTTL }
    }

    private mutating func recordComeback(in scoped: [OrcaWorktreeSnapshot], successes: [AgentKey: StateToken]) {
        guard failureHistory.count >= 2 else { return }
        let reviews = scoped.filter(\.isInReview)
        let counts = Dictionary(grouping: failureHistory, by: \.key).mapValues(\.count)
        for tree in reviews {
            for agent in tree.agents {
                guard let pane = agent.paneKey?.trimmingCharacters(in: .whitespacesAndNewlines) else { continue }
                let key = AgentKey(worktree: tree.worktreeId, pane: pane)
                guard counts[key, default: 0] >= 2, let token = successes[key],
                      token.isNew(after: knownSuccessfulPanes[key]) else { continue }
                for index in failureHistory.indices where failureHistory[index].key == key {
                    failureHistory[index].key = nil
                }
                pendingNarrativeEvents.append(.comebackReview)
                return
            }
        }
        for tree in reviews where !knownReviewWorktrees.contains(tree.worktreeId) && tree.sidebarStatus == "done" {
            guard !tree.agents.contains(where: \.hasFailed),
                  failureHistory.lazy.filter({ $0.key?.worktree == tree.worktreeId }).prefix(2).count == 2
            else { continue }
            for index in failureHistory.indices where failureHistory[index].key?.worktree == tree.worktreeId {
                failureHistory[index].key = nil
            }
            pendingNarrativeEvents.append(.comebackReview)
            return
        }
    }

    private mutating func resetUnreadBaseline() {
        hasUnreadBaseline = false
        previousUnreadWorktrees.removeAll()
        unreadBasketArmed = false
    }

    private mutating func trackUnread(_ scoped: [OrcaWorktreeSnapshot], truncated: Bool) {
        guard !truncated else { resetUnreadBaseline(); return }
        let unread = Set(scoped.filter(\.unread).map(\.worktreeId))
        let dropped = previousUnreadWorktrees.subtracting(unread)
        if !hasUnreadBaseline || !dropped.isSubset(of: scoped.map(\.worktreeId)) {
            unreadBasketArmed = unread.count >= 2
        } else if unread.count >= 2 {
            unreadBasketArmed = true
        } else if unreadBasketArmed && unread.isEmpty {
            unreadBasketArmed = false
            if hasBaseline && currentState == .idle { pendingNarrativeEvents.append(.unreadBasketCleared) }
        }
        hasUnreadBaseline = true
        previousUnreadWorktrees = unread
    }

    private mutating func pruneAlert() {
        guard activeFailureAlert != nil else { return }
        alertSources = alertSources.filter { failures[$0] != nil && (scope == .allWorkspaces || focused.contains($0.worktree)) }
        if alertSources.isEmpty { clearAlert() }
    }

    private mutating func clearAlert() {
        activeAlertQualifiesForWarmth = false
        activeFailureAlert = nil
        alertSources.removeAll()
    }

    private mutating func recompute() -> PetStateName {
        let worktrees = lastSnapshot?.worktrees.filter { !$0.isArchived && (scope == .allWorkspaces || $0.isActive) } ?? []
        activeWorkingWorktreeCount = Set(worktrees.lazy.filter {
            $0.sidebarStatus == "working" || $0.agents.contains(where: \.isWorking)
        }.map(\.worktreeId)).count
        if worktrees.contains(where: { $0.sidebarStatus == "permission" || $0.agents.contains(where: \.isWaiting) }) {
            currentState = .waiting
        } else if activeFailureAlert != nil {
            currentState = .failed
        } else if activeWorkingWorktreeCount > 0 {
            currentState = .running
        } else if worktrees.contains(where: \.isInReview) {
            currentState = .review
        } else {
            currentState = .idle
        }
        return currentState
    }
}
