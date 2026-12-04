import MikoPetCore
import Testing

@Suite("Localization")
struct LocalizationTests {
    @Test("AppLanguage resolves system preference and explicit overrides accurately")
    func languageResolution() {
        #expect(AppLanguage.zhHans.resolved(preferredLanguages: ["en-US"]) == .zhHans)
        #expect(AppLanguage.en.resolved(preferredLanguages: ["zh-Hans-CN"]) == .en)

        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh-Hans-CN", "en-US"]) == .zhHans)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh-Hant-TW", "en-US"]) == .zhHans)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["zh_CN"]) == .zhHans)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["en-US", "zh-Hans-CN"]) == .en)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["ja-JP", "zh-Hans-CN"]) == .zhHans)
        #expect(AppLanguage.system.resolved(preferredLanguages: ["fr-FR"]) == .en)
        #expect(AppLanguage.system.resolved(preferredLanguages: []) == .en)
    }

    @Test("Chinese and English string tables cover all states, statuses, presets, and self-identifying language labels")
    func completeBilingualCoverage() {
        let zh = AppStrings(language: .zhHans)
        let en = AppStrings(language: .en)

        #expect(zh.audioActivityHint == "音频活跃伴听" && en.audioActivityHint == "Audio Activity Hint")
        #expect(zh.clearGreetingHistory == "清空重逢记录" && en.clearGreetingHistory == "Clear Greeting History")

        // Language names remain recognizable regardless of currently active UI language.
        #expect(zh.languageOptionTitle(.zhHans) == "简体中文")
        #expect(en.languageOptionTitle(.zhHans) == "简体中文")
        #expect(zh.languageOptionTitle(.en) == "English")
        #expect(en.languageOptionTitle(.en) == "English")
        #expect(zh.languageOptionTitle(.system) == "跟随系统")
        #expect(en.languageOptionTitle(.system) == "System Default")

        for state in PetStateName.allCases {
            #expect(!zh.stateTitle(state).isEmpty)
            #expect(en.stateTitle(state) == state.rawValue)
            #expect(zh.stateTitle(state) != en.stateTitle(state))
        }

        for preset in PetSizePreset.allCases {
            #expect(!zh.sizePresetTitle(preset).isEmpty)
            #expect(en.sizePresetTitle(preset) == preset.menuTitle)
            #expect(zh.sizePresetTitle(preset) != en.sizePresetTitle(preset))
        }

        let syncStatuses: [OrcaSyncStatus] = [.live, .livePartial, .paused, .orcaOffline, .reconnecting, .cliUnavailable]
        for status in syncStatuses {
            #expect(!zh.syncStatusTitle(status, isPreview: false, isPaused: false).isEmpty)
            #expect(!en.syncStatusTitle(status, isPreview: false, isPaused: false).isEmpty)
        }
        #expect(zh.syncStatusTitle(.live, isPreview: true, isPaused: false) == "预览")
        #expect(en.syncStatusTitle(.live, isPreview: true, isPaused: false) == "Preview")
        #expect(zh.syncStatusTitle(.live, isPreview: false, isPaused: true) == "已暂停")
        #expect(en.syncStatusTitle(.live, isPreview: false, isPaused: true) == "Paused")

        let keyboardStatuses: [KeyboardSyncStatus] = [.off, .permissionNeeded, .standby, .active, .pausedSecureInput, .unavailable]
        for status in keyboardStatuses {
            #expect(!zh.keyboardStatusTitle(status).isEmpty)
            #expect(!en.keyboardStatusTitle(status).isEmpty)
            #expect(zh.keyboardStatusTitle(status) != en.keyboardStatusTitle(status))
        }

        let axStatuses: [AccessibilityTrackingStatus] = [.off, .permissionNeeded, .onlyInDockMode, .standby, .active, .fallbackL0]
        for status in axStatuses {
            #expect(!zh.accessibilityStatusTitle(status).isEmpty)
            #expect(!en.accessibilityStatusTitle(status).isEmpty)
            #expect(zh.accessibilityStatusTitle(status) != en.accessibilityStatusTitle(status))
        }
    }
}
