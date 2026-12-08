import AppKit
@testable import MikoPet
import MikoPetCore
import Testing
import MikoVideoCore

@MainActor
private final class LandingPanel: PetPanel {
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
        let panel = LandingPanel(contentRect: CGRect(x: 0, y: 0, width: prefs.sizePreset.points, height: prefs.sizePreset.points))
        app.setupPetPanel(panel: panel)
        app.installVideo(VideoTestDesktop.packRoot, manifest: try VideoPackManifest.load(in: VideoTestDesktop.packRoot), persist: false)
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
            #expect(app.currentAnimation == .dragged)
        }
        func shake(at origin: CGPoint) {
            for x in [30.0, 5, 30, 5, 30] { view.onDragMoved?(origin, x) }
        }

        let first = try host(1, x: 100), replacement = try host(2, x: 100)
        app.refreshPlacementAndVisibility(precomputedDockResolution: first)
        let landingPoint = panel.frame.origin
        beginDrag()
        shake(at: landingPoint)
        panel.setFrameOrigin(landingPoint)
        app.handleDragEnded(finalOrigin: CGPoint(x: 40, y: 50), precomputedDockResolution: replacement)
        #expect(panel.frame.origin == landingPoint)
        #expect(prefs.orcaDockOffset == .zero && prefs.desktopOrigin == nil)

        beginDrag()
        shake(at: landingPoint)
        app.handleDragEnded(finalOrigin: landingPoint, precomputedDockResolution: replacement)
        #expect(panel.frame.origin == landingPoint)
        app.refreshPlacementAndVisibility(precomputedDockResolution: replacement)
        let moved = try host(2, x: 160)
        app.refreshPlacementAndVisibility(precomputedDockResolution: moved)
        #expect(panel.frame.origin == CGPoint(x: landingPoint.x + 60, y: landingPoint.y))
        #expect(prefs.orcaDockOffset == .zero && prefs.desktopOrigin == nil)

        beginDrag()
        app.handleDragEnded(finalOrigin: panel.frame.origin, precomputedDockResolution: moved)
        let right = panel.frame.maxX
        prefs.sizePreset = .medium
        app.refreshPlacementAndVisibility(precomputedDockResolution: moved)
        #expect(panel.frame.width == prefs.sizePreset.points && panel.frame.maxX == right)
        let savedOffset = prefs.orcaDockOffset
        beginDrag()
        app.handleDragEnded(finalOrigin: .zero, precomputedDockResolution: (.notRunning, screens, .notRunning))
        #expect(app.currentAnimation == .idle && prefs.orcaDockOffset == savedOffset && prefs.desktopOrigin == nil)

        app.refreshPlacementAndVisibility(precomputedDockResolution: first)
        beginDrag()
        app.refreshPlacementAndVisibility(precomputedDockResolution: replacement)
        app.handleDragEnded(finalOrigin: .zero, precomputedDockResolution: replacement)
        #expect(prefs.orcaDockOffset == savedOffset && prefs.desktopOrigin == nil)

        prefs.displayMode = .alwaysOnDesktop
        prefs.desktopOrigin = landingPoint
        app.refreshPlacementAndVisibility(precomputedDockResolution: (.notRunning, screens, .notRunning))
        beginDrag()
        app.handleDragEnded(finalOrigin: landingPoint, precomputedDockResolution: (.notRunning, screens, .notRunning))
        let desktopRight = panel.frame.maxX
        app.performSettingsCommand(.size(.small))
        #expect(panel.frame.maxX == desktopRight)
        #expect(panel.frame.minY == landingPoint.y && prefs.desktopOrigin == panel.frame.origin)
        #expect(prefs.orcaDockOffset == savedOffset)
    }
}
