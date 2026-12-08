import Foundation

public enum ResolvedLanguage: String, Equatable, Sendable {
    case zhHans = "zh-Hans"
    case en
}

public enum AppLanguage: String, CaseIterable, Codable, Equatable, Sendable {
    case system
    case zhHans = "zh-Hans"
    case en

    public func resolved(preferredLanguages: [String] = Locale.preferredLanguages) -> ResolvedLanguage {
        switch self {
        case .zhHans:
            return .zhHans
        case .en:
            return .en
        case .system:
            for code in preferredLanguages {
                let normalized = code.lowercased()
                if normalized.hasPrefix("zh") {
                    return .zhHans
                }
                if normalized.hasPrefix("en") {
                    return .en
                }
            }
            return .en
        }
    }
}

public struct AppStrings: Equatable, Sendable {
    public let language: ResolvedLanguage

    public init(language: ResolvedLanguage) {
        self.language = language
    }

    private func pick(zh: String, en: String) -> String {
        language == .zhHans ? zh : en
    }

    public var assetErrorTitle: String {
        pick(zh: "MikoPet — 资源加载失败", en: "MikoPet — Asset Error")
    }

    public func headerTitle(state: PetStateName, syncStatus: String, displayMode: DisplayMode) -> String {
        "MikoPet — \(stateTitle(state)) (\(syncStatus) · \(shortDisplayModeTitle(displayMode)))"
    }

    public func shortDisplayModeTitle(_ mode: DisplayMode) -> String {
        switch mode {
        case .alwaysOnDesktop:
            return pick(zh: "桌面常驻", en: "Desktop")
        case .dockToOrca:
            return pick(zh: "吸附 Orca", en: "Dock to Orca")
        }
    }

    public func syncStatusTitle(_ status: OrcaSyncStatus, isPaused: Bool) -> String {
        if isPaused {
            return pick(zh: "已暂停", en: "Paused")
        }
        switch status {
        case .live:
            return pick(zh: "实时", en: "Live")
        case .livePartial:
            return pick(zh: "实时（部分）", en: "Live (Partial)")
        case .paused:
            return pick(zh: "已暂停", en: "Paused")
        case .orcaOffline:
            return pick(zh: "Orca 未运行", en: "Orca Offline")
        case .reconnecting:
            return pick(zh: "同步中", en: "Syncing")
        case .cliUnavailable:
            return pick(zh: "CLI 不可用", en: "CLI Unavailable")
        }
    }

    public func stateTitle(_ state: PetStateName) -> String {
        switch state {
        case .idle:
            return pick(zh: "待机", en: "idle")
        case .workIntense: return pick(zh: "高频疾打", en: "work-intense")
        case .drowsySit: return pick(zh: "迷糊缓神", en: "drowsy-sit")
        case .pouting: return pick(zh: "背手赌气", en: "pouting")
        case .rainShelter: return pick(zh: "撑伞避雨", en: "rain-shelter")
        case .cheerJump: return pick(zh: "翻盘欢呼", en: "cheer-jump")
        case .tailGrooming: return pick(zh: "抱尾梳毛", en: "tail-grooming")
        case .sneakSnack: return pick(zh: "偷吃橡果糖", en: "sneak-snack")
        case .remindWater: return pick(zh: "提醒喝水", en: "remind-water")
        case .remindStand: return pick(zh: "提醒站起", en: "remind-stand")
        case .jumping:
            return pick(zh: "跳跃", en: "jumping")
        case .waiting:
            return pick(zh: "等待回复", en: "waiting")
        case .running:
            return pick(zh: "工作中", en: "running")
        case .review:
            return pick(zh: "待阅", en: "review")
        case .waving:
            return pick(zh: "挥手", en: "waving")
        case .failed:
            return pick(zh: "异常", en: "failed")
        case .dragged:
            return pick(zh: "被拎起", en: "dragged")
        case .petted:
            return pick(zh: "摸头享受", en: "petted")
        case .sleeping:
            return pick(zh: "抱尾打盹", en: "sleeping")
        case .startled:
            return pick(zh: "惊醒", en: "startled")
        case .stretching:
            return pick(zh: "伸懒腰", en: "stretching")
        case .drinking:
            return pick(zh: "喝热饮", en: "drinking")
        case .listening:
            return pick(zh: "哼歌摇摆", en: "listening")
        case .peeking:
            return pick(zh: "托腮看你", en: "peeking")
        case .sitting:
            return pick(zh: "乖巧坐姿", en: "sitting")
        }
    }

