import AppKit
import Foundation
import MikoPetCore
@testable import MikoPet
import Testing

@Suite("Settings presentation")
struct SettingsPresentationTests {
    @Test func appAppearanceDefaultsToSystemAndPersists() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        #expect(prefs.appAppearance == .system)
        #expect(prefs.sizePreset == .extraLarge)
        for mode in [AppAppearance.light, .dark, .system] {
            prefs.appAppearance = mode
            #expect(prefs.appAppearance == mode)
        }
        #expect(AppAppearance.system.nsAppearance == nil)
        #expect(AppAppearance.light.nsAppearance?.name == .aqua)
        #expect(AppAppearance.dark.nsAppearance?.name == .darkAqua)
    }

    @Test func bilingualSettingsLabelsAndHelp() {
        let zh = AppStrings(language: .zhHans), en = AppStrings(language: .en)
        for label in SettingsText.allCases {
            #expect(!zh[label].isEmpty && !en[label].isEmpty && zh[label] != en[label])
        }
        for appearance in AppAppearance.allCases {
            let zhTitle = zh.appearanceOptionTitle(appearance)
            let enTitle = en.appearanceOptionTitle(appearance)
            #expect(!zhTitle.isEmpty && !enTitle.isEmpty && zhTitle != enTitle)
        }
        #expect(zh[.openSettings] == "设置…" && en[.appearanceMode] == "Appearance")
        #expect(zh.appearanceOptionTitle(.system) == "跟随系统" && en.appearanceOptionTitle(.system) == "System")
    }
}
