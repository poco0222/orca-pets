import Foundation

/// Only a normal placement can drive Orca sampling, keyboard sync, or autonomous activities.
public enum PetPlacementSource: Equatable, Sendable {
    case hidden, normal, temporaryBesideSettings

    public var allowsRuntimeActivity: Bool { self == .normal }
}

extension IdleCompanionEngine {
    public mutating func notePanelActivity(now: TimeInterval, placement: PetPlacementSource,
                                           context: IdleScheduleContext = .defaultDaytime) {
        guard placement.allowsRuntimeActivity else { return }
        noteUserOrAgentActivity(now: now, context: context)
    }
}

public struct SettingsWindowAnchor: Equatable, Sendable {
    public let window: CGRect
    public let screen: CGRect

    public init?(window: CGRect, screen: CGRect, appActive: Bool, windowKey: Bool,
                 visible: Bool, onActiveSpace: Bool) {
        guard appActive, windowKey, visible, onActiveSpace, !screen.isEmpty else { return nil }
        self.window = window
        self.screen = screen
    }

    public func petFrame(size: CGSize) -> CGRect {
        let width = min(size.width, screen.width), height = min(size.height, screen.height)
        let left = window.minX - screen.minX, right = screen.maxX - window.maxX
        let gap: CGFloat = 8
        let maxX = screen.maxX - width, maxY = screen.maxY - height
        if max(left, right) >= width + gap {
            let x = right >= left ? window.maxX + gap : window.minX - gap - width
            return CGRect(x: min(maxX, max(screen.minX, x)),
                          y: min(maxY, max(screen.minY, window.midY - height / 2)),
                          width: width, height: height)
        }

        let corners = [CGPoint(x: maxX, y: screen.minY), screen.origin,
                       CGPoint(x: maxX, y: maxY), CGPoint(x: screen.minX, y: maxY)]
        let frames = corners.map { CGRect(origin: $0, size: CGSize(width: width, height: height)) }
        func overlap(_ frame: CGRect) -> CGFloat {
            let rect = frame.intersection(window)
            return rect.isEmpty ? 0 : rect.width * rect.height
        }
        return frames.dropFirst().reduce(frames[0]) { overlap($1) < overlap($0) ? $1 : $0 }
    }
}

public struct SettingsPresentation: Equatable, Sendable {
    public let source: PetPlacementSource
    public let frame: CGRect?

    public static func resolve(mode: DisplayMode, manuallyHidden: Bool, suspended: Bool,
                               assetsAvailable: Bool, petSize: CGSize, savedDesktopOrigin: CGPoint?,
                               orcaDockOffset: CGPoint, screens: [ScreenMetrics], orca: OrcaRuntimeSnapshot,
                               screensHaveSeparateSpaces: Bool, settings: SettingsWindowAnchor?) -> Self {
        guard !manuallyHidden, !suspended, assetsAvailable, !screens.isEmpty else {
            return Self(source: .hidden, frame: nil)
        }
        let normal = WindowPlacement.resolve(mode: mode, manuallyHidden: false, petSize: petSize,
                                             savedDesktopOrigin: savedDesktopOrigin, orcaDockOffset: orcaDockOffset,
                                             screens: screens, orca: orca, screensHaveSeparateSpaces: screensHaveSeparateSpaces)
        if let frame = normal.frame { return Self(source: .normal, frame: frame) }
        if mode == .dockToOrca, let settings {
            return Self(source: .temporaryBesideSettings, frame: settings.petFrame(size: petSize))
        }
        return Self(source: .hidden, frame: nil)
    }
}

public enum PreviewGroup: CaseIterable, Sendable {
    case work, interaction, companion

    public func states(in manifest: AnimationManifest) -> [PetStateName] {
        let states: [PetStateName] = switch self {
        case .work:
            [.idle, .notice, .running, .workIntense, .waiting, .review, .failed, .rainShelter, .cheerJump]
        case .interaction:
            [.waving, .jumping, .dragged, .landing, .petted, .startled, .drowsySit, .pouting]
        case .companion:
            [.runningLeft, .runningRight, .tiptoeLeft, .tiptoeRight, .stretching, .sleeping, .drinking, .listening,
             .peeking, .sitting, .tailGrooming, .sneakSnack, .edgePeekLeft, .edgePeekRight]
        }
        return states.filter(manifest.hasDeclaredState)
    }
}
