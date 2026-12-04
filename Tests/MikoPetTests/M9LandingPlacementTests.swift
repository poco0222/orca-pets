import AppKit
@testable import MikoPet
import MikoPetCore
import Testing

@MainActor
private final class LandingPanel: PetPanel {
    var statesBeforeMoving: [PetStateName] = []

    override func setFrame(_ frameRect: NSRect, display flag: Bool) {
        if frameRect != frame, let view = contentView as? PetContentView {
            statesBeforeMoving.append(view.displayedState)
        }
        super.setFrame(frameRect, display: flag)
    }

    override func orderFrontRegardless() {} // Exercise placement without presenting a test window.
}

@MainActor
struct M9LandingPlacementTests {
    @Test func dockReleaseAndMidLandingRelocation() throws {
        _ = NSApplication.shared
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        prefs.displayMode = .dockToOrca
        prefs.isOrcaSyncPaused = true
        prefs.recordVisiblePresence(at: Date())
        let app = AppDelegate(preferences: prefs)
        let assets = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Assets")
        let panel = LandingPanel(contentRect: CGRect(x: 0, y: 0, width: prefs.sizePreset.points, height: prefs.sizePreset.points))
        app.setupPetPanel(sheet: try SpriteSheet(assets: AssetResolver.loadAssets(in: assets)), panel: panel)
        defer { app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification)) }
        let view = try #require(panel.contentView as? PetContentView)
        let desktop = CGRect(x: 0, y: 0, width: 1200, height: 900)
        let screens = [ScreenMetrics(frame: desktop, visibleFrame: desktop, isPrimary: true)]
        let process = OrcaProcessStatus(isRunning: true, isFrontmost: true, isHidden: false, pid: 100, bundleURL: nil)
        func host(_ id: UInt32, x: CGFloat) throws -> AppDelegate.DockResolution {
            let cg = CGRect(x: x, y: 50, width: 600, height: 700)
            let candidate = CGWindowCandidate(windowID: id, ownerPID: 100, layer: 0, alpha: 1, isOnScreen: true, cgBounds: cg)
            let window = try #require(WindowPlacement.selectOrcaWindow(from: [candidate], orcaPID: 100, screens: screens))
            let snapshot = OrcaRuntimeSnapshot(isRunning: true, isFrontmost: true, isHidden: false,
                                               frontmostWindowFrame: window.appKitFrame)
            return (process, screens, OrcaWindowResolution(snapshot: snapshot, selectedWindow: window))
        }
        func beginDrag() {
            view.onDragBegan?(5, CGPoint(x: 0.5, y: 0.5), 10)
            #expect(view.displayedState == .dragged)
        }
        func shake(at origin: CGPoint) {
            for x in [30.0, 5, 30, 5, 30] { view.onDragMoved?(origin, x == 30 ? 25 : -25, x) }
        }

        let first = try host(1, x: 100), replacement = try host(2, x: 100)
        app.refreshPlacementAndVisibility(precomputedDockResolution: first)
        let landingPoint = panel.frame.origin
        beginDrag()
        shake(at: landingPoint)
        panel.setFrameOrigin(landingPoint)
        // Identical geometry means refresh cannot mask an incorrectly started landing.
        app.handleDragEnded(finalOrigin: CGPoint(x: 40, y: 50), precomputedDockResolution: replacement)
        #expect(view.displayedState != .landing && panel.frame.origin == landingPoint)
        #expect(prefs.orcaDockOffset == .zero && prefs.desktopOrigin == nil)

        beginDrag()
        shake(at: landingPoint)
        app.handleDragEnded(finalOrigin: landingPoint, precomputedDockResolution: replacement)
        #expect(view.displayedState == .landing && panel.frame.origin == landingPoint)
        for _ in 0..<3 { try #require(app.frameTimer).fire() }
        panel.statesBeforeMoving = []
        app.refreshPlacementAndVisibility(precomputedDockResolution: replacement)
        #expect(view.displayedState == .landing && panel.statesBeforeMoving.isEmpty)
        let moved = try host(2, x: 160)
        app.refreshPlacementAndVisibility(precomputedDockResolution: moved)
        #expect(panel.frame.origin == CGPoint(x: landingPoint.x + 60, y: landingPoint.y))
        #expect(panel.statesBeforeMoving == [.pouting] && view.displayedState == .pouting)
        #expect(prefs.orcaDockOffset == .zero && prefs.desktopOrigin == nil)

        beginDrag()
        app.handleDragEnded(finalOrigin: panel.frame.origin, precomputedDockResolution: moved)
        #expect(view.displayedState == .landing)
        panel.statesBeforeMoving = []
        let right = panel.frame.maxX
        prefs.sizePreset = .extraLarge
        app.refreshPlacementAndVisibility(precomputedDockResolution: moved)
        #expect(panel.frame.width == prefs.sizePreset.points && panel.frame.maxX == right)
        #expect(panel.statesBeforeMoving == [.idle] && view.displayedState == .idle)
        let savedOffset = prefs.orcaDockOffset
        beginDrag()
        app.handleDragEnded(finalOrigin: .zero, precomputedDockResolution: (.notRunning, screens, .notRunning))
        #expect(view.displayedState == .idle && prefs.orcaDockOffset == savedOffset && prefs.desktopOrigin == nil)

        prefs.displayMode = .alwaysOnDesktop
        prefs.desktopOrigin = landingPoint
        app.refreshPlacementAndVisibility(precomputedDockResolution: (.notRunning, screens, .notRunning))
        beginDrag()
        app.handleDragEnded(finalOrigin: landingPoint, precomputedDockResolution: (.notRunning, screens, .notRunning))
        #expect(view.displayedState == .landing)
        let desktopRight = panel.frame.maxX
        panel.statesBeforeMoving = []
        let item = NSMenuItem()
        item.tag = PetSizePreset.small.rawValue
        #expect(NSApplication.shared.sendAction(NSSelectorFromString("selectSizePreset:"), to: app, from: item))
        #expect(panel.statesBeforeMoving == [.idle] && panel.frame.maxX == desktopRight)
        #expect(panel.frame.minY == landingPoint.y && prefs.desktopOrigin == panel.frame.origin)
        #expect(prefs.orcaDockOffset == savedOffset)
    }
}
