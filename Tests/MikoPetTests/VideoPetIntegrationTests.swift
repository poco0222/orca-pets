import AppKit
@testable import MikoPet
import MikoPetCore
@testable import MikoVideo
import MikoVideoCore
import Testing

@MainActor
struct VideoPetIntegrationTests {
    @Test func twoPlayersZoneSamplingAndLifecycleThroughPetPanel() async throws {
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temp) }
        let root: URL
        if let path = ProcessInfo.processInfo.environment["MIKO_VIDEO_PLAYBACK_PACK"] {
            root = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            root = temp.appendingPathComponent("pack")
            try await MikoVideoFixture.write(temp.appendingPathComponent("idle-magenta.mp4"), key: .magenta, side: 192, frames: 18)
            try await MikoVideoFixture.write(temp.appendingPathComponent("click-wave-green.mp4"), key: .green, side: 192, frames: 18)
            var options = VideoIngestOptions()
            options.width = 192; options.height = 192
            _ = try await VideoPackLibrary.batch(temp, to: root, options: options)
        }
        let manifest = try VideoPackManifest.load(in: root)
        let idle = try #require(manifest.slots.loops["idle"]?.first)
        let wave = try #require(manifest.slots.oneShots["clickWave"]?.first)
        let suite = UUID().uuidString, defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        prefs.isOrcaSyncPaused = true
        prefs.recordVisiblePresence(at: Date())
        let tracker = OrcaWindowTracker()
        let app = AppDelegate(preferences: prefs, orcaTracker: tracker, idleEngine: .init(seed: 1))
        _ = NSApplication.shared
        let panel = M10Panel(contentRect: CGRect(x: 0, y: 0, width: 128, height: 128))
        app.setupPetPanel(sheet: try M10Desktop.sharedSheet.get(), panel: panel)
        let screens = [ScreenMetrics(frame: .init(x: 0, y: 0, width: 1280, height: 800), visibleFrame: .init(x: 0, y: 0, width: 1280, height: 800), isPrimary: true)]
        func refresh() { app.refreshPlacementAndVisibility(precomputedDockResolution: (.notRunning, screens, .notRunning)) }
        tracker.onChange = { _ in refresh() }
        refresh()
        defer {
            tracker.onChange = nil
            app.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification))
        }
        let host = try #require(panel.contentView as? PetContentView)
        #expect(prefs.rendererBackend == .sprite2D && host.video == nil)
        app.installVideo(root, manifest: manifest, persist: true)
        let view = try #require(host.video)
        func eventually(line: Int = #line, _ predicate: () -> Bool) async throws {
            let clock = ContinuousClock()
            let deadline = clock.now.advanced(by: .seconds(5))
            repeat {
                CATransaction.flush()
                if predicate() { return }
                try await Task.sleep(for: .milliseconds(10))
            } while clock.now < deadline
            try #require(predicate(), "Caller line \(line), clip \(view.activeCommand?.clipPath ?? "none"), slots \(view.slotCount), loop \(view.loopCount), active \(view.isPlaybackActive)")
        }
        try await eventually { view.activeCommand?.clipPath == idle && view.isPlaybackActive }
        #expect(prefs.rendererBackend == .videoAlpha && app.frameTimer == nil)
        let point: (Double, Double) -> CGPoint = { x, y in .init(x: view.bounds.width*x, y: view.bounds.height*(1-y)) }
        try await eventually { view.zone(at: point(0.45,0.34)) == .head }
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: point(0.44,0.63), modifierFlags: [],
            timestamp: 0, windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        host.mouseDown(with: event)
        #expect(view.layer?.sublayers?.first?.animation(forKey: "click")?.duration == 0.12)
        host.cancelActiveDrag()
        #expect(view.zone(at: point(0.44,0.63)) == .body)
        #expect(view.zone(at: point(0.69,0.70)) == .tail)
        #expect(view.zone(at: point(0.02,0.02)) == .transparent)
        try await eventually { view.loopCount >= 2 }
        try await eventually { view.zone(at: point(0.45,0.34)) == .head }
        host.onVideoClick?(.head)
        #expect(view.activeCommand?.clipPath == idle && view.slotCount == 2)
        try await eventually { view.activeCommand?.clipPath == wave && view.slotCount == 2 }
        try await eventually { view.activeCommand?.clipPath == idle }
        view.drag(by: 40)
        try await eventually { abs(view.layer?.sublayers?.first?.affineTransform().b ?? 0) > 0.001 }
        let tilt = try #require(view.layer?.sublayers?.first?.affineTransform())
        #expect(abs(atan2(tilt.b, tilt.a)) <= 14 * .pi / 180 + 0.0001)
        try await eventually { !view.isSwayActive }
        #expect(view.layer?.sublayers?.first?.affineTransform() == .identity)
        for transition in [tracker.setScreenLocked, tracker.setSystemAsleep, { app.performSettingsCommand(.showMiko(!$0)) }] {
            view.drag(by: 10)
            #expect(view.isSwayActive)
            view.showsSpeechBubble = true
            view.playPetWiggle()
            transition(true)
            #expect(view.layer?.sublayers?.allSatisfy { $0.animationKeys()?.isEmpty != false } == true)
            #expect(app.videoDebounceTimer == nil)
            #expect(!view.isPlaybackActive && !view.isSwayActive && app.frameTimer == nil)
            transition(false)
            try await eventually { view.isPlaybackActive }
        }
        // Drive the existing Orca parser and state arbiter through a real start / loop / end sequence.
        var relayPack = manifest
        relayPack.slots.relays["working"] = [.init(start: wave, loop: idle, end: wave)]
        app.installVideo(root, manifest: relayPack, persist: true)
        let relayView = try #require(host.video)
        func poll(_ rows: [[String: Any]]) throws {
            let data = try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["truncated": false, "worktrees": rows]])
            app.handlePollEvent(.snapshot(try OrcaWorktreePSParser.decode(data)))
        }
        try poll([])
        try poll([["worktreeId": "fixture", "sidebarStatus": "working"]])
        try await eventually { relayView.activeCommand?.reason == .working && relayView.activeCommand?.clipPath == wave }
        try await eventually { relayView.activeCommand?.reason == .working && relayView.activeCommand?.shouldLoop == true }
        try poll([])
        try await eventually { relayView.activeCommand?.reason == .working && relayView.activeCommand?.clipPath == wave }
        try await eventually { relayView.activeCommand?.reason == .idle }
        app.useClassicRenderer()
        #expect(!view.isPlaybackActive && view.slotCount == 0)
        #expect(prefs.rendererBackend == .sprite2D && host.video == nil && host.displayedState == .idle)
        host.onSingleClick?()
        #expect(host.displayedState == .waving && app.frameTimer != nil)
    }
}
