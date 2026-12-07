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

    public var optionalFeaturesMenuTitle: String { pick(zh: "可选增强", en: "Optional Features") }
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
            pick(zh: "一起喝茶 \(journal.drinksShared) 次", en: "Drinks shared: \(journal.drinksShared)")
        ]
    }

    public var clearGreetingHistory: String { pick(zh: "清空重逢记录", en: "Clear Greeting History") }
    public var keyboardRhythmSync: String { pick(zh: "键盘敲击节奏同步", en: "Keyboard Rhythm Sync") }
    public var enhancedOrcaTracking: String { pick(zh: "辅助功能窗口增强 (AX)", en: "Enhanced Orca Tracking (AX)") }

    public func statusLine(_ value: String) -> String {
        pick(zh: "  状态：\(value)", en: "  Status: \(value)")
    }

    public func keyboardStatusTitle(_ status: KeyboardSyncStatus) -> String {
        switch status {
        case .off:
            return pick(zh: "已关闭", en: "Off")
        case .active:
            return pick(zh: "已启用（仅 Orca 前台）", en: "Active (Orca Frontmost)")
        case .standby:
            return pick(zh: "待命（仅 Orca 前台）", en: "Standby (Orca Frontmost)")
        case .pausedSecureInput:
            return pick(zh: "安全输入中已暂停", en: "Secure Input")
        case .permissionNeeded:
            return pick(zh: "需要授权", en: "Permission Needed")
        case .unavailable:
            return pick(zh: "暂不可用", en: "Unavailable")
        }
    }

    public func accessibilityStatusTitle(_ status: AccessibilityTrackingStatus) -> String {
        switch status {
        case .off:
            return pick(zh: "已关闭", en: "Off")
        case .active:
            return pick(zh: "已启用", en: "Active")
        case .onlyInDockMode:
            return pick(zh: "仅在吸附 Orca 模式生效", en: "Only in Dock to Orca")
        case .standby:
            return pick(zh: "待命（仅 Orca 前台）", en: "Standby (Orca Frontmost)")
        case .fallbackL0:
            return pick(zh: "已启用（已回退 L0 选窗）", en: "Active (Fallback to L0)")
        case .permissionNeeded:
            return pick(zh: "需要授权", en: "Permission Needed")
        }
    }

    public var requestInputMonitoringAccess: String {
        pick(zh: "请求“输入监控”权限…", en: "Request Input Monitoring Access…")
    }

    public var openInputMonitoringSettings: String {
        pick(zh: "打开“输入监控”系统设置…", en: "Open Input Monitoring Settings…")
    }

    public var retryKeyboardRhythmSync: String {
        pick(zh: "重试键盘敲击节奏同步", en: "Retry Keyboard Rhythm Sync")
    }

    public var inputMonitoringReopenHint: String {
        pick(zh: "若已勾选仍未生效，请退出并重新打开 MikoPet。", en: "If it still doesn’t work, quit and reopen MikoPet.")
    }

    public var inputMonitoringSettingsPathHint: String {
        pick(zh: "系统设置 → 隐私与安全性 → 输入监控", en: "System Settings → Privacy & Security → Input Monitoring")
    }

    public var requestAccessibilityAccess: String {
        pick(zh: "请求“辅助功能”权限…", en: "Request Accessibility Access…")
    }

    public var openAccessibilitySettings: String {
        pick(zh: "打开“辅助功能”系统设置…", en: "Open Accessibility Settings…")
    }

    public var accessibilitySettingsPathHint: String {
        pick(zh: "系统设置 → 隐私与安全性 → 辅助功能", en: "System Settings → Privacy & Security → Accessibility")
    }
}

public enum SettingsText: CaseIterable, Sendable {
    case videoPack, speed, original, lively, brisk, bubbles, choosePack, importClip, restorePack, builtin, external, sessionPack, noPack, closed, openPreview, replay, demoEnd, intro, looping, outro, single, finished, light, dark, transparent, backdrop, fallback, importInProgress
    case windowTitle, openSettings, closeWindow, endPreview, general, orca, privacy, animations, hidden
    case appearance, mode, position, language, modeHelp
    case companionDays, headPats, completionsWitnessed, comebacksWitnessed, drinksShared, journalPrivacy
    case dailyContext, greetingHistory, audioHintHelp
    case sync, current, automaticSync, scope, syncHelp, privacyHelp, enableKeyboard, enableAX, status
    case request, systemSettings, checkAgain, keyboardHelp, axHelp, dockOnlyHelp
    case previewHelp, previewing, work, interaction, companion
}

