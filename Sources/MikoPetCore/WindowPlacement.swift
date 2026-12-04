import CoreGraphics
import Foundation

public enum DisplayMode: String, CaseIterable, Codable, Equatable, Sendable {
    case alwaysOnDesktop
    case dockToOrca
}

public enum PetSizePreset: Int, CaseIterable, Codable, Equatable, Sendable {
    case small = 96
    case medium = 128
    case large = 192
    case extraLarge = 256

    public var points: CGFloat {
        CGFloat(rawValue)
    }

    public var menuTitle: String {
        switch self {
        case .small: return "Small (96 pt)"
        case .medium: return "Medium (128 pt)"
        case .large: return "Large (192 pt)"
        case .extraLarge: return "Extra Large (256 pt)"
        }
    }
}

public enum ScreenEdgeSide: String, Equatable, Sendable { case left, right }

public enum EdgePeekDecision: Equatable, Sendable {
    case none
    case peek(side: ScreenEdgeSide, flushOrigin: CGPoint, restoreOrigin: CGPoint)
    case degradedSitting
}

public struct ScreenMetrics: Equatable, Sendable {
    public let frame: CGRect
    public let visibleFrame: CGRect
    public let isPrimary: Bool

    public init(frame: CGRect, visibleFrame: CGRect, isPrimary: Bool) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isPrimary = isPrimary
    }
}

public struct CGWindowCandidate: Equatable, Sendable {
    public let windowID: UInt32
    public let ownerPID: Int32
    public let layer: Int
    public let alpha: Double
    public let isOnScreen: Bool
    /// CoreGraphics global coordinates (origin top-left of primary screen, Y downwards).
    public let cgBounds: CGRect

    public init(
        windowID: UInt32,
        ownerPID: Int32,
        layer: Int,
        alpha: Double,
        isOnScreen: Bool,
        cgBounds: CGRect
    ) {
        self.windowID = windowID
        self.ownerPID = ownerPID
        self.layer = layer
        self.alpha = alpha
        self.isOnScreen = isOnScreen
        self.cgBounds = cgBounds
    }
}

public struct SelectedOrcaWindow: Equatable, Sendable {
    public let windowID: UInt32
    public let appKitFrame: CGRect
    public let usedAccessibilityMatch: Bool
}

public struct OrcaRuntimeSnapshot: Equatable, Sendable {
    public let isRunning: Bool
    public let isFrontmost: Bool
    public let isHidden: Bool
    /// Frontmost valid Orca window frame in AppKit global coordinates (origin bottom-left of primary screen, Y upwards).
    public let frontmostWindowFrame: CGRect?

    public init(
        isRunning: Bool,
        isFrontmost: Bool,
        isHidden: Bool,
        frontmostWindowFrame: CGRect?
    ) {
        self.isRunning = isRunning
        self.isFrontmost = isFrontmost
        self.isHidden = isHidden
        self.frontmostWindowFrame = frontmostWindowFrame
    }

    public static let notRunning = OrcaRuntimeSnapshot(
        isRunning: false,
        isFrontmost: false,
        isHidden: false,
        frontmostWindowFrame: nil
    )
}

public struct PetWindowDecision: Equatable, Sendable {
    public let isVisible: Bool
    public let frame: CGRect?

    public init(isVisible: Bool, frame: CGRect?) {
        self.isVisible = isVisible
        self.frame = frame
    }

    public static let hidden = PetWindowDecision(isVisible: false, frame: nil)
}

public enum WindowPlacement {
    public static let minimumOrcaWindowSize = CGSize(width: 200, height: 150)
    public static let defaultDesktopMargin = CGSize(width: 24, height: 16)
    public static let defaultOrcaInset = CGSize(width: 16, height: 16)

    /// Returns the height of the primary display (the screen with AppKit origin `(0, 0)`).
    public static func primaryScreenHeight(from screens: [ScreenMetrics]) -> CGFloat? {
        if let primary = screens.first(where: \.isPrimary) {
            return primary.frame.height
        }
        if let zeroOrigin = screens.first(where: { $0.frame.origin == .zero }) {
            return zeroOrigin.frame.height
        }
        return screens.first?.frame.height
    }

