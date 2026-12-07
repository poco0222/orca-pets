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
        let preview = try #require(settings.preview)
        let stale = preview.video.onFinished, oldCommand = preview.state.command
        preview.restart()
        stale?(oldCommand)
        #expect(preview.state.phase == .single)
        settings.model.send(.preview(work))
        preview.playEnding()
        #expect(preview.state.endingQueued)
        for color in PreviewBackdrop.allCases { preview.setBackdrop(color) }
        stale?(oldCommand)
        #expect(preview.state.phase == .intro && preview.state.item == work)
        settings.closePreview()
        stale?(oldCommand)
        #expect(settings.preview == nil && preview.video.slotCount == 0 && !preview.video.isSwayActive)
        #expect(scene.view.video === main && main.activeCommand == command && active?.player != nil)
        #expect(scene.app.currentAnimation == snapshot.displayedState && scene.panel.frame == frame && scene.prefs.companionJournal == journal)
        #expect(settings.model.snapshot.syncTitle == snapshot.syncTitle && settings.model.snapshot.keyboardStatus == snapshot.keyboardStatus
                && settings.model.snapshot.axStatus == snapshot.axStatus)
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
        let preview = try #require(settings.preview)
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
        try await waitForVideo { preview.state.phase == .finished }
        let held = player.currentTime()
        #expect(player.rate == 0)
        preview.window?.miniaturize(nil)
        preview.window?.deminiaturize(nil)
        scene.tracker.setScreenLocked(true); scene.refresh()
        scene.tracker.setScreenLocked(false); scene.refresh()
        #expect(preview.state.phase == .finished && player.rate == 0 && player.currentTime() == held)
        let work = try #require(items.first { $0.slot == .working })
        settings.model.send(.preview(work))
        preview.playEnding()
        try await waitForVideo { preview.state.phase == .outro }
        try await waitForVideo { preview.state.phase == .finished }
        #expect(!preview.video.isPlaybackActive && preview.video.activeCommand?.clipPath == "clips/work-end.mov")
        settings.close()
        #expect(preview.video.slotCount == 0 && settings.preview == nil)
    }

    @Test func previewKeepsLivePollingKeyboardTapAndAXObservation() async throws {
        final class Tracker: OrcaWindowTracker {
            var bundle = URL(fileURLWithPath: "/")
            override func currentFrontmostApplicationPID() -> Int32? { 42 }
            override func currentOrcaProcessStatus() -> OrcaProcessStatus {
                .init(isRunning: true, isFrontmost: true, isHidden: false, pid: 42, bundleURL: bundle)
            }
            override func currentOrcaResolution(for process: OrcaProcessStatus, screens: [ScreenMetrics],
                    preferredAXCGFrame: CGRect? = nil, preferredWindowID: UInt32? = nil) -> OrcaWindowResolution {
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
        let keyboard = KeyboardDriverSpy(), ax = AXDriverSpy()
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        prefs.displayMode = .dockToOrca
        prefs.isKeyboardSyncEnabled = true
        prefs.isAccessibilityTrackingEnabled = true
        prefs.recordVisiblePresence(at: Date())
        let app = AppDelegate(preferences: prefs, orcaTracker: tracker, orcaPoller: poller,
                              keyboardDriver: keyboard, accessibilityDriver: ax, monotonicNow: { 0 })
        _ = NSApplication.shared
        app.setupEnhancements()
        app.setupOrcaPolling()
        let panel = VideoTestPanel(contentRect: NSRect(x: 0, y: 0, width: 128, height: 128))
        app.setupPetPanel(panel: panel)
        defer { app.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification)); clock.fire() }
        let root = VideoTestDesktop.packRoot
        app.installVideo(root, manifest: try VideoPackManifest.load(in: root), persist: false, source: .devAssets)
        try await waitForVideo { fetcher.requests == 1 && keyboard.onTap != nil && ax.invalidate != nil }
        func snapshot(_ rows: String) throws -> OrcaWorktreePSSnapshot {
            try OrcaWorktreePSParser.decode(Data(("{\"ok\":true,\"result\":{\"worktrees\":" + rows + "}}").utf8))
        }
        fetcher.finish(.success(try snapshot("[]")))
        try await waitForVideo { !clock.intervals.isEmpty }
        let settings = try #require(app.settingsController(on: nil))
        let entries = try #require(settings.model.snapshot.catalog?.items)
        let work = try #require(entries.first { $0.slot == .working })
        let keyCalls = keyboard.calls, axCalls = ax.calls, intervals = clock.intervals
        settings.model.send(.preview(work))
        let preview = try #require(settings.preview)
        preview.restart()
        preview.playEnding()
        for background in PreviewBackdrop.allCases { preview.setBackdrop(background) }
        #expect(keyboard.calls == keyCalls && ax.calls == axCalls && fetcher.requests == 1 && clock.intervals == intervals)
        keyboard.onTap?()
        #expect(app.currentAnimation == .running)
        clock.fire()
        try await waitForVideo { fetcher.requests == 2 }
        fetcher.finish(.success(try snapshot(#"[{"worktreeId":"sample","unread":true,"sidebarStatus":"done"}]"#)))
        try await waitForVideo { settings.model.snapshot.baseState == .review }
        let beforeClose = (keyboard.calls, ax.calls, clock.intervals)
        settings.closePreview()
        #expect(keyboard.calls == beforeClose.0 && ax.calls == beforeClose.1 && clock.intervals == beforeClose.2)
        #expect(preview.video.slotCount == 0 && fetcher.requests == 2)
    }

    @Test func everyPreviewModeDrivesNativePlayersWhileDockIsHidden() async throws {
        let scene = try VideoTestDesktop(mode: .dockToOrca)
        defer { scene.close() }
        var manifest = try VideoPackManifest.load(in: VideoTestDesktop.packRoot)
        manifest.canvasWidth = 128
        manifest.canvasHeight = 128
        manifest.drinkingFirstSipSeconds = nil
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("clips"), withIntermediateDirectories: true)
        let source = root.appendingPathComponent(manifest.paths[0])
        try await MikoVideoFixture.write(source, key: .alpha, side: 128, frames: 6)
        for path in manifest.paths.dropFirst() { try fm.linkItem(at: source, to: root.appendingPathComponent(path)) }
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("manifest.json"))
        scene.app.installVideo(root, manifest: manifest, persist: false)
        let main = try #require(scene.view.video)
        let settings = try #require(scene.app.settingsController(on: nil))
        let items = try #require(settings.model.snapshot.catalog?.items)
        let ears = try #require(items.first { $0.path.hasSuffix("idle-ear-play.mov") })
        settings.model.send(.preview(ears))
        let preview = try #require(settings.preview)
        try await waitForVideo { preview.video.loopCount >= 3 }
        #expect(preview.video.activeCommand?.clipPath == ears.path && main.slotCount == 0)
        preview.window?.miniaturize(nil)
        try await waitForVideo { !preview.video.isPlaybackActive }
        preview.window?.deminiaturize(nil)
        try await waitForVideo { preview.video.isPlaybackActive }
        preview.window?.orderOut(nil)
        try await waitForVideo { !preview.video.isPlaybackActive }
        preview.present()
        for item in items {
            settings.model.send(.preview(item))
            switch item.mode {
            case .loop:
                try await waitForVideo { preview.video.activeCommand?.clipPath == item.path && preview.video.isPlaybackActive }
            case .oneShot:
                try await waitForVideo { preview.state.phase == .finished && !preview.video.isPlaybackActive }
            case let .relay(relay):
                try await waitForVideo { preview.state.phase == .looping && preview.video.activeCommand?.clipPath == relay.loop }
                #expect(preview.state.canEnd == (relay.end != nil))
                if let end = relay.end {
                    preview.playEnding()
                    try await waitForVideo { preview.state.phase == .finished && preview.video.activeCommand?.clipPath == end }
                    #expect(!preview.video.isPlaybackActive)
                }
            }
        }
        settings.model.send(.preview(ears))
        let stale = preview.video.onFinished
        let old = preview.state.command
        scene.app.performSettingsCommand(.restorePack)
        try await waitForVideo { scene.app.installedPack?.source == .devAssets }
        stale?(old)
        #expect(preview.state.item == ears && preview.state.phase == .looping && main.slotCount == 0)
        try await waitForVideo { preview.video.displayedMedia?.path == ears.path }
        settings.closePreview()
        #expect(preview.video.slotCount == 0)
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
