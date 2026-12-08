import AppKit
import SwiftUI
import MikoPetCore
import MikoSpeedCore
import MikoVideoCore
import MikoVideo

enum BreakReminderUIStatus: Equatable, Sendable {
    case off
    case suspended
    case prompting
    case quietBadge
    case deferred
    case counting(remainingMinutes: Int, isDueSoon: Bool)
}

struct SettingsSnapshot: Equatable {
    let strings: AppStrings
    let appearance: AppAppearance
    let language: AppLanguage
    let mode: DisplayMode
    let size: PetSizePreset
    let manuallyHidden: Bool
    let scope: AgentScope
    let syncPaused: Bool
    let syncStatus: OrcaSyncStatus
    let baseState: PetStateName
    let displayedState: PetStateName
    let catalog: VideoPreviewCatalog?
    let preview: VideoPreviewItem?
    let packName, packPath: String?
    let packSource: VideoPackSource?
    let packError: String?
    let canRestore: Bool
    let tempo: VideoPlaybackTempo
    let bubbles: Bool
    let audioHintEnabled: Bool
    let hasGreetingHistory: Bool
    let journal: CompanionJournalSnapshot
    let dayLedger: CompanionDayLedger
    let progress: CompanionProgress
    let timePhase: TimeOfDayPhase
    let availableRitual: DailyRitualKind?
    var speedEnabled: Bool = false
    var speedSuspended: Bool = false
    var speedConfig: SpeedMonitorConfig = SpeedMonitorConfig()
    var speedSnapshot: SpeedSnapshot = .empty
    var speedImportFeedback: SpeedImportFeedback? = nil
    var breakConfig: BreakReminderConfig = BreakReminderConfig()
    var breakStatus: BreakReminderUIStatus = .off

    var syncTitle: String {
        strings.syncStatusTitle(syncStatus, isPaused: syncPaused)
    }

    var speedStrings: SpeedStrings {
        SpeedStrings(language: strings.language)
    }
}

enum SettingsCommand {
    case showMiko(Bool), mode(DisplayMode), size(PetSizePreset), resetPosition, appearance(AppAppearance), language(AppLanguage)
    case sync(Bool), scope(AgentScope)
    case audioHint(Bool), clearGreetingHistory, recordJournal(Bool), clearJournal
    case preview(VideoPreviewItem), choosePack, importClip, restorePack, tempo(VideoPlaybackTempo), bubbles(Bool)
    case speedEnabled(Bool), speedSource(SpeedSourceKind, Bool), speedHoldSeconds(Double)
    case speedUpsertRemoteHost(SpeedRemoteHostConfig), speedRemoveRemoteHost(String), speedToggleRemoteHost(String, Bool)
    case speedReconnectRemotes, speedImportLegacyConfig
    case breakEnabled(Bool), breakIntervalMinutes(Int), breakSnoozeMinutes(Int)
    case breakSoundEnabled(Bool), breakHiddenBehavior(BreakReminderHiddenBehavior)
    case breakOrcaBreakpoint(Bool), breakEmptyRoomGuard(Bool), breakPreview
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published private(set) var snapshot: SettingsSnapshot
    @Published var selectedPage: SettingsPage = .general
    @Published var editingRemoteHost: RemoteHostEditorMode?
    let send: (SettingsCommand) -> Void

    init(snapshot: SettingsSnapshot, send: @escaping (SettingsCommand) -> Void) {
        self.snapshot = snapshot
        self.send = send
    }

    func update(_ next: SettingsSnapshot) {
        if next != snapshot { snapshot = next }
    }
}

enum SettingsPage: CaseIterable {
    case general, orca, reminders, tokenSpeed, companion, animations

    var title: SettingsText {
        switch self {
        case .general: .general
        case .orca: .orca
        case .reminders: .reminders
        case .tokenSpeed: .tokenSpeed
        case .companion: .companion
        case .animations: .animations
        }
    }

    var icon: (name: String, color: Color) {
        switch self {
        case .general: ("gearshape.fill", .gray)
        case .orca: ("arrow.triangle.2.circlepath", .teal)
        case .reminders: ("cup.and.saucer.fill", .mint)
        case .tokenSpeed: ("speedometer", .blue)
        case .companion: ("heart.fill", .indigo)
        case .animations: ("sparkles", .orange)
        }
    }
}

struct SettingsSidebar: View {
    @ObservedObject var model: SettingsViewModel
    let thumbnail: NSImage?
    let onSelect: (SettingsPage) -> Void

