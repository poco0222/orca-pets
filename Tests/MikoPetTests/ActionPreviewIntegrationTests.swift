import AppKit
import AVFoundation
import MikoPetCore
import MikoVideoCore
@testable import MikoVideo
@testable import MikoPet
import Testing

@MainActor
@Suite(.serialized)
struct ActionPreviewIntegrationTests {
    private func idleEngine(for activity: PetIdleActivity) throws -> IdleCompanionEngine {
        for seed in UInt64(0)..<200 {
            var engine = IdleCompanionEngine(activityGapRange: 1...1, seed: seed)
            engine.advance(now: -2, displayMode: .alwaysOnDesktop)
            if engine.advance(now: 0, displayMode: .alwaysOnDesktop) == activity { return engine }
        }
        throw CocoaError(.coderValueNotFound)
    }

    @Test(arguments: ["working", "double click", "reunion", "tea"])
    func previewControlsLeaveVisiblePetAndJournalAlone(_ scenario: String) async throws {
        let scene = try VideoTestDesktop(engine: scenario == "tea" ? idleEngine(for: .drinking) : IdleCompanionEngine(seed: 1),
            lastPresence: scenario == "reunion" ? Date(timeIntervalSinceNow: -72 * 3600) : Date())
        defer { scene.close() }
        let main = try #require(scene.view.video)
        let expected: VideoSlot
        switch scenario {
        case "working":
            let snapshot = try OrcaWorktreePSParser.decode(Data(#"{"ok":true,"result":{"worktrees":[{"worktreeId":"fixture","sidebarStatus":"working"}]}}"#.utf8))
            scene.app.handlePollEvent(.snapshot(snapshot))
            expected = .working
        case "double click": scene.view.onDoubleClick?(); expected = .cheer
        case "reunion": expected = .cheer
        default: scene.app.syncIdleCompanion(advanceNow: true); expected = .idleVignette
        }
        try await waitForVideo { main.activeCommand?.reason == expected }
        let settings = try #require(scene.app.settingsController(on: nil))
        let snapshot = settings.model.snapshot, journal = scene.prefs.companionJournal
        if scenario == "tea" { #expect(journal.drinksShared == 1) }
        let frame = scene.panel.frame, command = main.activeCommand
        let active = main.layer?.sublayers?.first?.sublayers?.compactMap { $0 as? AVPlayerLayer }.first { $0.opacity == 1 }
        let items = try #require(snapshot.catalog?.items)
        let wave = try #require(items.first { $0.slot == .clickWave })
        let work = try #require(items.first { $0.slot == .working })
        settings.model.send(.preview(wave))
        let preview = settings.preview
        let stale = preview.video.onFinished, oldCommand = try #require(preview.state?.command)
        preview.restart()
        stale?(oldCommand)
        #expect(preview.state?.phase == .single)
        settings.model.send(.preview(work))
        preview.playEnding()
        #expect(preview.state?.endingQueued == true)
        for appearance in [AppAppearance.light, .dark, .system] {
            settings.model.send(.appearance(appearance))
        }
        stale?(oldCommand)
        #expect(preview.state?.phase == .intro && preview.state?.item == work)
        settings.selectPage(.general)
        stale?(oldCommand)
        #expect(!preview.isActive && preview.state == nil && preview.video.slotCount == 0 && !preview.video.isSwayActive)
        #expect(scene.view.video === main && main.activeCommand == command && active?.player != nil)
        #expect(scene.app.currentAnimation == snapshot.displayedState && scene.panel.frame == frame && scene.prefs.companionJournal == journal)
        #expect(settings.model.snapshot.syncTitle == snapshot.syncTitle)
        if scenario == "reunion" {
            try await waitForVideo { scene.app.currentAnimation == .waving && main.activeCommand?.reason == .clickWave }
            try await waitForVideo { scene.app.currentAnimation == .idle && main.activeCommand?.reason == .idle }
        }
    }

    @Test func hiddenPetAllowsPreviewAndFinishedClipStaysPausedAcrossVisibilityChanges() async throws {
        let scene = try VideoTestDesktop()
        defer { scene.close() }
        scene.app.performSettingsCommand(.showMiko(false))
        let settings = try #require(scene.app.settingsController(on: nil))
        let items = try #require(settings.model.snapshot.catalog?.items)
        let wave = try #require(items.first { $0.slot == .clickWave })
        settings.model.send(.preview(wave))
        let preview = settings.preview
        try await waitForVideo { preview.video.isPlaybackActive }
        let player = try #require(preview.video.layer?.sublayers?.first?.sublayers?.compactMap { ($0 as? AVPlayerLayer)?.player }.first)
        settings.model.send(.tempo(.brisk))
        #expect(player.rate == 1.7 && preview.video.activeCommand?.playbackRate == 1.7)
        settings.model.send(.bubbles(true))
        #expect(preview.video.showsSpeechBubble && scene.view.video?.showsSpeechBubble == true)
        for set in [scene.tracker.setScreenLocked, scene.tracker.setSystemAsleep] {
            set(true); scene.refresh()
            #expect(!preview.video.isPlaybackActive && player.rate == 0)
            set(false); scene.refresh()
            #expect(preview.video.isPlaybackActive && scene.view.video?.isPlaybackActive == false)
        }
        scene.settingsOcclusion.isOccluded = true
        settings.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: settings.window))
        #expect(!preview.video.isPlaybackActive && player.rate == 0)
        scene.settingsOcclusion.isOccluded = false
        settings.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: settings.window))
        #expect(preview.video.isPlaybackActive && scene.view.video?.isPlaybackActive == false)
        try await waitForVideo { preview.state?.phase == .finished }
        let held = player.currentTime()
        #expect(player.rate == 0)
        scene.settingsOcclusion.isOccluded = true
        settings.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: settings.window))
        scene.settingsOcclusion.isOccluded = false
        settings.windowDidChangeOcclusionState(Notification(name: NSWindow.didChangeOcclusionStateNotification, object: settings.window))
        settings.window?.miniaturize(nil)
        settings.window?.deminiaturize(nil)
        scene.tracker.setScreenLocked(true); scene.refresh()
        scene.tracker.setScreenLocked(false); scene.refresh()
        #expect(preview.state?.phase == .finished && player.rate == 0 && player.currentTime() == held)
        let work = try #require(items.first { $0.slot == .working })
        settings.model.send(.preview(work))
        preview.playEnding()
        try await waitForVideo { preview.state?.phase == .outro }
        try await waitForVideo { preview.state?.phase == .finished }
        #expect(!preview.video.isPlaybackActive && preview.video.activeCommand?.clipPath == "clips/work-end.mov")
        settings.close()
        #expect(preview.video.slotCount == 0 && !preview.isActive && preview.state == nil)
    }

    @Test func previewKeepsLiveOrcaPollingWithLegacyEnhancementsEnabled() async throws {
        final class Tracker: OrcaWindowTracker {
            var bundle = URL(fileURLWithPath: "/")
            override func currentOrcaProcessStatus() -> OrcaProcessStatus {
                .init(isRunning: true, isFrontmost: true, isHidden: false, pid: 42, bundleURL: bundle)
            }
            override func currentOrcaResolution(for process: OrcaProcessStatus, screens: [ScreenMetrics]) -> OrcaWindowResolution {
                .init(snapshot: .init(isRunning: true, isFrontmost: true, isHidden: false,
                    frontmostWindowFrame: .init(x: 200, y: 200, width: 640, height: 480)), selectedWindow: nil)
            }
            override func setFollowPollingEnabled(_ enabled: Bool) {}
        }
        let tracker = Tracker(), fm = FileManager.default
        tracker.bundle = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: tracker.bundle) }
        let executable = tracker.bundle.appendingPathComponent("Contents/Resources/bin/orca")
        try fm.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data().write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let fetcher = OrcaPollingTests.GatedFetcher(), clock = OrcaPollingTests.TimerClock()
        let poller = OrcaStatePoller(fetcher: fetcher, sleep: { try await clock.sleep($0) }, now: { 0 })
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        prefs.displayMode = .dockToOrca
        defaults.set(true, forKey: "mikoPet.isKeyboardSyncEnabled")
        defaults.set(true, forKey: "mikoPet.isAccessibilityTrackingEnabled")
        let lastVisit = Date().addingTimeInterval(-36 * 3600)
        prefs.recordVisiblePresence(at: lastVisit)
        let app = AppDelegate(preferences: prefs, orcaTracker: tracker, orcaPoller: poller,
                              monotonicNow: { 0 },
                              isSettingsWindowUnoccluded: { _ in true })
        _ = NSApplication.shared
        app.setupOrcaPolling()
        let panel = VideoTestPanel(contentRect: NSRect(x: 0, y: 0, width: 128, height: 128))
        app.setupPetPanel(panel: panel)
        defer { app.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification)); clock.fire() }
        let root = VideoTestDesktop.packRoot
        app.installVideo(root, manifest: try VideoPackManifest.load(in: root), persist: false, source: .devAssets)
        try await waitForVideo { fetcher.requests == 1 }
        func snapshot(_ rows: String) throws -> OrcaWorktreePSSnapshot {
            try OrcaWorktreePSParser.decode(Data(("{\"ok\":true,\"result\":{\"worktrees\":" + rows + "}}").utf8))
        }
        #expect(prefs.lastVisibleTimestamp == lastVisit.timeIntervalSince1970)
        fetcher.finish(.success(try snapshot(#"[{"worktreeId":"sample","sidebarStatus":"working"}]"#)))
        try await waitForVideo { !clock.intervals.isEmpty }
        #expect(app.currentAnimation == .running && prefs.lastVisibleTimestamp == lastVisit.timeIntervalSince1970)
        let settings = try #require(app.settingsController(on: nil))
        let entries = try #require(settings.model.snapshot.catalog?.items)
        let work = try #require(entries.first { $0.slot == .working })
        let intervals = clock.intervals
        settings.model.send(.preview(work))
        let preview = settings.preview
        preview.restart()
        preview.playEnding()
        for appearance in [AppAppearance.light, .dark, .system] {
            settings.model.send(.appearance(appearance))
        }
        #expect(fetcher.requests == 1 && clock.intervals == intervals)
        #expect(app.currentAnimation == .running)
        #expect(defaults.bool(forKey: "mikoPet.isKeyboardSyncEnabled"))
        #expect(defaults.bool(forKey: "mikoPet.isAccessibilityTrackingEnabled"))
        clock.fire()
        try await waitForVideo { fetcher.requests == 2 }
        fetcher.finish(.success(try snapshot(#"[{"worktreeId":"sample","unread":true,"sidebarStatus":"done"}]"#)))
        try await waitForVideo { settings.model.snapshot.baseState == .review && clock.intervals.count == intervals.count + 1 }
        #expect(prefs.lastVisibleTimestamp == lastVisit.timeIntervalSince1970)
        let beforeClose = clock.intervals
        settings.selectPage(.general)
        #expect(clock.intervals == beforeClose)
        #expect(preview.video.slotCount == 0 && fetcher.requests == 2)
        clock.fire()
        try await waitForVideo { fetcher.requests == 3 }
        fetcher.finish(.success(try snapshot("[]")))
        try await waitForVideo { app.currentAnimation == .stretching }
        #expect(prefs.lastVisibleTimestamp != lastVisit.timeIntervalSince1970)
    }

    @Test func everyPreviewModeDrivesNativePlayersWhileDockIsHidden() async throws {
        let scene = try VideoTestDesktop(mode: .dockToOrca)
        defer { scene.close() }
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try await MikoVideoFixture.writeShortPack(at: root, frames: 6)
        scene.app.installVideo(root, manifest: try VideoPackManifest.load(in: root), persist: false)
        let main = try #require(scene.view.video)
        let settings = try #require(scene.app.settingsController(on: nil))
        let items = try #require(settings.model.snapshot.catalog?.items)
        let ears = try #require(items.first { $0.path.hasSuffix("idle-ear-play.mov") })
        settings.model.send(.preview(ears))
        let preview = settings.preview
        try await waitForVideo { preview.video.loopCount >= 3 }
        #expect(preview.video.activeCommand?.clipPath == ears.path && main.slotCount == 0)
        settings.window?.miniaturize(nil)
        try await waitForVideo { !preview.video.isPlaybackActive }
        settings.window?.deminiaturize(nil)
        try await waitForVideo { preview.video.isPlaybackActive }
        settings.window?.orderOut(nil)
        try await waitForVideo { !preview.video.isPlaybackActive }
        settings.window?.orderFront(nil)
        try await waitForVideo { preview.video.isPlaybackActive }
        for item in items {
            settings.model.send(.preview(item))
            switch item.mode {
            case .loop:
                try await waitForVideo { preview.video.activeCommand?.clipPath == item.path && preview.video.isPlaybackActive }
            case .oneShot:
                try await waitForVideo { preview.state?.phase == .finished && !preview.video.isPlaybackActive }
            case let .relay(relay):
                try await waitForVideo { preview.state?.phase == .looping && preview.video.activeCommand?.clipPath == relay.loop }
                #expect(preview.state?.canEnd == (relay.end != nil))
                if let end = relay.end {
                    preview.playEnding()
                    try await waitForVideo { preview.state?.phase == .finished && preview.video.activeCommand?.clipPath == end }
                    #expect(!preview.video.isPlaybackActive)
                }
            }
        }
        settings.model.send(.preview(ears))
        let stale = preview.video.onFinished
        let old = try #require(preview.state?.command)
        scene.app.performSettingsCommand(.restorePack)
        try await waitForVideo { scene.app.installedPack?.source == .devAssets }
        stale?(old)
        #expect(preview.state?.item == ears && preview.state?.phase == .looping && main.slotCount == 0)
        try await waitForVideo { preview.video.displayedMedia?.path == ears.path }
        settings.selectPage(.general)
        #expect(preview.video.slotCount == 0 && !preview.isActive)
    }

    @Test func pageSwitchingUnloadsPlayersAndAppearanceAppliesOfficialBaselines() async throws {
        let scene = try VideoTestDesktop()
        defer { scene.close() }
        let settings = try #require(scene.app.settingsController(on: nil))
        let window = try #require(settings.window)
        window.orderFront(nil)
        #expect(settings.currentPage == .general && !settings.preview.isActive && settings.preview.video.slotCount == 0)
        #expect(window.appearance == nil && scene.prefs.appAppearance == .system)

        settings.model.send(.appearance(.light))
        #expect(scene.prefs.appAppearance == .light && window.appearance?.name == .aqua)
        #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)

        settings.selectPage(.animations)
        try await waitForVideo { settings.preview.video.isPlaybackActive }
        #expect(settings.preview.state?.item.slot == .idle)

        settings.model.send(.appearance(.dark))
        #expect(scene.prefs.appAppearance == .dark && window.appearance?.name == .darkAqua)
        #expect(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        #expect(settings.preview.video.isPlaybackActive)

        settings.model.send(.appearance(.system))
        #expect(scene.prefs.appAppearance == .system && window.appearance == nil)
        #expect(settings.preview.video.isPlaybackActive)

        settings.selectPage(.orca)
        #expect(!settings.preview.isActive && settings.preview.state == nil && settings.preview.video.slotCount == 0)

        settings.selectPage(.animations)
        try await waitForVideo { settings.preview.video.isPlaybackActive }
        #expect(settings.preview.state?.item.slot == .idle)

        settings.close()
        #expect(!settings.preview.isActive && settings.preview.video.slotCount == 0)
    }

    @Test func reportedLeanAndMediaPositionDriveOnlyMainPetMood() async throws {
        let scene = try VideoTestDesktop(engine: idleEngine(for: .drinking))
        defer { scene.close() }
        scene.app.syncIdleCompanion(advanceNow: true)
        let video = try #require(scene.view.video)
        try await waitForVideo { video.displayedMedia?.path == "clips/drinking-tea.mov" }
        let settings = try #require(scene.app.settingsController(on: nil))
        settings.model.send(.tempo(.brisk))
        let media = try #require(video.displayedMedia)
        #expect(media.seconds < 76.0 / 24 && scene.prefs.companionJournal.drinksShared == 1)
        scene.view.onVideoClick?(.body)
        try await waitForVideo { video.displayedMedia?.slot == .pokeBody }
        scene.view.onDragBegan?(6, .zero, 50)
        video.onSwayLeanChanged?(0.9)
        scene.clock.now = 2
        video.onSwayLeanChanged?(0.9)
        scene.clock.now = 2.01
        video.onSwayLeanChanged?(0.9)
        scene.app.handleDragEnded(finalOrigin: scene.panel.frame.origin, precomputedDockResolution: (.notRunning, scene.screens, .notRunning))
        #expect(scene.app.currentAnimation == .pouting)
    }
}
