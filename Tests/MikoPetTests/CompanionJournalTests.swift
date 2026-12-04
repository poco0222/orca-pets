import AppKit
@testable import MikoPet
import MikoPetCore
import Testing

struct CompanionJournalTests {
    private func snapshot(_ rows: [[String: Any]], truncated: Bool = false) throws -> OrcaWorktreePSSnapshot {
        let data = try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["truncated": truncated, "worktrees": rows]])
        return try OrcaWorktreePSParser.decode(data)
    }

    @Test func localDayCountersSwitchAndClear() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: -8 * 3600))
        var journal = CompanionJournalSnapshot()
        let date = Date(timeIntervalSince1970: 8 * 3600 - 1)
        journal.recordVisibleDay(at: date, calendar: calendar)
        journal.recordVisibleDay(at: date, calendar: calendar)
        #expect(journal.companionDays == 1 && journal.lastCountedDayKey == "1969-12-31")
        func record(_ journal: inout CompanionJournalSnapshot) {
            journal.recordVisibleDay(at: date.addingTimeInterval(1), calendar: calendar)
            journal.recordHeadPat()
            journal.recordCompletionWitnessed()
            journal.recordComebackWitnessed()
            journal.recordDrinkShared()
        }
        record(&journal)
        #expect(journal == .init(companionDays: 2, lastCountedDayKey: "1970-01-01", headPats: 1, completionsWitnessed: 1,
                                 comebacksWitnessed: 1, drinksShared: 1))
        journal.isEnabled = false
        let saved = journal
        record(&journal)
        journal.recordVisibleDay(at: date, calendar: calendar)
        #expect(journal == saved)
        #expect(try JSONDecoder().decode(CompanionJournalSnapshot.self, from: JSONEncoder().encode(journal)) == saved)
        journal.clear()
        #expect(journal == .init(isEnabled: false))
    }

    @Test func onlyNewCompleteScopedReviewsCount() throws {
        var tracker = OrcaAgentStateTracker()
        func row(_ id: String, active: Bool = true, archived: Bool = false) -> [String: Any] {
            ["worktreeId": id, "isActive": active, "isArchived": archived, "unread": true, "sidebarStatus": "done"]
        }
        let both = try snapshot([row("a"), row("b", active: false), row("old", archived: true)])
        tracker.ingest(try snapshot([], truncated: true), now: 0)
        tracker.ingest(both, now: 1)
        #expect(tracker.consumeNarrativeEvents().isEmpty)
        tracker.ingest(try snapshot([]), now: 2)
        tracker.ingest(both, now: 3)
        #expect(tracker.consumeNarrativeEvents() == [.reviewWitnessed, .reviewWitnessed])
        tracker.ingest(both, now: 4)
        tracker.ingest(try snapshot([row("new")], truncated: true), now: 5)
        tracker.ingest(try snapshot([row("a"), row("new")]), now: 6)
        #expect(tracker.consumeNarrativeEvents().isEmpty)
        tracker.setScope(.focusedWorkspace, now: 7)
        tracker.ingest(both, now: 8)
        tracker.setScope(.allWorkspaces, now: 9)
        tracker.ingest(both, now: 10)
        #expect(tracker.consumeNarrativeEvents().isEmpty)
        tracker.resetBaseline()
        tracker.ingest(both, now: 11)
        #expect(tracker.consumeNarrativeEvents().isEmpty)
    }

    @MainActor @Test func liveEdgesPreferencesAndRealMenus() throws {
        let scene = try M10Desktop()
        defer { scene.close() }
        let app = scene.app, prefs = scene.prefs
        func send(_ rows: [[String: Any]]) throws {
            scene.clock.now += 1
            app.handlePollEvent(.snapshot(try snapshot(rows)))
        }
        let worktree = "/private/fictional/workspace-name"
        func failure(_ start: Int) -> [[String: Any]] {
            [["worktreeId": worktree, "agents": [["paneKey": "pane", "state": "done", "stateStartedAt": start, "mainAgent": ["outcome": "failure"]]]]]
        }
        let review: [[String: Any]] = [["worktreeId": worktree, "unread": true, "sidebarStatus": "done", "agents": [["paneKey": "pane", "state": "done"]]]]
        try send([])
        try send(failure(1))
        for _ in 0..<8 { try #require(app.frameTimer).fire() }
        #expect(scene.view.displayedState == .failed)
        try send(failure(2))
        #expect(scene.view.displayedState == .rainShelter)
        try send(review)
        try send(review)
        #expect(scene.view.displayedState == .cheerJump)
        #expect(prefs.companionJournal.completionsWitnessed == 1 && prefs.companionJournal.comebacksWitnessed == 1)
        try send([])
        scene.view.onHoverEnter?()
        scene.view.onHoverEnter?()
        scene.view.onHoverExit?()
        #expect(prefs.companionJournal.headPats == 1)
        try send((0..<3).map { ["worktreeId": "job\($0)", "sidebarStatus": "working"] })
        scene.clock.now += 12
        try send([])
        for _ in 0..<50 where prefs.companionJournal.drinksShared == 0 { try #require(app.frameTimer).fire() }
        scene.refresh()
        #expect(prefs.companionJournal.drinksShared == 1)
        let before = prefs.companionJournal
        let domain = try #require(scene.defaults.persistentDomain(forName: scene.suite))
        let journalKeys = domain.filter { $0.key.hasPrefix("mikoPet.journal.") }
        #expect(Set(journalKeys.keys.map { String($0.dropFirst("mikoPet.journal.".count)) }) ==
            ["companionDays", "headPats", "completionsWitnessed", "comebacksWitnessed", "drinksShared", "lastCountedDayKey"])
        for (key, value) in journalKeys {
            if key.hasSuffix("lastCountedDayKey") {
                #expect((value as? String)?.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil)
            } else { #expect(value is NSNumber) }
        }

        for language in [AppLanguage.zhHans, .en] {
            prefs.language = language
            let strings = AppStrings(language: language.resolved())
            let statusMenu = NSMenu()
            app.menuNeedsUpdate(statusMenu)
            for menu in [statusMenu, try #require(scene.view.onRequestContextMenu?())] {
                let root = try #require(menu.item(withTitle: strings.companionJournal))
                let journal = try #require(root.submenu)
                #expect(menu.index(of: root) == menu.indexOfItem(withTitle: strings.clearGreetingHistory) + 1)
                #expect(menu.items.last?.title == strings.quitMikoPet)
                #expect(journal.items.prefix(5).map(\.title) == strings.journalStatistics(before))
                #expect(journal.items.prefix(5).allSatisfy { !$0.isEnabled && $0.action == nil })
                #expect(journal.items[5].isSeparatorItem && journal.items[6].title == strings.recordCompanionJournal)
                #expect(journal.items[6].state == .on && journal.items[7].title == strings.clearCompanionJournal)
                #expect(journal.numberOfItems == 8)
            }
        }
        let menu = NSMenu()
        app.menuNeedsUpdate(menu)
        let journal = try #require(menu.item(withTitle: "Companion Journal")?.submenu)
        journal.performActionForItem(at: 6)
        #expect(!prefs.isJournalEnabled)
        scene.view.onHoverEnter?()
        scene.refresh()
        #expect(prefs.companionJournal.headPats == before.headPats)
        journal.performActionForItem(at: 7)
        #expect(prefs.companionJournal == .init(isEnabled: false))
        let remaining = try #require(scene.defaults.persistentDomain(forName: scene.suite))
        #expect(remaining.keys.filter { $0.hasPrefix("mikoPet.journal.") } == ["mikoPet.journal.isEnabled"])
        #expect(prefs.hasGreetingHistory)
    }

    @MainActor @Test func soothingHeadPatIsCountedOnce() throws {
        let scene = try M10Desktop()
        defer { scene.close() }
        let point = CGPoint(x: 500, y: 400)
        for _ in 0..<2 {
            scene.view.onDragBegan?(5, .zero, 5)
            for x in [30.0, 5, 30, 5, 30] { scene.view.onDragMoved?(point, x == 30 ? 25 : -25, x) }
            scene.app.handleDragEnded(finalOrigin: point, precomputedDockResolution: (.notRunning, scene.screens, .notRunning))
            for _ in 0..<40 where scene.view.displayedState == .landing { try #require(scene.app.frameTimer).fire() }
        }
        #expect(scene.view.displayedState == .pouting)
        for _ in 0..<10 { try #require(scene.app.frameTimer).fire() }
        scene.panel.cursor = CGPoint(x: 189.0 / 3, y: 128 - 131.0 / 3)
        scene.view.refreshHeadHover()
        scene.clock.now += 2
        try #require(scene.app.poutingTimer).fire()
        scene.view.refreshHeadHover()
        #expect(scene.view.displayedState == .petted && scene.prefs.companionJournal.headPats == 1)
    }
}