    var body: some View {
        let state = model.snapshot
        List(selection: Binding<SettingsPage?>(
            get: { model.selectedPage },
            set: { page in
                guard let page, page != model.selectedPage else { return }
                onSelect(page)
            }
        )) {
            HStack(spacing: 8) {
                if let thumbnail {
                    Image(nsImage: thumbnail)
                        .resizable().scaledToFit().frame(width: 36, height: 36)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "MikoPet").font(.headline)
                    Text(state.manuallyHidden ? state.strings[.hidden]
                         : "\(state.strings.stateTitle(state.displayedState)) · \(state.syncTitle)")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 6)
            .selectionDisabled()

            ForEach(SettingsPage.allCases, id: \.self) { page in
                Label {
                    Text(state.strings[page.title]).lineLimit(2)
                } icon: {
                    Image(systemName: page.icon.name)
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.white)
                        .frame(width: 20, height: 20)
                        .background(page.icon.color, in: RoundedRectangle(cornerRadius: 5))
                }.tag(page)
            }
        }
        .listStyle(.sidebar)
    }
}

private struct VideoPreviewStageView: NSViewRepresentable {
    let video: VideoPetView

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        container.wantsLayer = true
        attach(to: container)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if video.superview !== nsView { attach(to: nsView) }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        for subview in nsView.subviews where subview is VideoPetView {
            subview.removeFromSuperview()
        }
    }

    private func attach(to container: NSView) {
        video.removeFromSuperview()
        video.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(video)
        NSLayoutConstraint.activate([
            video.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            video.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            video.topAnchor.constraint(equalTo: container.topAnchor),
            video.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}

struct SettingsDetail: View {
    @ObservedObject var model: SettingsViewModel
    @ObservedObject var preview: ActionPreviewController
    let page: SettingsPage
    private var state: SettingsSnapshot { model.snapshot }
    private var strings: AppStrings { state.strings }
    private var speedStrings: SpeedStrings { state.speedStrings }

    var body: some View {
        Group {
            if page == .animations {
                animations
            } else {
                Form {
                    switch page {
                    case .general: general
                    case .orca: orca
                    case .reminders: reminders
                    case .tokenSpeed: tokenSpeed
                    case .companion: companion
                    case .animations: EmptyView()
                    }
                }
                .formStyle(.grouped)
            }
        }
        .toggleStyle(.switch)
        .id(page)
        .environment(\.locale, Locale(identifier: strings.language.rawValue))
        .sheet(item: $model.editingRemoteHost) { mode in
            RemoteHostEditorSheet(
                strings: speedStrings,
                editor: mode.editor,
                isEditing: mode.isEditing,
                onSave: { host in
                    model.send(.speedUpsertRemoteHost(host))
                    model.editingRemoteHost = nil
                },
                onCancel: {
                    model.editingRemoteHost = nil
                }
            )
        }
    }

    private func binding<T>(_ value: T, _ command: @escaping (T) -> SettingsCommand) -> Binding<T> {
        Binding(get: { value }, set: { model.send(command($0)) })
    }

    private var speedPicker: some View {
        Picker(strings[.speed], selection: binding(state.tempo, SettingsCommand.tempo)) {
            Text(strings[.original]).tag(VideoPlaybackTempo.original)
            Text(strings[.lively]).tag(VideoPlaybackTempo.lively)
            Text(strings[.brisk]).tag(VideoPlaybackTempo.brisk)
        }.pickerStyle(.segmented)
    }

    @ViewBuilder private var general: some View {
        Section {
            Toggle(strings.showMiko, isOn: binding(!state.manuallyHidden, SettingsCommand.showMiko))
            Picker(strings[.mode], selection: binding(state.mode, SettingsCommand.mode)) {
                Text(strings.alwaysOnDesktop).tag(DisplayMode.alwaysOnDesktop)
                Text(strings.dockToOrcaAutoHide).tag(DisplayMode.dockToOrca)
            }
            Picker(strings.sizeMenuTitle, selection: binding(state.size, SettingsCommand.size)) {
                ForEach(PetSizePreset.allCases, id: \.self) { size in
                    Text(verbatim: "\(size.rawValue) pt").tag(size)
                }
            }.pickerStyle(.segmented)
            LabeledContent(strings[.position]) {
                Button(strings.resetPosition) { model.send(.resetPosition) }
            }
        } header: { Text(strings[.appearance]) } footer: {
            Text(strings[.modeHelp])
        }
        Section(strings[.interface]) {
            Picker(strings[.appearanceMode], selection: binding(state.appearance, SettingsCommand.appearance)) {
                ForEach(AppAppearance.allCases, id: \.self) { appearance in
                    Text(strings.appearanceOptionTitle(appearance)).tag(appearance)
                }
            }.pickerStyle(.segmented)
            Picker(strings[.language], selection: binding(state.language, SettingsCommand.language)) {
                ForEach(AppLanguage.allCases, id: \.self) { language in
                    Text(strings.languageOptionTitle(language)).tag(language)
                }
            }
        }
        Section(strings[.videoPack]) {
            speedPicker
            Toggle(strings[.bubbles], isOn: binding(state.bubbles, SettingsCommand.bubbles))
            if let name = state.packName {
                LabeledContent(name, value: strings[state.packSource == .cliOverride ? .sessionPack : state.packSource == .customExternal ? .external : .builtin])
                if state.packSource == .customExternal || state.packSource == .cliOverride { Text(state.packPath ?? "").textSelection(.enabled) }
            } else { Text(strings[.noPack]) }
            if let error = state.packError { Text(error).font(.caption).textSelection(.enabled) }
            HStack {
                Button(strings[.choosePack]) { model.send(.choosePack) }
                Button(strings[.importClip]) { model.send(.importClip) }
                if state.canRestore { Button(strings[.restorePack]) { model.send(.restorePack) } }
            }
        }
    }

    @ViewBuilder private var orca: some View {
        Section {
            statusRow(strings[.current], state.syncTitle, syncColor)
            Toggle(strings[.automaticSync], isOn: binding(!state.syncPaused, SettingsCommand.sync))
            Picker(strings[.scope], selection: binding(state.scope, SettingsCommand.scope)) {
                Text(strings.allWorkspaces).tag(AgentScope.allWorkspaces)
                Text(strings.focusedWorkspaceOnly).tag(AgentScope.focusedWorkspace)
            }
        } header: { Text(strings[.sync]) } footer: { Text(strings[.syncHelp]) }
    }

    @ViewBuilder private var reminders: some View {
        let config = state.breakConfig
        Section {
            Toggle(strings[.breakEnableToggle], isOn: binding(config.isEnabled, SettingsCommand.breakEnabled))
            statusRow(strings[.status], breakStatusSummary.text, breakStatusSummary.color)
            Picker(strings[.breakIntervalPresets], selection: binding(config.clampedIntervalMinutes, SettingsCommand.breakIntervalMinutes)) {
                ForEach(BreakReminderConfig.presetIntervalMinutes, id: \.self) { minutes in
                    Text(strings.breakMinutesValue(minutes)).tag(minutes)
                }
            }.pickerStyle(.segmented)
            Stepper(
                value: binding(config.clampedIntervalMinutes, SettingsCommand.breakIntervalMinutes),
                in: BreakReminderConfig.minIntervalMinutes...BreakReminderConfig.maxIntervalMinutes,
                step: 5
            ) {
                LabeledContent(strings[.breakIntervalStepper], value: strings.breakMinutesValue(config.clampedIntervalMinutes))
            }
            Stepper(
                value: binding(config.clampedSnoozeMinutes, SettingsCommand.breakSnoozeMinutes),
                in: BreakReminderConfig.minSnoozeMinutes...BreakReminderConfig.maxSnoozeMinutes,
                step: 5
            ) {
                LabeledContent(strings[.breakSnoozeStepper], value: strings.breakMinutesValue(config.clampedSnoozeMinutes))
            }
            Toggle(strings[.breakSoundToggle], isOn: binding(config.soundEnabled, SettingsCommand.breakSoundEnabled))
        } header: { Text(strings[.breakScheduleHeader]) }

        Section {
            Picker(strings[.breakHiddenBehavior], selection: binding(config.hiddenBehavior, SettingsCommand.breakHiddenBehavior)) {
                ForEach(BreakReminderHiddenBehavior.allCases, id: \.self) { behavior in
                    Text(strings.breakHiddenBehaviorTitle(behavior)).tag(behavior)
                }
            }
            Toggle(strings[.breakOrcaBreakpointToggle], isOn: binding(config.useOrcaBreakpoint, SettingsCommand.breakOrcaBreakpoint))
            Toggle(strings[.breakEmptyRoomToggle], isOn: binding(config.emptyRoomGuardEnabled, SettingsCommand.breakEmptyRoomGuard))
        } header: { Text(strings[.breakBehaviorHeader]) } footer: {
            Text([strings[.breakOrcaBreakpointHelp], strings[.breakEmptyRoomPrivacyHelp]].joined(separator: "\n"))
        }

        Section {
            Button(strings[.breakPreviewButton]) {
                model.send(.breakPreview)
            }
        } footer: {
            Text(strings[.breakPreviewHelp])
        }
    }

    private var breakStatusSummary: (text: String, color: Color) {
        switch state.breakStatus {
        case .off:
            return (strings[.breakStatusOff], .secondary)
        case .suspended:
            return (strings[.breakStatusSuspended], .orange)
        case .prompting:
            return (strings[.breakStatusPrompting], .mint)
        case .quietBadge:
            return (strings[.breakStatusQuietBadge], .orange)
        case .deferred:
            return (strings[.breakStatusDeferred], .orange)
        case let .counting(minutes, isDueSoon):
            return (strings.breakStatusCountdown(minutes: minutes, isDueSoon: isDueSoon), .green)
        }
    }

    @ViewBuilder private var tokenSpeed: some View {
        Section {
            Toggle(speedStrings.enableToggle, isOn: binding(state.speedEnabled, SettingsCommand.speedEnabled))
            statusRow(speedStrings.monitorStatusLabel, speedStatusSummary.text, speedStatusSummary.color)
        } header: { Text(speedStrings.enableSectionHeader) } footer: {
            Text(speedStrings.enableSectionFooter)
        }

        Section {
            ForEach(SpeedSourceKind.allCases, id: \.self) { source in
                Toggle(source.displayName, isOn: Binding(
                    get: { state.speedConfig.enabledSources.contains(source) },
                    set: { model.send(.speedSource(source, $0)) }
                ))
            }
            let clampedHoldSec = Int((Double(state.speedConfig.clampedHoldMs) / 1000.0).rounded())
            Stepper(
                value: Binding(
                    get: { clampedHoldSec },
                    set: { model.send(.speedHoldSeconds(Double(max(0, min(Int(SpeedMonitorConfig.maxHoldSeconds), $0))))) }
                ),
                in: 0...Int(SpeedMonitorConfig.maxHoldSeconds),
                step: 5
            ) {
                LabeledContent(speedStrings.holdSecondsLabel, value: speedStrings.holdSecondsValue(clampedHoldSec))
            }
        } header: { Text(speedStrings.localSourcesHeader) } footer: {
            Text(speedStrings.localSourcesFooter)
        }

        Section {
            if state.speedConfig.remoteHosts.isEmpty {
                Text(speedStrings.noRemoteHosts)
                    .foregroundStyle(.secondary)
            } else {
                let statusKeys = resolvedRemoteDisplayKeys(for: state.speedConfig.remoteHosts)
                ForEach(state.speedConfig.remoteHosts) { host in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Toggle(isOn: Binding(
                                get: { host.enabled },
                                set: { model.send(.speedToggleRemoteHost(host.id, $0)) }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(host.name.isEmpty ? "SSH" : host.name)
                                    Text(host.port == 22 ? host.destination : "\(host.destination):\(host.port)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Button(speedStrings.editButton) {
                                model.editingRemoteHost = RemoteHostEditorMode(existing: host)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            Button(speedStrings.removeButton, role: .destructive) {
                                model.send(.speedRemoveRemoteHost(host.id))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        if state.speedEnabled && !state.speedSuspended && host.enabled,
                           let key = statusKeys[host.id],
                           let status = state.speedSnapshot.remoteStatuses[key] {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(remoteStatusColor(status))
                                    .frame(width: 7, height: 7)
                                    .accessibilityHidden(true)
                                Text(speedStrings.remoteStatusTitle(status))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            HStack {
                Button(speedStrings.addRemoteHost) {
                    model.editingRemoteHost = RemoteHostEditorMode(existing: nil)
                }
                if state.speedEnabled && !state.speedSuspended && state.speedConfig.remoteHosts.contains(where: \.enabled) {
                    Button(speedStrings.reconnectRemotes) {
                        model.send(.speedReconnectRemotes)
                    }
                }
            }
        } header: { Text(speedStrings.remoteHostsHeader) } footer: {
            Text(speedStrings.remoteHostsFooter)
        }

        Section {
            Button(speedStrings.importLegacyButton) {
                model.send(.speedImportLegacyConfig)
            }
            if let feedback = state.speedImportFeedback {
                Text(speedStrings.importFeedbackTitle(feedback))
                    .font(.caption)
                    .foregroundStyle(feedback.isError ? .orange : .secondary)
            }
        } header: { Text(speedStrings.migrationHeader) } footer: {
            Text(speedStrings.migrationFooter)
        }
    }

    private var speedStatusSummary: (text: String, color: Color) {
        guard state.speedEnabled else { return (speedStrings.statusOff, .secondary) }
        if state.speedSuspended { return (speedStrings.statusPaused, .orange) }
        let snap = state.speedSnapshot
        if snap.generatingCount > 0 {
            let rate = snap.liveOutputRate > 0 ? SpeedFormat.speed(snap.liveOutputRate) : "…"
            return (speedStrings.statusGenerating(rate, count: snap.generatingCount, estimated: snap.isEstimated), .green)
        }
        if snap.holdRemainingMs > 0, let last = snap.lastTurn {
            return (speedStrings.statusHolding(SpeedFormat.speed(last.outputRate)), .green)
        }
        return (speedStrings.statusIdle, .green)
    }

    private func remoteStatusColor(_ status: SpeedRemoteHostStatus) -> Color {
        switch status {
        case .connected: .green
        case .connecting: .orange
        case .disconnected: .red
        }
    }

    private func resolvedRemoteDisplayKeys(for hosts: [SpeedRemoteHostConfig]) -> [String: String] {
        var used: Set<String> = ["local"]
        var keys: [String: String] = [:]
        for host in hosts where host.enabled {
            let base = host.name.isEmpty ? "SSH" : host.name
            var name = base
            var suffix = 2
            while !used.insert(name).inserted {
                name = "\(base) (\(suffix))"
                suffix += 1
            }
            keys[host.id] = name
        }
        return keys
    }

    private var syncColor: Color {
        if state.syncPaused { return .secondary }
        switch state.syncStatus {
        case .live: return .green
        case .livePartial, .cliUnavailable, .reconnecting: return .orange
        case .orcaOffline, .paused: return .secondary
        }
    }

    private func statusRow(_ label: String, _ title: String, _ color: Color) -> some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true)
                Text(title)
            }
        }
    }

    @ViewBuilder private var companion: some View {
        let completedRituals = DailyRitualKind.allCases.filter { state.dayLedger.completedRituals.contains($0) }
        Section {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    currentTimePhaseBadge
                    Spacer(minLength: 8)
                    dayPhaseLampStrip
                }
                VStack(alignment: .leading, spacing: 10) {
                    currentTimePhaseBadge
                    dayPhaseLampStrip
                }
            }

            if let ritual = state.availableRitual {
                let done = state.dayLedger.completedRituals.contains(ritual)
                let earlierDone = completedRituals.filter { $0 != ritual }
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Image(systemName: ritualSymbol(ritual))
                            .font(.body.weight(.medium))
                            .foregroundStyle(done ? .green : .indigo)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(strings.ritualSpotlightTitle(ritual))
                            Text(strings[.todayRitualLabel])
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        if done {
                            Text(strings[.ritualCompletedToday])
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.green)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Capsule().fill(Color.green.opacity(0.14)))
                                .overlay(Capsule().strokeBorder(Color.green.opacity(0.3), lineWidth: 0.75))
                                .fixedSize(horizontal: true, vertical: false)
                        } else {
                            Text(strings[.ritualMenuHint])
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !earlierDone.isEmpty {
                        completedRitualPillsRow(earlierDone)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Image(systemName: "leaf.fill")
                            .font(.body.weight(.medium))
                            .foregroundStyle(.mint)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(strings[.middayQuietWindow])
                            Text(strings[.middayQuietHint])
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if !completedRituals.isEmpty {
                        completedRitualPillsRow(completedRituals)
                    }
                }
            }

            if !state.journal.isEnabled {
                Text(strings[.todayActivityJournalPaused])
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if state.dayLedger.headPats > 0 || state.dayLedger.completionsWitnessed > 0 || state.dayLedger.breaksTaken > 0 {
                HStack(spacing: 8) {
                    todayStatChip(label: strings[.todayHeadPats], count: state.dayLedger.headPats, symbol: "heart.fill", color: .pink)
                    todayStatChip(label: strings[.todayCompletions], count: state.dayLedger.completionsWitnessed, symbol: "checkmark.seal.fill", color: .teal)
                    todayStatChip(label: strings[.todayBreaks], count: state.dayLedger.breaksTaken, symbol: "cup.and.saucer.fill", color: .mint)
                }
            } else {
                Text(strings[.todayActivityEmpty])
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            Text(strings[.todayDigest])
        }

        Section {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(.orange)
                        Text(strings.rankTitle(state.progress.rank))
                            .font(.headline)
                    }
                    Spacer(minLength: 8)
                    Text(strings.sparkPointsValue(state.progress.sparkPoints))
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                if let next = state.progress.nextRank, let remaining = state.progress.pointsToNextRank {
                    let floorPoints = state.progress.rank.minimumSparkPoints
                    let span = max(1, next.minimumSparkPoints - floorPoints)
                    let currentInTier = min(max(0, state.progress.sparkPoints - floorPoints), span)
                    ProgressView(value: Double(currentInTier), total: Double(span))
                        .tint(.orange)
                    Text(strings.nextRankProgress(remaining, nextRank: next))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ProgressView(value: 1, total: 1)
                        .tint(.mint)
                    Label(strings[.maxRankEarned], systemImage: "checkmark.seal.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.mint)
                }
            }
            .padding(.vertical, 2)

            VStack(alignment: .leading, spacing: 8) {
                Text(strings[.milestonesTitle])
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 2), spacing: 10) {
                    ForEach(CompanionMilestone.allCases, id: \.self) { milestone in
                        milestoneCard(milestone)
                    }
                }
            }
            .padding(.vertical, 2)
        } header: {
            Text(strings[.sparkGrowthHeader])
        } footer: {
            Text(strings[.sparkGrowthFooter])
        }

        Section {
            Toggle(strings.recordCompanionJournal, isOn: binding(state.journal.isEnabled, SettingsCommand.recordJournal))
            LabeledContent(strings[.companionDays], value: state.journal.companionDays, format: .number)
            LabeledContent(strings[.headPats], value: state.journal.headPats, format: .number)
            LabeledContent(strings[.completionsWitnessed], value: state.journal.completionsWitnessed, format: .number)
            LabeledContent(strings[.comebacksWitnessed], value: state.journal.comebacksWitnessed, format: .number)
            LabeledContent(strings[.drinksShared], value: state.journal.drinksShared, format: .number)
            LabeledContent(strings[.breaksTaken], value: state.journal.breaksTaken, format: .number)
            LabeledContent(strings[.ritualsCompleted], value: state.journal.ritualsCompleted, format: .number)
            Button(strings.clearCompanionJournal) { model.send(.clearJournal) }
        } header: { Text(strings.companionJournal) } footer: { Text(strings[.journalPrivacy]) }

        Section {
            Toggle(strings.audioActivityHint, isOn: binding(state.audioHintEnabled, SettingsCommand.audioHint))
            LabeledContent(strings[.greetingHistory]) {
                Button(strings.clearGreetingHistory) { model.send(.clearGreetingHistory) }
                    .disabled(!state.hasGreetingHistory)
            }
        } header: { Text(strings[.dailyContext]) } footer: { Text(strings[.audioHintHelp]) }
    }

    private var currentTimePhaseBadge: some View {
        let color = timePhaseColor(state.timePhase)
        return HStack(spacing: 10) {
            Image(systemName: timePhaseSymbol(state.timePhase))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(color)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.opacity(0.15)))
            VStack(alignment: .leading, spacing: 1) {
                Text(strings.timePhaseTitle(state.timePhase))
                    .font(.headline)
                    .fixedSize(horizontal: true, vertical: false)
                Text(strings[.currentTimePhase])
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }

    private var dayPhaseLampStrip: some View {
        HStack(spacing: 6) {
            ForEach(TimeOfDayPhase.allCases, id: \.self) { phase in
                let isActive = state.dayLedger.activePhases.contains(phase)
                let isCurrent = phase == state.timePhase
                let color = timePhaseColor(phase)
                HStack(spacing: 4) {
                    Circle()
                        .fill(isActive ? color : Color.secondary.opacity(0.35))
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text(strings.timePhaseShortTitle(phase))
                        .font(.caption.weight(isActive ? .semibold : .regular))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(isActive ? color : .secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(isActive ? color.opacity(0.14) : Color.secondary.opacity(0.08)))
                .overlay(
                    Capsule().strokeBorder(
                        isActive ? color.opacity(0.35) : (isCurrent ? Color.secondary.opacity(0.32) : Color.clear),
                        lineWidth: 0.75
                    )
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(strings.timePhaseTitle(phase))
            }
        }
    }

    private func completedRitualPillsRow(_ rituals: [DailyRitualKind]) -> some View {
        HStack(spacing: 6) {
            Text(strings[.todayRitualsCompletedLabel])
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(rituals, id: \.self) { ritual in
                Text("\(strings.ritualTitle(ritual)) ✓")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.green.opacity(0.12)))
                    .overlay(Capsule().strokeBorder(Color.green.opacity(0.28), lineWidth: 0.75))
            }
        }
    }

    private func todayStatChip(label: String, count: Int, symbol: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.caption.weight(.semibold))
                .foregroundStyle(color)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(count)")
                    .font(.headline.monospacedDigit())
                Text(label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.quinary))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
        )
    }

    private func milestoneCard(_ milestone: CompanionMilestone) -> some View {
        let unlocked = state.progress.milestones.contains(milestone)
        let (current, target) = milestoneProgress(milestone)
        let accent = milestoneAccent(milestone)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: milestoneSymbol(milestone))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(unlocked ? accent : .secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(unlocked ? accent.opacity(0.16) : Color.secondary.opacity(0.10))
                    )
                Text(strings.milestoneTitle(milestone))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(unlocked ? .primary : .secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                Spacer(minLength: 4)
                if unlocked {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(accent)
                        .accessibilityLabel(strings[.milestoneUnlocked])
                } else {
                    Text("\(min(max(0, current), target)) / \(target)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            Text(strings.milestoneDescription(milestone))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(.quinary)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(unlocked ? accent.opacity(0.06) : Color.clear)
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    unlocked ? accent.opacity(0.35) : Color(nsColor: .separatorColor).opacity(0.45),
                    lineWidth: 0.75
                )
        )
    }

    private func timePhaseSymbol(_ phase: TimeOfDayPhase) -> String {
        switch phase {
        case .morning: "sunrise.fill"
        case .daytime: "sun.max.fill"
        case .evening: "sunset.fill"
        case .lateNight: "moon.stars.fill"
        }
    }

    private func timePhaseColor(_ phase: TimeOfDayPhase) -> Color {
        switch phase {
        case .morning: .orange
        case .daytime: .teal
        case .evening: .pink
        case .lateNight: .indigo
        }
    }

    private func ritualSymbol(_ ritual: DailyRitualKind) -> String {
        switch ritual {
        case .morningGreeting: "sunrise.fill"
        case .afternoonTea: "cup.and.saucer.fill"
        case .nightWatchCheer: "moon.stars.fill"
        }
    }

    private func milestoneSymbol(_ milestone: CompanionMilestone) -> String {
        switch milestone {
        case .firstSpark: "sparkles"
        case .weekTogether: "calendar"
        case .gentlePats: "heart.fill"
        case .comebackWitness: "flame.fill"
        case .healthyBreaks: "figure.walk"
        case .teaAndTime: "cup.and.saucer.fill"
        }
    }

    private func milestoneAccent(_ milestone: CompanionMilestone) -> Color {
        switch milestone {
        case .firstSpark: .orange
        case .weekTogether: .mint
        case .gentlePats: .accentColor
        case .comebackWitness: .orange
        case .healthyBreaks: .mint
        case .teaAndTime: .accentColor
        }
    }

    private func milestoneProgress(_ milestone: CompanionMilestone) -> (Int, Int) {
        switch milestone {
        case .firstSpark: (state.journal.companionDays, 1)
        case .weekTogether: (state.journal.companionDays, 7)
        case .gentlePats: (state.journal.headPats, 20)
        case .comebackWitness: (state.journal.comebacksWitnessed, 3)
        case .healthyBreaks: (state.journal.breaksTaken, 5)
        case .teaAndTime: (state.journal.ritualsCompleted, 3)
        }
    }

    @ViewBuilder private var animations: some View {
        if let items = state.catalog?.items, !items.isEmpty {
            VStack(spacing: 0) {
                Divider()
                GeometryReader { geometry in
                    if geometry.size.width >= 620 {
                        HStack(spacing: 0) {
                            ScrollView {
                                actionGroupsStack(items)
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 14)
                            }
                            .frame(width: max(260, floor(geometry.size.width * 0.46)))
                            Divider()
                            previewStagePanel(compact: false)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else {
                        ScrollView {
                            VStack(spacing: 12) {
                                previewStagePanel(compact: true)
                                actionGroupsStack(items)
                                    .padding(.horizontal, 16)
                                    .padding(.bottom, 16)
                            }
                        }
                    }
                }
            }
        } else {
            Form {
                Section(strings[.current]) {
                    Text(state.packError ?? strings[.noPack])
                    Button(strings[.choosePack]) { model.send(.choosePack) }
                }
            }
            .formStyle(.grouped)
        }
    }

    private func groupTitle(_ group: VideoPreviewGroup) -> String {
        strings[group == .work ? .work : group == .interaction ? .interaction : .companionAnimations]
    }

    private func phaseText(_ phase: VideoPreviewPlaybackState.Phase) -> SettingsText {
        switch phase {
        case .intro: .intro
        case .looping: .looping
        case .single: .single
        case .outro: .outro
        case .finished: .finished
        }
    }

    @ViewBuilder private func actionButton(_ item: VideoPreviewItem) -> some View {
        let selected = item.id == (preview.state?.item.id ?? state.preview?.id)
        let button = Button { model.send(.preview(item)) } label: {
            Text(item.name(chinese: strings.language == .zhHans))
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity)
        }
        if selected {
            button.buttonStyle(.borderedProminent).accessibilityAddTraits(.isSelected)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    private func actionGroupsStack(_ items: [VideoPreviewItem]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(VideoPreviewGroup.allCases, id: \.self) { group in
                let groupItems = items.filter { $0.group == group }
                if !groupItems.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(groupTitle(group))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.leading, 4)
                        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 8) {
                            ForEach(groupItems) { item in actionButton(item) }
                        }
                        .padding(10)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(.quinary)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
                        )
                    }
                }
            }
        }
    }

    private func previewStagePanel(compact: Bool) -> some View {
        let stageSize: CGFloat = compact ? 200 : 256
        return VStack(spacing: 12) {
            if !compact { Spacer(minLength: 0) }
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.quinary)
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.55), lineWidth: 1)
                VideoPreviewStageView(video: preview.video)
                    .padding(10)
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: stageSize, maxHeight: stageSize)

            if let playback = preview.state {
                VStack(spacing: 3) {
                    Text(playback.item.name(chinese: strings.language == .zhHans))
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(strings[phaseText(playback.phase)]) · \(URL(fileURLWithPath: playback.command.clipPath).lastPathComponent)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(playback.command.clipPath)
                }
                .frame(maxWidth: 304)
            }

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 0) {
                    Text(strings[.speed])
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    speedPicker
                        .labelsHidden()
                        .fixedSize()
                }
                VStack(spacing: 6) {
                    Text(strings[.speed])
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    speedPicker
                        .labelsHidden()
                        .fixedSize()
                }
            }
            .frame(maxWidth: 320)

            HStack(spacing: 8) {
                Button(strings[.replay]) { preview.restart() }
                    .buttonStyle(.bordered)
                    .disabled(preview.state == nil)
                if preview.state?.canEnd == true {
                    Button(strings[.demoEnd]) { preview.playEnding() }
                        .buttonStyle(.bordered)
                }
            }

            Text(strings[.previewHelp])
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 304)
            if !compact { Spacer(minLength: 0) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }
}