    public var showMiko: String { pick(zh: "显示 Miko", en: "Show Miko") }
    public var hideMiko: String { pick(zh: "隐藏 Miko", en: "Hide Miko") }
    public var allWorkspaces: String { pick(zh: "全部工作区", en: "All Workspaces") }
    public var focusedWorkspaceOnly: String { pick(zh: "仅当前聚焦工作区", en: "Focused Workspace Only") }
    public var resumeOrcaSync: String { pick(zh: "恢复 Orca 同步", en: "Resume Orca Sync") }
    public var pauseOrcaSync: String { pick(zh: "暂停 Orca 同步", en: "Pause Orca Sync") }
    public var alwaysOnDesktop: String { pick(zh: "全桌面常驻", en: "Always on Desktop") }
    public var dockToOrcaAutoHide: String { pick(zh: "仅 Orca 前台吸附（自动隐藏）", en: "Dock to Orca (Auto-Hide)") }
    public var resetPosition: String { pick(zh: "重置位置", en: "Reset Position") }

    public var sizeMenuTitle: String { pick(zh: "尺寸", en: "Size") }
    public var languageMenuTitle: String { pick(zh: "语言", en: "Language") }
    public var previewStateMenuTitle: String { pick(zh: "状态预览", en: "Preview State") }
    public var liveAutoFromOrca: String { pick(zh: "实时（跟随 Orca）", en: "Live (Auto from Orca)") }
    public var quitMikoPet: String { pick(zh: "退出 MikoPet", en: "Quit MikoPet") }

    public func sizePresetTitle(_ preset: PetSizePreset) -> String {
        switch preset {
        case .small:
            return pick(zh: "小 (96 pt)", en: "Small (96 pt)")
        case .medium:
            return pick(zh: "中 (128 pt)", en: "Medium (128 pt)")
        case .large:
            return pick(zh: "大 (192 pt)", en: "Large (192 pt)")
        case .extraLarge:
            return pick(zh: "特大 (256 pt)", en: "Extra Large (256 pt)")
        }
    }

    public func languageOptionTitle(_ option: AppLanguage) -> String {
        switch option {
        case .system:
            return pick(zh: "跟随系统", en: "System Default")
        case .zhHans:
            return "简体中文"
        case .en:
            return "English"
        }
    }

    public func appearanceOptionTitle(_ option: AppAppearance) -> String {
        switch option {
        case .system:
            return pick(zh: "跟随系统", en: "System")
        case .light:
            return pick(zh: "浅色", en: "Light")
        case .dark:
            return pick(zh: "深色", en: "Dark")
        }
    }

    public var audioActivityHint: String { pick(zh: "音频活跃伴听", en: "Audio Activity Hint") }
    public var companionJournal: String { pick(zh: "陪伴手账", en: "Companion Journal") }
    public var recordCompanionJournal: String { pick(zh: "记录陪伴手账", en: "Record Companion Journal") }
    public var clearCompanionJournal: String { pick(zh: "清空陪伴手账", en: "Clear Companion Journal") }

    public func journalStatistics(_ journal: CompanionJournalSnapshot) -> [String] {
        [
            pick(zh: "相伴 \(journal.companionDays) 天", en: "Days together: \(journal.companionDays)"),
            pick(zh: "摸头 \(journal.headPats) 次", en: "Head pats: \(journal.headPats)"),
            pick(zh: "见证完成稿 \(journal.completionsWitnessed) 次", en: "Completions witnessed: \(journal.completionsWitnessed)"),
            pick(zh: "见证翻盘 \(journal.comebacksWitnessed) 次", en: "Comebacks witnessed: \(journal.comebacksWitnessed)"),
            pick(zh: "一起喝茶 \(journal.drinksShared) 次", en: "Drinks shared: \(journal.drinksShared)"),
            pick(zh: "一起休息 \(journal.breaksTaken) 次", en: "Breaks taken: \(journal.breaksTaken)"),
            pick(zh: "时段共度 \(journal.ritualsCompleted) 次", en: "Time rituals shared: \(journal.ritualsCompleted)")
        ]
    }

