import AppKit
import Foundation
import MikoPetCore
@testable import MikoSpeedCore
@testable import MikoPet
import Testing

@MainActor
@Suite("Token speed UI, menu integration, preferences, and lifecycle")
struct SpeedPresentationTests {
    private final class StubTracker: OrcaWindowTracker {
        var locked = false
        var asleep = false

        override var isScreenLocked: Bool { locked }
        override var isSystemAsleep: Bool { asleep }
        override func currentOrcaProcessStatus() -> OrcaProcessStatus { .notRunning }
        override func currentScreens() -> [ScreenMetrics] {
            [ScreenMetrics(frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                           visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                           isPrimary: true)]
        }
        override func startObserving() {}
        override func stopObserving() {}
        override func setFollowPollingEnabled(_ enabled: Bool) {}
    }

    private func makePreferences() throws -> (PetPreferences, UserDefaults, String) {
        let suite = "MikoPet.SpeedPresentationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        return (PetPreferences(defaults: defaults), defaults, suite)
    }

    private func sampleSnapshot() -> SpeedSnapshot {
        let root = SpeedAgentSummary(
            id: "cx-1",
            source: .codex,
            host: "local",
            model: "gpt-6.2-sol",
            effort: "xhigh",
            effortFilled: 4,
            effortTotal: 6,
            speedTier: "fast",
            sessionKey: "codex:local:root",
            parentSessionKey: nil,
            subagentName: nil,
            depth: 0,
            isSubagent: false,
            isLastChild: false,
            ancestorHasNextSibling: [],
            phase: .generating,
            liveOutputRate: 72.4,
            lastTurnRate: 68.0,
            lastTurnTokens: 340,
            lastTurnDurationMs: 5_000,
            lastActivityMs: 10_000
        )
        let child = SpeedAgentSummary(
            id: "cc-2",
            source: .claudeCode,
            host: "remote-vm",
            model: "claude-opus-5-5",
            effort: "high",
            effortFilled: 3,
            effortTotal: 5,
            speedTier: nil,
            sessionKey: "claude:remote-vm:sub",
            parentSessionKey: "codex:local:root",
            subagentName: "worker-1",
            depth: 1,
            isSubagent: true,
            isLastChild: true,
            ancestorHasNextSibling: [],
            phase: .tools,
            liveOutputRate: 0,
            lastTurnRate: 45.2,
            lastTurnTokens: 180,
            lastTurnDurationMs: 4_000,
            lastActivityMs: 9_000
        )
        let last = SpeedLastTurnSummary(
            source: .codex,
            host: "local",
            model: "gpt-6.2-sol",
            outputTokens: 340,
            durationMs: 5_000,
            outputRate: 68.0,
            endMs: 9_000
        )
        return SpeedSnapshot(
            timestampMs: 10_000,
            liveOutputRate: 72.4,
            isEstimated: false,
            generatingCount: 1,
            lastTurn: last,
            holdRemainingMs: 0,
            agents: [root, child],
            remoteStatuses: [
                "remote-vm": .connected,
                "backup": .disconnected(.hostKeyUntrusted),
            ]
        )
    }

