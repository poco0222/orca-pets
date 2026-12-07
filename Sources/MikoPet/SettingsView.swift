import AppKit
import SwiftUI
import MikoPetCore
import MikoVideoCore
import MikoVideo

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
    let keyboardEnabled: Bool
    let keyboardStatus: KeyboardSyncStatus
    let keyboardPathHint: Bool
    let axEnabled: Bool
    let axStatus: AccessibilityTrackingStatus
    let axPathHint: Bool
    let audioHintEnabled: Bool
    let hasGreetingHistory: Bool
    let journal: CompanionJournalSnapshot

    var syncTitle: String {
        strings.syncStatusTitle(syncStatus, isPaused: syncPaused)
    }
}

enum SettingsCommand {
    case showMiko(Bool), mode(DisplayMode), size(PetSizePreset), resetPosition, appearance(AppAppearance), language(AppLanguage)
    case sync(Bool), scope(AgentScope), keyboard(Bool), accessibility(Bool)
    case requestKeyboard, keyboardSettings, checkKeyboard, retryKeyboard
    case requestAX, axSettings, checkAX
    case audioHint(Bool), clearGreetingHistory, recordJournal(Bool), clearJournal
    case preview(VideoPreviewItem), choosePack, importClip, restorePack, tempo(VideoPlaybackTempo), bubbles(Bool)
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published private(set) var snapshot: SettingsSnapshot
    @Published var selectedPage: SettingsPage = .general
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
    case general, orca, privacy, animations

    var title: SettingsText {
        switch self {
        case .general: .general
        case .orca: .orca
        case .privacy: .privacy
        case .animations: .animations
        }
    }

    var icon: (name: String, color: Color) {
        switch self {
        case .general: ("gearshape.fill", .gray)
        case .orca: ("arrow.triangle.2.circlepath", .teal)
        case .privacy: ("hand.raised.fill", .indigo)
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

    var body: some View {
        Group {
            if page == .animations {
                animations
            } else {
                Form {
                    switch page {
                    case .general: general
                    case .orca: orca
                    case .privacy: privacy
                    case .animations: EmptyView()
                    }
                }
                .formStyle(.grouped)
            }
        }
        .toggleStyle(.switch)
        .id(page)
        .environment(\.locale, Locale(identifier: strings.language.rawValue))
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
        Section {
            Toggle(strings.recordCompanionJournal, isOn: binding(state.journal.isEnabled, SettingsCommand.recordJournal))
            LabeledContent(strings[.companionDays], value: state.journal.companionDays, format: .number)
            LabeledContent(strings[.headPats], value: state.journal.headPats, format: .number)
            LabeledContent(strings[.completionsWitnessed], value: state.journal.completionsWitnessed, format: .number)
            LabeledContent(strings[.comebacksWitnessed], value: state.journal.comebacksWitnessed, format: .number)
            LabeledContent(strings[.drinksShared], value: state.journal.drinksShared, format: .number)
            Button(strings.clearCompanionJournal) { model.send(.clearJournal) }
        } header: { Text(strings.companionJournal) } footer: { Text(strings[.journalPrivacy]) }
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

    @ViewBuilder private var privacy: some View {
        Section {
            Toggle(strings[.enableKeyboard], isOn: binding(state.keyboardEnabled, SettingsCommand.keyboard))
            statusRow(strings[.status], strings.keyboardStatusTitle(state.keyboardStatus), keyboardColor)
            if state.keyboardEnabled && (state.keyboardStatus == .permissionNeeded || state.keyboardStatus == .unavailable) {
                permissionButtons(keyboard: true, retry: state.keyboardStatus == .unavailable)
            }
        } header: {
            VStack(alignment: .leading, spacing: 12) {
                Text(strings[.privacyHelp]).font(.callout).foregroundStyle(.secondary).textCase(nil)
                Text("\(strings.keyboardRhythmSync) · L1")
            }
        } footer: {
            Text(keyboardFooter)
        }
        Section {
            Toggle(strings[.enableAX], isOn: binding(state.axEnabled, SettingsCommand.accessibility))
            statusRow(strings[.status], strings.accessibilityStatusTitle(state.axStatus), axColor)
            if state.axEnabled && state.axStatus == .permissionNeeded {
                permissionButtons(keyboard: false, retry: false)
            }
        } header: { Text("\(strings.enhancedOrcaTracking) · L2") } footer: {
            Text(([strings[.axHelp]] + (state.mode == .alwaysOnDesktop ? [strings[.dockOnlyHelp]] : [])
                  + (state.axPathHint ? [strings.accessibilitySettingsPathHint] : [])).joined(separator: "\n"))
        }
        Section {
            Toggle(strings.audioActivityHint, isOn: binding(state.audioHintEnabled, SettingsCommand.audioHint))
            LabeledContent(strings[.greetingHistory]) {
                Button(strings.clearGreetingHistory) { model.send(.clearGreetingHistory) }
                    .disabled(!state.hasGreetingHistory)
            }
        } header: { Text(strings[.dailyContext]) } footer: { Text(strings[.audioHintHelp]) }
    }

    private var keyboardFooter: String {
        var lines = [strings[.keyboardHelp]]
        if state.keyboardEnabled && (state.keyboardStatus == .permissionNeeded || state.keyboardStatus == .unavailable) {
            lines.append(strings.inputMonitoringReopenHint)
            if state.keyboardPathHint { lines.append(strings.inputMonitoringSettingsPathHint) }
        }
        return lines.joined(separator: "\n")
    }

    private var keyboardColor: Color {
        switch state.keyboardStatus {
        case .active: .green
        case .permissionNeeded, .unavailable, .pausedSecureInput: .orange
        case .standby, .off: .secondary
        }
    }

    private var axColor: Color {
        switch state.axStatus {
        case .active: .green
        case .permissionNeeded, .fallbackL0: .orange
        case .standby, .off, .onlyInDockMode: .secondary
        }
    }

    private func permissionButtons(keyboard: Bool, retry: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { permissionActions(keyboard: keyboard, retry: retry) }.fixedSize()
            VStack(alignment: .leading, spacing: 6) { permissionActions(keyboard: keyboard, retry: retry) }
        }
    }

    @ViewBuilder private func permissionActions(keyboard: Bool, retry: Bool) -> some View {
        Button(retry ? strings.retryKeyboardRhythmSync : strings[.request]) {
            model.send(retry ? .retryKeyboard : (keyboard ? .requestKeyboard : .requestAX))
        }.buttonStyle(.borderedProminent)
        Button(strings[.systemSettings]) { model.send(keyboard ? .keyboardSettings : .axSettings) }.buttonStyle(.bordered)
        if !retry {
            Button(strings[.checkAgain]) { model.send(keyboard ? .checkKeyboard : .checkAX) }.buttonStyle(.bordered)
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
        strings[group == .work ? .work : group == .interaction ? .interaction : .companion]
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