    public var clearGreetingHistory: String { pick(zh: "清空重逢记录", en: "Clear Greeting History") }
    public func ritualTitle(_ ritual: DailyRitualKind, completed: Bool = false) -> String {
        let title = switch ritual {
        case .morningGreeting: pick(zh: "道早安", en: "Say Good Morning")
        case .afternoonTea: pick(zh: "一起喝茶", en: "Share Tea")
        case .nightWatchCheer: pick(zh: "深夜打气", en: "Night Watch Cheer")
        }
        return completed ? pick(zh: "\(title)（今日已完成）", en: "\(title) (Done Today)") : title
    }

    public func ritualSpotlightTitle(_ ritual: DailyRitualKind) -> String {
        switch ritual {
        case .morningGreeting: pick(zh: "和 Miko 道早安", en: "Say Good Morning to Miko")
        case .afternoonTea: pick(zh: "和 Miko 一起喝茶", en: "Share Tea with Miko")
        case .nightWatchCheer: pick(zh: "给熬夜的 Miko 打气", en: "Cheer On Night-Watch Miko")
        }
    }

    public func timePhaseTitle(_ phase: TimeOfDayPhase) -> String {
        switch phase {
        case .morning: pick(zh: "清晨", en: "Morning")
        case .daytime: pick(zh: "白昼", en: "Daytime")
        case .evening: pick(zh: "傍晚", en: "Evening")
        case .lateNight: pick(zh: "深夜", en: "Late Night")
        }
    }

    public func timePhaseShortTitle(_ phase: TimeOfDayPhase) -> String {
        switch phase {
        case .morning: pick(zh: "早", en: "Morn")
        case .daytime: pick(zh: "日", en: "Day")
        case .evening: pick(zh: "晚", en: "Eve")
        case .lateNight: pick(zh: "夜", en: "Night")
        }
    }

    public func rankTitle(_ rank: CompanionRank) -> String {
        switch rank {
        case .sparkApprentice: pick(zh: "Lv.1 见习星火官", en: "Lv.1 Spark Apprentice")
        case .deskPartner: pick(zh: "Lv.2 桌角常驻搭档", en: "Lv.2 Desk Companion")
        case .dawnDuskCompanion: pick(zh: "Lv.3 晨昏同行者", en: "Lv.3 Dawn-Dusk Companion")
        case .sparkRanger: pick(zh: "Lv.4 星火巡林官", en: "Lv.4 Spark Ranger")
        }
    }

    public func sparkPointsValue(_ points: Int) -> String {
        pick(zh: "累计 \(points) 星火", en: "\(points) Spark")
    }

    public func nextRankProgress(_ pointsRemaining: Int, nextRank: CompanionRank) -> String {
        pick(zh: "距 \(rankTitle(nextRank)) 还差 \(pointsRemaining) 星火",
             en: "\(pointsRemaining) Spark to \(rankTitle(nextRank))")
    }

    public func milestoneTitle(_ milestone: CompanionMilestone) -> String {
        switch milestone {
        case .firstSpark: pick(zh: "初点星火", en: "First Spark")
        case .weekTogether: pick(zh: "七日同行", en: "Week Together")
        case .gentlePats: pick(zh: "耳尖温柔", en: "Gentle Pats")
        case .comebackWitness: pick(zh: "翻盘同庆", en: "Comeback Witness")
        case .healthyBreaks: pick(zh: "起身接水官", en: "Water & Stretch")
        case .teaAndTime: pick(zh: "朝暮茶约", en: "Tea & Time")
        }
    }

