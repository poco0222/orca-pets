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

    public func syncStatusTitle(_ status: OrcaSyncStatus, isPreview: Bool, isPaused: Bool) -> String {
        if isPreview {
            return pick(zh: "预览", en: "Preview")
        }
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
        case .runningRight:
            return pick(zh: "向右散步", en: "running-right")
        case .runningLeft:
            return pick(zh: "向左散步", en: "running-left")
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