@MainActor
final class RemoteHostEditorModel: ObservableObject {
    let existingId: String?
    @Published var name: String
    @Published var destination: String
    @Published var portText: String
    @Published var identityFile: String
    @Published var claudeProjectsPath: String
    @Published var enabled: Bool

    init(existing: SpeedRemoteHostConfig?) {
        existingId = existing?.id
        name = existing?.name ?? ""
        destination = existing?.destination ?? ""
        portText = String(existing?.port ?? 22)
        identityFile = existing?.identityFile ?? ""
        claudeProjectsPath = existing?.claudeProjectsPath ?? "~/.claude/projects"
        enabled = existing?.enabled ?? true
    }

    var trimmedDestination: String {
        destination.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var parsedPort: Int? {
        guard let value = Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)),
              (1...65535).contains(value) else { return nil }
        return value
    }

    var canSave: Bool {
        SpeedRemoteHostConfig.isValidDestination(trimmedDestination) && parsedPort != nil
    }

    func buildConfig() -> SpeedRemoteHostConfig? {
        guard let port = parsedPort, SpeedRemoteHostConfig.isValidDestination(trimmedDestination) else { return nil }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedIdentity = identityFile.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedProjects = claudeProjectsPath.trimmingCharacters(in: .whitespacesAndNewlines)
        return SpeedRemoteHostConfig(
            id: existingId ?? UUID().uuidString,
            name: trimmedName.isEmpty ? trimmedDestination : trimmedName,
            destination: trimmedDestination,
            port: port,
            identityFile: trimmedIdentity.isEmpty ? nil : trimmedIdentity,
            claudeProjectsPath: trimmedProjects.isEmpty ? "~/.claude/projects" : trimmedProjects,
            enabled: enabled
        )
    }
}