    public func milestoneDescription(_ milestone: CompanionMilestone) -> String {
        switch milestone {
        case .firstSpark: pick(zh: "和 Miko 一起度过第 1 天", en: "Spend 1 day together")
        case .weekTogether: pick(zh: "累计相伴达到 7 天", en: "Reach 7 days together")
        case .gentlePats: pick(zh: "累计被摸头 20 次", en: "Receive 20 gentle head pats")
        case .comebackWitness: pick(zh: "见证 3 次连败后翻盘", en: "Witness 3 comebacks")
        case .healthyBreaks: pick(zh: "一起起身休息 5 次", en: "Take 5 breaks together")
        case .teaAndTime: pick(zh: "完成 3 次时段轻互动", en: "Complete 3 time rituals")
        }
    }

    // MARK: - Break Reminders

    public func breakCardTitle(_ cue: BreakVisualCue) -> String {
        switch cue {
        case .water: pick(zh: "起来接杯水吧", en: "Time to stretch & grab water")
        case .stand: pick(zh: "起来活动一下吧", en: "Time to stand up & stretch")
        }
    }

    public func breakCardBody(_ cue: BreakVisualCue) -> String {
        switch cue {
        case .water:
            pick(zh: "已经坐了一会儿，起身走两步喝口水，我帮你盯着工作台",
                 en: "Take a quick step away and hydrate—I'll keep an eye on your desk.")
        case .stand:
            pick(zh: "站起来舒展下肩颈、接杯水歇会儿吧，回来继续高效推进",
                 en: "Stand up, roll your shoulders, and grab some water—I'll watch things here.")
        }
    }

    public var breakConfirmButton: String { pick(zh: "喝了 / 起来了", en: "Done") }
    public func breakSnoozeButton(_ minutes: Int) -> String {
        pick(zh: "稍后 \(minutes) 分钟", en: "Snooze \(minutes)m")
    }
    public var breakSkipButton: String { pick(zh: "跳过", en: "Skip") }
    public var breakPreviewBadge: String { pick(zh: "试演", en: "Preview") }

    public var breakMenuHeaderActive: String { pick(zh: "起来接杯水", en: "Break Reminder") }
    public var breakMenuHeaderPending: String { pick(zh: "起来接杯水（待确认）", en: "Break Reminder (Pending)") }
    public var breakMenuBarTooltip: String {
        pick(zh: "MikoPet — 起来接杯水（待确认）", en: "MikoPet — Break reminder pending")
    }

    public func breakHiddenBehaviorTitle(_ behavior: BreakReminderHiddenBehavior) -> String {
        switch behavior {
        case .peekMiko: pick(zh: "探头现身 + 卡片", en: "Peek Miko + Card")
        case .cardOnly: pick(zh: "仅弹出卡片", en: "Floating Card Only")
        case .menuBarOnly: pick(zh: "仅菜单栏轻提示", en: "Menu Bar Only")
        }
    }

    public func breakMinutesValue(_ minutes: Int) -> String {
        pick(zh: "\(minutes) 分钟", en: "\(minutes) min")
    }

    public func breakStatusCountdown(minutes: Int, isDueSoon: Bool) -> String {
        if isDueSoon {
            return pick(zh: "即将提醒", en: "Due soon")
        }
        if minutes < 1 {
            return pick(zh: "不到 1 分钟", en: "Under 1 min")
        }
        return pick(zh: "约 \(minutes) 分钟后", en: "In ~\(minutes) min")
    }
}

