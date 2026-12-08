import AppKit
import CoreGraphics
import Foundation
import MikoPetCore
import MikoSpeedCore
import MikoVideoCore
import MikoVideo
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private struct StatusBarButtonState: Equatable {
        let speed: SpeedStatusBarPresentation?
        let breakIndicatorActive: Bool
        let language: ResolvedLanguage
    }

    private(set) var statusItem: NSStatusItem?
    private let preferences: PetPreferences
    private let orcaTracker: OrcaWindowTracker
    private let orcaPoller: OrcaStatePoller
    private let keyboardController: KeyboardSyncController
    private let accessibilityController: AccessibilityTrackingController
    private let legacySpeedConfigURL: URL
    private let speedMonitorFactory: ((@escaping @Sendable (SpeedSnapshot) -> Void) -> SpeedMonitor)?
    private(set) var speedMonitor: SpeedMonitor?
    private lazy var speedMenuSection: SpeedMenuSectionController = {
        let controller = SpeedMenuSectionController()
        controller.configureReconnect(target: self, action: #selector(reconnectSpeedRemotes))
        return controller
    }()
    private var hasCreatedSpeedMenuSection = false
    private(set) var speedSnapshot: SpeedSnapshot = .empty
    private var lastRenderedStatusBarState: StatusBarButtonState?
    private var lastSyncedSpeedContext: SpeedMonitorContext?
    private var lastSyncedSpeedConfig: SpeedMonitorConfig?
    private var lastObservedSpeedSuspended: Bool?
    private(set) var speedSyncForwardCountForTesting = 0
    private var isStatusMenuOpen = false
    private(set) var speedImportFeedback: SpeedImportFeedback?
    private var statusBarUsesSymbol = false
    private let speedActiveAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium),
        .foregroundColor: NSColor.labelColor,
    ]
    private let speedDimmedAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular),
        .foregroundColor: NSColor.secondaryLabelColor,
    ]
    private let breakDotAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 12.5, weight: .semibold),
        .foregroundColor: NSColor.systemTeal,
    ]

    var currentAnimation: PetStateName { stateController.currentAnimation }
    private var stateController = PetStateController(baseState: .idle)
    private var idleEngine: IdleCompanionEngine
    private let monotonicNow: () -> TimeInterval
    private var director = PetDirector(seed: UInt64.random(in: 1...UInt64.max))
    private var grumpiness = GrumpinessEngine()
    private var shake = DragShakeDetector()
    private(set) var poutingTimer: Timer?
    private var poutingDeadline: TimeInterval?
    private var directorTimer: Timer?
    private var directorDeadline: TimeInterval?
    private var directorWasEngaged = false
    private let powerMonitor = PowerSourceMonitor()
    private var powerTracker = PowerSignalTracker()
    private let audioMonitor = AudioOutputMonitor()
    private var audioTracker = AudioActivityTracker()
    private var wasLockedOrAsleep = false
    private var pendingPresenceGreetingCheck = true
    private var presenceHistoryClearedInSession = false
    private var typingEngine = TypingRhythmEngine()
    private var agentTracker = OrcaAgentStateTracker(scope: .allWorkspaces)
    private var syncStatus: OrcaSyncStatus = .orcaOffline
    private var lastAppliedFailureAlertID: UInt64?
    private var packError: String?
    private var assetErrorDescription: String? {
        packError ?? installedPack?.diagnostic.map { currentStrings[.fallback] + "\n" + $0 }
    }

    var launchVideoPack: URL?
    private(set) var installedPack: ResolvedVideoPack?
    private var videoRoot: URL? { installedPack?.root }
    private var recordedDrinking = false
    private let resolver: VideoPackResolver
    var userPackDirectory = URL.applicationSupportDirectory.appendingPathComponent("MikoPet/VideoPack")
    private var finishingVideoOneShot = false
    private var preparedReturn: (target: VideoActivityRequest, engine: VideoDirectorEngine)?
    private var videoDirector: VideoDirectorEngine?
    private var videoClick = VideoSlot.clickWave
    private var lastVideoActivity: VideoActivityRequest?
    private(set) var videoDebounceTimer: Timer?
    private var videoDeadline: TimeInterval?
    private var hasPetVideo = false
    private var videoRequest = UUID()
    private var importingTargets: Set<String> = []
    // Imports requested during cold-start validation need the resolved pack's destination and session policy.
    private var importsAwaitingResolution: [URL]?

    private var panel: PetPanel?
    private var petView: PetContentView?
    private var idleBehaviorTimer: Timer?
    private var dragPointerOrigin = CGPoint.zero
    private var typingTimer: Timer?
    private var typingTimerGeneration: UInt64 = 0
    private var failureDecayTimer: Timer?

    private var breakReminder: BreakReminderEngine
    private let continuousNow: () -> TimeInterval
    private let readSystemIdleSeconds: () -> TimeInterval?
    private let playBreakSound: @MainActor () -> Void
    private let breakPanelFactory: (@MainActor (BreakPromptState, AppStrings, Int, AppAppearance, @escaping () -> Void, @escaping () -> Void, @escaping () -> Void) -> BreakReminderPanel)?
    private(set) var breakReminderPanel: BreakReminderPanel?
    private(set) var breakReminderTimer: Timer?
    private var breakReminderDeadline: TimeInterval?
    private var lastObservedBreakSuspended: Bool?
    private var lastHandledBreakBeckon: (id: UInt64, count: Int)?
    private var isPeekingForBreak = false
    private var isPeekingCheerPending = false
    private var breakPeekFrame: CGRect?
    private(set) var isBreakCardShown = false

    private var manuallyHidden = false
    private var placementSource: PetPlacementSource = .hidden
    private var isPanelVisible: Bool { placementSource != .hidden }
    private var isPanelShown: Bool { isPanelVisible || isPeekingForBreak || isPeekingCheerPending }
    private var settingsWindow: SettingsWindowController?
    private var lastSettingsFrame: CGRect?
    private var wasOrcaFrontmost = false
    private var lastTrackedOrcaPID: Int32?
    private var lastOrcaWindowFrame: CGRect?
    private var lastOrcaWindowID: UInt32?
    private var dragStartOrcaWindowID: UInt32?
    private var isRefreshingPlacement = false
    private var inputMonitoringSettingsFallbackHint = false
    private var accessibilitySettingsFallbackHint = false
    private let isSettingsWindowUnoccluded: @MainActor (NSWindow) -> Bool

    init(preferences: PetPreferences = PetPreferences(), orcaTracker: OrcaWindowTracker = OrcaWindowTracker(),
         orcaPoller: OrcaStatePoller = .init(), keyboardDriver: any KeyboardTapDriver = CGEventTapKeyboardDriver(),
         accessibilityDriver: any OrcaAccessibilityDriver = AXOrcaWindowDriver(),
         idleEngine: IdleCompanionEngine = IdleCompanionEngine(seed: UInt64.random(in: 1...UInt64.max)),
         resolver: VideoPackResolver = .init(
             bundled: Bundle.main.bundleURL.pathExtension == "app" ? Bundle.main.resourceURL?.appendingPathComponent("VideoPack") : nil,
             packaged: Bundle.main.bundleURL.pathExtension == "app",
             searchFrom: [URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
                          URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()]),
         monotonicNow: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         isSettingsWindowUnoccluded: @escaping @MainActor (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) },
         legacySpeedConfigURL: URL = SpeedMonitorConfig.legacyTokSpeedConfigURL,
         speedMonitorFactory: ((@escaping @Sendable (SpeedSnapshot) -> Void) -> SpeedMonitor)? = nil,
         continuousNow: @escaping () -> TimeInterval = ContinuousClockSource.now,
         readSystemIdleSeconds: @escaping () -> TimeInterval? = SystemIdleReader.idleSeconds,
         playBreakSound: @escaping @MainActor () -> Void = { BreakReminderAudio.playSoftChime() },
         breakPanelFactory: (@MainActor (BreakPromptState, AppStrings, Int, AppAppearance, @escaping () -> Void, @escaping () -> Void, @escaping () -> Void) -> BreakReminderPanel)? = nil) {
        self.resolver = resolver
        self.orcaTracker = orcaTracker
        self.orcaPoller = orcaPoller
        keyboardController = KeyboardSyncController(driver: keyboardDriver, currentFrontmostPID: orcaTracker.currentFrontmostApplicationPID)
        accessibilityController = AccessibilityTrackingController(driver: accessibilityDriver)
        self.idleEngine = idleEngine
        self.monotonicNow = monotonicNow
        self.isSettingsWindowUnoccluded = isSettingsWindowUnoccluded
        self.preferences = preferences
        self.legacySpeedConfigURL = legacySpeedConfigURL
        self.speedMonitorFactory = speedMonitorFactory
        self.continuousNow = continuousNow
        self.readSystemIdleSeconds = readSystemIdleSeconds
        self.playBreakSound = playBreakSound
        self.breakPanelFactory = breakPanelFactory
        self.breakReminder = BreakReminderEngine(config: preferences.breakReminderConfig, now: continuousNow())
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        agentTracker = OrcaAgentStateTracker(scope: preferences.agentScope)
        NotificationCenter.default.addObserver(self, selector: #selector(recordVisibleJournalDay),
                                               name: .NSCalendarDayChanged, object: nil)
        setupStatusBar()
        let launchProcess = orcaTracker.currentOrcaProcessStatus()
        director.observeOrcaProcess(isRunning: launchProcess.isRunning, establishesBaseline: true)
        setupPetPanel()
        setupEnhancements()
        setupOrcaPolling()
        setupDeviceMonitors()
        setupOrcaTracking()
        syncSpeedMonitor()
        syncBreakReminder()
        resolveVideo()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        lastRenderedStatusBarState = nil
        stopBreakReminderTimer()
        hideBreakReminderPanel()
        breakReminderPanel = nil
        isPeekingForBreak = false
        isPeekingCheerPending = false
        breakPeekFrame = nil
        stateController.clearBreakOverlay()
        speedMonitor?.stopSync()
        speedMonitor = nil
        lastSyncedSpeedContext = nil
        lastSyncedSpeedConfig = nil
        lastObservedSpeedSuspended = nil
        videoRequest = UUID()
        stopVideoDebounce()
        settingsWindow?.closePreview()
        petView?.video?.unload()
        recordVisiblePresenceIfNeeded()
        placementSource = .hidden
        resetGrumpiness()
        resetDirector()
        resetTypingState(syncUI: false)
        audioMonitor.stop()
        powerMonitor.stop()
        stopIdleBehaviorTimer()
        stopFailureDecayTimer()
        keyboardController.stop()
        accessibilityController.stop()
        orcaPoller.onEvent = nil
        orcaPoller.stop()
        orcaTracker.stopObserving()
    }

    // MARK: - Setup

    func setupStatusBar() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let symbol = NSImage(
                systemSymbolName: "pawprint.fill",
                accessibilityDescription: "MikoPet"
            ) {
                symbol.isTemplate = true
                button.image = symbol
                button.imagePosition = .imageOnly
                statusBarUsesSymbol = true
            } else {
                button.title = "Miko"
                statusBarUsesSymbol = false
            }
            button.toolTip = "MikoPet"
        }

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        renderStatusItemButton()
        installApplicationCommands()
    }

    func setupSpeedMonitor() {
        guard speedMonitor == nil else { return }
        let onSnapshot: @Sendable (SpeedSnapshot) -> Void = { [weak self] snapshot in
            // DispatchQueue.main drains in kCFRunLoopCommonModes (including NSEventTrackingRunLoopMode),
            // so both the menu bar title and open unified menu refresh live while tracking the menu.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.handleSpeedSnapshot(snapshot)
                }
            }
        }
        speedMonitor = speedMonitorFactory?(onSnapshot) ?? SpeedMonitor(onSnapshot: onSnapshot)
    }

    private var isSpeedSuspended: Bool {
        orcaTracker.isScreenLocked || orcaTracker.isSystemAsleep
    }

    private var currentSpeedStrings: SpeedStrings {
        SpeedStrings(language: preferences.language.resolved())
    }

    func syncSpeedMonitor(configChanged: Bool = false) {
        let context = SpeedMonitorContext(
            isEnabled: preferences.isSpeedMonitorEnabled,
            isScreenLocked: orcaTracker.isScreenLocked,
            isSystemAsleep: orcaTracker.isSystemAsleep
        )
        lastObservedSpeedSuspended = isSpeedSuspended

        if !configChanged, lastSyncedSpeedContext == context {
            return
        }

        if !context.isEnabled {
            lastSyncedSpeedContext = context
            lastSyncedSpeedConfig = nil
            if let monitor = speedMonitor {
                speedSyncForwardCountForTesting += 1
                monitor.stopSync()
                speedMonitor = nil
            }
            speedSnapshot = .empty
            renderStatusItemButton()
            if isStatusMenuOpen, hasCreatedSpeedMenuSection, let menu = statusItem?.menu {
                speedMenuSection.detach(from: menu)
            }
            return
        }

        if !SpeedRunPolicy.shouldRun(for: context) {
            lastSyncedSpeedContext = context
            if let monitor = speedMonitor {
                speedSyncForwardCountForTesting += 1
                monitor.update(context: context, config: lastSyncedSpeedConfig ?? SpeedMonitorConfig())
            }
            speedSnapshot = .empty
            renderStatusItemButton()
            if isStatusMenuOpen, let menu = statusItem?.menu {
                hasCreatedSpeedMenuSection = true
                speedMenuSection.reconcile(
                    in: menu,
                    snapshot: speedSnapshot,
                    suspended: isSpeedSuspended,
                    strings: currentSpeedStrings,
                    allowWidthResize: false
                )
            }
            return
        }

        let config = preferences.speedMonitorConfig
        if lastSyncedSpeedContext == context && lastSyncedSpeedConfig == config && speedMonitor != nil {
            return
        }
        lastSyncedSpeedContext = context
        lastSyncedSpeedConfig = config
        if speedMonitor == nil {
            setupSpeedMonitor()
        }
        speedSyncForwardCountForTesting += 1
        speedMonitor?.update(context: context, config: config)
        renderStatusItemButton()
        if isStatusMenuOpen, let menu = statusItem?.menu {
            hasCreatedSpeedMenuSection = true
            speedMenuSection.reconcile(
                in: menu,
                snapshot: speedSnapshot,
                suspended: isSpeedSuspended,
                strings: currentSpeedStrings,
                allowWidthResize: false
            )
        }
    }

    func handleSpeedSnapshot(_ snapshot: SpeedSnapshot) {
        let context = SpeedMonitorContext(
            isEnabled: preferences.isSpeedMonitorEnabled,
            isScreenLocked: orcaTracker.isScreenLocked,
            isSystemAsleep: orcaTracker.isSystemAsleep
        )
        speedSnapshot = SpeedRunPolicy.shouldRun(for: context) ? snapshot : .empty
        renderStatusItemButton()
        if isStatusMenuOpen, preferences.isSpeedMonitorEnabled, let menu = statusItem?.menu {
            hasCreatedSpeedMenuSection = true
            speedMenuSection.reconcile(
                in: menu,
                snapshot: speedSnapshot,
                suspended: isSpeedSuspended,
                strings: currentSpeedStrings,
                allowWidthResize: false
            )
        }
        if settingsWindow?.currentPage == .tokenSpeed {
            updateSettingsWindow()
        }
    }

    private var isBreakMenuBarIndicatorActive: Bool {
        !isBreakReminderSuspended && (breakReminder.isQuietBadgeActive || (breakReminder.activePrompt != nil && !isBreakCardShown))
    }

    private func renderStatusItemButton() {
        guard let button = statusItem?.button else { return }
        let speed = SpeedStatusBarPresentation.resolve(
            enabled: preferences.isSpeedMonitorEnabled,
            suspended: isSpeedSuspended,
            snapshot: speedSnapshot
        )
        let breakActive = isBreakMenuBarIndicatorActive
        let strings = currentStrings
        let state = StatusBarButtonState(
            speed: speed,
            breakIndicatorActive: breakActive,
            language: strings.language
        )
        if lastRenderedStatusBarState == state { return }
        lastRenderedStatusBarState = state

        if let speed {
            if statusBarUsesSymbol { button.imagePosition = .imageLeading }
            let title = NSMutableAttributedString(
                string: speed.text,
                attributes: speed.dimmed ? speedDimmedAttrs : speedActiveAttrs
            )
            if breakActive {
                title.append(NSAttributedString(string: " •", attributes: breakDotAttrs))
            }
            button.attributedTitle = title
        } else if breakActive {
            if statusBarUsesSymbol { button.imagePosition = .imageLeading }
            let title = NSMutableAttributedString()
            if !statusBarUsesSymbol {
                title.append(NSAttributedString(string: "Miko"))
            }
            title.append(NSAttributedString(string: " •", attributes: breakDotAttrs))
            button.attributedTitle = title
        } else {
            if statusBarUsesSymbol { button.imagePosition = .imageOnly }
            button.attributedTitle = NSAttributedString(string: statusBarUsesSymbol ? "" : "Miko")
        }
        button.toolTip = breakActive ? strings.breakMenuBarTooltip : "MikoPet"
        button.needsDisplay = true
    }

    @objc private func reconnectSpeedRemotes() {
        speedMonitor?.reconnectRemotes()
    }

    func setupPetPanel(panel: PetPanel? = nil) {
        let side = preferences.sizePreset.points
        let initialRect = NSRect(x: 0, y: 0, width: side, height: side)
        let panel = panel ?? PetPanel(contentRect: initialRect)
        let view = PetContentView(frame: NSRect(origin: .zero, size: initialRect.size))
        view.autoresizingMask = [.width, .height]
        view.onDrop = { [weak self] url in
            if url.hasDirectoryPath { self?.loadVideo(url) } else { self?.importVideo(url) }
        }
        view.onVideoZoneHover = { [weak self] zone in
            guard let self, let video = self.petView?.video, let root = self.videoRoot,
                  var director = self.videoDirector, director.command?.shouldLoop == true,
                  self.stateController.interaction == nil else { return }
            let target: VideoSlot
            switch zone {
            case .head: target = self.hasPetVideo ? .petted : .clickWave
            case .body: target = .pokeBody
            case .tail: target = .touchTail
            case .transparent: return
            }
            if let command = director.request(target, now: self.monotonicNow()) { video.preloadHover(command, root: root) }
        }
        view.onVideoClick = { [weak self] zone in
            guard let self else { return }
            videoClick = zone == .body ? .pokeBody : (zone == .tail ? .touchTail : .clickWave)
            handleSingleClick()
        }
        view.onDoubleClick = { [weak self] in
            self?.handleDoubleClick()
        }
        view.onPanelPointerEntered = { [weak self] in
            guard let self, self.canRunIdleCompanion, self.stateController.idleActivity == .sneakSnack else { return }
            let now = self.monotonicNow()
            let context = self.currentIdleScheduleContext(now: now)
            if self.idleEngine.triggerSneakSnackHide(now: now, context: context) {
                self.stateController.triggerSneakSnackHide()
                self.syncPresentation(resetAnimationIfSame: false)
                self.scheduleIdleBehaviorTimerIfNeeded(now: now, context: context)
            }
        }
        view.onHoverEnter = { [weak self] in
            self?.handleHoverEnter()
        }
        view.onHoverExit = { [weak self] in
            self?.handleHoverExit()
        }
        view.onDragBegan = { [weak self] deltaX, grip, cursorX in
            self?.handleDragBegan(deltaX: deltaX, grip: grip, cursorX: cursorX)
        }
        view.onDragMoved = { [weak self] proposedOrigin, cursorX in
            self?.handleDragMoved(proposedOrigin: proposedOrigin, cursorX: cursorX)
        }
        view.onDragEnded = { [weak self] finalOrigin in
            self?.handleDragEnded(finalOrigin: finalOrigin)
        }
        view.onRequestContextMenu = { [weak self] in
            let menu = NSMenu()
            self?.populateMenu(menu)
            return menu
        }

        panel.contentView = view
        self.panel = panel
        self.petView = view
    }

    func setupEnhancements() {
        keyboardController.onStatusChanged = { [weak self] status in
            guard let self else { return }
            if status != .permissionNeeded && status != .unavailable { inputMonitoringSettingsFallbackHint = false }
            updateSettingsWindow()
        }
        accessibilityController.onStatusChanged = { [weak self] status in
            guard let self else { return }
            if status != .permissionNeeded { accessibilitySettingsFallbackHint = false }
            updateSettingsWindow()
        }
        keyboardController.onTypingTap = { [weak self] in
            self?.handleKeyboardTap()
        }
        keyboardController.onTypingShouldReset = { [weak self] in
            self?.resetTypingState()
        }
        accessibilityController.onGeometryInvalidated = { [weak self] in
            guard let self, !self.isRefreshingPlacement else { return }
            self.refreshPlacementAndVisibility(
                triggerImmediatePollIfEligible: false,
                fromAccessibilityInvalidation: true
            )
        }
    }

    private func setupDeviceMonitors() {
        powerMonitor.onChange = { [weak self] snapshot in
            guard let self else { return }
            let old = self.powerTracker.current
            if self.powerTracker.update(snapshot) {
                self.director.handlePowerRecovered(baseState: self.stateController.baseState,
                    wasSleeping: self.stateController.isSleeping, canStartIdleSequence: self.canRunIdleCompanion,
                    now: self.monotonicNow())
            }
            if old != snapshot { self.syncIdleCompanion() }
        }
        audioMonitor.onChange = { [weak self] running in
            guard let self else { return }
            self.audioTracker.update(isRunningSomewhere: running, now: self.monotonicNow())
        }
        powerMonitor.start()
        syncAudioMonitor()
    }

    private func syncAudioMonitor() {
        audioTracker.setEnabled(preferences.isAudioHintEnabled)
        if audioTracker.isEnabled && !orcaTracker.isScreenLocked && !orcaTracker.isSystemAsleep {
            audioMonitor.start()
        } else {
            audioMonitor.stop()
            audioTracker.reset()
        }
    }

    func setupOrcaPolling() {
        orcaPoller.onEvent = { [weak self] event in
            self?.handlePollEvent(event)
        }
    }

    private func setupOrcaTracking() {
        orcaTracker.onChange = { [weak self] reason in
            self?.handleTrackerChange(reason)
        }
        orcaTracker.startObserving()
    }

    private func handleTrackerChange(_ reason: OrcaTrackerChangeReason) {
        refreshPlacementAndVisibility(spaceChanged: reason == .spaceChanged)
    }

    // MARK: - Orca Agent State Sync

    func handlePollEvent(_ event: OrcaStatePoller.PollEvent) {
        defer { updateSettingsWindow() }
        switch event {
        case .baselineResetRequired:
            agentTracker.resetBaseline(clearState: true)
            syncFailureDecayTimer()
            applyEffectiveBaseState(fromBaselineReset: true)

        case let .snapshot(snapshot):
            _ = agentTracker.ingest(snapshot, now: monotonicNow())
            syncFailureDecayTimer()
            applyEffectiveBaseState()

        case let .statusChanged(newStatus):
            syncStatus = newStatus
            if newStatus == .orcaOffline || newStatus == .paused || newStatus == .cliUnavailable {
                agentTracker.resetBaseline(clearState: true)
                syncFailureDecayTimer()
                applyEffectiveBaseState(fromBaselineReset: true)
            }
        }
    }

    private func applyEffectiveBaseState(forceSyncPresentation: Bool = false, fromBaselineReset: Bool = false) {
        let targetState: PetStateName = switch agentTracker.currentState {
        case .running where agentTracker.isHighConcurrencyActive: .workIntense
        case .failed where agentTracker.isRepeatedFailureAlertActive: .rainShelter
        default: agentTracker.currentState
        }
        if targetState != .idle { cancelPouting() }
        let currentAlertID = targetState.isFailureAlert
            ? agentTracker.activeFailureAlert?.id
            : nil
        let isNewFailureAlert = currentAlertID != nil && currentAlertID != lastAppliedFailureAlertID
        lastAppliedFailureAlertID = currentAlertID

        let oldBase = stateController.baseState
        let baseChanged = oldBase != targetState
        let now = monotonicNow()
        let previousBreakOverlay = stateController.breakOverlay
        if baseChanged { stateController.setBaseState(targetState) }
        let orcaEnteredWorking = !oldBase.isSeatedWork && targetState.isSeatedWork
        let isLive = canPresentLiveActivity
        director.noteBaseStateTransition(from: oldBase, to: targetState,
            hasActiveWorking: isLive && agentTracker.activeWorkingWorktreeCount > 0,
            highConcurrencyActive: isLive && agentTracker.isHighConcurrencyActive,
            isSnapshotTruncated: isLive && agentTracker.isLastSnapshotTruncated,
            fromBaselineReset: fromBaselineReset || !isLive, displayMode: preferences.displayMode,
            now: now, canStartIdleSequence: canRunIdleCompanion)
        if baseChanged {
            idleEngine.notePanelActivity(now: now, placement: placementSource,
                                         context: currentIdleScheduleContext(now: now))
            stateController.cancelIdleActivity()
        }
        for event in agentTracker.consumeNarrativeEvents() {
            switch event {
            case .reviewWitnessed: recordJournal { $0.recordCompletionWitnessed() }
            case .comebackReview: recordJournal { $0.recordComebackWitnessed() }
            default: break
            }
            director.handleOrcaEvent(event, baseState: targetState, displayMode: preferences.displayMode,
                                     canStartSequence: canPresentDirector, now: now)
        }
        syncBreakReminder(orcaEnteredWorking: orcaEnteredWorking)
        let breakOverlayChanged = previousBreakOverlay != stateController.breakOverlay
        if baseChanged || isNewFailureAlert || forceSyncPresentation || breakOverlayChanged || director.currentStep != stateController.directorStep {
            syncPresentation(resetAnimationIfSame: (isNewFailureAlert || breakOverlayChanged) && stateController.interaction == nil && !stateController.isTyping)
        }
        syncIdleCompanion()
    }

    private func syncFailureDecayTimer() {
        stopFailureDecayTimer()
        guard let alert = agentTracker.activeFailureAlert
        else {
            return
        }

        let alertID = alert.id
        let remaining = max(0.01, alert.expiresAt - monotonicNow())
        let timer = Timer(timeInterval: remaining, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleFailureDecayTimerFired(alertID: alertID)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        failureDecayTimer = timer
    }

    private func stopFailureDecayTimer() {
        failureDecayTimer?.invalidate()
        failureDecayTimer = nil
    }

    private func handleFailureDecayTimerFired(alertID: UInt64) {
        failureDecayTimer = nil
        let now = monotonicNow()
        if agentTracker.expireFailureAlertIfNeeded(now: now, expectedAlertID: alertID) {
            syncFailureDecayTimer()
            applyEffectiveBaseState()
        } else if let current = agentTracker.activeFailureAlert, current.id == alertID {
            syncFailureDecayTimer()
        }
    }

    private func dismissLiveFailureAlertIfActive() {
        guard agentTracker.currentState == .failed else {
            return
        }
        if agentTracker.dismissActiveFailureAlert(now: monotonicNow()) {
            syncFailureDecayTimer()
            lastAppliedFailureAlertID = agentTracker.activeFailureAlert?.id
            applyEffectiveBaseState()
        }
    }

    private func syncOrcaPoller(process: OrcaProcessStatus, triggerImmediate: Bool = false) {
        let gainedFrontmost = !wasOrcaFrontmost && process.isFrontmost
        wasOrcaFrontmost = process.isFrontmost

        let context = OrcaPollContext(
            displayMode: preferences.displayMode,
            isManuallyPaused: preferences.isOrcaSyncPaused,
            isManuallyHidden: manuallyHidden,
            isScreenLocked: orcaTracker.isScreenLocked,
            isSystemAsleep: orcaTracker.isSystemAsleep,
            isOrcaRunning: process.isRunning,
            isOrcaFrontmost: process.isFrontmost,
            isOrcaHidden: process.isHidden,
            isPanelVisible: placementSource.allowsRuntimeActivity,
            orcaPID: process.pid
        )
        let executableURL = process.isRunning
            ? OrcaCLIRunner.resolveExecutableURL(runningOrcaBundleURL: process.bundleURL)
            : nil
        orcaPoller.update(
            context: context,
            executableURL: executableURL,
            triggerImmediateIfEligible: triggerImmediate || gainedFrontmost
        )
    }

    private func syncKeyboardController(process: OrcaProcessStatus, refreshPermission: Bool = false) {
        let context = KeyboardSyncContext(
            isEnabled: preferences.isKeyboardSyncEnabled,
            isManuallyHidden: manuallyHidden,
            isPanelVisible: placementSource.allowsRuntimeActivity,
            isScreenLocked: orcaTracker.isScreenLocked,
            isSystemAsleep: orcaTracker.isSystemAsleep,
            isOrcaFrontmost: process.isRunning && process.isFrontmost && !process.isHidden,
            orcaPID: process.pid
        )
        keyboardController.update(context: context, refreshPermission: refreshPermission)
    }

    func handleKeyboardTap() {
        guard placementSource.allowsRuntimeActivity,
              !manuallyHidden,
              !orcaTracker.isScreenLocked,
              !orcaTracker.isSystemAsleep
        else {
            return
        }
        let now = monotonicNow()
        idleEngine.noteUserOrAgentActivity(now: now, context: currentIdleScheduleContext(now: now))
        stopIdleBehaviorTimer()
        if typingEngine.isActive, typingEngine.advance(now: now) == nil { director.noteTypingCancelled() }
        cancelPouting()
        let activity = typingEngine.registerTap(now: now)
        director.noteTypingTap(now: now, isBurst: activity == .burst)
        stopDirectorTimer()
        stateController.setTyping(true)
        scheduleTypingTimerIfNeeded(now: now)
        syncPresentation(resetAnimationIfSame: false)
    }

    private func scheduleTypingTimerIfNeeded(now: TimeInterval) {
        stopTypingTimer()
        guard isPanelVisible,
              let deadline = typingEngine.nextDeadline(now: now)
        else {
            return
        }

        typingTimerGeneration &+= 1
        let generation = typingTimerGeneration
        let interval = max(0.01, deadline - now)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleTypingTimerFired(generation: generation)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        typingTimer = timer
    }

    private func stopTypingTimer() {
        typingTimerGeneration &+= 1
        typingTimer?.invalidate()
        typingTimer = nil
    }

    private func handleTypingTimerFired(generation: UInt64) {
        guard generation == typingTimerGeneration else { return }
        typingTimer = nil
        let now = monotonicNow()
        let activity = typingEngine.advance(now: now)
        stateController.setTyping(activity != nil)
        if activity != nil {
            scheduleTypingTimerIfNeeded(now: now)
        } else {
            finishNaturalTyping(now: now)
        }
        syncPresentation(resetAnimationIfSame: false)
        if activity == nil { syncIdleCompanion() }
    }

    private func advanceTypingStateIfNeeded() {
        guard typingEngine.isActive else { return }
        let now = monotonicNow()
        let activity = typingEngine.advance(now: now)
        stateController.setTyping(activity != nil)
        if activity == nil {
            finishNaturalTyping(now: now)
            stopTypingTimer()
        } else if typingTimer == nil {
            scheduleTypingTimerIfNeeded(now: now)
        }
    }

    private func finishNaturalTyping(now: TimeInterval) {
        // Focus, permission or Secure Input can change between the final tap and its deadline.
        if keyboardController.status == .active { keyboardController.refreshPermissionStatus() }
        director.noteTypingEndedNaturally(baseState: stateController.baseState,
            canStartIdleSequence: canRunIdleCompanion && keyboardController.status == .active, now: now)
        syncBreakReminder()
    }

    private func resetTypingState(syncUI: Bool = true) {
        stopTypingTimer()
        director.noteTypingCancelled()
        typingEngine.reset()
        let wasTyping = stateController.isTyping
        stateController.cancelTyping()
        if syncUI && wasTyping {
            syncPresentation(resetAnimationIfSame: false)
            syncIdleCompanion()
            syncBreakReminder()
        }
    }

    // MARK: - Animation & State Sync

    private func syncPresentation(resetAnimationIfSame: Bool) {
        let changedStep = director.currentStep != stateController.directorStep
        if changedStep { stateController.setDirectorStep(director.currentStep) }
        let restart = resetAnimationIfSame || (changedStep && stateController.directorStep != nil)
        grumpiness.noteSleeping(stateController.isSleeping, now: monotonicNow())
        if let previous = settingsWindow?.model.snapshot,
           previous.displayedState != stateController.currentAnimation || previous.baseState != stateController.baseState {
            updateSettingsWindow()
        }

        if restart { lastVideoActivity = nil }
        renderCurrentFrame()
    }

    private func renderCurrentFrame() {
        guard isPanelShown, let video = petView?.video, let videoRoot else { return }
        video.setVisible(true)
        video.setDragHeld(stateController.isDragging)
        guard !finishingVideoOneShot else { return }
        let activity = videoActivity(for: stateController)
        if lastVideoActivity != activity {
            lastVideoActivity = activity
            preparedReturn = nil
            if let command = videoDirector?.request(activity.slot, interrupt: stateController.isDragging, restart: true,
                preferredClipHint: activity.preferredClipHint, forceOneShot: activity.forceOneShot,
                isTypingDriven: activity.isTypingDriven, now: monotonicNow()) {
                video.play(command, root: videoRoot)
            }
        }
        syncVideoDebounce()
        video.prepareSuccessor()
    }

    private func finishPresentation(now: TimeInterval, finishingDirectorStep: Bool) -> Bool {
        let finishedStartled = stateController.interaction == .wakingStartled
        let finishedOneShotIdle = (stateController.interaction == nil && stateController.idleActivity?.isOneShot == true)
        if stateController.handleAnimationFinished() {
            if isPeekingCheerPending && stateController.breakOverlay != .celebrate && stateController.interaction == nil {
                retreatBreakPeekIfNeeded()
                return true
            }
            if finishingDirectorStep { director.noteCurrentStepFinished(now: now) }
            if finishedOneShotIdle {
                idleEngine.noteOneShotActivityFinished(now: now, context: currentIdleScheduleContext(now: now))
            }
            advanceTypingStateIfNeeded()
            activatePendingPouting()
            syncPresentation(resetAnimationIfSame: false)
            petView?.refreshHeadHover()
            if finishedStartled {
                director.noteStartledWakeFinished(baseState: stateController.baseState,
                    canStartIdleSequence: canRunIdleCompanion, now: now)
            }
            syncIdleCompanion()
            return true
        }
        renderCurrentFrame()
        return false
    }

    // MARK: - Autonomous Idle Companion

    private var canRunIdleCompanion: Bool { canPresentDirector && stateController.baseState == .idle }

    private var canPresentDirector: Bool {
        canPresentLiveActivity && stateController.interaction == nil && !stateController.isTyping && !stateController.isPouting
    }

    private func currentIdleScheduleContext(now: TimeInterval) -> IdleScheduleContext {
        return .current(isLowPower: powerTracker.current.isLowBattery,
                        isSustainedAudioActive: audioTracker.isSustainedActive(now: now))
    }

    private func noteIdleActivityAnchor() {
        let now = monotonicNow()
        idleEngine.notePanelActivity(now: now, placement: placementSource,
                                     context: currentIdleScheduleContext(now: now))
    }

    private func stopDirectorTimer() {
        directorTimer?.invalidate()
        directorTimer = nil
        directorDeadline = nil
    }

    private func resetDirector() {
        stopDirectorTimer()
        director.resetAll()
        directorWasEngaged = false
        stateController.clearDirectorStep()
    }

    private func syncDirector(now: TimeInterval, context: IdleScheduleContext) {
        if directorWasEngaged && !director.hasActiveOrPendingSequence {
            idleEngine.noteUserOrAgentActivity(now: now, context: context)
        }
        directorWasEngaged = director.hasActiveOrPendingSequence
        if director.currentStep != stateController.directorStep {
            syncPresentation(resetAnimationIfSame: false)
        }
        let deadline = canPresentDirector ? director.nextDeadline(now: now) : nil
        guard directorDeadline != deadline else { return }
        stopDirectorTimer()
        guard let deadline else { return }
        directorDeadline = deadline
        let timer = Timer(timeInterval: max(0.001, deadline - now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.stopDirectorTimer()
                self.director.advance(now: self.monotonicNow())
                self.syncIdleCompanion()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        directorTimer = timer
    }

    func syncIdleCompanion(advanceNow: Bool = false) {
        let now = monotonicNow()
        let context = currentIdleScheduleContext(now: now)
        syncDirector(now: now, context: context)
        if director.hasActiveOrPendingSequence {
            stopIdleBehaviorTimer()
            return
        }
        guard canRunIdleCompanion else {
            stopIdleBehaviorTimer()
            if !placementSource.allowsRuntimeActivity || orcaTracker.isScreenLocked || orcaTracker.isSystemAsleep {
                idleEngine.reset()
                stateController.cancelIdleActivity()
            }
            return
        }

        if advanceNow || idleEngine.nextDeadline(now: now, context: context) == nil && stateController.idleActivity == nil {
            let activity = idleEngine.advance(now: now, displayMode: preferences.displayMode, context: context)
            if stateController.idleActivity != activity {
                stateController.setIdleActivity(activity)
                syncPresentation(resetAnimationIfSame: activity?.isOneShot == true)
            }
        }
        scheduleIdleBehaviorTimerIfNeeded(now: now, context: context)
    }

    private func scheduleIdleBehaviorTimerIfNeeded(now: TimeInterval, context: IdleScheduleContext) {
        stopIdleBehaviorTimer()
        guard canRunIdleCompanion,
              let deadline = idleEngine.nextDeadline(now: now, context: context)
        else {
            return
        }
        let interval = max(0.05, deadline - now)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.idleBehaviorTimer = nil
                self?.syncIdleCompanion(advanceNow: true)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        idleBehaviorTimer = timer
    }

    private func stopIdleBehaviorTimer() {
        idleBehaviorTimer?.invalidate()
        idleBehaviorTimer = nil
    }

    private func interruptCompanionForMouse() {
        stopIdleBehaviorTimer()
        noteIdleActivityAnchor()
        director.cancelAll()
        director.noteTypingCancelled()
        stateController.clearDirectorStep()
        stopDirectorTimer()
    }

    private func handleSingleClick() {
        dismissLiveFailureAlertIfActive()
        guard !stateController.isPouting else { return }
        noteRoughInterruption(dragging: false)
        interruptCompanionForMouse()
        stateController.handleSingleClick()
        syncPresentation(resetAnimationIfSame: true)
    }

    private func handleDoubleClick() {
        dismissLiveFailureAlertIfActive()
        guard !stateController.isPouting else { return }
        noteRoughInterruption(dragging: false)
        interruptCompanionForMouse()
        stateController.handleDoubleClick()
        syncPresentation(resetAnimationIfSame: true)
    }

    private func handleHoverEnter() {
        if stateController.isPouting {
            grumpiness.noteHeadHoverEntered(now: monotonicNow())
            syncPoutingTimer()
            return
        }
        guard stateController.handleHoverEnter(now: monotonicNow()) else { return }
        petView?.video?.playPetWiggle()
        recordJournal { $0.recordHeadPat() }
        interruptCompanionForMouse()
        syncPresentation(resetAnimationIfSame: true)
    }

    private func handleHoverExit() {
        if stateController.isPouting {
            grumpiness.noteHeadHoverExited()
            syncPoutingTimer()
        }
        if stateController.handleHoverExit() {
            if isPeekingCheerPending && stateController.breakOverlay != .celebrate && stateController.interaction == nil {
                retreatBreakPeekIfNeeded()
                return
            }
            advanceTypingStateIfNeeded()
            activatePendingPouting()
            syncPresentation(resetAnimationIfSame: false)
            syncIdleCompanion()
        }
    }

    private func handleDragBegan(deltaX: Double, grip: CGPoint, cursorX: Double) {
        stopVideoDebounce()
        petView?.video?.beginDrag(at: grip)
        grumpiness.beginDrag()
        stateController.setPouting(false)
        syncPoutingTimer()
        shake.beginDrag(cursorX: cursorX - deltaX, now: monotonicNow())
        noteRoughInterruption(dragging: true)
        dragPointerOrigin = panel?.frame.origin ?? .zero
        interruptCompanionForMouse()
        dragStartOrcaWindowID = lastOrcaWindowID
        stateController.beginDrag()
        syncPresentation(resetAnimationIfSame: false)
    }

    private func clampOriginForCurrentMode(
        _ proposedOrigin: CGPoint,
        size: CGSize,
        screens: [ScreenMetrics],
        orcaFrame: CGRect?
    ) -> CGPoint {
        if !isPanelVisible {
            return WindowPlacement.clampOrigin(proposedOrigin, size: size, across: screens)
        }
        switch preferences.displayMode {
        case .alwaysOnDesktop:
            return WindowPlacement.clampOrigin(proposedOrigin, size: size, across: screens)
        case .dockToOrca:
            if let orcaFrame {
                return WindowPlacement.clampDockedOrigin(
                    proposedOrigin,
                    size: size,
                    orcaFrame: orcaFrame,
                    screens: screens,
                    screensHaveSeparateSpaces: orcaTracker.screensHaveSeparateSpaces
                )
            }
            return WindowPlacement.clampOrigin(proposedOrigin, size: size, across: screens)
        }
    }

    private func placeDraggedPanel() {
        guard let panel else { return }
        let origin = clampOriginForCurrentMode(dragPointerOrigin, size: panel.frame.size,
                                               screens: orcaTracker.currentScreens(), orcaFrame: lastOrcaWindowFrame)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
        if isPeekingForBreak { breakPeekFrame = panel.frame }
        repositionBreakCardIfShown()
    }

    private func handleDragMoved(proposedOrigin: CGPoint, cursorX: Double) {
        petView?.video?.drag(by: proposedOrigin.x - dragPointerOrigin.x, dy: proposedOrigin.y - dragPointerOrigin.y)
        if shake.noteCursor(x: cursorX, now: monotonicNow()) { noteRoughInterruption(dragging: true, shook: true) }
        dragPointerOrigin = proposedOrigin
        placeDraggedPanel()
    }

    typealias DockResolution = (process: OrcaProcessStatus, screens: [ScreenMetrics], resolution: OrcaWindowResolution)

    func handleDragEnded(finalOrigin: CGPoint, precomputedDockResolution: DockResolution? = nil) {
        if shake.noteLean(0, now: monotonicNow()) { noteRoughInterruption(dragging: true, shook: true) }
        shake.endDrag()
        guard let panel else { return }
        let screens = precomputedDockResolution?.screens ?? orcaTracker.currentScreens()
        let startedWindowID = dragStartOrcaWindowID
        dragStartOrcaWindowID = nil

        if !isPanelVisible {
            let clampedOrigin = WindowPlacement.clampOrigin(finalOrigin, size: panel.frame.size, across: screens)
            panel.setFrameOrigin(clampedOrigin)
            if isPeekingForBreak || isPeekingCheerPending { breakPeekFrame = panel.frame }
            finishDragPresentation()
            repositionBreakCardIfShown()
            return
        }

        switch preferences.displayMode {
        case .alwaysOnDesktop:
            let clampedOrigin = clampOriginForCurrentMode(
                finalOrigin,
                size: panel.frame.size,
                screens: screens,
                orcaFrame: nil
            )
            panel.setFrameOrigin(clampedOrigin)
            preferences.desktopOrigin = clampedOrigin
            finishDragPresentation()
            syncIdleCompanion()

        case .dockToOrca:
            let process = precomputedDockResolution?.process ?? orcaTracker.currentOrcaProcessStatus()
            let lockedOrAsleep = orcaTracker.isScreenLocked || orcaTracker.isSystemAsleep
            let resolution: OrcaWindowResolution
            if !manuallyHidden && !lockedOrAsleep {
                resolution = precomputedDockResolution?.resolution ?? orcaTracker.currentOrcaResolution(
                    for: process,
                    screens: screens,
                    preferredAXCGFrame: accessibilityController.cachedAXCGFrame,
                    preferredWindowID: accessibilityController.trackedWindowID
                )
                if let pid = process.pid {
                    accessibilityController.recordMatchedWindowID(
                        resolution.selectedWindow?.usedAccessibilityMatch == true
                            ? resolution.selectedWindow?.windowID
                            : nil,
                        forPID: pid
                    )
                }
            } else {
                resolution = .notRunning
            }

            let freshWindow = resolution.selectedWindow
            let targetUnchanged = freshWindow != nil &&
                (startedWindowID == nil || freshWindow?.windowID == startedWindowID)

            lastOrcaWindowFrame = freshWindow?.appKitFrame
            lastOrcaWindowID = freshWindow?.windowID

            if let freshWindow, targetUnchanged {
                let clampedOrigin = clampOriginForCurrentMode(
                    finalOrigin,
                    size: panel.frame.size,
                    screens: screens,
                    orcaFrame: freshWindow.appKitFrame
                )
                panel.setFrameOrigin(clampedOrigin)
                preferences.orcaDockOffset = WindowPlacement.dockOffset(
                    forPanelOrigin: clampedOrigin,
                    petSize: panel.frame.size,
                    orcaFrame: freshWindow.appKitFrame
                )
                finishDragPresentation()
                syncIdleCompanion()
            } else {
                // Target Orca window closed or changed during the gesture: do not persist a mismatched offset.
                finishDragPresentation()
                refreshPlacementAndVisibility(
                    precomputedDockResolution: (process: process, screens: screens, resolution: resolution)
                )
            }
        }
    }



    private func finishDragPresentation() {
        stateController.endDrag()
        if isPeekingCheerPending && stateController.breakOverlay != .celebrate {
            retreatBreakPeekIfNeeded()
            return
        }
        advanceTypingStateIfNeeded()
        activatePendingPouting()
        syncPresentation(resetAnimationIfSame: false)
        syncBreakReminder()
    }

    private var canPresentLiveActivity: Bool {
        placementSource.allowsRuntimeActivity && !manuallyHidden && !orcaTracker.isScreenLocked && !orcaTracker.isSystemAsleep
    }

    private var preFirstSip: Bool {
        guard let media = petView?.video?.displayedMedia, media.slot == .idleVignette else { return false }
        return installedPack?.manifest.isBeforeFirstSip(clip: media.path, seconds: media.seconds) == true
    }

    private func noteRoughInterruption(dragging: Bool, shook: Bool = false) {
        grumpiness.noteInterruption(preFirstSip: preFirstSip, shook: shook,
            dragging: dragging, eligible: canPresentLiveActivity && stateController.baseState == .idle && !stateController.isTyping,
            now: monotonicNow())
    }

    private func activatePendingPouting() {
        if grumpiness.activatePendingPoutingIfEligible(baseState: stateController.baseState,
            interaction: stateController.interaction, isTyping: stateController.isTyping,
            canPresent: canPresentLiveActivity, now: monotonicNow()) {
            director.cancelAll()
            stopDirectorTimer()
            stopIdleBehaviorTimer()
            stateController.setPouting(true)
            syncPoutingTimer()
        }
    }

    private func cancelPouting() {
        grumpiness.cancelPouting()
        stateController.setPouting(false)
        syncPoutingTimer()
    }

    private func resetGrumpiness() {
        grumpiness = GrumpinessEngine()
        shake.endDrag()
        cancelPouting()
    }

    private func syncPoutingTimer() {
        let deadline = grumpiness.nextDeadline
        guard poutingDeadline != deadline else { return }
        poutingTimer?.invalidate()
        poutingTimer = nil
        poutingDeadline = deadline
        guard let deadline else { return }
        let timer = Timer(timeInterval: max(0.001, deadline - monotonicNow()), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.petView?.refreshHeadHover()
                guard self.poutingDeadline == deadline else { return }
                self.poutingDeadline = nil
                self.poutingTimer = nil
                let now = self.monotonicNow()
                if let outcome = self.grumpiness.advance(now: now) {
                    self.stateController.setPouting(false)
                    if outcome == .soothed, self.stateController.handleHoverEnter(now: now) {
                        self.recordJournal { $0.recordHeadPat() }
                    }
                    self.noteIdleActivityAnchor()
                    self.syncPresentation(resetAnimationIfSame: false)
                    self.syncIdleCompanion()
                }
                self.syncPoutingTimer()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        poutingTimer = timer
    }

    // MARK: - Window Placement & Visibility

    func refreshPlacementAndVisibility(
        triggerImmediatePollIfEligible: Bool = false,
        fromAccessibilityInvalidation: Bool = false,
        refreshPermissions: Bool = false,
        spaceChanged: Bool = false,
        precomputedDockResolution: DockResolution? = nil
    ) {
        let lockedOrAsleepNow = orcaTracker.isScreenLocked || orcaTracker.isSystemAsleep
        settingsWindow?.setPreviewSuspended(lockedOrAsleepNow)
        if lastObservedSpeedSuspended != lockedOrAsleepNow {
            syncSpeedMonitor()
            if settingsWindow?.currentPage == .tokenSpeed {
                updateSettingsWindow()
            }
        }
        if panel == nil && lastObservedBreakSuspended != isBreakReminderSuspended {
            syncBreakReminder()
        }
        guard let panel else { return }
        isRefreshingPlacement = true
        defer { isRefreshingPlacement = false }

        if spaceChanged {
            lastOrcaWindowFrame = nil
            lastOrcaWindowID = nil
            accessibilityController.noteSpaceChanged()
        }

        let mode = preferences.displayMode
        let process = precomputedDockResolution?.process ?? orcaTracker.currentOrcaProcessStatus()
        let lockedOrAsleep = orcaTracker.isScreenLocked || orcaTracker.isSystemAsleep

        let sleepChanged = wasLockedOrAsleep != lockedOrAsleep
        let processEdge = director.observeOrcaProcess(isRunning: process.isRunning, establishesBaseline: lockedOrAsleep || sleepChanged)
        let wasSleeping = stateController.isSleeping
        if sleepChanged {
            wasLockedOrAsleep = lockedOrAsleep
            if lockedOrAsleep {
                resetDirector()
            } else {
                pendingPresenceGreetingCheck = true
            }
            syncAudioMonitor()
        }

        if lastTrackedOrcaPID != process.pid {
            lastTrackedOrcaPID = process.pid
            lastOrcaWindowFrame = nil
            lastOrcaWindowID = nil
        }
        if mode != .dockToOrca || manuallyHidden || lockedOrAsleep ||
            !process.isRunning || !process.isFrontmost || process.isHidden
        {
            lastOrcaWindowFrame = nil
            lastOrcaWindowID = nil
        }

        let axContext = AccessibilityTrackingContext(
            displayMode: mode,
            isEnabled: preferences.isAccessibilityTrackingEnabled,
            isManuallyHidden: manuallyHidden,
            isScreenLocked: orcaTracker.isScreenLocked,
            isSystemAsleep: orcaTracker.isSystemAsleep,
            isOrcaRunning: process.isRunning,
            isOrcaFrontmost: process.isFrontmost,
            isOrcaHidden: process.isHidden,
            orcaPID: process.pid
        )
        accessibilityController.update(context: axContext, refreshPermission: refreshPermissions)

        let shouldPollGeometry = (mode == .dockToOrca) &&
            !manuallyHidden &&
            !lockedOrAsleep &&
            process.isRunning &&
            process.isFrontmost &&
            !process.isHidden
        orcaTracker.setFollowPollingEnabled(shouldPollGeometry)

        let screens = precomputedDockResolution?.screens ?? orcaTracker.currentScreens()
        let snapshot: OrcaRuntimeSnapshot
        let selectedWindow: SelectedOrcaWindow?
        if mode == .dockToOrca && !manuallyHidden && !lockedOrAsleep {
            let resolution = precomputedDockResolution?.resolution ?? orcaTracker.currentOrcaResolution(
                for: process,
                screens: screens,
                preferredAXCGFrame: accessibilityController.cachedAXCGFrame,
                preferredWindowID: accessibilityController.trackedWindowID
            )
            snapshot = resolution.snapshot
            selectedWindow = resolution.selectedWindow
            if precomputedDockResolution == nil, let pid = process.pid {
                accessibilityController.recordMatchedWindowID(
                    selectedWindow?.usedAccessibilityMatch == true ? selectedWindow?.windowID : nil,
                    forPID: pid
                )
            }
        } else {
            snapshot = .notRunning
            selectedWindow = nil
        }

        if let selectedWindow {
            lastOrcaWindowFrame = selectedWindow.appKitFrame
            lastOrcaWindowID = selectedWindow.windowID
        } else if mode == .dockToOrca {
            lastOrcaWindowFrame = nil
            lastOrcaWindowID = nil
        }

        // Do not fight the user's cursor while actively dragging in desktop or visible docked mode.
        if stateController.isDragging &&
            !manuallyHidden &&
            !lockedOrAsleep &&
            (mode == .alwaysOnDesktop || (snapshot.isRunning && snapshot.isFrontmost && !snapshot.isHidden && snapshot.frontmostWindowFrame != nil))
        {
            syncKeyboardController(process: process, refreshPermission: refreshPermissions)
            syncOrcaPoller(
                process: process,
                triggerImmediate: !fromAccessibilityInvalidation && triggerImmediatePollIfEligible
            )
            return
        }

        let petSize = CGSize(width: preferences.sizePreset.points, height: preferences.sizePreset.points)
        let decision = SettingsPresentation.resolve(
            mode: mode,
            manuallyHidden: manuallyHidden,
            suspended: lockedOrAsleep,
            assetsAvailable: installedPack != nil,
            petSize: petSize,
            savedDesktopOrigin: preferences.desktopOrigin,
            orcaDockOffset: preferences.orcaDockOffset,
            screens: screens,
            orca: snapshot,
            screensHaveSeparateSpaces: orcaTracker.screensHaveSeparateSpaces
        )

        let previousSource = placementSource
        if previousSource == .normal && decision.source != .normal {
            recordVisiblePresenceIfNeeded()
        }
        placementSource = decision.source
        let shouldMaintainPeek = decision.source == .hidden &&
            !manuallyHidden &&
            !lockedOrAsleep &&
            !isBreakReminderSuspended &&
            installedPack != nil &&
            !screens.isEmpty &&
            (isPeekingCheerPending || (breakReminder.activePrompt != nil && breakReminder.config.hiddenBehavior == .peekMiko))

        if let targetFrame = decision.frame {
            if panel.frame != targetFrame { panel.setFrame(targetFrame, display: true) }
            if previousSource == .hidden {
                recordVisibleJournalDay()
                if !isPeekingForBreak && !isPeekingCheerPending {
                    panel.orderFrontRegardless()
                }
                isPeekingForBreak = false
                isPeekingCheerPending = false
                breakPeekFrame = nil
                renderCurrentFrame()
            }
        } else if shouldMaintainPeek {
            if previousSource != .hidden {
                resetPanelActivities(preserveBreakOverlay: true)
            }
        } else if previousSource != .hidden || isPeekingForBreak || isPeekingCheerPending ||
                    panel.isVisible || (petView?.video?.isPlaybackActive == true) || ((petView?.video?.slotCount ?? 0) > 0) {
            hidePanel()
        }

        syncKeyboardController(process: process, refreshPermission: refreshPermissions)
        syncOrcaPoller(
            process: process,
            triggerImmediate: !fromAccessibilityInvalidation && triggerImmediatePollIfEligible
        )
        if canPresentLiveActivity && pendingPresenceGreetingCheck {
            pendingPresenceGreetingCheck = false
            presenceHistoryClearedInSession = false
            let wallNow = Date()
            let greeting = PresenceGreetingEvaluator.evaluate(lastVisibleTimestamp: preferences.lastVisibleTimestamp,
                lastVisibleDayKey: preferences.lastVisibleDate, now: wallNow)
            preferences.recordVisiblePresence(at: wallNow)
            director.handlePresenceGreeting(greeting, baseState: stateController.baseState,
                canStartIdleSequence: canRunIdleCompanion, now: monotonicNow())
        }
        if processEdge {
            director.noteOrcaProcessEdge(isRunning: process.isRunning, wasSleeping: wasSleeping, displayMode: mode,
                baseState: stateController.baseState, canStartIdleSequence: canRunIdleCompanion, now: monotonicNow())
        }
        syncBreakReminder()
        if placementSource == .hidden && !isPeekingForBreak && !isPeekingCheerPending &&
            (panel.isVisible || (petView?.video?.isPlaybackActive == true) || ((petView?.video?.slotCount ?? 0) > 0)) {
            hidePanel()
        }
        syncIdleCompanion()
        if previousSource != placementSource { updateSettingsWindow() }
    }

    @objc private func recordVisibleJournalDay() {
        recordJournal { $0.recordVisibleDay(at: Date()) }
    }

    private func recordJournal(_ update: (inout CompanionJournalSnapshot) -> Void) {
        guard canPresentLiveActivity else { return }
        preferences.recordJournal(update)
        updateSettingsWindow()
    }

    private func recordVisiblePresenceIfNeeded() {
        if placementSource.allowsRuntimeActivity && !presenceHistoryClearedInSession {
            preferences.recordVisiblePresence(at: Date())
        }
    }

    private func resetPanelActivities(preserveBreakOverlay: Bool = false) {
        resetGrumpiness()
        resetDirector()
        stopIdleBehaviorTimer()
        idleEngine.reset()
        resetTypingState(syncUI: false)
        petView?.cancelActiveDrag()
        dragStartOrcaWindowID = nil
        stateController.cancelIdleActivity()
        stateController.cancelTransientInteraction()
        if !preserveBreakOverlay {
            stateController.clearBreakOverlay()
        }
    }

    private func hidePanel() {
        isPeekingForBreak = false
        isPeekingCheerPending = false
        breakPeekFrame = nil
        stopVideoDebounce()
        petView?.video?.setVisible(false)
        resetPanelActivities()
        recordedDrinking = false
        panel?.orderOut(nil)
    }

    // MARK: - Menus

    private var currentStrings: AppStrings {
        AppStrings(language: preferences.language.resolved())
    }

    func applicationDidBecomeActive(_ notification: Notification) { settingsWindow?.focusChanged() }
    func applicationDidResignActive(_ notification: Notification) { settingsWindow?.focusChanged() }

    private func makeSettingsSnapshot() -> SettingsSnapshot {
        SettingsSnapshot(strings: currentStrings, appearance: preferences.appAppearance, language: preferences.language, mode: preferences.displayMode,
                         size: preferences.sizePreset, manuallyHidden: manuallyHidden,
                         scope: preferences.agentScope,
                         syncPaused: preferences.isOrcaSyncPaused, syncStatus: syncStatus,
                         baseState: stateController.baseState, displayedState: stateController.currentAnimation,
                         catalog: installedPack.map { VideoPreviewCatalog(slots: $0.manifest.slots) }, preview: settingsWindow?.preview.state?.item,
                         packName: installedPack?.manifest.name, packPath: installedPack?.root.path,
                         packSource: installedPack?.source, packError: assetErrorDescription,
                         canRestore: preferences.videoPackPath != nil || launchVideoPack != nil,
                         tempo: preferences.videoPlaybackTempo, bubbles: preferences.showsSpeechBubble,
                         keyboardEnabled: preferences.isKeyboardSyncEnabled,
                         keyboardStatus: keyboardController.status, keyboardPathHint: inputMonitoringSettingsFallbackHint,
                         axEnabled: preferences.isAccessibilityTrackingEnabled, axStatus: accessibilityController.status,
                         axPathHint: accessibilitySettingsFallbackHint, audioHintEnabled: preferences.isAudioHintEnabled,
                         hasGreetingHistory: preferences.hasGreetingHistory, journal: preferences.companionJournal,
                         speedEnabled: preferences.isSpeedMonitorEnabled, speedSuspended: isSpeedSuspended,
                         speedConfig: preferences.speedMonitorConfig, speedSnapshot: speedSnapshot,
                         speedImportFeedback: speedImportFeedback,
                         breakConfig: breakReminder.config,
                         breakStatus: currentBreakUIStatus(now: continuousNow()))
    }

    private func updateSettingsWindow() {
        guard let settingsWindow else { return }
        settingsWindow.update(makeSettingsSnapshot())
    }

    @objc private func openSettings(_ sender: NSMenuItem) {
        let screen = sender.representedObject as? NSScreen ?? NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) }
        settingsController(on: screen)?.present()
    }

    func settingsController(on screen: NSScreen?) -> SettingsWindowController? {
        if let settingsWindow { return settingsWindow }
        let model = SettingsViewModel(snapshot: makeSettingsSnapshot()) { [weak self] command in self?.performSettingsCommand(command) }
        let controller = SettingsWindowController(model: model, pack: installedPack,
                                                  suspended: orcaTracker.isScreenLocked || orcaTracker.isSystemAsleep,
                                                  screen: screen, previousFrame: lastSettingsFrame,
                                                  isWindowUnoccluded: isSettingsWindowUnoccluded)
        controller.onFocus = { [weak self] in
            self?.keyboardController.refreshPermissionStatus()
            self?.accessibilityController.refreshPermissionStatus()
            self?.updateSettingsWindow()
        }
        controller.onPageChanged = { [weak self] in
            guard let self else { return }
            if self.settingsWindow?.currentPage == .tokenSpeed,
               self.preferences.isSpeedMonitorEnabled, !self.isSpeedSuspended,
               let latest = self.speedMonitor?.currentSnapshot() {
                self.speedSnapshot = latest
            }
            self.updateSettingsWindow()
        }
        controller.onPreviewChanged = { [weak self] in self?.updateSettingsWindow() }
        controller.onClose = { [weak self] frame in
            self?.lastSettingsFrame = frame
            self?.settingsWindow = nil
        }
        settingsWindow = controller
        return controller
    }

    private func commandItem(_ title: String, _ action: Selector, key: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.target = self
        return item
    }

    private func installApplicationCommands() {
        let strings = currentStrings
        let main = NSMenu()
        let app = NSMenu(title: "MikoPet")
        main.addItem(withTitle: "MikoPet", action: nil, keyEquivalent: "").submenu = app
        app.addItem(commandItem(strings[.openSettings], #selector(openSettings(_:)), key: ","))
        app.addItem(commandItem(strings[.closeWindow], #selector(closeSettings), key: "w"))
        app.addItem(.separator())
        app.addItem(commandItem(strings.quitMikoPet, #selector(quitApp), key: "q"))
        NSApp.mainMenu = main
    }

    @objc private func closeSettings() { NSApp.keyWindow?.performClose(nil) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === statusItem?.menu {
            populateUnifiedStatusMenu(menu)
        } else {
            populateMenu(menu)
        }
    }

    func menuWillOpen(_ menu: NSMenu) {
        if menu === statusItem?.menu {
            isStatusMenuOpen = true
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        if menu === statusItem?.menu {
            isStatusMenuOpen = false
        }
    }

    func populateUnifiedStatusMenu(_ menu: NSMenu, refreshFromMonitor: Bool = true) {
        if preferences.isSpeedMonitorEnabled {
            if refreshFromMonitor {
                if !isSpeedSuspended, let latest = speedMonitor?.currentSnapshot() {
                    speedSnapshot = latest
                } else if isSpeedSuspended {
                    speedSnapshot = .empty
                }
            }
            renderStatusItemButton()
            hasCreatedSpeedMenuSection = true
            speedMenuSection.reconcile(
                in: menu,
                snapshot: speedSnapshot,
                suspended: isSpeedSuspended,
                strings: currentSpeedStrings,
                allowWidthResize: !isStatusMenuOpen
            )
            let mikoStart = speedMenuSection.managedItemCount
            while menu.numberOfItems > mikoStart {
                menu.removeItem(at: mikoStart)
            }
            appendMikoMenuItems(to: menu, isStatusMenu: true)
        } else {
            if hasCreatedSpeedMenuSection {
                speedMenuSection.detach(from: menu)
            }
            menu.removeAllItems()
            appendMikoMenuItems(to: menu, isStatusMenu: true)
        }
    }

    func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        appendMikoMenuItems(to: menu, isStatusMenu: false)
    }

    private func appendMikoMenuItems(to menu: NSMenu, isStatusMenu: Bool) {
        let strings = currentStrings
        if breakReminder.isPromptOrBadgeActive {
            let headerTitle = breakReminder.isQuietBadgeActive
                ? strings.breakMenuHeaderPending
                : strings.breakMenuHeaderActive
            menu.addItem(withTitle: headerTitle, action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(commandItem(strings.breakConfirmButton, #selector(confirmBreakReminder)))
            menu.addItem(commandItem(strings.breakSnoozeButton(breakReminder.config.clampedSnoozeMinutes),
                                     #selector(snoozeBreakReminder)))
            menu.addItem(commandItem(strings.breakSkipButton, #selector(skipBreakReminder)))
            menu.addItem(.separator())
        }
        if let assetErrorDescription {
            menu.addItem(withTitle: strings.assetErrorTitle, action: nil, keyEquivalent: "").isEnabled = false
            menu.addItem(withTitle: assetErrorDescription, action: nil, keyEquivalent: "").isEnabled = false
        } else {
            let sync = strings.syncStatusTitle(syncStatus, isPaused: preferences.isOrcaSyncPaused)
            let title = strings.headerTitle(state: stateController.baseState, syncStatus: sync, displayMode: preferences.displayMode)
            menu.addItem(withTitle: title, action: nil, keyEquivalent: "").isEnabled = false
        }
        let settings = commandItem(strings[.openSettings], #selector(openSettings(_:)), key: ",")
        settings.representedObject = isStatusMenu ? statusItem?.button?.window?.screen : panel?.screen
        menu.addItem(settings)
        menu.addItem(.separator())
        menu.addItem(commandItem(manuallyHidden ? strings.showMiko : strings.hideMiko, #selector(toggleManualVisibility)))
        menu.addItem(commandItem(preferences.isOrcaSyncPaused ? strings.resumeOrcaSync : strings.pauseOrcaSync,
                                 #selector(toggleOrcaSyncPaused)))
        menu.addItem(commandItem(strings.resetPosition, #selector(resetPosition)))
        menu.addItem(.separator())
        menu.addItem(commandItem(strings.quitMikoPet, #selector(quitApp), key: "q"))
    }

    func performSettingsCommand(_ command: SettingsCommand) {
        defer { updateSettingsWindow() }
        switch command {
        case let .showMiko(show): if show == manuallyHidden { toggleManualVisibility() }
        case let .mode(mode):
            if preferences.displayMode != mode {
                preferences.displayMode = mode
                manuallyHidden = false
                refreshPlacementAndVisibility()
            }
        case let .size(preset): if preferences.sizePreset != preset { setSizePreset(preset) }
        case .resetPosition: resetPosition()
        case let .appearance(appearance):
            preferences.appAppearance = appearance
            reconcileBreakPresentationAfterPlacementChange()
        case let .language(language):
            preferences.language = language
            installApplicationCommands()
            reconcileBreakPresentationAfterPlacementChange()
            renderStatusItemButton()
            if isStatusMenuOpen, preferences.isSpeedMonitorEnabled, let menu = statusItem?.menu {
                hasCreatedSpeedMenuSection = true
                speedMenuSection.reconcile(
                    in: menu,
                    snapshot: speedSnapshot,
                    suspended: isSpeedSuspended,
                    strings: currentSpeedStrings,
                    allowWidthResize: false
                )
            }
        case let .scope(scope): setAgentScope(scope)
        case let .sync(enabled): if enabled == preferences.isOrcaSyncPaused { toggleOrcaSyncPaused() }
        case let .keyboard(enabled): if enabled != preferences.isKeyboardSyncEnabled { toggleKeyboardSync() }
        case let .accessibility(enabled): if enabled != preferences.isAccessibilityTrackingEnabled { toggleAccessibilityTracking() }
        case let .audioHint(enabled):
            preferences.isAudioHintEnabled = enabled
            syncAudioMonitor()
        case let .recordJournal(enabled):
            preferences.isCompanionJournalEnabled = enabled
            if enabled { recordVisibleJournalDay() }
        case .clearJournal: preferences.clearCompanionJournal()
        case .clearGreetingHistory: clearGreetingHistory()
        case .requestKeyboard: keyboardController.requestPermissionAndRefresh()
        case .requestAX: accessibilityController.requestPermissionAndRefresh()
        case .keyboardSettings: inputMonitoringSettingsFallbackHint = !PrivacyPermissions.openInputMonitoringSettings()
        case .axSettings: accessibilitySettingsFallbackHint = !PrivacyPermissions.openAccessibilitySettings()
        case .checkKeyboard: keyboardController.refreshPermissionStatus()
        case .checkAX: accessibilityController.refreshPermissionStatus()
        case .retryKeyboard: keyboardController.retryAfterUnavailable()
        case let .preview(item):
            if let pack = installedPack { settingsWindow?.showPreview(item, pack: pack, suspended: orcaTracker.isScreenLocked || orcaTracker.isSystemAsleep) }
        case .choosePack: chooseVideoPack()
        case .importClip: chooseVideoFile()
        case .restorePack:
            preferences.videoPackPath = nil
            launchVideoPack = nil
            resolveVideo()
        case let .tempo(value): setVideoPlaybackTempo(value)
        case let .bubbles(value):
            preferences.showsSpeechBubble = value
            petView?.video?.showsSpeechBubble = value
        case let .speedEnabled(enabled):
            if preferences.isSpeedMonitorEnabled != enabled {
                preferences.isSpeedMonitorEnabled = enabled
                syncSpeedMonitor()
            }
        case let .speedSource(source, enabled):
            var config = preferences.speedMonitorConfig
            var set = Set(config.enabledSources)
            if enabled { set.insert(source) } else { set.remove(source) }
            config.enabledSources = SpeedSourceKind.allCases.filter { set.contains($0) }
            preferences.speedMonitorConfig = config
            syncSpeedMonitor(configChanged: true)
        case let .speedHoldSeconds(seconds):
            var config = preferences.speedMonitorConfig
            config.holdSeconds = min(max(0, seconds), SpeedMonitorConfig.maxHoldSeconds)
            preferences.speedMonitorConfig = config
            syncSpeedMonitor(configChanged: true)
        case let .speedUpsertRemoteHost(host):
            guard SpeedRemoteHostConfig.isValidDestination(host.destination), (1...65535).contains(host.port) else { break }
            var config = preferences.speedMonitorConfig
            if let idx = config.remoteHosts.firstIndex(where: { $0.id == host.id }) {
                config.remoteHosts[idx] = host
            } else {
                config.remoteHosts.append(host)
            }
            preferences.speedMonitorConfig = config
            syncSpeedMonitor(configChanged: true)
        case let .speedRemoveRemoteHost(id):
            var config = preferences.speedMonitorConfig
            config.remoteHosts.removeAll { $0.id == id }
            preferences.speedMonitorConfig = config
            syncSpeedMonitor(configChanged: true)
        case let .speedToggleRemoteHost(id, enabled):
            var config = preferences.speedMonitorConfig
            if let idx = config.remoteHosts.firstIndex(where: { $0.id == id }) {
                config.remoteHosts[idx].enabled = enabled
                preferences.speedMonitorConfig = config
                syncSpeedMonitor(configChanged: true)
            }
        case .speedReconnectRemotes:
            reconnectSpeedRemotes()
        case .speedImportLegacyConfig:
            importLegacySpeedConfig()
        case let .breakEnabled(enabled):
            updateBreakConfig { $0.isEnabled = enabled }
        case let .breakIntervalMinutes(minutes):
            updateBreakConfig {
                $0.intervalMinutes = min(max(BreakReminderConfig.minIntervalMinutes, minutes), BreakReminderConfig.maxIntervalMinutes)
            }
        case let .breakSnoozeMinutes(minutes):
            updateBreakConfig {
                $0.snoozeMinutes = min(max(BreakReminderConfig.minSnoozeMinutes, minutes), BreakReminderConfig.maxSnoozeMinutes)
            }
        case let .breakSoundEnabled(enabled):
            updateBreakConfig { $0.soundEnabled = enabled }
        case let .breakHiddenBehavior(behavior):
            updateBreakConfig { $0.hiddenBehavior = behavior }
        case let .breakOrcaBreakpoint(enabled):
            updateBreakConfig { $0.useOrcaBreakpoint = enabled }
        case let .breakEmptyRoomGuard(enabled):
            updateBreakConfig { $0.emptyRoomGuardEnabled = enabled }
        case .breakPreview:
            triggerBreakPreview()
        }
    }

    // MARK: - Break Reminders

    @objc func confirmBreakReminder() {
        let now = continuousNow()
        let effect = breakReminder.confirmBreak(now: now)
        handleBreakReminderEffect(effect, now: now, reconcileIfUnchanged: false)
        syncBreakReminderTimer(now: now)
        updateSettingsWindow()
    }

    @objc func snoozeBreakReminder() {
        let now = continuousNow()
        let effect = breakReminder.snooze(now: now)
        handleBreakReminderEffect(effect, now: now, reconcileIfUnchanged: false)
        syncBreakReminderTimer(now: now)
        updateSettingsWindow()
    }

    @objc func skipBreakReminder() {
        let now = continuousNow()
        let effect = breakReminder.skip(now: now)
        handleBreakReminderEffect(effect, now: now, reconcileIfUnchanged: false)
        syncBreakReminderTimer(now: now)
        updateSettingsWindow()
    }

    func triggerBreakPreview() {
        let now = continuousNow()
        let effect = breakReminder.triggerPreview(now: now)
        handleBreakReminderEffect(effect, now: now, reconcileIfUnchanged: false)
        syncBreakReminderTimer(now: now)
        updateSettingsWindow()
    }

    private func updateBreakConfig(_ mutate: (inout BreakReminderConfig) -> Void) {
        var config = preferences.breakReminderConfig
        mutate(&config)
        preferences.breakReminderConfig = config
        let now = continuousNow()
        let effect = breakReminder.updateConfig(config, now: now)
        handleBreakReminderEffect(effect, now: now, reconcileIfUnchanged: true)
        syncBreakReminderTimer(now: now)
    }

    private var isBreakReminderSuspended: Bool {
        orcaTracker.isScreenLocked || orcaTracker.isSystemAsleep || orcaTracker.isDisplayAsleep
    }

    private func currentBreakUIStatus(now: TimeInterval) -> BreakReminderUIStatus {
        guard breakReminder.config.isEnabled else { return .off }
        if isBreakReminderSuspended { return .suspended }
        switch breakReminder.phase {
        case .disabled: return .off
        case .prompting: return .prompting
        case .quietBadge: return .quietBadge
        case .deferred: return .deferred
        case .counting, .snoozed:
            let remaining = breakReminder.remainingSeconds(now: now) ?? 0
            let minutes = Int(ceil(remaining / 60.0))
            return .counting(remainingMinutes: minutes, isDueSoon: remaining <= 30)
        }
    }

    private func makeBreakContext(now: TimeInterval, orcaEnteredWorking: Bool) -> BreakReminderContext {
        let suspended = isBreakReminderSuspended
        let isBlocking = stateController.baseState == .waiting || stateController.baseState.isFailureAlert
        let isDragging = stateController.isDragging
        let isTyping = stateController.isTyping
        let isWorking = stateController.baseState.isSeatedWork

        let typingCapHit: Bool
        if case let .deferred(maxDeadline) = breakReminder.phase {
            typingCapHit = !isTyping || (maxDeadline.map { now >= $0 } ?? false)
        } else {
            typingCapHit = !isTyping
        }

        var idleSeconds: TimeInterval?
        if !suspended, !isBlocking, !isDragging, typingCapHit,
           breakReminder.shouldQueryIdleTime(now: now, orcaEnteredWorking: orcaEnteredWorking) {
            idleSeconds = readSystemIdleSeconds()
        }

        return BreakReminderContext(
            isSuspended: suspended,
            isOrcaWorking: isWorking,
            isOrcaBlockingAlert: isBlocking,
            isUserTyping: isTyping,
            isDraggingPet: isDragging,
            systemIdleSeconds: idleSeconds
        )
    }

    func syncBreakReminder(orcaEnteredWorking: Bool = false) {
        let now = continuousNow()
        lastObservedBreakSuspended = isBreakReminderSuspended
        let context = makeBreakContext(now: now, orcaEnteredWorking: orcaEnteredWorking)
        let effect = breakReminder.advance(now: now, context: context)
        handleBreakReminderEffect(effect, now: now, reconcileIfUnchanged: true)
        syncBreakReminderTimer(now: now)
        renderStatusItemButton()
        if settingsWindow?.currentPage == .reminders {
            updateSettingsWindow()
        }
    }

    private func stopBreakReminderTimer() {
        breakReminderTimer?.invalidate()
        breakReminderTimer = nil
        breakReminderDeadline = nil
    }

    private func syncBreakReminderTimer(now: TimeInterval) {
        let deadline = breakReminder.nextDeadline(now: now)
        guard breakReminderDeadline != deadline else { return }
        stopBreakReminderTimer()
        guard let deadline else { return }
        breakReminderDeadline = deadline
        let interval = max(0.01, deadline - now)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.breakReminderDeadline == deadline else { return }
                self.stopBreakReminderTimer()
                self.syncBreakReminder()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        breakReminderTimer = timer
    }

    private func handleBreakReminderEffect(_ effect: BreakReminderEffect, now: TimeInterval, reconcileIfUnchanged: Bool) {
        defer { renderStatusItemButton() }
        switch effect {
        case .none:
            if reconcileIfUnchanged {
                reconcileBreakPresentationAfterPlacementChange()
            }
        case let .beckon(prompt, playSound):
            syncBreakPromptUI(prompt: prompt, playSoundIfNew: playSound, allowBeckon: true)
        case .minimizedToQuietBadge, .dismissed:
            lastHandledBreakBeckon = nil
            if let restoredPrompt = breakReminder.activePrompt {
                syncBreakPromptUI(prompt: restoredPrompt, playSoundIfNew: false, allowBeckon: false)
            } else {
                hideBreakReminderPanel()
                let hadOverlay = stateController.breakOverlay != nil
                stateController.clearBreakOverlay()
                retreatBreakPeekIfNeeded()
                if hadOverlay && isPanelVisible {
                    syncPresentation(resetAnimationIfSame: false)
                    syncIdleCompanion()
                }
            }
        case let .celebrateConfirm(recordJournal):
            lastHandledBreakBeckon = nil
            hideBreakReminderPanel()
            if recordJournal {
                preferences.recordJournal { $0.recordBreakTaken() }
                updateSettingsWindow()
            }
            let hasRestoredRealPrompt = breakReminder.activePrompt != nil
            if (isPanelVisible || isPeekingForBreak) && installedPack != nil && petView?.video != nil {
                stateController.setBreakOverlay(.celebrate)
                if stateController.breakOverlay == .celebrate {
                    if isPeekingForBreak && !hasRestoredRealPrompt {
                        isPeekingForBreak = false
                        isPeekingCheerPending = true
                    }
                    clearIdleAndOneShotDirectorForBreak()
                    syncPresentation(resetAnimationIfSame: true)
                } else {
                    stateController.clearBreakOverlay()
                    if !hasRestoredRealPrompt {
                        retreatBreakPeekIfNeeded()
                    }
                }
            } else {
                stateController.clearBreakOverlay()
                if !hasRestoredRealPrompt {
                    retreatBreakPeekIfNeeded()
                }
            }
            if let restoredPrompt = breakReminder.activePrompt {
                syncBreakPromptUI(prompt: restoredPrompt, playSoundIfNew: false, allowBeckon: false)
            }
        }
    }

    private func reconcileBreakPresentationAfterPlacementChange() {
        if let prompt = breakReminder.activePrompt {
            syncBreakPromptUI(prompt: prompt, playSoundIfNew: false, allowBeckon: false)
        } else {
            hideBreakReminderPanel()
            if !isPeekingCheerPending || stateController.breakOverlay != .celebrate ||
                isBreakReminderSuspended || manuallyHidden || installedPack == nil || !breakReminder.config.isEnabled {
                retreatBreakPeekIfNeeded()
            }
            if (isBreakReminderSuspended || !breakReminder.config.isEnabled || stateController.breakOverlay != .celebrate),
               stateController.breakOverlay != nil {
                stateController.clearBreakOverlay()
                if isPanelVisible {
                    syncPresentation(resetAnimationIfSame: false)
                    syncIdleCompanion()
                }
            }
        }
        renderStatusItemButton()
    }

    private func syncBreakPromptUI(prompt: BreakPromptState, playSoundIfNew: Bool, allowBeckon: Bool) {
        let beckonKey = (id: prompt.id, count: prompt.beckonCount)
        let isNewBeckon = lastHandledBreakBeckon?.id != beckonKey.id || lastHandledBreakBeckon?.count != beckonKey.count
        lastHandledBreakBeckon = beckonKey

        if isBreakReminderSuspended {
            hideBreakReminderPanel()
            stateController.clearBreakOverlay()
            retreatBreakPeekIfNeeded()
            return
        }

        let shouldSuppressWhenHidden = !isPanelVisible && !prompt.isPreview && breakReminder.config.hiddenBehavior == .menuBarOnly
        if shouldSuppressWhenHidden {
            hideBreakReminderPanel()
            stateController.clearBreakOverlay()
            retreatBreakPeekIfNeeded()
            if allowBeckon && isNewBeckon && playSoundIfNew {
                playBreakSound()
            }
            return
        }

        let screens = orcaTracker.currentScreens()
        if screens.isEmpty {
            hideBreakReminderPanel()
            stateController.clearBreakOverlay()
            retreatBreakPeekIfNeeded()
            return
        }

        let canPeek = !isPanelVisible &&
            !manuallyHidden &&
            installedPack != nil &&
            petView?.video != nil &&
            breakReminder.config.hiddenBehavior == .peekMiko

        if isPanelVisible {
            if isPeekingForBreak || isPeekingCheerPending {
                isPeekingForBreak = false
                isPeekingCheerPending = false
                breakPeekFrame = nil
            }
            if allowBeckon && isNewBeckon {
                triggerMikoBeckon(cue: prompt.cue)
            }
        } else if canPeek {
            let wasPeeking = isPeekingForBreak
            let petSize = CGSize(width: preferences.sizePreset.points, height: preferences.sizePreset.points)
            let peekOrigin = breakPeekFrame?.origin ?? BreakReminderPlacement.activeCornerOrigin(
                size: petSize,
                screens: screens,
                mouseLocation: orcaTracker.mouseLocation()
            )
            let clampedOrigin = WindowPlacement.clampOrigin(peekOrigin, size: petSize, across: screens)
            let targetFrame = CGRect(origin: clampedOrigin, size: petSize)
            breakPeekFrame = targetFrame
            isPeekingForBreak = true
            isPeekingCheerPending = false
            if let panel, panel.frame != targetFrame {
                panel.setFrame(targetFrame, display: true)
            }
            if !wasPeeking {
                panel?.orderFrontRegardless()
                lastVideoActivity = nil
                preparedReturn = nil
            }
            if allowBeckon && isNewBeckon {
                triggerMikoBeckon(cue: prompt.cue)
            } else if !wasPeeking {
                renderCurrentFrame()
            }
        } else {
            let hadOverlay = stateController.breakOverlay != nil
            if allowBeckon {
                stateController.clearBreakOverlay()
            }
            retreatBreakPeekIfNeeded()
            if hadOverlay && isPanelVisible {
                syncPresentation(resetAnimationIfSame: false)
            }
        }

        if allowBeckon && isNewBeckon && playSoundIfNew {
            playBreakSound()
        }

        let cardPanel = ensureBreakReminderPanel(for: prompt)
        let petFrame: CGRect? = isPanelVisible ? panel?.frame : (isPeekingForBreak ? (panel?.frame ?? breakPeekFrame) : nil)
        let cardOrigin = BreakReminderPlacement.cardOrigin(
            besidePetFrame: petFrame,
            cardSize: cardPanel.preferredSize,
            screens: screens,
            mouseLocation: orcaTracker.mouseLocation()
        )
        cardPanel.present(at: cardOrigin)
        isBreakCardShown = true
    }

    private func triggerMikoBeckon(cue: BreakVisualCue) {
        clearIdleAndOneShotDirectorForBreak()
        stateController.setBreakOverlay(.beckon(cue))
        syncPresentation(resetAnimationIfSame: true)
        petView?.video?.playLandingBounce()
    }

    private func clearIdleAndOneShotDirectorForBreak() {
        stopIdleBehaviorTimer()
        if isPanelVisible {
            let now = monotonicNow()
            idleEngine.noteUserOrAgentActivity(now: now, context: currentIdleScheduleContext(now: now))
        }
        stateController.cancelIdleActivity()
        if stateController.directorStep?.duration == nil {
            director.noteCurrentStepFinished(now: monotonicNow())
            stateController.clearDirectorStep()
        }
    }

    private func ensureBreakReminderPanel(for prompt: BreakPromptState) -> BreakReminderPanel {
        let strings = currentStrings
        let snoozeMinutes = breakReminder.config.clampedSnoozeMinutes
        let appearance = preferences.appAppearance
        if let existing = breakReminderPanel {
            existing.update(prompt: prompt, strings: strings, snoozeMinutes: snoozeMinutes, appearance: appearance)
            return existing
        }
        let onConfirm: () -> Void = { [weak self] in self?.confirmBreakReminder() }
        let onSnooze: () -> Void = { [weak self] in self?.snoozeBreakReminder() }
        let onSkip: () -> Void = { [weak self] in self?.skipBreakReminder() }
        let created = breakPanelFactory?(prompt, strings, snoozeMinutes, appearance, onConfirm, onSnooze, onSkip)
            ?? BreakReminderPanel(
                prompt: prompt,
                strings: strings,
                snoozeMinutes: snoozeMinutes,
                appearance: appearance,
                onConfirm: onConfirm,
                onSnooze: onSnooze,
                onSkip: onSkip
            )
        breakReminderPanel = created
        return created
    }

    private func hideBreakReminderPanel() {
        isBreakCardShown = false
        breakReminderPanel?.orderOut(nil)
    }

    private func repositionBreakCardIfShown() {
        guard isBreakCardShown,
              let cardPanel = breakReminderPanel,
              breakReminder.activePrompt != nil
        else { return }
        let screens = orcaTracker.currentScreens()
        guard !screens.isEmpty else { return }
        let petFrame: CGRect? = isPanelVisible ? panel?.frame : (isPeekingForBreak ? (panel?.frame ?? breakPeekFrame) : nil)
        let cardOrigin = BreakReminderPlacement.cardOrigin(
            besidePetFrame: petFrame,
            cardSize: cardPanel.frame.size,
            screens: screens,
            mouseLocation: orcaTracker.mouseLocation()
        )
        if cardPanel.frame.origin != cardOrigin {
            cardPanel.setFrameOrigin(cardOrigin)
        }
    }

    private func retreatBreakPeekIfNeeded() {
        let wasPeeking = isPeekingForBreak || isPeekingCheerPending
        isPeekingForBreak = false
        isPeekingCheerPending = false
        breakPeekFrame = nil
        if wasPeeking || !isPanelVisible {
            stateController.clearBreakOverlay()
        }
        if !isPanelVisible && (wasPeeking || panel?.isVisible == true || petView?.video?.isPlaybackActive == true || (petView?.video?.slotCount ?? 0) > 0) {
            lastVideoActivity = nil
            preparedReturn = nil
            stopVideoDebounce()
            petView?.video?.unload()
            resetPanelActivities()
            recordedDrinking = false
            panel?.orderOut(nil)
        }
    }

    private func importLegacySpeedConfig() {
        do {
            let imported = try SpeedMonitorConfig.importLegacyTokSpeedJSON(from: legacySpeedConfigURL)
            preferences.speedMonitorConfig = imported
            speedImportFeedback = .imported(
                sourceCount: imported.enabledSources.count,
                remoteCount: imported.remoteHosts.count
            )
            syncSpeedMonitor(configChanged: true)
        } catch {
            switch error {
            case .fileNotFound:
                speedImportFeedback = .fileNotFound
            case .unreadable:
                speedImportFeedback = .unreadable
            case .invalidFormat:
                speedImportFeedback = .invalidFormat
            }
        }
    }

    private func clearGreetingHistory() {
        preferences.clearGreetingHistory()
        presenceHistoryClearedInSession = true
        pendingPresenceGreetingCheck = false
    }

    @objc private func toggleManualVisibility() {
        manuallyHidden.toggle()
        refreshPlacementAndVisibility()
        updateSettingsWindow()
    }

    private func setAgentScope(_ scope: AgentScope) {
        guard preferences.agentScope != scope else { return }
        preferences.agentScope = scope
        _ = agentTracker.setScope(scope, now: monotonicNow())
        syncFailureDecayTimer()
        applyEffectiveBaseState(fromBaselineReset: true)
        orcaPoller.triggerImmediatePoll()
    }

    @objc private func toggleOrcaSyncPaused() {
        preferences.isOrcaSyncPaused.toggle()
        refreshPlacementAndVisibility(triggerImmediatePollIfEligible: !preferences.isOrcaSyncPaused)
        updateSettingsWindow()
    }

    @objc private func resetPosition() {
        noteIdleActivityAnchor()
        stateController.cancelIdleActivity()
        switch preferences.displayMode {
        case .alwaysOnDesktop:
            preferences.desktopOrigin = nil
        case .dockToOrca:
            preferences.orcaDockOffset = .zero
        }
        syncPresentation(resetAnimationIfSame: false)
        refreshPlacementAndVisibility()
    }

    private func setSizePreset(_ preset: PetSizePreset) {
        let oldSide = preferences.sizePreset.points
        let newSide = preset.points
        if preferences.displayMode == .alwaysOnDesktop, let origin = preferences.desktopOrigin {
            // Keep bottom-right edge anchored when resizing in desktop mode.
            let adjusted = CGPoint(x: origin.x + (oldSide - newSide), y: origin.y)
            preferences.desktopOrigin = adjusted
        }
        preferences.sizePreset = preset
        refreshPlacementAndVisibility()
    }

    private func toggleKeyboardSync() {
        preferences.isKeyboardSyncEnabled.toggle()
        inputMonitoringSettingsFallbackHint = false
        if !preferences.isKeyboardSyncEnabled {
            resetTypingState()
            refreshPlacementAndVisibility()
            return
        }
        refreshPlacementAndVisibility()
        if keyboardController.status == .permissionNeeded {
            keyboardController.requestPermissionAndRefresh()
        }
    }

    private func toggleAccessibilityTracking() {
        preferences.isAccessibilityTrackingEnabled.toggle()
        accessibilitySettingsFallbackHint = false
        refreshPlacementAndVisibility()
        if preferences.isAccessibilityTrackingEnabled && accessibilityController.status == .permissionNeeded {
            accessibilityController.requestPermissionAndRefresh()
        }
    }

    private func videoActivity(for state: PetStateController) -> VideoActivityRequest {
        .init(animation: state.currentAnimation, click: state.interaction == .clicking ? videoClick : .clickWave,
              isTypingDriven: state.interaction == nil && state.isTyping && !state.baseState.isSeatedWork)
    }

    private func stopVideoDebounce() {
        videoDebounceTimer?.invalidate(); videoDebounceTimer = nil; videoDeadline = nil
    }

    private func syncVideoDebounce() {
        let now = monotonicNow()
        guard isPanelShown, !stateController.isDragging, let deadline = videoDirector?.nextDeadline(now: now) else {
            stopVideoDebounce()
            return
        }
        guard deadline != videoDeadline else { return }
        stopVideoDebounce()
        videoDeadline = deadline
        let timer = Timer(timeInterval: max(0.001, deadline-now), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.videoDeadline == deadline else { return }
                self.stopVideoDebounce()
                if let command = self.videoDirector?.advance(now: self.monotonicNow()), let root = self.videoRoot {
                    self.petView?.video?.play(command, root: root)
                }
                self.syncVideoDebounce()
            }
        }
        videoDebounceTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func oneShotReturn(after state: PetStateController, advanced: Bool) -> VideoDirectorEngine? {
        let activity = videoActivity(for: state)
        let target = advanced || activity.slot != videoDirector?.command?.reason ? activity : .init(animation: .idle)
        if let preparedReturn, preparedReturn.target == target { return preparedReturn.engine }
        guard var next = videoDirector, next.finished(returningTo: target.slot, preferredClipHint: target.preferredClipHint,
            forceOneShot: target.forceOneShot, isTypingDriven: target.isTypingDriven, now: monotonicNow()) != nil else { return nil }
        preparedReturn = (target, next)
        return next
    }

    private func previewVideoSuccessor() -> VideoPlaybackCommand? {
        if isPeekingCheerPending && stateController.breakOverlay == .celebrate { return nil }
        guard var next = videoDirector else { return nil }
        if next.command?.shouldLoop == true { return next.peekNextLoopCommand(now: monotonicNow()) }
        guard next.isPlayingOneShot else { return next.finished(now: monotonicNow()) }
        var state = stateController, sequence = director
        let finishingStep = state.directorStep != nil
        let advanced = state.handleAnimationFinished()
        if advanced && finishingStep {
            sequence.noteCurrentStepFinished(now: monotonicNow())
            state.setDirectorStep(sequence.currentStep)
        }
        return oneShotReturn(after: state, advanced: advanced)?.command
    }

    func installVideo(_ root: URL, manifest: VideoPackManifest, persist: Bool, source: VideoPackSource = .customExternal, diagnostic: String? = nil) {
        guard let petView else { return }
        stopVideoDebounce()
        hasPetVideo = manifest.slots.relays["petted"]?.isEmpty == false
        let video = VideoPetView(frame: petView.bounds)
        video.hitZones = manifest.hitZones
        video.showsSpeechBubble = preferences.showsSpeechBubble
        video.successor = { [weak self] in self?.previewVideoSuccessor() }
        video.onClipDisplayed = { [weak self] command in
            guard let self else { return }
            let drinking = command.reason == .idleVignette && command.clipPath == manifest.drinkingClip
            if drinking && !recordedDrinking { recordJournal { $0.recordDrinkShared() } }
            recordedDrinking = drinking
        }
        video.onSwayLeanChanged = { [weak self] lean in
            guard let self, shake.noteLean(lean, now: monotonicNow()) else { return }
            noteRoughInterruption(dragging: true, shook: true)
        }
        video.onLoopCompleted = { [weak self, weak video] command in
            guard let self, let video, self.petView?.video === video, self.videoDirector?.command == command else { return }
            if let next = self.videoDirector?.loopCompleted(now: self.monotonicNow()) { video.play(next, root: root) }
            self.syncVideoDebounce()
        }
        video.onFinished = { [weak self, weak video] command in
            guard let self, let video, self.petView?.video === video, self.videoDirector?.command == command else { return }
            if self.videoDirector?.isPlayingOneShot == true {
                // Settle all app arbitration before publishing one successor to the player.
                self.finishingVideoOneShot = true
                let advanced = self.finishPresentation(now: self.monotonicNow(), finishingDirectorStep: self.stateController.directorStep != nil)
                self.finishingVideoOneShot = false
                if !self.isPanelShown {
                    self.stopVideoDebounce()
                    return
                }
                self.lastVideoActivity = self.videoActivity(for: self.stateController)
                self.videoDirector = self.oneShotReturn(after: self.stateController, advanced: advanced)
                self.preparedReturn = nil
                if let next = self.videoDirector?.command { video.play(next, root: root) }
            } else if let next = self.videoDirector?.finished(now: self.monotonicNow()) {
                video.play(next, root: root)
            }
            self.syncVideoDebounce()
        }
        installedPack = .init(root: root, source: source, manifest: manifest, diagnostic: diagnostic)
        packError = nil
        preparedReturn = nil
        videoDirector = VideoDirectorEngine(manifest: manifest, seed: .random(in: 0...UInt64.max), tempo: preferences.videoPlaybackTempo)
        lastVideoActivity = nil
        petView.installVideo(video)
        if persist { preferences.videoPackPath = root.path; launchVideoPack = nil }
        if let installedPack { settingsWindow?.replacePreviewPack(installedPack) }
        updateSettingsWindow()
        refreshPlacementAndVisibility()
        renderCurrentFrame()
    }

    func setVideoPlaybackTempo(_ tempo: VideoPlaybackTempo) {
        preferences.videoPlaybackTempo = tempo
        preparedReturn = nil
        if let updated = videoDirector?.setTempo(tempo) { petView?.video?.updateActiveCommand(updated) }
    }

    @objc private func chooseVideoPack() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        if panel.runModal() == .OK, let url = panel.url { loadVideo(url) }
    }
    @objc private func chooseVideoFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie]
        if panel.runModal() == .OK, let url = panel.url { importVideo(url) }
    }
    func resolveVideo(afterSelectionError selectionError: String? = nil) {
        let request = UUID()
        videoRequest = request
        importsAwaitingResolution = []
        let cli = launchVideoPack
        let saved = preferences.videoPackPath.map { URL(fileURLWithPath: $0) }
        Task {
            do {
                let pack = try await resolver.resolve(cli: cli, saved: saved) { [self] url, source in
                    guard await videoRequest == request else { throw CancellationError() }
                    if source == .cliOverride || source == .customExternal { _ = try await VideoPackLibrary.verify(url) }
                    return try VideoPackManifest.load(in: url)
                }
                guard request == videoRequest else { return }
                let diagnostics = [selectionError, pack.diagnostic].compactMap { $0 }
                installVideo(pack.root, manifest: pack.manifest, persist: false, source: pack.source,
                             diagnostic: diagnostics.isEmpty ? nil : diagnostics.joined(separator: "\n"))
            } catch {
                guard request == videoRequest else { return }
                packError = [selectionError, error.localizedDescription].compactMap { $0 }.joined(separator: "\n")
                installedPack = nil
                videoDirector = nil
                petView?.installVideo(nil)
                settingsWindow?.replacePreviewPack(nil)
                refreshPlacementAndVisibility()
                updateSettingsWindow()
            }
            let waiting = importsAwaitingResolution ?? []
            importsAwaitingResolution = nil
            for file in waiting { importVideo(file) }
        }
    }

    func importVideo(_ url: URL) {
        if importsAwaitingResolution != nil { importsAwaitingResolution?.append(url); return }
        let pack = installedPack
        let readOnly = pack.map { resolver.isReadOnly($0.root) } ?? false
        let root = readOnly ? userPackDirectory : pack?.root ?? userPackDirectory
        loadVideo(root, adding: url, baseline: readOnly ? pack?.root : nil,
                  temporary: pack?.source == .cliOverride)
    }

    private func loadVideo(_ root: URL, adding file: URL? = nil, baseline: URL? = nil, temporary: Bool = false) {
        let target = file.map { _ in VideoPackResolver.resolvedDirectory(root).path }
        if let target, !importingTargets.insert(target).inserted {
            packError = currentStrings[.importInProgress] + "\n" + target
            updateSettingsWindow()
            return
        }
        let request = UUID()
        videoRequest = request
        importsAwaitingResolution = nil
        Task {
            defer { if let target { importingTargets.remove(target) } }
            do {
                if let file { try await VideoPackLibrary.importClip(file, to: root, baseline: baseline, protectedBy: resolver) }
                else { _ = try await VideoPackLibrary.verify(root) }
                guard request == videoRequest else { return }
                let manifest = try VideoPackManifest.load(in: root)
                if temporary { launchVideoPack = root }
                installVideo(root, manifest: manifest, persist: !temporary,
                             source: temporary ? .cliOverride : .customExternal)
            } catch {
                guard request == videoRequest else { return }
                let diagnostic = file == nil ? "\(root.path) — \(error.localizedDescription)" : error.localizedDescription
                packError = diagnostic
                updateSettingsWindow()
                if file == nil && installedPack == nil { resolveVideo(afterSelectionError: diagnostic) }
                if let window = settingsWindow?.window, window.isVisible { NSAlert(error: error).beginSheetModal(for: window, completionHandler: nil) }
            }
        }
    }

    @objc private func quitApp() {
        NSApplication.shared.terminate(nil)
    }
}

@main
@MainActor
struct MikoPetApp {
    static func main() {
        let args = CommandLine.arguments
        if let command = args.dropFirst().first, VideoCommands.offline.contains(command) {
            Task {
                do { try await VideoCommands.run(Array(args.dropFirst())); exit(0) }
                catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n" + VideoCommands.usage + "\n").utf8)); exit(1) }
            }
            dispatchMain()
        }
        guard args.count == 1 || (args.count == 3 && args[1] == "--video-pack" && !args[2].isEmpty && !args[2].hasPrefix("-")) else {
            FileHandle.standardError.write(Data((VideoCommands.usage + "\n").utf8))
            exit(1)
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        if args.count == 3 { delegate.launchVideoPack = URL(fileURLWithPath: args[2], isDirectory: true) }
        app.delegate = delegate

        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        termination.setEventHandler { NSApplication.shared.terminate(nil) }
        termination.resume()
        withExtendedLifetime((delegate, termination)) {
            app.run()
        }
    }
}