@MainActor
struct RemoteHostEditorMode: Identifiable {
    let id: String
    let isEditing: Bool
    let editor: RemoteHostEditorModel

    init(existing: SpeedRemoteHostConfig?) {
        id = existing?.id ?? "add-\(UUID().uuidString)"
        isEditing = existing != nil
        editor = RemoteHostEditorModel(existing: existing)
    }
}

private struct RemoteHostEditorSheet: View {
    let strings: SpeedStrings
    @ObservedObject var editor: RemoteHostEditorModel
    let isEditing: Bool
    let onSave: (SpeedRemoteHostConfig) -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(isEditing ? strings.editRemoteSheetTitle : strings.addRemoteSheetTitle)
                .font(.headline)
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 8)

            Form {
                TextField(strings.hostNameField, text: $editor.name)
                TextField(strings.hostDestinationField, text: $editor.destination, prompt: Text(strings.hostDestinationPlaceholder))
                TextField(strings.hostPortField, text: $editor.portText)
                TextField(strings.hostIdentityField, text: $editor.identityFile, prompt: Text(strings.hostIdentityPlaceholder))
                TextField(strings.hostProjectsPathField, text: $editor.claudeProjectsPath)
                Toggle(strings.hostEnabledToggle, isOn: $editor.enabled)
            }
            .formStyle(.grouped)

            if !editor.trimmedDestination.isEmpty && !editor.canSave {
                Text(strings.invalidDestinationHint)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 8)
            }

            HStack {
                Spacer()
                Button(strings.cancelButton, role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(strings.saveButton) {
                    if let host = editor.buildConfig() {
                        onSave(host)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(!editor.canSave)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(width: 440)
    }
}
