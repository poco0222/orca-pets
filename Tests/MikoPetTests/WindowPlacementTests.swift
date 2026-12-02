import CoreGraphics
import Foundation
import MikoPetCore
import Testing

@Suite("WindowPlacement")
struct WindowPlacementTests {
    @Test("AX selects the unique visible Orca window even behind another window, and uses the CG rectangle in points")
    func uniqueAccessibilityMatch() {
        let front = CGRect(x: 200, y: 50, width: 600, height: 500)
        let back = CGRect(x: -1600, y: 150, width: 650, height: 540)
        func candidate(_ id: UInt32, _ rect: CGRect, pid: Int32 = 42, visible: Bool = true) -> CGWindowCandidate {
            CGWindowCandidate(windowID: id, ownerPID: pid, layer: 0, alpha: 1, isOnScreen: visible, cgBounds: rect)
        }
        let windows = [candidate(1, front), candidate(9, back, pid: 24), candidate(8, back, visible: false), candidate(2, back)]
        func choose(_ frame: CGRect?, id: UInt32? = nil) -> SelectedOrcaWindow? {
            WindowPlacement.selectOrcaWindow(from: windows, orcaPID: 42, screens: dualScreens,
                                             preferredAXCGFrame: frame, preferredWindowID: id)
        }
        let match = choose(back.insetBy(dx: 2, dy: 2))
        #expect(match?.windowID == 2 && match?.usedAccessibilityMatch == true)
        #expect(match?.appKitFrame == CGRect(x: -1600, y: 750, width: 650, height: 540))
        #expect(choose(back.insetBy(dx: 2.01, dy: 0))?.usedAccessibilityMatch == false)
        #expect(choose(nil, id: 2)?.windowID == 2)
        #expect(choose(nil, id: 8)?.windowID == 1)
        #expect(choose(back, id: 1)?.windowID == 2)
        let duplicate = WindowPlacement.selectOrcaWindow(from: windows + [candidate(3, back)], orcaPID: 42,
                                                          screens: dualScreens, preferredAXCGFrame: back)
        #expect(duplicate?.windowID == 1 && duplicate?.usedAccessibilityMatch == false)

        // Ambiguous AX match must still fall back to L0 frontmost (window 1) even when an older trackedWindowID (2) is supplied.
        let ambiguousWithTrackedID = WindowPlacement.selectOrcaWindow(
            from: [candidate(1, front), candidate(3, back), candidate(2, back)],
            orcaPID: 42,
            screens: dualScreens,
            preferredAXCGFrame: back,
            preferredWindowID: 2
        )
        #expect(ambiguousWithTrackedID?.windowID == 1 && ambiguousWithTrackedID?.usedAccessibilityMatch == false)

        // Zero AX match (e.g. tracked window moved > 2pt during drag before AXWindowMoved fires) still follows trackedWindowID.
        let movedBack = back.offsetBy(dx: 40, dy: 20)
        let dragFollow = WindowPlacement.selectOrcaWindow(
            from: [candidate(1, front), candidate(2, movedBack)],
            orcaPID: 42,
            screens: dualScreens,
            preferredAXCGFrame: back,
            preferredWindowID: 2
        )
        #expect(dragFollow?.windowID == 2 && dragFollow?.usedAccessibilityMatch == true)
    }

    @Test("Invalid geometry or an absent Space/window never becomes an accessibility match")
    func invalidAccessibilityGeometry() {
        let rect = CGRect(x: 0, y: 30, width: 200, height: 150)
        let candidate = CGWindowCandidate(windowID: 42, ownerPID: 12, layer: 0, alpha: 1, isOnScreen: true, cgBounds: rect)
        let badFrames: [CGRect] = [.null, .infinite, CGRect(x: CGFloat.nan, y: 30, width: 200, height: 150),
                                   CGRect(x: 0, y: 30, width: -200, height: 150),
                                   CGRect(x: 0, y: 30, width: 200, height: 149), rect.offsetBy(dx: 800, dy: 0)]
        for frame in badFrames {
            let result = WindowPlacement.selectOrcaWindow(from: [candidate], orcaPID: 12, screens: dualScreens,
                                                         preferredAXCGFrame: frame)
            #expect(result?.windowID == 42 && result?.usedAccessibilityMatch == false)
        }
        #expect(WindowPlacement.selectOrcaWindow(from: [], orcaPID: 12, screens: dualScreens, preferredWindowID: 42) == nil)
        #expect(WindowPlacement.selectOrcaWindow(from: [candidate], orcaPID: 12, screens: []) == nil)
    }

