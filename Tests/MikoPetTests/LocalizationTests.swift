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
            #expect(!zh.syncStatusTitle(status, isPaused: false).isEmpty)
            #expect(!en.syncStatusTitle(status, isPaused: false).isEmpty)
        }
        #expect(zh.syncStatusTitle(.live, isPaused: true) == "已暂停")
        #expect(en.syncStatusTitle(.live, isPaused: true) == "Paused")

        for text in SettingsText.allCases {
            #expect(!zh[text].isEmpty)
            #expect(!en[text].isEmpty)
            #expect(zh[text] != en[text])
        }

        let zhShortPhases = Set(TimeOfDayPhase.allCases.map { zh.timePhaseShortTitle($0) })
        let enShortPhases = Set(TimeOfDayPhase.allCases.map { en.timePhaseShortTitle($0) })
        #expect(zhShortPhases.count == TimeOfDayPhase.allCases.count)
        #expect(enShortPhases.count == TimeOfDayPhase.allCases.count)
        for phase in TimeOfDayPhase.allCases {
            #expect(!zh.timePhaseTitle(phase).isEmpty && !en.timePhaseTitle(phase).isEmpty)
            #expect(zh.timePhaseTitle(phase) != en.timePhaseTitle(phase))
            #expect(zh.timePhaseShortTitle(phase) != en.timePhaseShortTitle(phase))
        }

        for ritual in DailyRitualKind.allCases {
            #expect(!zh.ritualTitle(ritual).isEmpty && !en.ritualTitle(ritual).isEmpty)
            #expect(zh.ritualTitle(ritual) != en.ritualTitle(ritual))
            #expect(zh.ritualTitle(ritual, completed: true) != zh.ritualTitle(ritual, completed: false))
            #expect(en.ritualTitle(ritual, completed: true) != en.ritualTitle(ritual, completed: false))
            #expect(!zh.ritualSpotlightTitle(ritual).isEmpty && !en.ritualSpotlightTitle(ritual).isEmpty)
            #expect(zh.ritualSpotlightTitle(ritual) != en.ritualSpotlightTitle(ritual))
        }

        for rank in CompanionRank.allCases {
            #expect(zh.rankTitle(rank).contains("Lv."))
            #expect(en.rankTitle(rank).contains("Lv."))
            #expect(zh.rankTitle(rank) != en.rankTitle(rank))
        }

        for milestone in CompanionMilestone.allCases {
            #expect(!zh.milestoneTitle(milestone).isEmpty && !en.milestoneTitle(milestone).isEmpty)
            #expect(zh.milestoneTitle(milestone) != en.milestoneTitle(milestone))
            #expect(!zh.milestoneDescription(milestone).isEmpty && !en.milestoneDescription(milestone).isEmpty)
            #expect(zh.milestoneDescription(milestone) != en.milestoneDescription(milestone))
        }

        let sampleJournal = CompanionJournalSnapshot(companionDays: 7, headPats: 20, completionsWitnessed: 8,
                                                     comebacksWitnessed: 3, drinksShared: 4, breaksTaken: 5,
                                                     ritualsCompleted: 3)
        #expect(zh.journalStatistics(sampleJournal).count == 7)
        #expect(en.journalStatistics(sampleJournal).count == 7)
        #expect(zh.sparkPointsValue(15) != en.sparkPointsValue(15))
        #expect(zh.nextRankProgress(5, nextRank: .deskPartner) != en.nextRankProgress(5, nextRank: .deskPartner))
    }
}
