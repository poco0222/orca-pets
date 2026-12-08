import Foundation
import MikoPetCore
import MikoSpeedCore

struct SpeedStrings: Equatable, Sendable {
    let language: ResolvedLanguage

    private func pick(zh: String, en: String) -> String {
        language == .zhHans ? zh : en
    }

    // MARK: - Menu & Summary

    var liveOutputPrefix: String { pick(zh: "实时输出: ", en: "Live Output: ") }
    var calculating: String { pick(zh: "计算中…", en: "Calculating…") }
    var estimatedTag: String { pick(zh: " (估算)", en: " (est.)") }
    func activeCount(_ count: Int) -> String {
        pick(zh: "  ·  活跃 \(count)", en: "  ·  Active \(count)")
    }
    var lastTurnPrefix: String { pick(zh: "最近一轮: ", en: "Last Turn: ") }
    var idleNow: String { pick(zh: "当前空闲", en: "Idle") }
    var noRecentOutput: String { pick(zh: "  ·  暂无近期输出记录", en: "  ·  No recent output") }
    func previousTurnDetail(rate: String, detail: String) -> String {
        pick(zh: "  ·  上轮 \(rate) t/s (\(detail))", en: "  ·  Prev \(rate) t/s (\(detail))")
    }
    var pausedForLockOrSleep: String { pick(zh: "锁屏或休眠中已暂停测速", en: "Speed monitor paused (locked/asleep)") }
    var subagentFallback: String { pick(zh: "子代理", en: "Subagent") }
    var generatingEllipsis: String { pick(zh: "生成中…", en: "Generating…") }
    func avgRate(_ rate: String) -> String {
        pick(zh: "均 \(rate) t/s", en: "avg \(rate) t/s")
    }
    func remoteLabel(_ name: String) -> String {
        pick(zh: "远端 \(name)", en: "Remote \(name)")
    }
    var reconnectRemotes: String { pick(zh: "立即重连远端", en: "Reconnect Remotes") }

    func phaseTitle(_ phase: SpeedAgentPhase) -> String {
        switch phase {
        case .idle: pick(zh: "空闲", en: "Idle")
        case .generating: pick(zh: "生成中", en: "Generating")
        case .tools: pick(zh: "工具中", en: "Tools")
        }
    }

    func remoteStatusTitle(_ status: SpeedRemoteHostStatus) -> String {
        switch status {
        case .connected:
            return pick(zh: "已连接", en: "Connected")
        case .connecting:
            return pick(zh: "连接中…", en: "Connecting…")
        case let .disconnected(reason):
            return pick(
                zh: "未连接 (\(disconnectReasonTitle(reason)))",
                en: "Disconnected (\(disconnectReasonTitle(reason)))"
            )
        }
    }

    func disconnectReasonTitle(_ reason: SpeedRemoteDisconnectReason) -> String {
        switch reason {
        case .invalidConfig: pick(zh: "无效主机配置", en: "Invalid host config")
        case .launchFailed: pick(zh: "启动 ssh 失败", en: "SSH launch failed")
        case .connectionRefused: pick(zh: "未启动或拒绝连接", en: "Connection refused")
        case .timedOut: pick(zh: "连接超时", en: "Timed out")
        case .authFailed: pick(zh: "认证失败", en: "Auth failed")
        case .hostKeyUntrusted: pick(zh: "主机指纹未信任", en: "Host key untrusted")
        case .missingPython3: pick(zh: "远端缺少 python3", en: "Missing python3")
        case .connectionDropped: pick(zh: "连接中断", en: "Connection dropped")
        case let .exitCode(code): pick(zh: "退出码 \(code)", en: "Exit \(code)")
        }
    }

    // MARK: - Settings Page

    var enableSectionHeader: String { pick(zh: "菜单栏 Token 速度", en: "Menu Bar Token Speed") }
    var enableToggle: String { pick(zh: "启用 Token 速度监控", en: "Enable Token Speed Monitor") }
    var monitorStatusLabel: String { pick(zh: "运行状态", en: "Status") }
    var statusOff: String { pick(zh: "已关闭", en: "Off") }
    var statusPaused: String { pick(zh: "锁屏或休眠已暂停", en: "Paused (Locked / Asleep)") }
    var statusIdle: String { pick(zh: "已启用（空闲，事件驱动）", en: "Active (Idle, Event-Driven)") }
    func statusGenerating(_ rate: String, count: Int, estimated: Bool) -> String {
        let est = estimated ? estimatedTag : ""
        return pick(
            zh: "生成中 · \(rate) t/s\(est)（活跃 \(count)）",
            en: "Generating · \(rate) t/s\(est) (\(count) active)"
        )
    }
    func statusHolding(_ rate: String) -> String {
        pick(zh: "刚完成 · \(rate) t/s", en: "Recent · \(rate) t/s")
    }
    var enableSectionFooter: String {
        pick(
            zh: "默认关闭且零后台调用。启用后仅在本地按白名单字段只读扫描所选代理日志以计算聚合 t/s 与代理明细，绝不解码或缓存对话正文、工具输入或文件路径；结果不驱动 Miko 动作，也不随 Miko 隐藏停采，仅在锁屏、系统休眠或关闭开关时彻底停采归零唤醒。",
            en: "Off by default with zero background activity. When enabled, reads whitelisted metadata fields from selected agent logs to display aggregate t/s and agent details without decoding or caching prompts, tool inputs, or file paths. Does not drive Miko's animations, stays active in the menu bar while Miko is hidden, and stops completely when disabled, screen-locked, or asleep."
        )
    }