    // Matches real dual-display setup: primary 2560x1440 on right, secondary 1920x1080 on left at (-1920, 360).
    private let dualScreens: [ScreenMetrics] = [
        ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1410),
            isPrimary: true
        ),
        ScreenMetrics(
            frame: CGRect(x: -1920, y: 360, width: 1920, height: 1080),
            visibleFrame: CGRect(x: -1920, y: 360, width: 1920, height: 1050),
            isPrimary: false
        ),
    ]

    @Test("Converts CoreGraphics global rect to AppKit coordinates accurately on negative-X secondary display")
    func multiMonitorCoordinateConversion() {
        let primaryHeight = WindowPlacement.primaryScreenHeight(from: dualScreens)
        #expect(primaryHeight == 1440)

        let cgOrcaRect = CGRect(x: -1920, y: 30, width: 1920, height: 1050)
        let appKitRect = WindowPlacement.convertCGToAppKit(cgOrcaRect, primaryScreenHeight: 1440)
        #expect(appKitRect == CGRect(x: -1920, y: 360, width: 1920, height: 1050))
    }

    @Test("Selects frontmost valid standard layer-0 Orca window while filtering overlays and tiny helpers")
    func selectFrontmostOrcaWindowFiltersCorrectly() {
        let orcaPID: Int32 = 3739
        let candidates: [CGWindowCandidate] = [
            // Another app's window in front
            CGWindowCandidate(windowID: 1, ownerPID: 999, layer: 0, alpha: 1, isOnScreen: true, cgBounds: CGRect(x: 0, y: 30, width: 1000, height: 800)),
            // Orca tooltip/status overlay on higher layer
            CGWindowCandidate(windowID: 2, ownerPID: orcaPID, layer: 25, alpha: 1, isOnScreen: true, cgBounds: CGRect(x: 100, y: 100, width: 300, height: 200)),
            // Orca tiny invisible helper window
            CGWindowCandidate(windowID: 3, ownerPID: orcaPID, layer: 0, alpha: 1, isOnScreen: true, cgBounds: CGRect(x: 0, y: 0, width: 80, height: 40)),
            // Orca transparent window
            CGWindowCandidate(windowID: 4, ownerPID: orcaPID, layer: 0, alpha: 0, isOnScreen: true, cgBounds: CGRect(x: 0, y: 30, width: 1200, height: 800)),
            // Orca frontmost valid window on secondary display
            CGWindowCandidate(windowID: 5, ownerPID: orcaPID, layer: 0, alpha: 1, isOnScreen: true, cgBounds: CGRect(x: -1920, y: 30, width: 1920, height: 1050)),
            // Orca second window behind it (must not override frontmost)
            CGWindowCandidate(windowID: 6, ownerPID: orcaPID, layer: 0, alpha: 1, isOnScreen: true, cgBounds: CGRect(x: 100, y: 100, width: 1200, height: 900)),
        ]

        let selected = WindowPlacement.selectFrontmostOrcaWindow(
            from: candidates,
            orcaPID: orcaPID,
            screens: dualScreens
        )
        #expect(selected == CGRect(x: -1920, y: 360, width: 1920, height: 1050))
    }

    @Test("Always-on-desktop mode defaults to primary bottom-right and recovers when secondary monitor disconnects")
    func alwaysOnDesktopDefaultAndDisconnectRecovery() {
        let petSize = CGSize(width: 128, height: 128)
        let decision = WindowPlacement.resolve(
            mode: .alwaysOnDesktop,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: dualScreens,
            orca: .notRunning
        )

        #expect(decision.isVisible)
        #expect(decision.frame == CGRect(x: 2560 - 128 - 24, y: 16, width: 128, height: 128))

        // Saved position was on secondary display at x = -1500; now secondary display is disconnected.
        let singlePrimary = [dualScreens[0]]
        let recovered = WindowPlacement.resolve(
            mode: .alwaysOnDesktop,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: CGPoint(x: -1500, y: 500),
            orcaDockOffset: .zero,
            screens: singlePrimary,
            orca: .notRunning
        )
        #expect(recovered.isVisible)
        #expect(recovered.frame?.origin == CGPoint(x: 0, y: 500))
    }

    @Test("Dock-to-Orca anchors to Orca bottom-right, applies custom offset, and auto-hides when inactive or minimized")
    func dockToOrcaVisibilityAndAnchor() {
        let petSize = CGSize(width: 128, height: 128)
        let orcaRect = CGRect(x: -1920, y: 360, width: 1920, height: 1050)

        let activeOrca = OrcaRuntimeSnapshot(
            isRunning: true,
            isFrontmost: true,
            isHidden: false,
            frontmostWindowFrame: orcaRect
        )
        let docked = WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: dualScreens,
            orca: activeOrca
        )
        #expect(docked.isVisible)
        #expect(docked.frame == CGRect(x: 0 - 128 - 16, y: 360 + 16, width: 128, height: 128))

        // Custom user drag offset persists relative to Orca bottom-right.
        let draggedOrigin = CGPoint(x: -400, y: 420)
        let offset = WindowPlacement.dockOffset(forPanelOrigin: draggedOrigin, petSize: petSize, orcaFrame: orcaRect)
        let dockedWithOffset = WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: offset,
            screens: dualScreens,
            orca: activeOrca
        )
        #expect(dockedWithOffset.frame?.origin == draggedOrigin)

        // Inactive Orca -> hidden.
        let inactive = OrcaRuntimeSnapshot(isRunning: true, isFrontmost: false, isHidden: false, frontmostWindowFrame: orcaRect)
        #expect(!WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: dualScreens,
            orca: inactive
        ).isVisible)

        // Active Orca with minimized/closed windows -> hidden.
        let minimized = OrcaRuntimeSnapshot(isRunning: true, isFrontmost: true, isHidden: false, frontmostWindowFrame: nil)
        #expect(!WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: dualScreens,
            orca: minimized
        ).isVisible)

        // Orca not running -> hidden.
        #expect(!WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: dualScreens,
            orca: .notRunning
        ).isVisible)
    }

    @Test("Dock-to-Orca clamps fullscreen Orca against full screen bounds while respecting Dock on normal windows")
    func dockToOrcaFullscreenVsNormalClamping() {
        let petSize = CGSize(width: 128, height: 128)
        let screenWithDock = [
            ScreenMetrics(
                frame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                visibleFrame: CGRect(x: 0, y: 70, width: 1440, height: 805),
                isPrimary: true
            ),
        ]

        // Normal window dipping into Dock area -> pet clamped above Dock (y >= 70).
        let normalOrca = OrcaRuntimeSnapshot(
            isRunning: true,
            isFrontmost: true,
            isHidden: false,
            frontmostWindowFrame: CGRect(x: 100, y: 0, width: 1200, height: 800)
        )
        let normalDecision = WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: screenWithDock,
            orca: normalOrca
        )
        #expect(normalDecision.frame?.minY == 70)

        // Native fullscreen Orca (fills full 1440x900) -> pet allowed at y = 16 inside fullscreen window.
        let fullscreenOrca = OrcaRuntimeSnapshot(
            isRunning: true,
            isFrontmost: true,
            isHidden: false,
            frontmostWindowFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let fsDecision = WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: screenWithDock,
            orca: fullscreenOrca
        )
        #expect(fsDecision.frame?.minY == 16)

        // Dragging in fullscreen dockToOrca uses the same clampDockedOrigin rule (stays at y = 16, not pushed to Dock y = 70).
        let draggedFullscreen = WindowPlacement.clampDockedOrigin(
            CGPoint(x: 500, y: 16),
            size: petSize,
            orcaFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            screens: screenWithDock,
            screensHaveSeparateSpaces: false
        )
        #expect(draggedFullscreen == CGPoint(x: 500, y: 16))
    }

    @Test("Cross-screen Orca window docks to visible bottom-right under shared Spaces and stays on host screen under separate Spaces")
    func crossScreenOrcaWindowDocking() {
        let petSize = CGSize(width: 128, height: 128)
        // Window mostly on left screen (-1920..0), with bottom-right corner on primary screen (0..2560).
        let spanningOrcaRect = CGRect(x: -1000, y: 500, width: 1500, height: 800)
        let spanningOrca = OrcaRuntimeSnapshot(
            isRunning: true,
            isFrontmost: true,
            isHidden: false,
            frontmostWindowFrame: spanningOrcaRect
        )

        // Shared Spaces (screensHaveSeparateSpaces == false): right corner is visible at (356, 516) on primary screen.
        let sharedDecision = WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: dualScreens,
            orca: spanningOrca,
            screensHaveSeparateSpaces: false
        )
        #expect(sharedDecision.isVisible)
        #expect(sharedDecision.frame == CGRect(x: 356, y: 516, width: 128, height: 128))

        // Separate Spaces (screensHaveSeparateSpaces == true): macOS clips window to host (left) screen.
        let separateDecision = WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: dualScreens,
            orca: spanningOrca,
            screensHaveSeparateSpaces: true
        )
        #expect(separateDecision.isVisible)
        #expect(separateDecision.frame == CGRect(x: -128, y: 516, width: 128, height: 128))

        // Left-only Orca extending below staggered left display's bottom edge (y=360) into dead corner:
        // Under shared Spaces, pet must clamp to the left display where Orca lives, NOT detach to primary screen.
        let staggeredLeftOnlyOrca = OrcaRuntimeSnapshot(
            isRunning: true,
            isFrontmost: true,
            isHidden: false,
            frontmostWindowFrame: CGRect(x: -930, y: 100, width: 900, height: 800)
        )
        let staggeredDecision = WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: dualScreens,
            orca: staggeredLeftOnlyOrca,
            screensHaveSeparateSpaces: false
        )
        #expect(staggeredDecision.isVisible)
        #expect(staggeredDecision.frame == CGRect(x: -174, y: 360, width: 128, height: 128))

        // Zero-width edge touch at x=0 also stays on left display rather than hopping to primary screen.
        let edgeTouchingOrca = OrcaRuntimeSnapshot(
            isRunning: true,
            isFrontmost: true,
            isHidden: false,
            frontmostWindowFrame: CGRect(x: -900, y: 100, width: 900, height: 800)
        )
        let edgeDecision = WindowPlacement.resolve(
            mode: .dockToOrca,
            manuallyHidden: false,
            petSize: petSize,
            savedDesktopOrigin: nil,
            orcaDockOffset: .zero,
            screens: dualScreens,
            orca: edgeTouchingOrca,
            screensHaveSeparateSpaces: false
        )
        #expect(edgeDecision.isVisible)
        #expect(edgeDecision.frame == CGRect(x: -144, y: 360, width: 128, height: 128))
    }
}
