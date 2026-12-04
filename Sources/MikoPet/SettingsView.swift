import SwiftUI
import MikoPetCore

struct SettingsSnapshot: Equatable {
    let strings: AppStrings
    let language: AppLanguage
    let mode: DisplayMode
    let size: PetSizePreset
    let manuallyHidden: Bool
    let temporary: Bool
    let scope: AgentScope
    let syncPaused: Bool
    let syncStatus: OrcaSyncStatus
    let baseState: PetStateName
    let displayedState: PetStateName
    let preview: PetStateName?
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
        strings.syncStatusTitle(syncStatus, isPreview: preview != nil, isPaused: syncPaused)
    }
}

enum SettingsCommand {
    case showMiko(Bool), mode(DisplayMode), size(PetSizePreset), resetPosition, language(AppLanguage)
    case sync(Bool), scope(AgentScope), keyboard(Bool), accessibility(Bool)
    case requestKeyboard, keyboardSettings, checkKeyboard, retryKeyboard
    case requestAX, axSettings, checkAX
    case audioHint(Bool), clearGreetingHistory, recordJournal(Bool), clearJournal
    case preview(PetStateName), endPreview
}

@MainActor
final class SettingsViewModel: ObservableObject {
    @Published private(set) var snapshot: SettingsSnapshot
    let groups: [(group: PreviewGroup, states: [PetStateName])]
    let send: (SettingsCommand) -> Void

    init(snapshot: SettingsSnapshot, manifest: AnimationManifest, send: @escaping (SettingsCommand) -> Void) {
        self.snapshot = snapshot
        groups = PreviewGroup.allCases.map { ($0, $0.states(in: manifest)) }.filter { !$0.1.isEmpty }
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
    let thumbnail: CGImage?
    let onSelect: (SettingsPage) -> Void
    // Use the State type explicitly to keep sidebar selection local across snapshot updates.
    private var selection = State<SettingsPage>(initialValue: .general)

    init(model: SettingsViewModel, thumbnail: CGImage?, onSelect: @escaping (SettingsPage) -> Void) {
        self.model = model
        self.thumbnail = thumbnail
        self.onSelect = onSelect
    }

    var body: some View {
        let state = model.snapshot
        List(selection: Binding<SettingsPage?>(
            get: { selection.wrappedValue },
            set: { page in
                guard let page, page != selection.wrappedValue else { return }
                selection.wrappedValue = page
                onSelect(page)
            }
        )) {
            HStack(spacing: 8) {
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 2)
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

struct SettingsDetail: View {
    @ObservedObject var model: SettingsViewModel
    let page: SettingsPage
    private var state: SettingsSnapshot { model.snapshot }
    private var strings: AppStrings { state.strings }

    var body: some View {
        Form {
            switch page {
            case .general: general
            case .orca: orca
            case .privacy: privacy
            case .animations: animations
            }
        }
        .formStyle(.grouped)
        .toggleStyle(.switch)
        .id(page)
        .environment(\.locale, Locale(identifier: strings.language.rawValue))
    }

    private func binding<T>(_ value: T, _ command: @escaping (T) -> SettingsCommand) -> Binding<T> {
        Binding(get: { value }, set: { model.send(command($0)) })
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
            Text(([strings[.modeHelp]] + (state.temporary ? [strings[.temporaryHelp], strings[.resetHelp]] : [])).joined(separator: "\n"))
        }
        Section(strings.languageMenuTitle) {
            Picker(strings[.language], selection: binding(state.language, SettingsCommand.language)) {
                ForEach(AppLanguage.allCases, id: \.self) { language in
                    Text(strings.languageOptionTitle(language)).tag(language)
                }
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
        if state.preview != nil || state.syncPaused { return .secondary }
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
        Section {
            if state.manuallyHidden {
                Text(strings[.hiddenHelp])
                Button(strings.showMiko) { model.send(.showMiko(true)) }
            } else if let preview = state.preview {
                Text("\(strings[.previewing]) · \(strings.stateTitle(preview))")
            } else {
                Text("\(strings[.following]) · \(strings.stateTitle(state.baseState)) · \(state.syncTitle)")
            }
            if state.preview != nil {
                Button(strings[.endPreview]) { model.send(.endPreview) }.buttonStyle(.borderedProminent)
            }
        } header: { Text(strings[.current]) } footer: {
            if state.preview != nil { Text(strings[.previewHelp]) }
            else if !state.manuallyHidden { Text(strings[.autoHelp]) }
        }
        ForEach(model.groups, id: \.group) { entry in
            Section(strings[groupTitle(entry.group)]) {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 3), spacing: 6) {
                    ForEach(entry.states, id: \.self) { animation in
                        let button = Button {
                            model.send(.preview(animation))
                        } label: {
                            Text(strings.stateTitle(animation)).frame(maxWidth: .infinity)
                        }
                        if animation == state.preview {
                            button.buttonStyle(.borderedProminent).accessibilityAddTraits(.isSelected)
                        } else {
                            button.buttonStyle(.bordered)
                        }
                    }
                }.disabled(state.manuallyHidden)
            }
        }
    }

    private func groupTitle(_ group: PreviewGroup) -> SettingsText {
        switch group {
        case .work: .work
        case .interaction: .interaction
        case .companion: .companion
        }
    }
}