    /// Converts a CoreGraphics global rect (top-left of primary display, Y down)
    /// into an AppKit global rect (bottom-left of primary display, Y up).
    public static func convertCGToAppKit(_ cgRect: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: primaryScreenHeight - (cgRect.origin.y + cgRect.size.height),
            width: cgRect.size.width,
            height: cgRect.size.height
        )
    }

    /// Picks the frontmost valid on-screen standard window owned by `orcaPID`
    /// (preserves `CGWindowListCopyWindowInfo` front-to-back z-order) and converts it to AppKit coordinates.
    public static func selectFrontmostOrcaWindow(
        from candidates: [CGWindowCandidate],
        orcaPID: Int32,
        screens: [ScreenMetrics]
    ) -> CGRect? {
        selectOrcaWindow(from: candidates, orcaPID: orcaPID, screens: screens)?.appKitFrame
    }

    public static func isValidOrcaWindowFrame(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite && frame.origin.x.isFinite && frame.origin.y.isFinite &&
            frame.size.width.isFinite && frame.size.height.isFinite &&
            frame.maxX.isFinite && frame.maxY.isFinite &&
            frame.size.width >= minimumOrcaWindowSize.width && frame.size.height >= minimumOrcaWindowSize.height
    }

    /// A tracked ID must come from a unique AX match in the current PID and Space.
    public static func selectOrcaWindow(
        from candidates: [CGWindowCandidate], orcaPID: Int32, screens: [ScreenMetrics],
        preferredAXCGFrame: CGRect? = nil, preferredWindowID: UInt32? = nil, axMatchTolerance: CGFloat = 2
    ) -> SelectedOrcaWindow? {
        guard let height = primaryScreenHeight(from: screens) else { return nil }
        let valid = candidates.lazy.filter {
            $0.ownerPID == orcaPID && $0.isOnScreen && $0.layer == 0 && $0.alpha > 0.01 && isValidOrcaWindowFrame($0.cgBounds)
        }
        guard let front = valid.first else { return nil }
        var preferred: CGWindowCandidate?
        var ambiguousAXMatch = false
        if let frame = preferredAXCGFrame, isValidOrcaWindowFrame(frame) {
            let matches = valid.filter {
                let cg = $0.cgBounds
                return abs(cg.minX - frame.minX) <= axMatchTolerance && abs(cg.minY - frame.minY) <= axMatchTolerance &&
                    abs(cg.maxX - frame.maxX) <= axMatchTolerance && abs(cg.maxY - frame.maxY) <= axMatchTolerance
            }
            var iterator = matches.makeIterator()
            if let first = iterator.next() {
                if iterator.next() == nil {
                    preferred = first
                } else {
                    ambiguousAXMatch = true
                }
            }
        }
        if preferred == nil, !ambiguousAXMatch, let preferredWindowID {
            preferred = valid.first { $0.windowID == preferredWindowID }
        }
        let match = preferred ?? front
        return SelectedOrcaWindow(windowID: match.windowID, appKitFrame: convertCGToAppKit(match.cgBounds, primaryScreenHeight: height),
                                  usedAccessibilityMatch: preferred != nil)
    }

    /// Resolves pet visibility and window frame for the current mode, preferences, screens, and Orca state.
    public static func resolve(
        mode: DisplayMode,
        manuallyHidden: Bool,
        petSize: CGSize,
        savedDesktopOrigin: CGPoint?,
        orcaDockOffset: CGPoint,
        screens: [ScreenMetrics],
        orca: OrcaRuntimeSnapshot,
        screensHaveSeparateSpaces: Bool = false
    ) -> PetWindowDecision {
        guard !manuallyHidden, !screens.isEmpty else {
            return .hidden
        }

        switch mode {
        case .alwaysOnDesktop:
            let origin: CGPoint
            if let savedDesktopOrigin {
                origin = clampOrigin(savedDesktopOrigin, size: petSize, across: screens)
            } else {
                origin = defaultDesktopOrigin(size: petSize, screens: screens)
            }
            return PetWindowDecision(isVisible: true, frame: CGRect(origin: origin, size: petSize))

        case .dockToOrca:
            guard orca.isRunning,
                  orca.isFrontmost,
                  !orca.isHidden,
                  let orcaFrame = orca.frontmostWindowFrame
            else {
                return .hidden
            }

            let rawOrigin = CGPoint(
                x: orcaFrame.maxX - petSize.width - defaultOrcaInset.width + orcaDockOffset.x,
                y: orcaFrame.minY + defaultOrcaInset.height + orcaDockOffset.y
            )
            let clamped = clampDockedOrigin(
                rawOrigin,
                size: petSize,
                orcaFrame: orcaFrame,
                screens: screens,
                screensHaveSeparateSpaces: screensHaveSeparateSpaces
            )
            return PetWindowDecision(isVisible: true, frame: CGRect(origin: clamped, size: petSize))
        }
    }

    /// Computes default bottom-right desktop origin on the primary screen's visible frame.
    public static func defaultDesktopOrigin(size: CGSize, screens: [ScreenMetrics]) -> CGPoint {
        guard let screen = screens.first(where: \.isPrimary) ?? screens.first else {
            return .zero
        }
        let target = CGPoint(
            x: screen.visibleFrame.maxX - size.width - defaultDesktopMargin.width,
            y: screen.visibleFrame.minY + defaultDesktopMargin.height
        )
        return clamp(origin: target, size: size, within: screen.visibleFrame)
    }

    /// Computes the relative dock offset corresponding to a user-dragged panel origin in `.dockToOrca` mode.
    public static func dockOffset(
        forPanelOrigin origin: CGPoint,
        petSize: CGSize,
        orcaFrame: CGRect
    ) -> CGPoint {
        let anchorX = orcaFrame.maxX - petSize.width - defaultOrcaInset.width
        let anchorY = orcaFrame.minY + defaultOrcaInset.height
        return CGPoint(x: origin.x - anchorX, y: origin.y - anchorY)
    }

    /// Clamps `origin` to the visible frame of the screen containing or nearest to the pet's center.
    public static func evaluateEdgePeek(clampedOrigin: CGPoint, size: CGSize, screens: [ScreenMetrics],
                                        threshold: CGFloat = 8) -> EdgePeekDecision {
        guard !screens.isEmpty else { return .none }
        let panel = CGRect(origin: clampedOrigin, size: size)
        let screen = nearestScreen(to: CGPoint(x: panel.midX, y: panel.midY), in: screens)
        let leftGap = panel.minX - screen.visibleFrame.minX
        let rightGap = screen.visibleFrame.maxX - panel.maxX
        guard min(leftGap, rightGap) <= threshold else { return .none }
        let side: ScreenEdgeSide = leftGap <= rightGap ? .left : .right
        let left = side == .left
        let edge = left ? screen.frame.minX : screen.frame.maxX
        let inset = left ? screen.visibleFrame.minX - edge : edge - screen.visibleFrame.maxX
        let seam = screens.contains { other in
            other.frame != screen.frame && abs((left ? other.frame.maxX : other.frame.minX) - edge) <= 1 &&
                other.frame.maxY >= panel.minY - 4 && other.frame.minY <= panel.maxY + 4
        }
        if inset > 1 || seam { return .degradedSitting }
        guard abs(edge - (left ? panel.minX : panel.maxX)) <= threshold else { return .none }
        let flush = CGPoint(x: left ? edge : edge - size.width, y: panel.minY)
        return .peek(side: side, flushOrigin: flush, restoreOrigin: clampedOrigin)
    }

    public static func canMaintainEdgePeek(side: ScreenEdgeSide, flushOrigin: CGPoint, size: CGSize,
                                           screens: [ScreenMetrics]) -> Bool {
        let clamped = clampOrigin(flushOrigin, size: size, across: screens)
        guard case let .peek(newSide, flush, _) = evaluateEdgePeek(clampedOrigin: clamped, size: size, screens: screens)
        else { return false }
        return newSide == side && flush == flushOrigin
    }

    public static func clampOrigin(
        _ origin: CGPoint,
        size: CGSize,
        across screens: [ScreenMetrics]
    ) -> CGPoint {
        guard !screens.isEmpty else { return origin }
        let center = CGPoint(x: origin.x + size.width * 0.5, y: origin.y + size.height * 0.5)
        let targetScreen = nearestScreen(to: center, in: screens)
        return clamp(origin: origin, size: size, within: targetScreen.visibleFrame)
    }

    /// Clamps `origin` for `.dockToOrca` mode, shared by both automatic docking and user drag clamping.
    /// When `screensHaveSeparateSpaces` is `false` (shared Spaces), windows can span across monitors so clamping
    /// considers only displays that actually intersect `orcaFrame` (falling back to all screens if completely off-screen)
    /// and picks the one containing/nearest to the pet's target center; when `true`, windows are clipped to one host
    /// display so clamping stays within Orca's host display.
    public static func clampDockedOrigin(
        _ origin: CGPoint,
        size: CGSize,
        orcaFrame: CGRect,
        screens: [ScreenMetrics],
        screensHaveSeparateSpaces: Bool = false
    ) -> CGPoint {
        guard !screens.isEmpty else { return origin }
        let targetScreen: ScreenMetrics
        if screensHaveSeparateSpaces {
            targetScreen = bestScreen(for: orcaFrame, in: screens)
        } else {
            let intersecting = screens.filter { screen in
                let overlap = screen.frame.intersection(orcaFrame)
                return !overlap.isNull && overlap.width > 0 && overlap.height > 0
            }
            let candidateScreens = intersecting.isEmpty ? screens : intersecting
            let center = CGPoint(x: origin.x + size.width * 0.5, y: origin.y + size.height * 0.5)
            targetScreen = nearestScreen(to: center, in: candidateScreens)
        }

        // Use full frame when Orca occupies full screen bounds on the target display (native fullscreen Space),
        // otherwise keep pet inside visibleFrame to avoid overlapping menu bar or Dock.
        let intersection = orcaFrame.intersection(targetScreen.frame)
        let isFullscreen = !intersection.isNull &&
            intersection.height >= targetScreen.frame.height - 2 &&
            intersection.width >= targetScreen.frame.width - 2
        let bounds = isFullscreen ? targetScreen.frame : targetScreen.visibleFrame
        return clamp(origin: origin, size: size, within: bounds)
    }

    private static func bestScreen(for rect: CGRect, in screens: [ScreenMetrics]) -> ScreenMetrics {
        var best = screens[0]
        var bestArea: CGFloat = -1
        for screen in screens {
            let intersection = rect.intersection(screen.frame)
            let area = intersection.isNull ? 0 : intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        if bestArea > 0 {
            return best
        }
        let center = CGPoint(x: rect.midX, y: rect.midY)
        return nearestScreen(to: center, in: screens)
    }

    private static func nearestScreen(to point: CGPoint, in screens: [ScreenMetrics]) -> ScreenMetrics {
        if let containing = screens.first(where: { $0.frame.contains(point) }) {
            return containing
        }
        var closest = screens[0]
        var minDistSq = CGFloat.greatestFiniteMagnitude
        for screen in screens {
            let dx = max(screen.frame.minX - point.x, 0, point.x - screen.frame.maxX)
            let dy = max(screen.frame.minY - point.y, 0, point.y - screen.frame.maxY)
            let distSq = dx * dx + dy * dy
            if distSq < minDistSq {
                minDistSq = distSq
                closest = screen
            }
        }
        return closest
    }

    private static func clamp(origin: CGPoint, size: CGSize, within bounds: CGRect) -> CGPoint {
        let minX = bounds.minX
        let maxX = max(bounds.minX, bounds.maxX - size.width)
        let minY = bounds.minY
        let maxY = max(bounds.minY, bounds.maxY - size.height)
        return CGPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }
}