    var localSourcesHeader: String { pick(zh: "本地数据源与显示", en: "Local Sources & Display") }
    var holdSecondsLabel: String { pick(zh: "结束后停留展示", en: "Hold Last Turn") }
    func holdSecondsValue(_ seconds: Int) -> String {
        seconds == 0 ? pick(zh: "立即回落空闲", en: "Off (0 s)") : pick(zh: "\(seconds) 秒", en: "\(seconds) s")
    }
    var localSourcesFooter: String {
        pick(
            zh: "Antigravity 通过自定义只读 SQLite VFS 读取（绝不创建 WAL/SHM）；Codex 与 Claude Code 采用按偏移增量读取并仅白名单解码元数据字段。",
            en: "Antigravity uses a dedicated read-only SQLite VFS (never creating WAL/SHM files); Codex and Claude Code read incrementally by byte offset using whitelisted metadata decoding only."
        )
    }

    var remoteHostsHeader: String { pick(zh: "远端 SSH 主机（Claude Code）", en: "Remote SSH Hosts (Claude Code)") }
    var noRemoteHosts: String { pick(zh: "尚未配置远端主机", en: "No remote hosts configured") }
    var addRemoteHost: String { pick(zh: "添加远端主机…", en: "Add Remote Host…") }
    var editButton: String { pick(zh: "编辑", en: "Edit") }
    var removeButton: String { pick(zh: "移除", en: "Remove") }
    var remoteHostsFooter: String {
        pick(
            zh: "仅对已启用主机建立只读 SSH 采集（使用 BatchMode=yes 与 StrictHostKeyChecking=yes，绝不自动改写 ~/.ssh/known_hosts）；新主机请先在终端完成 SSH 指纹信任。远端脚本仅回传白名单速度元数据，不传输对话正文。",
            en: "Connects only to enabled hosts via read-only SSH (BatchMode=yes, StrictHostKeyChecking=yes; never modifies ~/.ssh/known_hosts). Trust new host keys in Terminal first. The remote tailer returns whitelisted speed metadata only and never transmits conversation text."
        )
    }

    // Remote Host Editor Sheet
    var addRemoteSheetTitle: String { pick(zh: "添加远端 SSH 主机", en: "Add Remote SSH Host") }
    var editRemoteSheetTitle: String { pick(zh: "编辑远端 SSH 主机", en: "Edit Remote SSH Host") }
    var hostNameField: String { pick(zh: "显示名称", en: "Display Name") }
    var hostDestinationField: String { pick(zh: "SSH 目标", en: "SSH Destination") }
    var hostDestinationPlaceholder: String { pick(zh: "例如 user@127.0.0.1 或 ssh 别名", en: "e.g. user@127.0.0.1 or ssh alias") }
    var hostPortField: String { pick(zh: "端口", en: "Port") }
    var hostIdentityField: String { pick(zh: "私钥路径（可选）", en: "Identity File (Optional)") }
    var hostIdentityPlaceholder: String { pick(zh: "留空则使用 ssh-agent / ~/.ssh/config", en: "Leave empty to use ssh-agent / ~/.ssh/config") }
    var hostProjectsPathField: String { pick(zh: "远端 Claude 目录", en: "Remote Claude Path") }
    var hostEnabledToggle: String { pick(zh: "启用该主机", en: "Enable Host") }
    var cancelButton: String { pick(zh: "取消", en: "Cancel") }
    var saveButton: String { pick(zh: "保存", en: "Save") }
    var invalidDestinationHint: String {
        pick(zh: "请输入合法的 SSH 目标（不含空格且不以 - 开头）与有效端口（1–65535）。",
             en: "Enter a valid SSH destination (no spaces, cannot start with '-') and port (1–65535).")
    }

    // Legacy Migration Import
    var migrationHeader: String { pick(zh: "迁移与配置", en: "Migration & Configuration") }
    var importLegacyButton: String { pick(zh: "从 ~/.config/tokspeed.json 导入", en: "Import from ~/.config/tokspeed.json") }
    var migrationFooter: String {
        pick(
            zh: "单向只读导入旧 TokSpeed 配置（数据源、停留秒数、自定义目录与远端主机）至 MikoPet 偏好，绝不创建或改写原文件。",
            en: "One-way read-only import of legacy TokSpeed settings (sources, hold duration, custom roots, and remote hosts) into MikoPet preferences. Never creates or modifies the legacy file."
        )
    }

    func importFeedbackTitle(_ feedback: SpeedImportFeedback) -> String {
        switch feedback {
        case let .imported(sourceCount, remoteCount):
            return pick(
                zh: "已导入配置（\(sourceCount) 路本地来源，\(remoteCount) 台远端主机）。",
                en: "Imported settings (\(sourceCount) local sources, \(remoteCount) remote hosts)."
            )
        case .fileNotFound:
            return pick(zh: "未找到 ~/.config/tokspeed.json。", en: "~/.config/tokspeed.json was not found.")
        case .unreadable:
            return pick(zh: "无法读取 ~/.config/tokspeed.json。", en: "Could not read ~/.config/tokspeed.json.")
        case .invalidFormat:
            return pick(zh: "配置文件格式无效，已保留当前设置。", en: "Invalid config format; current settings were kept.")
        }
    }
}

enum SpeedImportFeedback: Equatable, Sendable {
    case imported(sourceCount: Int, remoteCount: Int)
    case fileNotFound
    case unreadable
    case invalidFormat

    var isError: Bool {
        if case .imported = self { return false }
        return true
    }
}
