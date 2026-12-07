import Foundation

/// Only a normal placement can drive Orca sampling, keyboard sync, or autonomous activities.
public enum PetPlacementSource: Equatable, Sendable {
    case hidden, normal

    public var allowsRuntimeActivity: Bool { self == .normal }
}

extension IdleCompanionEngine {
    public mutating func notePanelActivity(now: TimeInterval, placement: PetPlacementSource,
                                           context: IdleScheduleContext = .defaultDaytime) {
        guard placement.allowsRuntimeActivity else { return }
        noteUserOrAgentActivity(now: now, context: context)
    }
}

/// Official macOS appearance preference for the Settings window.
public enum AppAppearance: String, CaseIterable, Codable, Equatable, Sendable {
    case system
    case light
    case dark
}

public struct SettingsPresentation: Equatable, Sendable {
    public let source: PetPlacementSource
    public let frame: CGRect?

    public static func resolve(mode: DisplayMode, manuallyHidden: Bool, suspended: Bool,
                               assetsAvailable: Bool, petSize: CGSize, savedDesktopOrigin: CGPoint?,
                               orcaDockOffset: CGPoint, screens: [ScreenMetrics], orca: OrcaRuntimeSnapshot,
                               screensHaveSeparateSpaces: Bool) -> Self {
        guard !manuallyHidden, !suspended, assetsAvailable, !screens.isEmpty else {
            return Self(source: .hidden, frame: nil)
        }
        let normal = WindowPlacement.resolve(mode: mode, manuallyHidden: false, petSize: petSize,
                                             savedDesktopOrigin: savedDesktopOrigin, orcaDockOffset: orcaDockOffset,
                                             screens: screens, orca: orca, screensHaveSeparateSpaces: screensHaveSeparateSpaces)
        if let frame = normal.frame { return Self(source: .normal, frame: frame) }
        return Self(source: .hidden, frame: nil)
    }
}
