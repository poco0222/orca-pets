import CoreGraphics
import Foundation
import MikoPetCore
import MikoSpeedCore
import MikoVideoCore


final class PetPreferences {
    var videoPackPath: String? {
        get { defaults.string(forKey: "mikoPet.videoPackPath") }
        set { defaults.set(newValue, forKey: "mikoPet.videoPackPath") }
    }
    var showsSpeechBubble: Bool {
        get { defaults.bool(forKey: "mikoPet.showsSpeechBubble") }
        set { defaults.set(newValue, forKey: "mikoPet.showsSpeechBubble") }
    }
    var videoPlaybackTempo: VideoPlaybackTempo {
        get { defaults.string(forKey: Key.videoPlaybackTempo).flatMap(VideoPlaybackTempo.init(rawValue:)) ?? .lively }
        set { defaults.set(newValue.rawValue, forKey: Key.videoPlaybackTempo) }
    }

    private enum Key {
        static let videoPlaybackTempo = "mikoPet.videoPlaybackTempo"
        static let displayMode = "mikoPet.displayMode"
        static let sizePreset = "mikoPet.sizePreset"
        static let appAppearance = "mikoPet.appAppearance"
        static let language = "mikoPet.language"
        static let agentScope = "mikoPet.agentScope"
        static let isOrcaSyncPaused = "mikoPet.isOrcaSyncPaused"
        static let isKeyboardSyncEnabled = "mikoPet.isKeyboardSyncEnabled"
        static let isAccessibilityTrackingEnabled = "mikoPet.isAccessibilityTrackingEnabled"
        static let isAudioHintEnabled = "mikoPet.isAudioHintEnabled"
        static let lastVisibleTimestamp = "mikoPet.lastVisibleTimestamp"
        static let lastVisibleDate = "mikoPet.lastVisibleDate"
        static let hasDesktopOrigin = "mikoPet.hasDesktopOrigin"
        static let desktopOriginX = "mikoPet.desktopOriginX"
        static let desktopOriginY = "mikoPet.desktopOriginY"
        static let orcaDockOffsetX = "mikoPet.orcaDockOffsetX"
        static let orcaDockOffsetY = "mikoPet.orcaDockOffsetY"
        static let isSpeedMonitorEnabled = "mikoPet.isSpeedMonitorEnabled"
        static let speedMonitorConfig = "mikoPet.speedMonitorConfig"
        static let breakReminderConfig = "mikoPet.breakReminderConfig"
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
            return PetSizePreset(rawValue: raw) ?? .extraLarge
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.sizePreset)
        }
    }

    var appAppearance: AppAppearance {
        get {
            guard let raw = defaults.string(forKey: Key.appAppearance),
                  let selected = AppAppearance(rawValue: raw)
            else {
                return .system
            }
            return selected
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.appAppearance)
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

    var isAudioHintEnabled: Bool {
        get { defaults.object(forKey: Key.isAudioHintEnabled) as? Bool ?? true }
        set { defaults.set(newValue, forKey: Key.isAudioHintEnabled) }
    }

    private static let journalPrefix = "mikoPet.journal."
    private static let journalCounters: [(String, KeyPath<CompanionJournalSnapshot, Int> & Sendable)] = [
        ("companionDays", \.companionDays), ("headPats", \.headPats), ("completionsWitnessed", \.completionsWitnessed),
        ("comebacksWitnessed", \.comebacksWitnessed), ("drinksShared", \.drinksShared), ("breaksTaken", \.breaksTaken)
    ]

    var isCompanionJournalEnabled: Bool {
        get { defaults.object(forKey: Self.journalPrefix + "isEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: Self.journalPrefix + "isEnabled") }
    }

    var companionJournal: CompanionJournalSnapshot {
        func count(_ name: String) -> Int { defaults.integer(forKey: Self.journalPrefix + name) }
        return .init(isEnabled: isCompanionJournalEnabled, companionDays: count("companionDays"),
                     lastCountedDayKey: defaults.string(forKey: Self.journalPrefix + "lastCountedDayKey"),
                     headPats: count("headPats"), completionsWitnessed: count("completionsWitnessed"),
                     comebacksWitnessed: count("comebacksWitnessed"), drinksShared: count("drinksShared"),
                     breaksTaken: count("breaksTaken"))
    }

    func recordJournal(_ update: (inout CompanionJournalSnapshot) -> Void) {
        guard isCompanionJournalEnabled else { return }
        let previous = companionJournal
        var next = previous
        update(&next)
        for (name, count) in Self.journalCounters where next[keyPath: count] != previous[keyPath: count] {
            defaults.set(next[keyPath: count], forKey: Self.journalPrefix + name)
        }
        if next.lastCountedDayKey != previous.lastCountedDayKey {
            defaults.set(next.lastCountedDayKey, forKey: Self.journalPrefix + "lastCountedDayKey")
        }
    }

    func clearCompanionJournal() {
        for (name, _) in Self.journalCounters { defaults.removeObject(forKey: Self.journalPrefix + name) }
        defaults.removeObject(forKey: Self.journalPrefix + "lastCountedDayKey")
    }

    var lastVisibleTimestamp: TimeInterval? { defaults.object(forKey: Key.lastVisibleTimestamp) as? Double }
    var lastVisibleDate: String? { defaults.string(forKey: Key.lastVisibleDate) }
    var hasGreetingHistory: Bool { lastVisibleTimestamp != nil || lastVisibleDate != nil }

    func recordVisiblePresence(at date: Date, calendar: Calendar = .current) {
        defaults.set(date.timeIntervalSince1970, forKey: Key.lastVisibleTimestamp)
        defaults.set(PresenceGreetingEvaluator.localDayKey(for: date, calendar: calendar), forKey: Key.lastVisibleDate)
    }

    func clearGreetingHistory() {
        defaults.removeObject(forKey: Key.lastVisibleTimestamp)
        defaults.removeObject(forKey: Key.lastVisibleDate)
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

    var isSpeedMonitorEnabled: Bool {
        get { defaults.bool(forKey: Key.isSpeedMonitorEnabled) }
        set { defaults.set(newValue, forKey: Key.isSpeedMonitorEnabled) }
    }

    var speedMonitorConfig: SpeedMonitorConfig {
        get {
            guard let data = defaults.data(forKey: Key.speedMonitorConfig),
                  let decoded = try? JSONDecoder().decode(SpeedMonitorConfig.self, from: data)
            else {
                return SpeedMonitorConfig()
            }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Key.speedMonitorConfig)
            }
        }
    }

    var breakReminderConfig: BreakReminderConfig {
        get {
            guard let data = defaults.data(forKey: Key.breakReminderConfig),
                  let decoded = try? JSONDecoder().decode(BreakReminderConfig.self, from: data)
            else {
                return BreakReminderConfig()
            }
            return decoded
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) {
                defaults.set(data, forKey: Key.breakReminderConfig)
            }
        }
    }
}
