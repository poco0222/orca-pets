import AppKit
@testable import MikoPet
import MikoPetCore
import Testing
import MikoVideoCore
@testable import MikoVideo

@Suite(.serialized)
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

    @MainActor @Test func liveEdgesPreferencesAndRealMenus() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await MikoVideoFixture.writeShortPack(at: root)
        let scene = try VideoTestDesktop(pack: root)
        defer { scene.close() }
        let app = scene.app, prefs = scene.prefs
        let model = try #require(app.settingsController(on: nil)?.model)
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
        #expect(scene.app.currentAnimation == .failed)
        try send(failure(2))
        #expect(scene.app.currentAnimation == .rainShelter)
        try send(review)
        try send(review)
        #expect(scene.app.currentAnimation == .cheerJump)
        #expect(prefs.companionJournal.completionsWitnessed == 1 && prefs.companionJournal.comebacksWitnessed == 1)
        try send([])
        scene.view.onHoverEnter?()
        scene.view.onHoverEnter?()
        scene.view.onHoverExit?()
        #expect(prefs.companionJournal.headPats == 1)
        try send((0..<3).map { ["worktreeId": "job\($0)", "sidebarStatus": "working"] })
        scene.clock.now += 12
        try send([])
        try await waitForVideo { scene.app.currentAnimation == .drinking && prefs.companionJournal.drinksShared == 1 }
        scene.refresh()
        #expect(prefs.companionJournal.drinksShared == 1)
        let before = prefs.companionJournal
        #expect(model.snapshot.journal == before)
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
            model.send(.language(language))
            let strings = model.snapshot.strings
            let statusMenu = NSMenu()
            app.menuNeedsUpdate(statusMenu)
            for menu in [statusMenu, try #require(scene.view.onRequestContextMenu?())] {
                #expect(menu.items.allSatisfy { $0.submenu == nil })
                #expect(menu.item(withTitle: strings[.openSettings])?.keyEquivalent == ",")
                #expect(menu.items.last?.title == strings.quitMikoPet)
            }
        }
        model.send(.audioHint(false))
        #expect(!prefs.isAudioHintEnabled && !model.snapshot.audioHintEnabled)
        model.send(.recordJournal(false))
        #expect(!prefs.isCompanionJournalEnabled && !model.snapshot.journal.isEnabled)
        scene.view.onHoverEnter?()
        scene.refresh()
        #expect(prefs.companionJournal.headPats == before.headPats)
        model.send(.clearJournal)
        #expect(model.snapshot.journal == .init(isEnabled: false))
        #expect(prefs.companionJournal == .init(isEnabled: false))
        let remaining = try #require(scene.defaults.persistentDomain(forName: scene.suite))
        #expect(remaining.keys.filter { $0.hasPrefix("mikoPet.journal.") } == ["mikoPet.journal.isEnabled"])
        #expect(prefs.hasGreetingHistory && model.snapshot.hasGreetingHistory)
        model.send(.clearGreetingHistory)
        #expect(!prefs.hasGreetingHistory && !model.snapshot.hasGreetingHistory)
    }

    @MainActor @Test(arguments: [36, 72])
    func dockHiddenPreviewPreservesJournalAndPendingGreeting(hoursAway: Int) throws {
        let lastVisit = Date().addingTimeInterval(-TimeInterval(hoursAway * 3600))
        let scene = try VideoTestDesktop(mode: .dockToOrca, lastPresence: lastVisit)
        defer { scene.close() }
        let app = scene.app, prefs = scene.prefs
        let settings = try #require(app.settingsController(on: nil))
        let model = settings.model
        let savedOrigin = CGPoint(x: 306, y: 300)
        prefs.desktopOrigin = savedOrigin
        let item = try #require(model.snapshot.catalog?.items.first)
        let origin = scene.panel.frame.origin
        model.send(.preview(item))
        #expect(model.snapshot.preview == item && scene.app.currentAnimation == .idle)
        #expect(scene.panel.frame.origin == origin && prefs.companionJournal == .init())
        settings.selectPage(.general)
        #expect(model.snapshot.preview == nil && settings.preview.video.slotCount == 0)
        #expect(prefs.lastVisibleTimestamp == lastVisit.timeIntervalSince1970)
        prefs.displayMode = .alwaysOnDesktop
        scene.refresh()
        #expect(scene.panel.frame.origin == savedOrigin)
        #expect(model.snapshot.journal.companionDays == 1 && model.snapshot.journal.headPats == 0)
        #expect(model.snapshot.displayedState == (hoursAway >= 48 ? .jumping : .stretching))
        #expect(prefs.lastVisibleTimestamp != lastVisit.timeIntervalSince1970)
    }

    @MainActor private func provokePouting(in scene: VideoTestDesktop) throws {
        let point = CGPoint(x: 500, y: 400)
        for _ in 0..<2 {
            scene.view.onDragBegan?(5, .zero, 5)
            for x in [30.0, 5, 30, 5, 30] { scene.view.onDragMoved?(point, x) }
            scene.app.handleDragEnded(finalOrigin: point, precomputedDockResolution: (.notRunning, scene.screens, .notRunning))
        }
        #expect(scene.app.currentAnimation == .pouting)
    }

    @MainActor @Test func poutingExpiresWithItsNormalRelease() throws {
        let scene = try VideoTestDesktop()
        defer { scene.close() }
        try provokePouting(in: scene)
        scene.clock.now += 15
        try #require(scene.app.poutingTimer).fire()
        #expect(scene.app.currentAnimation == .idle && scene.app.poutingTimer == nil)
    }

    @MainActor @Test func soothingHeadPatIsCountedOnce() async throws {
        let scene = try VideoTestDesktop()
        defer { scene.close() }
        try provokePouting(in: scene)
        let bounds = scene.view.bounds
        scene.panel.cursor = CGPoint(x: bounds.width * (189.0 / 384.0), y: bounds.height * (1 - 131.0 / 384.0))
        try await waitForVideo { scene.view.video?.zone(at: scene.panel.cursor) == .head }
        scene.view.refreshHeadHover()
        scene.clock.now += 2
        try #require(scene.app.poutingTimer).fire()
        scene.view.refreshHeadHover()
        #expect(scene.app.currentAnimation == .petted && scene.prefs.companionJournal.headPats == 1)
    }
}