public enum SettingsText: CaseIterable, Sendable {
    case videoPack, speed, original, lively, brisk, bubbles, choosePack, importClip, restorePack, builtin, external, sessionPack, noPack, replay, demoEnd, intro, looping, outro, single, finished, fallback, importInProgress
    case windowTitle, openSettings, closeWindow, general, orca, reminders, tokenSpeed, companion, animations, hidden
    case appearance, mode, position, interface, appearanceMode, language, modeHelp
    case companionDays, headPats, completionsWitnessed, comebacksWitnessed, drinksShared, breaksTaken, ritualsCompleted, journalPrivacy
    case todayDigest, currentTimePhase, todayRitualLabel, ritualCompletedToday, ritualMenuHint
    case middayQuietWindow, middayQuietHint, todayRitualsCompletedLabel
    case todayHeadPats, todayCompletions, todayBreaks, todayActivityEmpty, todayActivityJournalPaused
    case sparkGrowthHeader, maxRankEarned, milestonesTitle, milestoneUnlocked, sparkGrowthFooter
    case breakScheduleHeader, breakEnableToggle, breakIntervalPresets, breakIntervalStepper, breakSnoozeStepper
    case breakSoundToggle, breakBehaviorHeader, breakHiddenBehavior, breakOrcaBreakpointToggle, breakOrcaBreakpointHelp
    case breakEmptyRoomToggle, breakEmptyRoomPrivacyHelp, breakPreviewButton, breakPreviewHelp
    case breakStatusOff, breakStatusSuspended, breakStatusPrompting, breakStatusQuietBadge, breakStatusDeferred
    case dailyContext, greetingHistory, audioHintHelp
    case sync, current, automaticSync, scope, syncHelp, status
    case previewHelp, work, interaction, companionAnimations
}

