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

    @Test func legacyDefaultsMigrateWithoutLosingCountersOrGreetingHistory() throws {
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(5, forKey: "mikoPet.journal.companionDays")
        defaults.set(12, forKey: "mikoPet.journal.headPats")
        defaults.set("2026-12-08", forKey: "mikoPet.journal.lastCountedDayKey")
        let prefs = PetPreferences(defaults: defaults)
        let date = TimeCompanionTests.date(hour: 16), calendar = TimeCompanionTests.calendar
        prefs.recordVisiblePresence(at: date, calendar: calendar)
        #expect(prefs.companionJournal == .init(companionDays: 5, lastCountedDayKey: "2026-12-08", headPats: 12))
        prefs.recordJournal { $0.record(.ritual(.afternoonTea), at: date, calendar: calendar) }
        let reopened = PetPreferences(defaults: defaults)
        #expect(reopened.companionJournal.companionDays == 5 && reopened.companionJournal.headPats == 12)
        #expect(reopened.companionJournal.ritualsCompleted == 1 && reopened.companionDayLedger.completedRituals == [.afternoonTea])
        #expect(reopened.lastVisibleTimestamp == date.timeIntervalSince1970)
        reopened.clearGreetingHistory()
        #expect(!reopened.hasGreetingHistory && reopened.companionJournal.ritualsCompleted == 1)
        reopened.recordVisiblePresence(at: date, calendar: calendar)
        reopened.clearCompanionJournal()
        #expect(reopened.companionJournal == .init() && reopened.hasGreetingHistory)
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
        #expect(Set(journalKeys.keys) == ["mikoPet.journal.snapshot"])
        let journalData = try #require(journalKeys["mikoPet.journal.snapshot"] as? Data)
        let journalFields = try #require(JSONSerialization.jsonObject(with: journalData) as? [String: Any])
        #expect(Set(journalFields.keys) == ["isEnabled", "companionDays", "lastCountedDayKey",
            "headPats", "completionsWitnessed", "comebacksWitnessed", "drinksShared", "breaksTaken",
            "ritualsCompleted", "dayLedger"])
        let persistedLedger = try #require(journalFields["dayLedger"] as? [String: Any])
        #expect(Set(persistedLedger.keys) == ["dayKey", "activePhases", "headPats", "completionsWitnessed",
                                             "comebacksWitnessed", "breaksTaken", "completedRituals"])
        #expect((persistedLedger["dayKey"] as? String)?.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil)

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

    @MainActor @Test func busyMidnightKeepsGreetingUntilIdleAndRollsTheLedger() throws {
        let calendar = TimeCompanionTests.calendar
        var date = TimeCompanionTests.date(hour: 23, minute: 59)
        let initial = date
        let scene = try VideoTestDesktop(lastPresence: date, wallNow: { date }, localCalendar: { calendar })
        defer { scene.close() }
        let app = scene.app, prefs = scene.prefs
        let model = try #require(app.settingsController(on: nil)?.model)
        try app.handlePollEvent(.snapshot(snapshot([["worktreeId": "job", "sidebarStatus": "working"]])))
        #expect(model.snapshot.baseState == .running)

        date = TimeCompanionTests.date(9, hour: 0)
        app.handleCalendarDayChanged()
        #expect(model.snapshot.dayLedger.dayKey == "2026-12-09")
        #expect(model.snapshot.dayLedger.activePhases == [.lateNight])
        #expect(prefs.lastVisibleTimestamp == initial.timeIntervalSince1970 && app.currentAnimation == .running)

        try app.handlePollEvent(.snapshot(snapshot([])))
        #expect(app.currentAnimation == .stretching)
        #expect(prefs.lastVisibleTimestamp == date.timeIntervalSince1970)
        date = date.addingTimeInterval(60)
        app.handleCalendarDayChanged()
        #expect(prefs.lastVisibleTimestamp == date.addingTimeInterval(-60).timeIntervalSince1970)
    }

    @MainActor @Test(arguments: [DailyRitualKind.morningGreeting, .afternoonTea, .nightWatchCheer])
    func bothMenusStartRitualsAndOnlyNaturalFinishCounts(_ ritual: DailyRitualKind) async throws {
        let hour = switch ritual {
        case .morningGreeting: 6
        case .afternoonTea: 16
        case .nightWatchCheer: 23
        }
        let date = TimeCompanionTests.date(hour: hour), calendar = TimeCompanionTests.calendar
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await MikoVideoFixture.writeShortPack(at: root, frames: 12)
        let scene = try VideoTestDesktop(lastPresence: date, pack: root, wallNow: { date }, localCalendar: { calendar })
        defer { scene.close() }
        let model = try #require(scene.app.settingsController(on: nil)?.model)
        #expect(!model.snapshot.bubbles && model.snapshot.availableRitual == ritual)
        let menu = NSMenu()
        scene.app.populateUnifiedStatusMenu(menu, refreshFromMonitor: false)
        let strings = model.snapshot.strings
        let title = strings.ritualTitle(ritual)
        let statusItem = try #require(menu.item(withTitle: title))
        let contextMenu = try #require(scene.view.onRequestContextMenu?())
        let contextItem = try #require(contextMenu.item(withTitle: title))
        let item = ritual == .afternoonTea ? contextItem : statusItem
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(scene.app.currentAnimation == ritual.animation)
        #expect(scene.prefs.companionJournal.ritualsCompleted == 0)
        try await waitForVideo { scene.prefs.companionJournal.ritualsCompleted == 1 }
        #expect(scene.prefs.companionDayLedger.completedRituals == [ritual])
        #expect(scene.prefs.companionJournal.drinksShared == 0 && scene.app.currentAnimation == .idle)
        scene.app.populateUnifiedStatusMenu(menu, refreshFromMonitor: false)
        let completed = try #require(menu.item(withTitle: strings.ritualTitle(ritual, completed: true)))
        #expect(completed.action == nil && !completed.isEnabled)
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(scene.app.currentAnimation == .idle && scene.prefs.companionJournal.ritualsCompleted == 1)
    }

    @MainActor @Test(arguments: ["waiting", "failed", "working", "drag", "hidden", "locked", "asleep", "break"])
    func interruptedTeaDoesNotCountOrBecomeAutoTea(_ interruption: String) async throws {
        let date = TimeCompanionTests.date(hour: 16), calendar = TimeCompanionTests.calendar
        let scene = try VideoTestDesktop(lastPresence: date, wallNow: { date }, localCalendar: { calendar })
        defer { scene.close() }
        let app = scene.app, prefs = scene.prefs
        let video = try #require(scene.view.video)
        let model = try #require(app.settingsController(on: nil)?.model)
        let menu = NSMenu()
        app.populateMenu(menu)
        let title = model.snapshot.strings.ritualTitle(.afternoonTea)
        let item = try #require(menu.item(withTitle: title))
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        try await waitForVideo { video.displayedMedia?.path == "clips/drinking-tea.mov" }
        let tea = try #require(video.activeCommand)
        #expect(!tea.shouldLoop && prefs.companionJournal.drinksShared == 0)
        let cut: PetStateName
        switch interruption {
        case "waiting", "working":
            let status = interruption == "waiting" ? "permission" : "working"
            try app.handlePollEvent(.snapshot(snapshot([["worktreeId": "job", "sidebarStatus": status]])))
            cut = interruption == "waiting" ? .waiting : .running
        case "failed":
            try app.handlePollEvent(.snapshot(snapshot([])))
            try app.handlePollEvent(.snapshot(snapshot([[
                "worktreeId": "job", "agents": [["paneKey": "pane", "state": "done", "mainAgent": ["outcome": "failure"]]]
            ]])))
            cut = .failed
        case "drag":
            scene.view.onDragBegan?(6, .zero, 0)
            cut = .dragged
        case "hidden":
            model.send(.showMiko(false))
            cut = .idle
        case "locked":
            scene.tracker.setScreenLocked(true)
            scene.refresh()
            cut = .idle
        case "asleep":
            scene.tracker.setSystemAsleep(true)
            scene.refresh()
            cut = .idle
        default:
            app.triggerBreakPreview()
            cut = .remindWater
        }
        #expect(app.currentAnimation == cut)
        video.onFinished?(tea)
        #expect(prefs.companionDayLedger.completedRituals.isEmpty && prefs.companionJournal.ritualsCompleted == 0)
        #expect(prefs.companionJournal.drinksShared == 0)
        app.populateMenu(menu)
        #expect(menu.item(withTitle: title) == nil)
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(app.currentAnimation == cut && prefs.companionJournal.ritualsCompleted == 0)
    }

    @MainActor @Test func headContextMenuStartsRitualWithoutStationaryHoverInterruptingIt() async throws {
        let date = TimeCompanionTests.date(hour: 8), calendar = TimeCompanionTests.calendar
        let scene = try VideoTestDesktop(lastPresence: date, wallNow: { date }, localCalendar: { calendar })
        defer { scene.close() }
        let view = scene.view
        let video = try #require(view.video)
        let head = CGPoint(x: view.bounds.width * (189.0 / 384.0), y: view.bounds.height * (1 - 131.0 / 384.0))
        func movePointer(to point: CGPoint) throws {
            scene.panel.cursor = view.convert(point, to: nil)
            let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: scene.panel.cursor, modifierFlags: [],
                timestamp: 0, windowNumber: scene.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
            view.mouseMoved(with: event)
        }
        try await waitForVideo { video.zone(at: head) == .head }
        try movePointer(to: head)
        #expect(scene.app.currentAnimation == .petted && scene.prefs.companionJournal.headPats == 1)

        let title = AppStrings(language: scene.prefs.language.resolved()).ritualTitle(.morningGreeting)
        let statusMenu = NSMenu()
        scene.app.populateUnifiedStatusMenu(statusMenu, refreshFromMonitor: false)
        #expect(statusMenu.item(withTitle: title)?.action != nil)
        let contextMenu = try #require(view.onRequestContextMenu?())
        let item = try #require(contextMenu.item(withTitle: title))
        #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
        #expect(scene.app.currentAnimation == .waving && scene.prefs.companionJournal.ritualsCompleted == 0)
        view.refreshHeadHover()
        try movePointer(to: head)
        #expect(scene.app.currentAnimation == .waving && scene.prefs.companionJournal.headPats == 1)
        try await waitForVideo { scene.prefs.companionJournal.ritualsCompleted == 1 }
        #expect(scene.prefs.companionDayLedger.completedRituals == [.morningGreeting])
        #expect(scene.app.currentAnimation == .idle && scene.prefs.companionJournal.headPats == 1)

        let moveWithinHead = CGPoint(x: head.x + 4, y: head.y)
        try await waitForVideo { video.activeCommand?.reason == .idle && video.zone(at: moveWithinHead) == .head }
        try movePointer(to: moveWithinHead)
        #expect(scene.app.currentAnimation == .petted && scene.prefs.companionJournal.headPats == 2)
    }

    @MainActor @Test func activeBreakCardStillGatesTheatreAfterBeckonFinishes() async throws {
        let date = TimeCompanionTests.date(hour: 16), calendar = TimeCompanionTests.calendar
        let scene = try VideoTestDesktop(lastPresence: date, wallNow: { date }, localCalendar: { calendar })
        defer { scene.close() }
        let app = scene.app
        let video = try #require(scene.view.video)
        app.triggerBreakPreview()
        try await waitForVideo { video.activeCommand?.reason == .remindWater }
        let beckon = try #require(video.activeCommand)
        video.onFinished?(beckon)
        #expect(app.currentAnimation == .idle && app.isBreakCardShown)
        app.syncIdleCompanion(advanceNow: true)
        #expect(app.currentAnimation == .idle)
        let model = try #require(app.settingsController(on: nil)?.model)
        let menu = NSMenu()
        app.populateMenu(menu)
        #expect(menu.item(withTitle: model.snapshot.strings.ritualTitle(.afternoonTea)) == nil)
    }

    @MainActor @Test func interruptsBeforeFirstSipDoNotMakeActiveTeaCountAsGrumpiness() async throws {
        let date = TimeCompanionTests.date(hour: 16), calendar = TimeCompanionTests.calendar
        let scene = try VideoTestDesktop(lastPresence: date, wallNow: { date }, localCalendar: { calendar })
        defer { scene.close() }
        let video = try #require(scene.view.video)
        for _ in 0..<2 {
            let menu = NSMenu()
            scene.app.populateMenu(menu)
            let item = try #require(menu.items.first { $0.representedObject as? String == DailyRitualKind.afternoonTea.rawValue })
            #expect(NSApp.sendAction(try #require(item.action), to: item.target, from: item))
            try await waitForVideo { video.displayedMedia?.path == "clips/drinking-tea.mov" }
            let media = try #require(video.displayedMedia)
            #expect(media.seconds < 76.0 / 24)
            scene.view.onVideoClick?(.body)
            try await waitForVideo { scene.app.currentAnimation == .idle }
        }
        #expect(scene.app.poutingTimer == nil)
        #expect(scene.prefs.companionJournal.ritualsCompleted == 0 && scene.prefs.companionJournal.drinksShared == 0)
    }
}