extension AppStrings {
    public subscript(_ text: SettingsText) -> String {
        switch text {
        case .videoPack: pick(zh: "动作与视频包", en: "Actions & Video Pack")
        case .speed: pick(zh: "动作速度", en: "Playback Speed")
        case .original: pick(zh: "原速 (1.0×)", en: "Original (1.0×)")
        case .lively: pick(zh: "灵动（推荐）", en: "Lively (Recommended)")
        case .brisk: pick(zh: "轻快", en: "Brisk")
        case .bubbles: pick(zh: "显示互动气泡", en: "Show speech bubbles")
        case .choosePack: pick(zh: "选择视频包…", en: "Choose Video Pack…")
        case .importClip: pick(zh: "导入视频…", en: "Import Video…")
        case .restorePack: pick(zh: "恢复内置视频包", en: "Restore Built-in Pack")
        case .builtin: pick(zh: "内置", en: "Built-in")
        case .external: pick(zh: "外部视频包", en: "External pack")
        case .sessionPack: pick(zh: "临时视频包", en: "Session pack")
        case .noPack: pick(zh: "没有可用的视频包", en: "No video pack available")
        case .closed: pick(zh: "未打开", en: "Closed")
        case .openPreview: pick(zh: "打开预览窗口", en: "Open Preview Window")
        case .replay: pick(zh: "重播", en: "Replay")
        case .demoEnd: pick(zh: "演示收尾", en: "Play Ending")
        case .intro: pick(zh: "入场中", en: "Intro")
        case .looping: pick(zh: "循环中", en: "Looping")
        case .outro: pick(zh: "收尾中", en: "Ending")
        case .single: pick(zh: "单次播放中", en: "Playing once")
        case .finished: pick(zh: "已播完", en: "Finished")
        case .light: pick(zh: "浅色", en: "Light")
        case .dark: pick(zh: "深色", en: "Dark")
        case .transparent: pick(zh: "透明", en: "Transparent")
        case .backdrop: pick(zh: "舞台背景", en: "Stage background")
        case .importInProgress: pick(zh: "视频包正在导入中，请稍候。", en: "An import is already updating this video pack.")
        case .fallback: pick(zh: "外部视频包加载失败，已回退", en: "External pack unavailable. Using fallback")
        case .windowTitle: pick(zh: "MikoPet 设置", en: "MikoPet Settings")
        case .openSettings: pick(zh: "设置…", en: "Settings…")
        case .closeWindow: pick(zh: "关闭窗口", en: "Close Window")
        case .endPreview: pick(zh: "关闭预览窗口", en: "Close Preview Window")
        case .general: pick(zh: "常规外观", en: "General")
        case .orca: pick(zh: "Orca 联动", en: "Orca Sync")
        case .privacy: pick(zh: "隐私与增强", en: "Privacy & Enhancements")
        case .animations: pick(zh: "动作预览", en: "Animations")
        case .hidden: pick(zh: "已隐藏", en: "Hidden")
        case .appearance: pick(zh: "外观与位置", en: "Appearance & Position")
        case .mode: pick(zh: "展示模式", en: "Display Mode")
        case .position: pick(zh: "位置", en: "Position")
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
        case .journalPrivacy: pick(zh: "手账只在本机保存匿名计数和日期，不记录路径、工作区名、对话或按键内容。",
                                   en: "The journal stores only anonymous counts and dates on this Mac. Paths, workspace names, conversations, and keystrokes are never recorded.")
        case .dailyContext: pick(zh: "日常共生与本地记录", en: "Daily Context & Local Records")
        case .greetingHistory: pick(zh: "重逢记录", en: "Greeting History")
        case .audioHintHelp: pick(zh: "伴听仅感知系统音频输出是否持续活跃，无需隐私权限，也不录制音频。",
                                  en: "Miko senses only whether system audio output stays active. This requires no privacy permissions and records no audio.")
        case .privacyHelp: pick(zh: "Miko 默认以 L0 零权限运行。两项增强默认关闭，关闭时不会调用对应的系统接口。MikoPet 从不请求录屏权限。", en: "Miko runs without privacy permissions (L0). Both enhancements are off by default and make no system calls while off. MikoPet never requests Screen Recording.")
        case .enableKeyboard: pick(zh: "启用键盘敲击节奏同步", en: "Enable Keyboard Rhythm Sync")
        case .enableAX: pick(zh: "启用辅助功能窗口增强", en: "Enable Enhanced Window Tracking")
        case .status: pick(zh: "状态", en: "Status")
        case .request: pick(zh: "请求权限…", en: "Request Permission…")
        case .systemSettings: pick(zh: "打开系统设置…", en: "Open System Settings…")
        case .checkAgain: pick(zh: "重新检测", en: "Check Again")
        case .keyboardHelp: pick(zh: "仅在 Orca 前台感知敲击节拍，不读取字符或键码，密码等安全输入期间暂停。", en: "Only keystroke timing is used while Orca is in front. Characters and key codes are never read. Monitoring pauses during secure input.")
        case .axHelp: pick(zh: "仅使用 Orca 窗口的位置与大小，不读取窗口标题或控件子树。", en: "Only Orca window geometry is used. Window titles and control hierarchies are never read.")
        case .dockOnlyHelp: pick(zh: "仅在“仅 Orca 前台吸附”模式下生效。", en: "This enhancement is available in Dock to Orca mode only.")
        case .previewHelp: pick(zh: "在独立窗口中试看动作，不影响桌面上的 Miko 与 Orca 同步。", en: "Try actions in a separate window while desktop Miko and Orca sync continue.")
        case .previewing: pick(zh: "正在预览", en: "Previewing")
        case .work: pick(zh: "工作与状态", en: "Work & Status")
        case .interaction: pick(zh: "互动与情绪", en: "Interactions & Emotions")
        case .companion: pick(zh: "日常与待机", en: "Daily & Idle")
        }
    }
}