extension AppStrings {
    public subscript(_ text: SettingsText) -> String {
        switch text {
        case .videoPack: pick(zh: "动作与视频包", en: "Actions & Video Pack")
        case .speed: pick(zh: "动作速度", en: "Playback Speed")
        case .original: pick(zh: "原速", en: "Original")
        case .lively: pick(zh: "灵动", en: "Lively")
        case .brisk: pick(zh: "轻快", en: "Brisk")
        case .bubbles: pick(zh: "显示互动气泡", en: "Show speech bubbles")
        case .choosePack: pick(zh: "选择视频包…", en: "Choose Video Pack…")
        case .importClip: pick(zh: "导入视频…", en: "Import Video…")
        case .restorePack: pick(zh: "恢复内置视频包", en: "Restore Built-in Pack")
        case .builtin: pick(zh: "内置", en: "Built-in")
        case .external: pick(zh: "外部视频包", en: "External pack")
        case .sessionPack: pick(zh: "临时视频包", en: "Session pack")
        case .noPack: pick(zh: "没有可用的视频包", en: "No video pack available")
        case .replay: pick(zh: "重播", en: "Replay")
        case .demoEnd: pick(zh: "演示收尾", en: "Play Ending")
        case .intro: pick(zh: "入场中", en: "Intro")
        case .looping: pick(zh: "循环中", en: "Looping")
        case .outro: pick(zh: "收尾中", en: "Ending")
        case .single: pick(zh: "单次播放中", en: "Playing once")
        case .finished: pick(zh: "已播完", en: "Finished")
        case .importInProgress: pick(zh: "视频包正在导入中，请稍候。", en: "An import is already updating this video pack.")
        case .fallback: pick(zh: "外部视频包加载失败，已回退", en: "External pack unavailable. Using fallback")
        case .windowTitle: pick(zh: "MikoPet 设置", en: "MikoPet Settings")
        case .openSettings: pick(zh: "设置…", en: "Settings…")
        case .closeWindow: pick(zh: "关闭窗口", en: "Close Window")
        case .general: pick(zh: "常规外观", en: "General")
        case .orca: pick(zh: "Orca 联动", en: "Orca Sync")
        case .reminders: pick(zh: "休息提醒", en: "Break Reminders")
        case .tokenSpeed: pick(zh: "Token 速度", en: "Token Speed")
        case .companion: pick(zh: "陪伴", en: "Companion")
        case .animations: pick(zh: "动作预览", en: "Animations")
        case .hidden: pick(zh: "已隐藏", en: "Hidden")
        case .appearance: pick(zh: "外观与位置", en: "Appearance & Position")
        case .mode: pick(zh: "展示模式", en: "Display Mode")
        case .position: pick(zh: "位置", en: "Position")
        case .interface: pick(zh: "界面", en: "Interface")
        case .appearanceMode: pick(zh: "界面外观", en: "Appearance")
        case .language: pick(zh: "界面语言", en: "Interface Language")
        case .modeHelp: pick(zh: "全桌面常驻会在各桌面显示 Miko。吸附模式仅在 Orca 位于前台且有可见窗口时显示。", en: "Desktop mode shows Miko across desktops. Dock mode follows a visible Orca window while Orca is in front.")
        case .sync: pick(zh: "同步状态", en: "Sync Status")
        case .current: pick(zh: "当前状态", en: "Current Status")
        case .automaticSync: pick(zh: "自动同步 Orca 状态", en: "Sync Orca Status Automatically")
        case .scope: pick(zh: "监听范围", en: "Workspace Scope")
        case .syncHelp: pick(zh: "仅使用本地工作区的状态元数据，不读取对话、提示词或代码。隐藏、锁屏及休眠期间暂停采样。", en: "Only approved local workspace status metadata is used. Conversations, prompts, and code stay private. Sampling pauses while Miko is hidden, the screen is locked, or the Mac is asleep.")
        case .companionDays: pick(zh: "陪伴天数", en: "Days together")
        case .headPats: pick(zh: "被摸头次数", en: "Head pats")
        case .completionsWitnessed: pick(zh: "见证完成稿", en: "Completions witnessed")
        case .comebacksWitnessed: pick(zh: "见证连败翻盘", en: "Comebacks witnessed")
        case .drinksShared: pick(zh: "捧杯共饮", en: "Drinks shared")
        case .breaksTaken: pick(zh: "一起休息", en: "Breaks taken")
        case .ritualsCompleted: pick(zh: "时段共度", en: "Time rituals shared")
        case .journalPrivacy: pick(zh: "手账只在本机保存日期与匿名计数，不记录路径、工作区名、对话或按键内容；清空仅重置手账与今日小结，不影响重逢记录。",
                                   en: "The journal stores only dates and anonymous counts on this Mac—never paths, workspace names, conversations, or keystrokes. Clearing resets only the journal and today's digest without affecting greeting history.")
        case .todayDigest: pick(zh: "今日小结", en: "Today's Digest")
        case .currentTimePhase: pick(zh: "当前本地时段", en: "Current Local Phase")
        case .todayRitualLabel: pick(zh: "当前时段轻互动", en: "Current Time Ritual")
        case .ritualCompletedToday: pick(zh: "今日已完成 ✓", en: "Completed Today ✓")
        case .ritualMenuHint: pick(zh: "可在状态栏或右键菜单触发", en: "Available in menu bar or right-click menu")
        case .middayQuietWindow: pick(zh: "午间静守中", en: "Midday Quiet Hours")
        case .middayQuietHint: pick(zh: "11:00–15:00 安静陪伴，下午茶时段将于 15:00 开启",
                                   en: "Quiet focus from 11:00 to 15:00; tea time opens at 15:00")
        case .todayRitualsCompletedLabel: pick(zh: "今日已达成", en: "Done today")
        case .todayHeadPats: pick(zh: "今日摸头", en: "Head pats")
        case .todayCompletions: pick(zh: "见证完成稿", en: "Completions")
        case .todayBreaks: pick(zh: "一起休息", en: "Breaks")
        case .todayActivityEmpty: pick(zh: "今天还没开始计次——摸摸 Miko、见证完成稿或一起休息后会温柔记在这里。",
                                     en: "A quiet day so far — head pats, witnessed completions, and shared breaks appear here.")
        case .todayActivityJournalPaused: pick(zh: "陪伴手账已停用，开启后即可记入今日小结与星火成长。",
                                             en: "Companion journal is paused. Enable it below to track today's digest and Spark growth.")
        case .sparkGrowthHeader: pick(zh: "星火成长与里程碑", en: "Spark Rank & Milestones")
        case .maxRankEarned: pick(zh: "已获正式巡林官徽章", en: "Official Spark Ranger Badge Earned")
        case .milestonesTitle: pick(zh: "同行徽章", en: "Milestones")
        case .milestoneUnlocked: pick(zh: "已解锁", en: "Unlocked")
        case .sparkGrowthFooter: pick(zh: "星火值与徽章仅随累计相伴与日常点滴温和生长，不会因忙碌或离开而倒扣。",
                                      en: "Spark points and milestones grow gently from shared moments—never lost or penalized when you step away.")
        case .breakScheduleHeader: pick(zh: "节奏与提醒", en: "Schedule & Alerts")
        case .breakEnableToggle: pick(zh: "定时提醒起来接杯水", en: "Enable Water & Stretch Reminders")
        case .breakIntervalPresets: pick(zh: "常用间隔", en: "Preset Interval")
        case .breakIntervalStepper: pick(zh: "自定义间隔", en: "Custom Interval")
        case .breakSnoozeStepper: pick(zh: "稍后提醒时长", en: "Snooze Duration")
        case .breakSoundToggle: pick(zh: "温和提示音", en: "Gentle Sound Alert")
        case .breakBehaviorHeader: pick(zh: "时机与隐私保护", en: "Timing & Privacy")
        case .breakHiddenBehavior: pick(zh: "Miko 未显示时", en: "When Miko Is Hidden")
        case .breakOrcaBreakpointToggle: pick(zh: "趁 Orca 忙碌空档顺势提醒", en: "Time Reminders Around Orca Activity")
        case .breakOrcaBreakpointHelp: pick(zh: "临近到点且 Orca 刚好开始执行任务时顺势轻提醒；正在等待审批、报错或拖拽 Miko 时不打扰。",
                                             en: "Gently prompts near the deadline when Orca starts working; defers during waiting/failure alerts or while dragging Miko.")
        case .breakEmptyRoomToggle: pick(zh: "离开电脑自动算作已休息", en: "Count Idle Away Time as Break")
        case .breakEmptyRoomPrivacyHelp: pick(zh: "仅在提醒即将触发时按需读取系统空闲时长（L0 零权限），绝不后台轮询，也不读取按键字符或窗口内容；锁屏、熄屏或休眠 ≥5 分钟自动重置计时。",
                                               en: "Reads macOS system idle time only on demand right before a reminder fires (L0, zero permissions, zero polling, never reads keystrokes). Screen lock, display sleep, or system sleep ≥5 min resets the timer.")
        case .breakPreviewButton: pick(zh: "立即试演提醒", en: "Preview Reminder Now")
        case .breakPreviewHelp: pick(zh: "立即预览提醒卡片与动作反馈，不改变当前倒计时或陪伴手账计数。",
                                     en: "Previews the reminder card and animation without altering your schedule or journal counts.")
        case .breakStatusOff: pick(zh: "已关闭", en: "Off")
        case .breakStatusSuspended: pick(zh: "锁屏、熄屏或休眠中已暂停", en: "Paused (Locked / Asleep)")
        case .breakStatusPrompting: pick(zh: "正在提醒中", en: "Prompting now")
        case .breakStatusQuietBadge: pick(zh: "待确认（可在菜单栏响应）", en: "Pending in menu bar")
        case .breakStatusDeferred: pick(zh: "等待忙碌空档后提醒", en: "Deferred until pause")
        case .dailyContext: pick(zh: "日常共生与重逢记录", en: "Daily Context & Greeting History")
        case .status: pick(zh: "状态", en: "Status")
        case .greetingHistory: pick(zh: "重逢记录", en: "Greeting History")
        case .audioHintHelp: pick(zh: "伴听仅感知系统音频输出是否持续活跃，无需隐私权限，也不录制音频。",
                                  en: "Miko senses only whether system audio output stays active. This requires no privacy permissions and records no audio.")
        case .previewHelp: pick(zh: "在设置窗口内试看动作与倍速，不影响桌面上的 Miko 与 Orca 同步。", en: "Preview actions and playback speed here while desktop Miko and Orca sync continue.")
        case .work: pick(zh: "工作与状态", en: "Work & Status")
        case .interaction: pick(zh: "互动与情绪", en: "Interactions & Emotions")
        case .companionAnimations: pick(zh: "日常与待机", en: "Daily & Idle")
        }
    }
}