    @Test("Status bar title formatting handles disabled, active, calculating, holding, idle, and suspended states")
    func statusBarTitleFormatting() {
        let active = sampleSnapshot()
        #expect(SpeedStatusBarPresentation.resolve(enabled: false, suspended: false, snapshot: active) == nil)
        #expect(SpeedStatusBarPresentation.resolve(enabled: true, suspended: true, snapshot: active)
                == SpeedStatusBarPresentation(text: " — t/s", dimmed: true))
        #expect(SpeedStatusBarPresentation.resolve(enabled: true, suspended: false, snapshot: active)
                == SpeedStatusBarPresentation(text: " 72 t/s", dimmed: false))

        var calculating = active
        calculating.liveOutputRate = 0
        #expect(SpeedStatusBarPresentation.resolve(enabled: true, suspended: false, snapshot: calculating)
                == SpeedStatusBarPresentation(text: " … t/s", dimmed: false))

        var holding = active
        holding.generatingCount = 0
        holding.liveOutputRate = 0
        holding.holdRemainingMs = 8_000
        #expect(SpeedStatusBarPresentation.resolve(enabled: true, suspended: false, snapshot: holding)
                == SpeedStatusBarPresentation(text: " · 68 t/s", dimmed: true))

        #expect(SpeedStatusBarPresentation.resolve(enabled: true, suspended: false, snapshot: .empty)
                == SpeedStatusBarPresentation(text: " — t/s", dimmed: true))
    }

    @Test("Speed preferences default to off and round-trip config cleanly via UserDefaults")
    func preferencesDefaultAndPersist() throws {
        let (prefs, defaults, suite) = try makePreferences()
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(!prefs.isSpeedMonitorEnabled)
        #expect(prefs.speedMonitorConfig == SpeedMonitorConfig())

        prefs.isSpeedMonitorEnabled = true
        let remote = SpeedRemoteHostConfig(
            id: "host-1",
            name: "claude-vm",
            destination: "reviewer@127.0.0.1",
            port: 2222,
            identityFile: "~/.ssh/id_ed25519",
            claudeProjectsPath: "~/.claude/projects",
            enabled: false
        )
        let custom = SpeedMonitorConfig(
            enabledSources: [.codex, .claudeCode],
            holdSeconds: 30,
            codexRoots: ["~/custom-codex"],
            remoteHosts: [remote]
        )
        prefs.speedMonitorConfig = custom
        #expect(prefs.isSpeedMonitorEnabled)
        #expect(prefs.speedMonitorConfig == custom)

        // Corrupted JSON falls back cleanly to defaults.
        defaults.set(Data("{broken".utf8), forKey: "mikoPet.speedMonitorConfig")
        #expect(prefs.speedMonitorConfig == SpeedMonitorConfig())
    }

    @Test("Bilingual speed strings cover all phases, disconnect reasons, and import feedback")
    func bilingualSpeedStrings() {
        let zh = SpeedStrings(language: .zhHans)
        let en = SpeedStrings(language: .en)

        for phase in [SpeedAgentPhase.idle, .generating, .tools] {
            #expect(!zh.phaseTitle(phase).isEmpty && !en.phaseTitle(phase).isEmpty)
            #expect(zh.phaseTitle(phase) != en.phaseTitle(phase))
        }

        let reasons: [SpeedRemoteDisconnectReason] = [
            .invalidConfig, .launchFailed, .connectionRefused, .timedOut,
            .authFailed, .hostKeyUntrusted, .missingPython3, .connectionDropped, .exitCode(255),
        ]
        for reason in reasons {
            let zhTitle = zh.remoteStatusTitle(.disconnected(reason))
            let enTitle = en.remoteStatusTitle(.disconnected(reason))
            #expect(!zhTitle.isEmpty && !enTitle.isEmpty && zhTitle != enTitle)
        }

        let feedbacks: [SpeedImportFeedback] = [
            .imported(sourceCount: 3, remoteCount: 1),
            .fileNotFound,
            .unreadable,
            .invalidFormat,
        ]
        for feedback in feedbacks {
            #expect(!zh.importFeedbackTitle(feedback).isEmpty && !en.importFeedbackTitle(feedback).isEmpty)
            #expect(zh.importFeedbackTitle(feedback) != en.importFeedbackTitle(feedback))
        }
    }

    @Test("Unified menu adds live-updating speed section when enabled, stays minimal when off, and keeps pet context menu minimal")
    func unifiedMenuIntegrationAndInPlaceRefresh() throws {
        let (prefs, defaults, suite) = try makePreferences()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tracker = StubTracker()
        let app = AppDelegate(preferences: prefs, orcaTracker: tracker)

        // Default off: unified status menu contains no custom view items, and speedMonitor is not instantiated.
        let statusMenu = NSMenu()
        app.populateUnifiedStatusMenu(statusMenu)
        #expect(app.speedMonitor == nil)
        #expect(statusMenu.items.allSatisfy { $0.view == nil })
        let baseMikoItemCount = statusMenu.numberOfItems

        // Enable monitor (with empty roots so tests touch no real user logs).
        prefs.speedMonitorConfig = SpeedMonitorConfig(enabledSources: [], holdSeconds: 15, remoteHosts: [])
        app.performSettingsCommand(.speedEnabled(true))
        #expect(prefs.isSpeedMonitorEnabled)
        #expect(app.speedMonitor != nil)

        // Feed a live snapshot and confirm Miko pet base state is completely untouched.
        let snap = sampleSnapshot()
        app.handleSpeedSnapshot(snap)
        #expect(app.currentAnimation == .idle)
        #expect(app.speedSnapshot == snap)

        // Populate unified menu: top has summary + sep + 2 agents + sep + 2 remotes + reconnect + trailing sep, bottom has Miko items.
        app.populateUnifiedStatusMenu(statusMenu, refreshFromMonitor: false)
        let customViews = statusMenu.items.compactMap(\.view)
        #expect(customViews.count == 5) // 1 summary + 2 agents + 2 remotes
        #expect(statusMenu.numberOfItems == baseMikoItemCount + 9) // 5 views + 3 separators + 1 reconnect

        // In-place refresh while menu is open preserves the exact summary view instance and bottom Miko items.
        let firstSummaryView = try #require(statusMenu.items.first?.view)
        let lastQuitItem = try #require(statusMenu.items.last)
        let section = SpeedMenuSectionController()
        let liveMenu = NSMenu()
        liveMenu.addItem(NSMenuItem(title: "MikoBottom", action: nil, keyEquivalent: ""))
        section.reconcile(in: liveMenu, snapshot: snap, suspended: false, strings: SpeedStrings(language: .zhHans), allowWidthResize: true)
        let summaryRef = liveMenu.items.first?.view
        var updatedSnap = snap
        updatedSnap.agents = [snap.agents[0]]
        updatedSnap.liveOutputRate = 128.0
        section.reconcile(in: liveMenu, snapshot: updatedSnap, suspended: false, strings: SpeedStrings(language: .zhHans), allowWidthResize: false)
        #expect(liveMenu.items.first?.view === summaryRef)
        #expect(liveMenu.items.last?.title == "MikoBottom")
        #expect(firstSummaryView === statusMenu.items.first?.view)
        #expect(lastQuitItem.title == statusMenu.items.last?.title)

        // Pet right-click context menu remains minimal (zero custom speed views).
        let contextMenu = NSMenu()
        app.populateMenu(contextMenu)
        #expect(contextMenu.items.allSatisfy { $0.view == nil })
        #expect(contextMenu.numberOfItems == baseMikoItemCount)

        // Disable speed monitor: unified menu cleanly returns to original minimal Miko menu and releases speedMonitor.
        app.performSettingsCommand(.speedEnabled(false))
        #expect(app.speedMonitor == nil)
        app.populateUnifiedStatusMenu(statusMenu)
        #expect(statusMenu.items.allSatisfy { $0.view == nil })
        #expect(statusMenu.numberOfItems == baseMikoItemCount)
    }

    @Test("Repeated placement/geometry refreshes never wake SpeedMonitor or keep a monitor alive after disable")
    func dockFollowGeometryTicksDoNotWakeSpeedMonitor() throws {
        let (prefs, defaults, suite) = try makePreferences()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tracker = StubTracker()
        prefs.speedMonitorConfig = SpeedMonitorConfig(enabledSources: [], holdSeconds: 15, remoteHosts: [])
        let app = AppDelegate(preferences: prefs, orcaTracker: tracker)

        // Default off: repeated placement ticks forward zero calls and never allocate SpeedMonitor.
        for _ in 0..<10 {
            app.refreshPlacementAndVisibility()
        }
        #expect(app.speedMonitor == nil)
        #expect(app.speedSyncForwardCountForTesting == 0)

        // Enable monitor: one forward call starts it; subsequent 20 geometry ticks forward zero calls.
        app.performSettingsCommand(.speedEnabled(true))
        #expect(app.speedMonitor != nil)
        let afterEnable = app.speedSyncForwardCountForTesting
        #expect(afterEnable == 1)
        for _ in 0..<20 {
            app.refreshPlacementAndVisibility()
        }
        #expect(app.speedSyncForwardCountForTesting == afterEnable)

        // Screen lock forwards once; repeated ticks while locked forward zero times.
        tracker.locked = true
        app.refreshPlacementAndVisibility()
        let afterLock = app.speedSyncForwardCountForTesting
        #expect(afterLock == afterEnable + 1)
        for _ in 0..<10 {
            app.refreshPlacementAndVisibility()
        }
        #expect(app.speedSyncForwardCountForTesting == afterLock)

        // Unlock resumes once.
        tracker.locked = false
        app.refreshPlacementAndVisibility()
        let afterUnlock = app.speedSyncForwardCountForTesting
        #expect(afterUnlock == afterLock + 1)

        // Disable stops and releases speedMonitor; subsequent ticks never forward or recreate it.
        app.performSettingsCommand(.speedEnabled(false))
        #expect(app.speedMonitor == nil)
        let afterDisable = app.speedSyncForwardCountForTesting
        #expect(afterDisable == afterUnlock + 1)
        for _ in 0..<20 {
            app.refreshPlacementAndVisibility()
        }
        #expect(app.speedMonitor == nil)
        #expect(app.speedSyncForwardCountForTesting == afterDisable)
    }

    @Test("Speed monitor stays active when Miko is hidden, and suspends immediately on screen lock or sleep")
    func lifecycleContinuesWhenHiddenAndSuspendsOnLockSleep() throws {
        let (prefs, defaults, suite) = try makePreferences()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MikoSpeedLifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tracker = StubTracker()
        prefs.speedMonitorConfig = SpeedMonitorConfig(
            enabledSources: [.codex],
            holdSeconds: 15,
            codexRoots: [tempDir.path],
            remoteHosts: []
        )
        let app = AppDelegate(preferences: prefs, orcaTracker: tracker)
        app.performSettingsCommand(.speedEnabled(true))
        app.handleSpeedSnapshot(sampleSnapshot())
        #expect(app.speedSnapshot.generatingCount == 1)

        // Hiding Miko manually must keep Token Speed active in the menu bar.
        app.performSettingsCommand(.showMiko(false))
        #expect(app.speedSnapshot.generatingCount == 1)

        // Switching to Dock to Orca (auto-hidden because Orca is not running) must also keep Token Speed active.
        app.performSettingsCommand(.mode(.dockToOrca))
        #expect(app.speedSnapshot.generatingCount == 1)

        // Locking screen must immediately suspend monitoring and clear stale snapshot.
        tracker.locked = true
        app.refreshPlacementAndVisibility()
        #expect(app.speedSnapshot == .empty)
        #expect(app.speedMonitor?.hasActiveRefreshTimerForTesting == false)

        // Unlocking resumes eligibility; sleeping suspends again.
        tracker.locked = false
        app.refreshPlacementAndVisibility()
        app.handleSpeedSnapshot(sampleSnapshot())
        #expect(app.speedSnapshot.generatingCount == 1)

        tracker.asleep = true
        app.refreshPlacementAndVisibility()
        #expect(app.speedSnapshot == .empty)
        #expect(app.speedMonitor?.hasActiveRefreshTimerForTesting == false)

        app.speedMonitor?.stopSync()
    }

    @Test("Importing legacy ~/.config/tokspeed.json is strictly read-only and never leaks file content on errors")
    func legacyImportReadOnlyAndSafeErrors() throws {
        let (prefs, defaults, suite) = try makePreferences()
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("MikoLegacyImport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let missingURL = tempDir.appendingPathComponent("missing.json")
        let appMissing = AppDelegate(preferences: prefs, orcaTracker: StubTracker(), legacySpeedConfigURL: missingURL)
        appMissing.performSettingsCommand(.speedImportLegacyConfig)
        #expect(appMissing.speedImportFeedback == .fileNotFound)
        #expect(!FileManager.default.fileExists(atPath: missingURL.path))

        let brokenURL = tempDir.appendingPathComponent("broken.json")
        let sentinel = "SECRET_LEGACY_SENTINEL_VALUE"
        let brokenText = "{ \"broken\": \"\(sentinel)\""
        try Data(brokenText.utf8).write(to: brokenURL)
        let appBroken = AppDelegate(preferences: prefs, orcaTracker: StubTracker(), legacySpeedConfigURL: brokenURL)
        appBroken.performSettingsCommand(.speedImportLegacyConfig)
        #expect(appBroken.speedImportFeedback == .invalidFormat)
        #expect(try String(contentsOf: brokenURL, encoding: .utf8) == brokenText)
        let zhMsg = SpeedStrings(language: .zhHans).importFeedbackTitle(.invalidFormat)
        let enMsg = SpeedStrings(language: .en).importFeedbackTitle(.invalidFormat)
        #expect(!zhMsg.contains(sentinel) && !enMsg.contains(sentinel))

        let validURL = tempDir.appendingPathComponent("tokspeed.json")
        let validJSON = """
        {
          "enabledSources": ["antigravity", "claudeCode"],
          "holdSeconds": 25,
          "remoteHosts": [
            {
              "name": "claude-vm",
              "destination": "reviewer@127.0.0.1",
              "port": 2222,
              "claudeProjectsPath": "~/.claude/projects",
              "enabled": true
            }
          ]
        }
        """
        try Data(validJSON.utf8).write(to: validURL)
        let appValid = AppDelegate(preferences: prefs, orcaTracker: StubTracker(), legacySpeedConfigURL: validURL)
        appValid.performSettingsCommand(.speedImportLegacyConfig)
        #expect(appValid.speedImportFeedback == .imported(sourceCount: 2, remoteCount: 1))
        #expect(prefs.speedMonitorConfig.enabledSources == [.antigravity, .claudeCode])
        #expect(prefs.speedMonitorConfig.holdSeconds == 25)
        #expect(prefs.speedMonitorConfig.remoteHosts.count == 1)
        #expect(prefs.speedMonitorConfig.remoteHosts.first?.name == "claude-vm")
        #expect(prefs.speedMonitorConfig.remoteHosts.first?.port == 2222)
        // Legacy import does not auto-enable monitoring when user had it off.
        #expect(!prefs.isSpeedMonitorEnabled)
    }

    @Test("Model-only menu formatting hides tool sources and last/previous-turn summary lines")
    func modelOnlyMenuPresentation() throws {
        let zh = SpeedStrings(language: .zhHans)
        let en = SpeedStrings(language: .en)
        let snap = sampleSnapshot()

        let rootTitle = SpeedMenuFormatting.agentRowTitle(for: snap.agents[0], strings: zh)
        #expect(rootTitle == .init(primary: "gpt-6.2-sol", hostSuffix: nil, isUnknownModel: false))

        let childTitle = SpeedMenuFormatting.agentRowTitle(for: snap.agents[1], strings: zh)
        #expect(childTitle == .init(primary: "claude-opus-5-5", hostSuffix: " [remote-vm]", isUnknownModel: false))

        var orphan = snap.agents[1]
        orphan.depth = 0
        orphan.isSubagent = true
        orphan.host = "local"
        #expect(SpeedMenuFormatting.agentRowTitle(for: orphan, strings: en)
                == .init(primary: "↳ claude-opus-5-5", hostSuffix: nil, isUnknownModel: false))

        var unknownModelAgent = snap.agents[0]
        unknownModelAgent.model = nil
        #expect(SpeedMenuFormatting.agentRowTitle(for: unknownModelAgent, strings: zh)
                == .init(primary: "未知模型", hostSuffix: nil, isUnknownModel: true))
        #expect(SpeedMenuFormatting.agentRowTitle(for: unknownModelAgent, strings: en)
                == .init(primary: "Unknown model", hostSuffix: nil, isUnknownModel: true))

        #expect(SpeedMenuFormatting.shortModel("a-very-long-model-name-exceeding-limit") == "a-very-long-model-name-…")

        func collectLabels(in view: NSView) -> [String] {
            var out: [String] = []
            if let field = view as? NSTextField { out.append(field.stringValue) }
            for child in view.subviews { out += collectLabels(in: child) }
            return out
        }

        // Verify rendered NSMenuItem views contain zero tool source names and never show "最近一轮" / "上轮".
        let section = SpeedMenuSectionController()
        let menu = NSMenu()
        var holdingSnap = snap
        holdingSnap.generatingCount = 0
        holdingSnap.liveOutputRate = 0
        holdingSnap.holdRemainingMs = 5_000
        section.reconcile(in: menu, snapshot: holdingSnap, suspended: false, strings: zh, allowWidthResize: true)

        let summaryTexts = menu.items.first?.view.map(collectLabels) ?? []
        #expect(summaryTexts == [zh.idleNow])

        let allRenderedTexts = menu.items.compactMap(\.view).flatMap(collectLabels)
        for text in allRenderedTexts {
            #expect(!text.contains("Antigravity"))
            #expect(!text.contains("Codex"))
            #expect(!text.contains("Claude Code"))
            #expect(!text.contains("最近一轮"))
            #expect(!text.contains("上轮"))
            #expect(!text.contains("Last Turn"))
            #expect(!text.contains("Prev "))
        }
        #expect(allRenderedTexts.contains { $0.contains("gpt-6.2-sol") })
        #expect(allRenderedTexts.contains { $0.contains("claude-opus-5-5") })

        // Even after hold expires with lastTurn retained, summary stays concise idle without previous-turn detail.
        holdingSnap.holdRemainingMs = 0
        section.reconcile(in: menu, snapshot: holdingSnap, suspended: false, strings: en, allowWidthResize: false)
        let enSummaryTexts = menu.items.first?.view.map(collectLabels) ?? []
        #expect(enSummaryTexts == [en.idleNow])
    }

    @Test("Remote host editor validates destinations, ports, and preserves IDs on edit")
    func remoteHostEditorValidation() throws {
        let model = RemoteHostEditorModel(existing: nil)
        #expect(!model.canSave)

        model.destination = "-oProxyCommand=bad"
        #expect(!model.canSave)
        model.destination = "user@host bad"
        #expect(!model.canSave)
        model.destination = "reviewer@127.0.0.1"
        model.portText = "0"
        #expect(!model.canSave)
        model.portText = "70000"
        #expect(!model.canSave)

        model.portText = "2222"
        #expect(model.canSave)
        let created = try #require(model.buildConfig())
        #expect(created.name == "reviewer@127.0.0.1")
        #expect(created.port == 2222)
        #expect(created.identityFile == nil)
        #expect(created.claudeProjectsPath == "~/.claude/projects")

        let editor = RemoteHostEditorModel(existing: created)
        editor.name = "claude-vm"
        editor.identityFile = " ~/.ssh/id_ed25519 "
        let updated = try #require(editor.buildConfig())
        #expect(updated.id == created.id)
        #expect(updated.name == "claude-vm")
        #expect(updated.identityFile == "~/.ssh/id_ed25519")
    }
}
