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
