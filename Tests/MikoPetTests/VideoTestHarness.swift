import AppKit
@testable import MikoPet
import MikoPetCore
import Testing
import MikoVideoCore
import QuartzCore

@MainActor
final class VideoTestPanel: PetPanel {
    var cursor = CGPoint(x: -1, y: -1)
    override var mouseLocationOutsideOfEventStream: NSPoint { cursor }
    override func orderFrontRegardless() {}
}

@MainActor
final class VideoTestTracker: OrcaWindowTracker {
    override func currentOrcaProcessStatus() -> OrcaProcessStatus { .notRunning }
    override func currentScreens() -> [ScreenMetrics] {
        let frame = CGRect(x: 200, y: 180, width: 800, height: 520)
        return [.init(frame: frame, visibleFrame: frame, isPrimary: true)]
    }
}

@MainActor
final class VideoTestDesktop {
    final class Clock { var now = 0.0 }
    final class OcclusionState { var isOccluded = false }
    let tracker = VideoTestTracker()
    let clock = Clock()
    let settingsOcclusion = OcclusionState()
    let app: AppDelegate
    let prefs: PetPreferences
    let panel = VideoTestPanel(contentRect: CGRect(x: 0, y: 0, width: 128, height: 128))
    static let packRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Assets/VideoPack")
    let view: PetContentView
    let screens: [ScreenMetrics]
    let defaults: UserDefaults
    let suite = UUID().uuidString

    init(engine: IdleCompanionEngine = IdleCompanionEngine(seed: 0), mode: DisplayMode = .alwaysOnDesktop,
         lastPresence: Date = Date(), pack: URL = VideoTestDesktop.packRoot,
         wallNow: @escaping () -> Date = Date.init, localCalendar: @escaping () -> Calendar = { .autoupdatingCurrent }) throws {
        _ = NSApplication.shared
        defaults = try #require(UserDefaults(suiteName: suite))
        prefs = PetPreferences(defaults: defaults)
        prefs.isOrcaSyncPaused = true
        prefs.displayMode = mode
        prefs.recordVisiblePresence(at: lastPresence)
        let clock = self.clock
        let occlusion = self.settingsOcclusion
        app = AppDelegate(preferences: prefs, orcaTracker: tracker, idleEngine: engine, monotonicNow: { clock.now },
                          wallNow: wallNow, localCalendar: localCalendar,
                          isSettingsWindowUnoccluded: { _ in !occlusion.isOccluded })
        screens = tracker.currentScreens()
        app.setupPetPanel(panel: panel)
        app.installVideo(pack, manifest: try VideoPackManifest.load(in: pack), persist: false, source: .devAssets)
        view = try #require(panel.contentView as? PetContentView)
        refresh()
    }

    func refresh() { app.refreshPlacementAndVisibility(precomputedDockResolution: (.notRunning, screens, .notRunning)) }
    func drag(to point: CGPoint) {
        view.onDragBegan?(5, CGPoint(x: 0.5, y: 0.5), panel.frame.midX)
        app.handleDragEnded(finalOrigin: point, precomputedDockResolution: (.notRunning, screens, .notRunning))
    }
    func close() {
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        defaults.removePersistentDomain(forName: suite)
    }
}

extension MikoVideoFixture {
    static func writeShortPack(at root: URL, frames: Int = 3) async throws {
        var manifest = try VideoPackManifest.load(in: repo.appendingPathComponent("Assets/VideoPack"))
        manifest.canvasWidth = 128
        manifest.canvasHeight = 128
        manifest.drinkingFirstSipSeconds = nil
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("clips"), withIntermediateDirectories: true)
        let paths = manifest.paths
        let first = root.appendingPathComponent(try #require(paths.first))
        try await write(first, key: .alpha, side: 128, frames: frames)
        for path in paths.dropFirst() { try fm.linkItem(at: first, to: root.appendingPathComponent(path)) }
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("manifest.json"))
    }
}

struct VideoIdleInteractionTests {
    @MainActor @Test func caughtSnackEndsOnPointerEntry() throws {
        func prepared(_ match: (PetIdleActivity) -> Bool, context: IdleScheduleContext) throws -> IdleCompanionEngine {
            for seed in UInt64(0)..<2000 {
                var e = IdleCompanionEngine(activityGapRange: 1...1, seed: seed)
                e.advance(now: -2, displayMode: .alwaysOnDesktop, context: context)
                if let activity = e.advance(now: 0, displayMode: .alwaysOnDesktop, context: context), match(activity) { return e }
            }
            throw CocoaError(.coderValueNotFound)
        }
        let snack = try VideoTestDesktop(engine: prepared({ $0 == .sneakSnack }, context: .defaultDaytime))
        defer { snack.close() }
        snack.app.syncIdleCompanion(advanceNow: true)
        #expect(snack.app.currentAnimation == .sneakSnack)
        let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: 1, y: 1), modifierFlags: [],
             timestamp: 0, windowNumber: snack.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        snack.view.mouseMoved(with: event)
        #expect(snack.app.currentAnimation == .idle)
    }
}

@MainActor
func waitForVideo(sourceLocation: SourceLocation = #_sourceLocation, _ predicate: () -> Bool) async throws {
    let deadline = CACurrentMediaTime() + 20
    repeat {
        CATransaction.flush()
        if predicate() { return }
        try await Task.sleep(for: .milliseconds(10))
    } while CACurrentMediaTime() < deadline
    try #require(predicate(), "Video condition timed out after 20 seconds", sourceLocation: sourceLocation)
}
