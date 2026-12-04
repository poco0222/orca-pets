import Foundation
import MikoPetCore
import Testing

@Suite("Orca worktree snapshots and agent state")
struct OrcaAgentStateTests {
    private func page(_ trees: [[String: Any]], truncated: Bool = false) throws -> OrcaWorktreePSSnapshot {
        let result: [String: Any] = ["worktrees": trees, "truncated": truncated]
        return try OrcaWorktreePSParser.decode(JSONSerialization.data(withJSONObject: ["ok": true, "result": result]))
    }

    private func tree(
        _ id: String = "w", _ agents: [[String: Any]] = [], active: Bool = false, archived: Bool = false,
        unread: Bool = false, sidebar: String? = nil
    ) -> [String: Any] {
        var tree: [String: Any] = ["worktreeId": id, "agents": agents, "isActive": active, "isArchived": archived, "unread": unread]
        tree["sidebarStatus"] = sidebar
        return tree
    }

    private func failed(_ pane: String, start: Int? = nil, updated: Int = 0) -> [String: Any] {
        var agent: [String: Any] = [
            "paneKey": pane, "state": "done", "updatedAt": updated, "mainAgent": ["state": "done", "outcome": "failure"],
        ]
        agent["stateStartedAt"] = start
        return agent
    }

    @Test func decodesOnlyWhitelistedFields() throws {
        let sentinel = "synthetic-private-value"
        let unknown: [String: Any] = [
            "prompt": sentinel, "toolInput": ["text": sentinel], "lastAssistantMessage": [sentinel],
            "conversationName": [sentinel: 42], "preview": [1, [sentinel]], "comment": false,
            "displayName": sentinel, "path": sentinel, "children": [["state": "waiting", "prompt": sentinel]],
        ]
        var main = unknown
        main["state"] = "done"
        main["outcome"] = "success"
        main["stateStartedAt"] = 123
        var agent = unknown
        agent["mainAgent"] = main
        agent["state"] = "done"
        agent["paneKey"] = "p"
        agent["workingMode"] = "monitoring"
        agent["stateStartedAt"] = 456
        agent["updatedAt"] = 789
        var worktree = unknown
        worktree["agents"] = [agent]
        worktree["worktreeId"] = "w"
        worktree["status"] = "active"
        let data = try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["worktrees": [worktree, ["worktreeId": "empty"]]]])
        let snapshot = try OrcaWorktreePSParser.decode(data)
        let first = try #require(snapshot.worktrees.first)
        let item = try #require(first.agents.first)
        #expect(!snapshot.truncated && !first.isActive && !first.isArchived && !first.unread && !item.interrupted)
        #expect(snapshot.worktrees.last?.agents == [] && first.status == "active")
        #expect(item.mainAgent?.state == "done" && item.mainAgent?.outcome == "success" && item.mainAgent?.stateStartedAt == 123)
        #expect(item.stateStartedAt == 456 && item.updatedAt == 789 && item.paneKey == "p" && item.workingMode == "monitoring")
        #expect(!String(reflecting: snapshot).contains(sentinel))
        var tracker = OrcaAgentStateTracker()
        #expect(tracker.ingest(snapshot, now: 0) == .idle)
    }

    @Test func rejectsInvalidEnvelopesAndAcceptsEmptyWorktrees() throws {
        let cases: [(String, OrcaWorktreePSParseError)] = [
            ("{private-value", .invalidPayload), (#"{"ok":false,"prompt":"private-value"}"#, .requestRejected),
            (#"{"ok":true}"#, .missingResult), (#"{"ok":true,"result":{}}"#, .missingWorktrees),
            (#"{"ok":true,"result":{"worktrees":[{"worktreeId":{"prompt":"private-value"}}]}}"#, .invalidPayload),
            (#"{"result":{"worktrees":[]}}"#, .invalidPayload),
        ]
        for (json, error) in cases {
            #expect(throws: error) { try OrcaWorktreePSParser.decode(Data(json.utf8)) }
            #expect(!String(describing: error).contains("private-value"))
        }
        var tracker = OrcaAgentStateTracker()
        tracker.ingest(try page([tree(sidebar: "working")]), now: 0)
        #expect(tracker.ingest(try page([]), now: 1) == .idle)
    }

    @Test func mapsOnlySupportedWaitingRunningAndReviewSignals() throws {
        let cases: [([String: Any], PetStateName)] = [
            (tree(sidebar: "permission"), .waiting),
            (tree("w", [["state": "blocked"]], sidebar: "working"), .waiting),
            (tree("w", [["state": "waiting"]]), .waiting),
            (tree("w", [["state": "working", "mainAgent": ["state": "blocked"]]]), .waiting),
            (tree("w", [["mainAgent": ["state": "waiting"]]]), .waiting),
            (tree("w", [["state": "done", "mainAgent": ["state": "waiting"]]]), .idle),
            (tree("w", [["state": "idle"]], sidebar: "working"), .running),
            (tree("w", [["mainAgent": ["state": "working"]]], unread: true, sidebar: "done"), .running),
            (tree("w", [["state": "working", "workingMode": "monitoring"]], sidebar: "monitoring"), .idle),
            (["worktreeId": "w", "status": "active"], .idle),
            (tree("w", [["state": "done"]], unread: true), .review),
            (tree("w", [["mainAgent": ["state": "done", "outcome": "success"]]], unread: true), .review),
            (tree(unread: true, sidebar: "done"), .review),
            (tree(sidebar: "done"), .idle),
            (tree("w", [["state": "done", "interrupted": true]], unread: true), .idle),
            (tree("w", [["state": "waiting"]], archived: true, unread: true, sidebar: "working"), .idle),
        ]
        for (worktree, expected) in cases {
            var tracker = OrcaAgentStateTracker()
            #expect(tracker.ingest(try page([worktree]), now: 0) == expected)
        }
        for outcome in ["failure", "interruption", "cancelled", "superseded", "unconfirmed"] {
            var tracker = OrcaAgentStateTracker()
            let agent: [String: Any] = ["state": "done", "mainAgent": ["outcome": outcome]]
            #expect(tracker.ingest(try page([tree("w", [agent], unread: true)]), now: 0) == .idle)
        }
        var tracker = OrcaAgentStateTracker()
        #expect(tracker.ingest(try page([tree("a", unread: true), tree("b", sidebar: "done")]), now: 0) == .idle)
    }

    @Test func comparesStableFailureTimesAndPreservesAlertAcrossWaiting() throws {
        var tracker = OrcaAgentStateTracker()
        func mixed(_ started: Int, _ outer: Int) -> [String: Any] {
            ["paneKey": "p", "state": "working", "stateStartedAt": outer,
             "mainAgent": ["state": "done", "outcome": "failure", "stateStartedAt": started]]
        }
        #expect(tracker.ingest(try page([tree("w", [mixed(10, 1)])]), now: 0) == .running)
        #expect(tracker.ingest(try page([tree("w", [mixed(10, 2)])]), now: 1) == .running)
        #expect(tracker.ingest(try page([tree("w", [mixed(20, 2)])]), now: 2) == .failed)
        let first = try #require(tracker.activeFailureAlert)
        #expect(first.expiresAt == 9)
        let secondPage = try page([tree("w", [mixed(30, 2)], sidebar: "permission")])
        #expect(tracker.ingest(secondPage, now: 3) == .waiting)
        let second = try #require(tracker.activeFailureAlert)
        #expect(second.id != first.id && second.expiresAt == 10)
        #expect(tracker.ingest(secondPage, now: 7) == .waiting && tracker.activeFailureAlert == second)
        let staleTimer = tracker.expireFailureAlertIfNeeded(now: 10, expectedAlertID: first.id)
        let currentTimer = tracker.expireFailureAlertIfNeeded(now: 10, expectedAlertID: second.id)
        #expect(!staleTimer && currentTimer)
        #expect(tracker.currentState == .waiting)
        #expect(tracker.ingest(try page([tree("w", [mixed(30, 2)])]), now: 11) == .running)
    }

    @Test func presenceOnlyIgnoresUpdatesReorderingAndUnkeyedAgents() throws {
        var tracker = OrcaAgentStateTracker()
        let unkeyed: [String: Any] = ["state": "done", "interrupted": true]
        let blank = failed("  ")
        #expect(tracker.ingest(try page([tree("w", [failed(" p "), unkeyed])]), now: 0) == .idle)
        #expect(tracker.ingest(try page([tree("w", [blank, unkeyed, failed("p", updated: 123)])]), now: 1) == .idle)
        #expect(tracker.ingest(try page([tree("w", [blank, unkeyed])]), now: 2) == .idle)
        #expect(tracker.ingest(try page([tree("w", [unkeyed, failed("p", updated: 123)])]), now: 3) == .failed)
        let dismissed = tracker.dismissActiveFailureAlert(now: 4)
        let repeated = tracker.dismissActiveFailureAlert(now: 4)
        #expect(dismissed && !repeated)
        #expect(tracker.currentState == .idle)
        #expect(tracker.ingest(try page([tree("w", [failed("p", updated: 999)])]), now: 5) == .idle)
        #expect(tracker.ingest(try page([tree("w", [failed("p", start: 1)])]), now: 6) == .idle)
        #expect(tracker.ingest(try page([tree("w", [failed("p")])]), now: 7) == .idle)
        #expect(tracker.ingest(try page([tree("w", [failed("p", start: 2)])]), now: 8) == .idle)
    }

    @Test func sameFrameFailureWinsAndNextNewWorkerClearsIt() throws {
        var tracker = OrcaAgentStateTracker()
        let working = ["state": "working", "paneKey": "work"]
        let monitoring = ["state": "working", "workingMode": "monitoring", "paneKey": "monitor"]
        let first = [failed("f", start: 1), working]
        tracker.ingest(try page([]), now: 0)
        #expect(tracker.ingest(try page([tree("w", first)]), now: 1) == .failed)
        #expect(tracker.ingest(try page([tree("w", first + [monitoring])]), now: 2) == .failed)
        let next = ["state": "working", "paneKey": "monitor"]
        #expect(tracker.ingest(try page([tree("w", first + [next])]), now: 3) == .running)
        #expect(tracker.activeFailureAlert == nil)
        #expect(tracker.ingest(try page([tree("w", [failed("f", start: 2), next])]), now: 4) == .failed)
        #expect(tracker.ingest(try page([tree("w", [next])]), now: 5) == .running)
    }

    @Test func expiresBetweenBackgroundPollsAndHandlesAllFailureForms() throws {
        let cases: [[String: Any]] = [
            ["state": "done", "interrupted": true],
            ["state": "done", "mainAgent": ["outcome": "failure"]],
            ["state": "done", "mainAgent": ["outcome": "interruption"]],
            ["state": "working", "mainAgent": ["state": "done", "outcome": "interruption"]],
        ]
        for var agent in cases {
            agent["paneKey"] = "p"
            var tracker = OrcaAgentStateTracker()
            tracker.ingest(try page([]), now: 0)
            let frame = try page([tree("w", [agent], sidebar: "working")])
            #expect(tracker.ingest(frame, now: 15) == .failed)
            let early = tracker.expireFailureAlertIfNeeded(now: 21.9)
            let expired = tracker.expireFailureAlertIfNeeded(now: 22)
            #expect(!early && expired)
            #expect(tracker.currentState == .running)
            #expect(tracker.ingest(frame, now: 30) == .running)
        }
    }

    @Test func changingFocusOrScopeRefiltersWithoutReplaying() throws {
        var tracker = OrcaAgentStateTracker(scope: .focusedWorkspace)
        tracker.ingest(try page([tree("a", active: true)]), now: 0)
        let background = tree("b", [failed("p")], sidebar: "working")
        #expect(tracker.ingest(try page([tree("a", active: true), background]), now: 1) == .idle)
        #expect(tracker.setScope(.allWorkspaces, now: 1) == .running)
        #expect(tracker.setScope(.focusedWorkspace, now: 1) == .idle)
        #expect(tracker.ingest(try page([tree("b", [failed("p")], active: true, sidebar: "working")]), now: 2) == .running)
        #expect(tracker.ingest(try page([tree("b", [failed("p"), failed("q")], active: true)]), now: 3) == .failed)
        #expect(tracker.ingest(try page([tree("b", [failed("q")])]), now: 4) == .idle)
        tracker.setScope(.allWorkspaces, now: 4)
        #expect(tracker.ingest(try page([tree("b", [failed("z")])]), now: 5) == .failed)
        #expect(tracker.setScope(.focusedWorkspace, now: 5) == .idle)
        #expect(tracker.setScope(.allWorkspaces, now: 5) == .idle)
        #expect(tracker.ingest(try page([tree("b", [failed("new")], archived: true)]), now: 6) == .idle)
    }

    @Test func partialPagesPreserveOmittedWorktreeBaselinesAndSources() throws {
        var tracker = OrcaAgentStateTracker()
        let historic = tree("a", [failed("old"), ["state": "working", "paneKey": "worker"]])
        tracker.ingest(try page([historic]), now: 0)
        let alert = tree("b", [failed("new")])
        #expect(tracker.ingest(try page([alert], truncated: true), now: 1) == .failed)
        let id = try #require(tracker.activeFailureAlert?.id)
        #expect(tracker.ingest(try page([historic], truncated: true), now: 2) == .failed)
        #expect(tracker.activeFailureAlert?.id == id && tracker.isLastSnapshotTruncated)
        #expect(tracker.ingest(try page([tree("b")], truncated: true), now: 3) == .idle)
        #expect(tracker.activeFailureAlert == nil)
        #expect(tracker.ingest(try page([historic, alert]), now: 4) == .failed)
        #expect(!tracker.isLastSnapshotTruncated)
        #expect(tracker.ingest(try page([historic]), now: 5) == .running)
    }

    @Test func resetStartsAFreshBaselineAndDoesNotReuseTimerIDs() throws {
        var tracker = OrcaAgentStateTracker()
        let frame = try page([tree("w", [failed("a")], sidebar: "working")], truncated: true)
        tracker.ingest(try page([]), now: 0)
        #expect(tracker.ingest(frame, now: 1) == .failed)
        let oldID = try #require(tracker.activeFailureAlert?.id)
        tracker.resetBaseline(clearState: false)
        #expect(tracker.currentState == .failed && tracker.activeFailureAlert == nil)
        #expect(tracker.ingest(frame, now: 2) == .running)
        tracker.resetBaseline()
        #expect(tracker.currentState == .idle && !tracker.isLastSnapshotTruncated)
        #expect(tracker.setScope(.allWorkspaces, now: 3) == .idle)
        #expect(tracker.ingest(frame, now: 4) == .running)
        #expect(tracker.ingest(try page([tree("w", [failed("a"), failed("b")])]), now: 5) == .failed)
        let staleTimer = tracker.expireFailureAlertIfNeeded(now: 15, expectedAlertID: oldID)
        #expect(!staleTimer)
    }

    @Test func sharedPaneNameAndPartialPagesKeepDistinctAlertSources() throws {
        var tracker = OrcaAgentStateTracker(scope: .focusedWorkspace)
        tracker.ingest(try page([]), now: 0)
        let a = tree("a", [failed("p")], active: true)
        let b = tree("b", [failed("p")], active: true)
        #expect(tracker.ingest(try page([a, b]), now: 1) == .failed)
        let id = try #require(tracker.activeFailureAlert?.id)
        #expect(tracker.ingest(try page([tree("a", active: true)], truncated: true), now: 2) == .failed)
        #expect(tracker.activeFailureAlert?.id == id)
        #expect(tracker.ingest(try page([tree("b", [failed("p")], archived: true)], truncated: true), now: 3) == .idle)
        #expect(tracker.activeFailureAlert == nil)
    }

    @Test func sidebarWorkingEdgeClearsFailureWhilePreservingSameFrameScopeAndTruncatedBaseline() throws {
        // 1. Next-frame sidebarStatus=="working" clears prior failure, whereas monitoring does not.
        var tracker = OrcaAgentStateTracker()
        tracker.ingest(try page([tree("a"), tree("b")]), now: 0)
        #expect(tracker.ingest(try page([tree("a", [failed("f", start: 1)]), tree("b")]), now: 1) == .failed)
        #expect(tracker.ingest(try page([tree("a", [failed("f", start: 1)]), tree("b", sidebar: "monitoring")]), now: 2) == .failed)
        #expect(tracker.ingest(try page([tree("a", [failed("f", start: 1)]), tree("b", sidebar: "working")]), now: 3) == .running)
        #expect(tracker.activeFailureAlert == nil)

        // 2. Same-frame new failure wins over new sidebar working; staying working does not clear it.
        tracker = OrcaAgentStateTracker()
        tracker.ingest(try page([tree("a"), tree("b")]), now: 0)
        #expect(tracker.ingest(try page([tree("a", [failed("f", start: 1)]), tree("b", sidebar: "working")]), now: 1) == .failed)
        #expect(tracker.ingest(try page([tree("a", [failed("f", start: 1)]), tree("b", sidebar: "working")]), now: 2) == .failed)

        // 3. Truncated page omitting already-working sidebar preserves its baseline.
        #expect(tracker.ingest(try page([tree("a", [failed("f", start: 1)])], truncated: true), now: 3) == .failed)
        #expect(tracker.ingest(try page([tree("a", [failed("f", start: 1)]), tree("b", sidebar: "working")], truncated: true), now: 4) == .failed)

        // 4. Out-of-scope sidebar working under focusedWorkspace does not clear focused failure.
        var focused = OrcaAgentStateTracker(scope: .focusedWorkspace)
        focused.ingest(try page([tree("a", active: true), tree("b")]), now: 0)
        #expect(focused.ingest(try page([tree("a", [failed("f", start: 1)], active: true), tree("b")]), now: 1) == .failed)
        #expect(focused.ingest(try page([tree("a", [failed("f", start: 1)], active: true), tree("b", sidebar: "working")]), now: 2) == .failed)
        #expect(focused.ingest(try page([tree("a", [failed("f", start: 1)], active: true, sidebar: "working"), tree("b", sidebar: "working")]), now: 3) == .running)
    }
}

extension OrcaAgentStateTests {
    private func twoFailures(_ panes: [String] = ["p", "p"]) throws -> OrcaAgentStateTracker {
        var tracker = OrcaAgentStateTracker()
        tracker.ingest(try page([tree("w", active: true)]), now: 0)
        for (index, pane) in panes.enumerated() {
            tracker.ingest(try page([tree("w", [failed(pane, start: index)], active: true)]), now: Double(index + 1))
        }
        return tracker
    }

    @Test func comebackRequiresTwoDistinctEdgesOnTheSuccessfulPaneWithinTTL() throws {
        let success = ["paneKey": " p ", "state": "done"]
        let review = try page([tree("w", [success], unread: true)])
        for (at, expected) in [(600.999, true), (601.0, false)] {
            var tracker = try twoFailures()
            tracker.ingest(review, now: at)
            #expect(tracker.consumeNarrativeEvents() == (expected ? [.comebackReview, .reviewWitnessed] : [.reviewWitnessed]))
            tracker.ingest(review, now: at)
            tracker.ingest(try page([tree("w")]), now: at)
            tracker.ingest(review, now: at)
            #expect(tracker.pendingNarrativeEvents == [.reviewWitnessed])
        }
        var tracker = try twoFailures(["p"])
        let repeatedFailure = try page([tree("w", [failed("p", start: 0)])])
        tracker.ingest(repeatedFailure, now: 2)
        tracker.ingest(repeatedFailure, now: 3)
        tracker.ingest(review, now: 4)
        #expect(tracker.pendingNarrativeEvents == [.reviewWitnessed])
        tracker = try twoFailures()
        tracker.ingest(try page([tree("w", [["paneKey": "q", "state": "done"]], unread: true)]), now: 3)
        #expect(tracker.pendingNarrativeEvents == [.reviewWitnessed])
        tracker.ingest(review, now: 4) // Already in review, but the matching pane just succeeded.
        #expect(tracker.consumeNarrativeEvents() == [.reviewWitnessed, .comebackReview])
    }

    @Test func sidebarComebackRequiresSameTreeAndNoRemainingFailedPane() throws {
        let tracker = try twoFailures(["p", "q"])
        for (id, residual, expected) in [("w", false, true), ("other", false, false), ("w", true, false)] {
            var copy = tracker
            copy.dismissActiveFailureAlert(now: 2)
            copy.ingest(try page([tree(id, residual ? [failed("q", start: 1)] : [], unread: true, sidebar: "done")]), now: 3)
            #expect(copy.currentState == .review)
            #expect(copy.consumeNarrativeEvents() == (expected ? [.comebackReview, .reviewWitnessed] : [.reviewWitnessed]))
        }
        var copy = tracker
        copy.ingest(try page([tree("w", archived: true)]), now: 3)
        copy.ingest(try page([tree("w", unread: true, sidebar: "done")]), now: 4)
        #expect(copy.pendingNarrativeEvents == [.reviewWitnessed])
    }

    @Test func coveredOrOutOfScopeSuccessIsNotReplayedAfterFocusOrPartialPages() throws {
        let success = ["paneKey": "p", "state": "done"]
        let review = tree("w", [success], unread: true, sidebar: "done")
        var tracker = try twoFailures()
        tracker.ingest(try page([review, tree("other", sidebar: "permission")]), now: 3)
        tracker.ingest(try page([tree("other")], truncated: true), now: 4)
        tracker.ingest(try page([review]), now: 5)
        #expect(tracker.pendingNarrativeEvents == [.reviewWitnessed])

        tracker = try twoFailures()
        tracker.setScope(.focusedWorkspace, now: 2)
        tracker.ingest(try page([review]), now: 3)
        tracker.setScope(.allWorkspaces, now: 4)
        tracker.ingest(try page([review]), now: 5)
        #expect(tracker.pendingNarrativeEvents.isEmpty)
        tracker = try twoFailures()
        tracker.resetBaseline(clearState: false)
        tracker.ingest(try page([review]), now: 3)
        #expect(tracker.pendingNarrativeEvents.isEmpty)
    }

    @Test func onlyCompleteAllWorkspaceObservationsQualifyForConcurrency() throws {
        let worker = ["paneKey": "p", "state": "working"]
        var trees = [tree("a", [worker, worker], active: true), tree("b", sidebar: "working"),
                     tree("m", [["state": "working", "workingMode": "monitoring"]]),
                     tree("x", [worker], archived: true)]
        var tracker = OrcaAgentStateTracker()
        tracker.ingest(try page(trees), now: 0)
        #expect(tracker.activeWorkingWorktreeCount == 2 && !tracker.isHighConcurrencyActive)
        trees.append(tree("c", [worker]))
        tracker.ingest(try page(trees, truncated: true), now: 1)
        #expect(tracker.activeWorkingWorktreeCount == 3 && !tracker.isHighConcurrencyActive)
        tracker.ingest(try page(trees), now: 2)
        #expect(tracker.isHighConcurrencyActive)
        tracker.setScope(.focusedWorkspace, now: 2)
        #expect(tracker.activeWorkingWorktreeCount == 1 && !tracker.isHighConcurrencyActive)
    }

    @Test func warmthOnlyOnNaturalExpiryIntoIdle() throws {
        for (sidebar, unread, expectedState) in [(nil, false, PetStateName.idle), ("permission", false, .waiting),
                                                  ("working", false, .running), ("done", true, .review)] {
            var tracker = OrcaAgentStateTracker()
            let other = tree("other", unread: unread, sidebar: sidebar)
            tracker.ingest(try page([tree("w"), other]), now: 0)
            tracker.ingest(try page([tree("w", [failed("p", start: 1)]), other]), now: 1)
            let first = try #require(tracker.activeFailureAlert?.id)
            tracker.ingest(try page([tree("w", [failed("p", start: 2)]), other]), now: 2)
            #expect(tracker.expireFailureAlertIfNeeded(now: 9, expectedAlertID: first) == false)
            #expect(tracker.expireFailureAlertIfNeeded(now: 8.999) == false)
            #expect(tracker.expireFailureAlertIfNeeded(now: 9) == true)
            #expect(tracker.currentState == expectedState)
            #expect(tracker.consumeNarrativeEvents() == (expectedState == .idle ? [.repeatedFailureWarmth] : []))
            #expect(tracker.expireFailureAlertIfNeeded(now: 10) == false)
            #expect(tracker.pendingNarrativeEvents.isEmpty)
        }
    }

    @Test func warmthRetainsIndependentFailuresAcrossWorktreeClosureWithinTTL() throws {
        var tracker = try twoFailures(["p"])
        tracker.ingest(try page([tree("another", [failed("p")])]), now: 3)
        tracker.expireFailureAlertIfNeeded(now: 10)
        #expect(tracker.consumeNarrativeEvents() == [.repeatedFailureWarmth])
    }

    @Test func cancelledAlertOrExpiredHistoryNeverWarms() throws {
        for reason in ["dismiss", "new work", "archive", "delete", "scope", "reset"] {
            var tracker = try twoFailures()
            let stale = try #require(tracker.activeFailureAlert?.id)
            switch reason {
            case "dismiss": tracker.dismissActiveFailureAlert(now: 3)
            case "new work": tracker.ingest(try page([tree("w", [failed("p", start: 1)], sidebar: "working")]), now: 3)
            case "archive": tracker.ingest(try page([tree("w", archived: true)]), now: 3)
            case "delete": tracker.ingest(try page([]), now: 3)
            case "scope":
                tracker.ingest(try page([tree("w", [failed("p", start: 1)])]), now: 3)
                tracker.setScope(.focusedWorkspace, now: 3)
            default: tracker.resetBaseline()
            }
            #expect(tracker.expireFailureAlertIfNeeded(now: 9, expectedAlertID: stale) == false)
            #expect(tracker.pendingNarrativeEvents.isEmpty)
        }
        var tracker = try twoFailures(["p"])
        tracker.ingest(try page([tree("w", [failed("p", start: 2)])]), now: 601)
        tracker.expireFailureAlertIfNeeded(now: 608)
        #expect(tracker.pendingNarrativeEvents.isEmpty)
    }

    @Test func basketClearsOnceOnlyWhenAllUnreadWorktreesWereActuallyRead() throws {
        let full = try page([tree("a", active: true, unread: true), tree("b", unread: true)])
        let partial = try page([tree("a"), tree("b", unread: true)])
        let read = try page([tree("a", active: true), tree("b")])
        for reason in ["read", "truncated", "archive", "delete", "reset", "scope", "busy"] {
            var tracker = OrcaAgentStateTracker()
            tracker.ingest(full, now: 0)
            switch reason {
            case "truncated": tracker.ingest(try page([tree("b")], truncated: true), now: 1)
            case "archive": tracker.ingest(try page([tree("a", archived: true), tree("b", unread: true)]), now: 1)
            case "delete": tracker.ingest(try page([tree("b", unread: true)]), now: 1)
            case "scope": tracker.setScope(.focusedWorkspace, now: 1)
            case "reset": tracker.resetBaseline()
            case "busy": tracker.ingest(try page([tree("a", sidebar: "working"), tree("b")]), now: 1)
            default: tracker.ingest(partial, now: 1)
            }
            tracker.ingest(read, now: 2)
            #expect(tracker.consumeNarrativeEvents() == (reason == "read" ? [.unreadBasketCleared] : []))
            tracker.ingest(read, now: 3)
            #expect(tracker.pendingNarrativeEvents.isEmpty)
        }
    }
}

extension OrcaAgentStateTests {
    private func observeWork(_ trees: [[String: Any]], at now: TimeInterval, truncated: Bool = false,
                             tracker: inout OrcaAgentStateTracker, director: inout PetDirector) throws {
        let previous = tracker.currentState
        let state = tracker.ingest(try page(trees, truncated: truncated), now: now)
        director.noteBaseStateTransition(from: previous, to: state, hasActiveWorking: tracker.activeWorkingWorktreeCount > 0,
            highConcurrencyActive: tracker.isHighConcurrencyActive, isSnapshotTruncated: tracker.isLastSnapshotTruncated,
            fromBaselineReset: false, displayMode: .alwaysOnDesktop, now: now, canStartIdleSequence: state == .idle)
    }

    @Test func partialIdlePageCannotSettleTheObservedWorkSession() throws {
        for count in [1, 3] {
            var tracker = OrcaAgentStateTracker()
            var director = PetDirector(sustainedPostWorkFollowUpProbability: 0)
            let working = (1...count).map { tree(String($0), sidebar: "working") }
            try observeWork(working, at: 0, tracker: &tracker, director: &director)
            try observeWork([tree("D")], at: 15, truncated: true, tracker: &tracker, director: &director)
            #expect(tracker.currentState == .idle && director.activeSequence == nil)
            try observeWork([tree("D")], at: 20, truncated: true, tracker: &tracker, director: &director)
            #expect(director.activeSequence == nil)
            try observeWork([tree("D")], at: 21, tracker: &tracker, director: &director)
            #expect(director.activeSequence == (count == 3 ? .highConcurrencyPostWork : .sustainedPostWork))
            director.noteCurrentStepFinished(now: 22)
            #expect(director.currentStep?.animation == (count == 3 ? .drinking : nil))
            director.cancelAll()
            try observeWork([tree("D")], at: 24, tracker: &tracker, director: &director)
            #expect(director.activeSequence == nil)
        }
    }

    @Test func workingBehindApprovalOrFailureCountsUntilTheCompleteIdleSnapshot() throws {
        let workers = ["A", "B", "C"].map { tree($0, sidebar: "working") }
        for covered in [PetStateName.waiting, .failed] {
            var tracker = OrcaAgentStateTracker()
            var director = PetDirector(sustainedPostWorkFollowUpProbability: 0)
            try observeWork([tree("D")], at: -1, tracker: &tracker, director: &director)
            func cover(_ time: Int) -> [String: Any] {
                covered == .waiting ? tree("D", sidebar: "permission") : tree("D", [failed("p", start: time)])
            }
            try observeWork([cover(-1)], at: -0.5, tracker: &tracker, director: &director)
            #expect(tracker.currentState == covered && tracker.activeWorkingWorktreeCount == 0)
            try observeWork(workers + [cover(0)], at: 0, tracker: &tracker, director: &director)
            try observeWork(workers + [cover(10)], at: 10, tracker: &tracker, director: &director)
            #expect(tracker.currentState == covered && director.activeSequence == nil)
            try observeWork([workers[0], tree("B"), tree("C"), tree("D")], at: 12, tracker: &tracker, director: &director)
            #expect(tracker.currentState == .running && !tracker.isHighConcurrencyActive)
            try observeWork([tree("A"), tree("B"), tree("C"), tree("D")], at: 15, tracker: &tracker, director: &director)
            #expect(director.activeSequence == .highConcurrencyPostWork)
            director.noteCurrentStepFinished(now: 16)
            #expect(director.currentStep?.animation == .drinking)
        }
    }

    @Test func unchangedSuccessfulPaneCannotBorrowAnotherPanesNewUnread() throws {
        func success(_ pane: String, _ start: Int?) -> [String: Any] {
            var result: [String: Any] = ["paneKey": pane, "state": "done"]
            result["stateStartedAt"] = start
            return result
        }
        let residual = failed("r", start: 0)
        let qWorking = ["paneKey": "q", "state": "working"]
        let qDone = success("q", 4)
        for (first, next, shouldCelebrate) in [(3, 3, false), (3, 5, true), (nil, nil, false),
                                               (nil, 5, false), (3, nil, false)] as [(Int?, Int?, Bool)] {
            var tracker = OrcaAgentStateTracker()
            tracker.ingest(try page([tree("A", [residual])]), now: 0)
            tracker.ingest(try page([tree("A", [failed("p", start: 1), residual])]), now: 2.5)
            tracker.ingest(try page([tree("A", [failed("p", start: 2), residual])]), now: 5)
            tracker.ingest(try page([tree("A", [success("p", first), qWorking, residual])]), now: 7.5)
            tracker.ingest(try page([tree("other")], truncated: true), now: 8)
            let finished = try page([tree("A", [success("p", next), qDone, residual], unread: true, sidebar: "done")])
            tracker.ingest(finished, now: 10)
            #expect(tracker.currentState == .review)
            #expect(tracker.consumeNarrativeEvents() == (shouldCelebrate ? [.comebackReview, .reviewWitnessed] : [.reviewWitnessed]))
            tracker.ingest(finished, now: 12)
            #expect(tracker.pendingNarrativeEvents.isEmpty)
        }

        // A genuinely new success on p still matches the two failures, even with r present.
        var tracker = OrcaAgentStateTracker()
        tracker.ingest(try page([tree("A", [residual])]), now: 0)
        for t in 1...2 {
            tracker.ingest(try page([tree("A", [failed("p", start: t), residual])]), now: Double(t))
        }
        tracker.ingest(try page([tree("A", [success("p", 3), residual], unread: true)]), now: 3)
        #expect(tracker.consumeNarrativeEvents() == [.comebackReview, .reviewWitnessed])
    }

    @Test func consumingPaneOrSidebarComebackKeepsOnlyUnexpiredGlobalWarmth() throws {
        for sidebarMatch in [false, true] {
            for failureAt in [12.5, 605.0] {
                var tracker = OrcaAgentStateTracker()
                tracker.ingest(try page([tree("A")]), now: 0)
                tracker.ingest(try page([tree("A", [failed("p", start: 1)])]), now: 2.5)
                tracker.ingest(try page([tree("A", [failed(sidebarMatch ? "q" : "p", start: 2)])]), now: 5)
                let pane: [[String: Any]] = sidebarMatch ? [] : [["paneKey": "p", "state": "done"]]
                let review = try page([tree("A", pane, unread: true, sidebar: sidebarMatch ? "done" : nil)])
                tracker.ingest(review, now: 7.5)
                #expect(tracker.consumeNarrativeEvents() == [.comebackReview, .reviewWitnessed])
                tracker.ingest(try page([tree("A")]), now: 9)
                tracker.ingest(review, now: 10)
                #expect(tracker.consumeNarrativeEvents() == [.reviewWitnessed])
                tracker.ingest(try page([tree("A"), tree("B", [failed("r", start: 4)])]), now: failureAt)
                tracker.expireFailureAlertIfNeeded(now: failureAt + 7)
                #expect(tracker.currentState == .idle)
                #expect(tracker.consumeNarrativeEvents() == (failureAt == 12.5 ? [.repeatedFailureWarmth] : []))
            }
        }
    }

    @Test func readingDuringComebackJumpImmediatelyHandsOffToIdleOrBasketWave() throws {
        let manifest = try AssetResolver.loadAssets(overrideDirectory: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Assets")).manifest
        for two in [false, true] {
            var tracker = try twoFailures()
            var director = PetDirector()
            var controller = PetStateController(baseState: tracker.currentState)
            var animator = SpriteAnimator(manifest: manifest)
            func apply(_ unread: Bool, now: TimeInterval) throws {
                let p = ["paneKey": "p", "state": "done"]
                let rows = [tree("w", [p], unread: unread)] + (two ? [tree("B", unread: unread, sidebar: "done")] : [])
                try observeWork(rows, at: now, tracker: &tracker, director: &director)
                if controller.baseState != tracker.currentState { controller.setBaseState(tracker.currentState) }
                for event in tracker.consumeNarrativeEvents() {
                    director.handleOrcaEvent(event, baseState: tracker.currentState, displayMode: .alwaysOnDesktop,
                                             canStartSequence: true, now: now)
                }
                controller.setDirectorStep(director.currentStep)
                controller.applyPresentation(to: &animator)
            }
            if two {
                try observeWork([tree("w"), tree("B", unread: true, sidebar: "done")], at: 6,
                                tracker: &tracker, director: &director)
                controller.setBaseState(tracker.currentState)
                controller.applyPresentation(to: &animator)
                #expect(animator.state == .review && director.currentStep == nil)
            }
            try apply(true, now: 7.5)
            let comeback = try #require(director.currentStep)
            for _ in 0..<10 { animator.advanceFrame() }
            #expect(animator.state == .cheerJump && animator.frameIndex == 10)
            try apply(true, now: 8)
            #expect(animator.state == .cheerJump && animator.frameIndex == 10)
            try apply(false, now: 8.1)
            #expect(controller.baseState == .idle && director.activeSequence == (two ? .unreadBasketCleared : nil))
            #expect(animator.state == (two ? .waving : .idle))
            controller.setDirectorStep(comeback)
            #expect(controller.directorStep == director.currentStep)
        }
    }
}
