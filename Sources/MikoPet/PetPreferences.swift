import CoreGraphics
import Foundation
import MikoPetCore

final class PetPreferences {
    private enum Key {
        static let displayMode = "mikoPet.displayMode"
        static let sizePreset = "mikoPet.sizePreset"
        static let language = "mikoPet.language"
        static let agentScope = "mikoPet.agentScope"
        static let isOrcaSyncPaused = "mikoPet.isOrcaSyncPaused"
        static let isKeyboardSyncEnabled = "mikoPet.isKeyboardSyncEnabled"
        static let isAccessibilityTrackingEnabled = "mikoPet.isAccessibilityTrackingEnabled"
        static let hasDesktopOrigin = "mikoPet.hasDesktopOrigin"
        static let desktopOriginX = "mikoPet.desktopOriginX"
        static let desktopOriginY = "mikoPet.desktopOriginY"
        static let orcaDockOffsetX = "mikoPet.orcaDockOffsetX"
        static let orcaDockOffsetY = "mikoPet.orcaDockOffsetY"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var displayMode: DisplayMode {
        get {
            guard let raw = defaults.string(forKey: Key.displayMode),
                  let mode = DisplayMode(rawValue: raw)
            else {
                return .alwaysOnDesktop
            }
            return mode
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.displayMode)
        }
    }

    var sizePreset: PetSizePreset {
        get {
            let raw = defaults.integer(forKey: Key.sizePreset)
            return PetSizePreset(rawValue: raw) ?? .medium
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.sizePreset)
        }
    }

    var language: AppLanguage {
        get {
            guard let raw = defaults.string(forKey: Key.language),
                  let selected = AppLanguage(rawValue: raw)
            else {
                return .system
            }
            return selected
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.language)
        }
    }

    var agentScope: AgentScope {
        get {
            guard let raw = defaults.string(forKey: Key.agentScope),
                  let scope = AgentScope(rawValue: raw)
            else {
                return .allWorkspaces
            }
            return scope
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.agentScope)
        }
    }

    var isOrcaSyncPaused: Bool {
        get {
            defaults.bool(forKey: Key.isOrcaSyncPaused)
        }
        set {
            defaults.set(newValue, forKey: Key.isOrcaSyncPaused)
        }
    }

    var isKeyboardSyncEnabled: Bool {
        get {
            defaults.bool(forKey: Key.isKeyboardSyncEnabled)
        }
        set {
            defaults.set(newValue, forKey: Key.isKeyboardSyncEnabled)
        }
    }

    var isAccessibilityTrackingEnabled: Bool {
        get {
            defaults.bool(forKey: Key.isAccessibilityTrackingEnabled)
        }
        set {
            defaults.set(newValue, forKey: Key.isAccessibilityTrackingEnabled)
        }
    }

    var desktopOrigin: CGPoint? {
        get {
            guard defaults.bool(forKey: Key.hasDesktopOrigin) else {
                return nil
            }
            return CGPoint(
                x: defaults.double(forKey: Key.desktopOriginX),
                y: defaults.double(forKey: Key.desktopOriginY)
            )
        }
        set {
            if let point = newValue {
                defaults.set(true, forKey: Key.hasDesktopOrigin)
                defaults.set(Double(point.x), forKey: Key.desktopOriginX)
                defaults.set(Double(point.y), forKey: Key.desktopOriginY)
            } else {
                defaults.set(false, forKey: Key.hasDesktopOrigin)
                defaults.removeObject(forKey: Key.desktopOriginX)
                defaults.removeObject(forKey: Key.desktopOriginY)
            }
        }
    }

    var orcaDockOffset: CGPoint {
        get {
            CGPoint(
                x: defaults.double(forKey: Key.orcaDockOffsetX),
                y: defaults.double(forKey: Key.orcaDockOffsetY)
            )
        }
        set {
            defaults.set(Double(newValue.x), forKey: Key.orcaDockOffsetX)
            defaults.set(Double(newValue.y), forKey: Key.orcaDockOffsetY)
        }
    }
}
