import AppKit
import CoreGraphics
import Foundation
import MikoPetCore
import MikoMotion

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem?
    private let preferences: PetPreferences
    private let orcaTracker = OrcaWindowTracker()
    private let orcaPoller = OrcaStatePoller()
    private lazy var keyboardController = KeyboardSyncController(
        driver: CGEventTapKeyboardDriver(),
        currentFrontmostPID: { [weak self] in
            self?.orcaTracker.currentFrontmostApplicationPID()
        }
    )
    private let accessibilityController = AccessibilityTrackingController(
        driver: AXOrcaWindowDriver()
    )

    private var spriteSheet: SpriteSheet?
    private var animator: SpriteAnimator?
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
    private var observedProcess = OrcaProcessStatus.notRunning
    private var wasLockedOrAsleep = false
    private var pendingPresenceGreetingCheck = true
    private var presenceHistoryClearedInSession = false
    private var typingEngine = TypingRhythmEngine()
    private var agentTracker = OrcaAgentStateTracker(scope: .allWorkspaces)
    private var syncStatus: OrcaSyncStatus = .orcaOffline
    private var previewStateOverride: PetStateName?
    private var previewFailureID: SpriteAnimator.FailurePlaybackID?
    private var lastAppliedFailureAlertID: UInt64?
    private var assetErrorDescription: String?

    private var panel: PetPanel?
    private var petView: PetContentView?
    private var frameClock = FrameClock()
    private(set) var frameTimer: Timer?
    private var idleBehaviorTimer: Timer?
    private var strollTimer: Timer?
    private var lastStrollTickTime: TimeInterval?
    private var activeEdgePeek: (side: ScreenEdgeSide, flush: CGPoint, restore: CGPoint)?
    private var walk: MikoWalk?
    private var sway = MikoSway()
    private var dragGrip = CGPoint.zero
    private var pickupOffset = CGPoint.zero
    private var dragPointerOrigin = CGPoint.zero
    private var dragPaintOffset = CGPoint.zero
    private var lastDragX = 0.0
    private var lastSwayTick: TimeInterval?
    private var typingTimer: Timer?
    private var typingTimerGeneration: UInt64 = 0
    private var failureDecayTimer: Timer?

    private var manuallyHidden = false
    private var isPanelVisible = false
    private var wasOrcaFrontmost = false
    private var lastTrackedOrcaPID: Int32?
    private var lastOrcaWindowFrame: CGRect?
    private var lastOrcaWindowID: UInt32?
    private var dragStartOrcaWindowID: UInt32?
    private var isRefreshingPlacement = false
    private var inputMonitoringSettingsFallbackHint = false
    private var accessibilitySettingsFallbackHint = false

    init(preferences: PetPreferences = PetPreferences(),
         idleEngine: IdleCompanionEngine = IdleCompanionEngine(seed: UInt64.random(in: 1...UInt64.max)),
         monotonicNow: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.idleEngine = idleEngine
        self.monotonicNow = monotonicNow
        self.preferences = preferences
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        agentTracker = OrcaAgentStateTracker(scope: preferences.agentScope)
        NotificationCenter.default.addObserver(self, selector: #selector(recordVisibleJournalDay),
                                               name: .NSCalendarDayChanged, object: nil)
        setupStatusBar()

        do {
            let assets = try AssetResolver.loadAssets()
            let sheet = try SpriteSheet(assets: assets)
            sheet.prewarm(states: preferences.isKeyboardSyncEnabled
                ? [.running, .petted, .waving]
                : [.petted, .waving, .dragged])
            observedProcess = orcaTracker.currentOrcaProcessStatus()
            director.observeOrcaProcess(isRunning: observedProcess.isRunning, establishesBaseline: true)
            setupPetPanel(sheet: sheet)
            setupEnhancements()
            setupOrcaPolling()
            setupDeviceMonitors()
            setupOrcaTracking()
            refreshPlacementAndVisibility()
            renderCurrentFrame()
        } catch {
            assetErrorDescription = error.localizedDescription
            fputs("MikoPet asset load failed: \(error.localizedDescription)\n", stderr)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        recordVisiblePresenceIfNeeded()
        isPanelVisible = false
        resetGrumpiness()
        resetDirector()
        resetTypingState(syncUI: false)
        audioMonitor.stop()
        powerMonitor.stop()
        stopFrameTimer()
        stopIdleBehaviorTimer()
        stopStrollTimer(persistOrigin: false)
        stopFailureDecayTimer()
        keyboardController.stop()
        accessibilityController.stop()
        orcaPoller.onEvent = nil
        orcaPoller.stop()
        orcaTracker.stopObserving()
    }

    // MARK: - Setup

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            if let symbol = NSImage(
                systemSymbolName: "pawprint.fill",
                accessibilityDescription: "MikoPet"
            ) {
                symbol.isTemplate = true
                button.image = symbol
            } else {
                button.title = "Miko"
            }
            button.toolTip = "MikoPet"
        }

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func setupPetPanel(sheet: SpriteSheet, panel: PetPanel? = nil) {
        spriteSheet = sheet
        animator = SpriteAnimator(manifest: sheet.manifest, initialState: stateController.baseState,
                                  blinkSeed: UInt64.random(in: 1...UInt64.max))
        let side = preferences.sizePreset.points
        let initialRect = NSRect(x: 0, y: 0, width: side, height: side)
        let panel = panel ?? PetPanel(contentRect: initialRect)
        let view = PetContentView(frame: NSRect(origin: .zero, size: initialRect.size))
        view.autoresizingMask = [.width, .height]
        view.manifest = sheet.manifest
        view.setBadgeImages(sheet.badgeImages)
        view.setRenderingMode(sheet.manifest.effectiveRenderingMode)

        view.onSingleClick = { [weak self] in
            self?.handleSingleClick()
        }
        view.onDoubleClick = { [weak self] in
            self?.handleDoubleClick()
        }
        view.onPanelPointerEntered = { [weak self] in
            guard let self, self.canRunIdleCompanion, self.stateController.idleActivity == .sneakSnack else { return }
            let now = self.monotonicNow()
            let context = self.currentIdleScheduleContext(now: now, process: self.observedProcess)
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
        view.onDragMoved = { [weak self] proposedOrigin, deltaX, cursorX in
            self?.handleDragMoved(proposedOrigin: proposedOrigin, deltaX: deltaX, cursorX: cursorX)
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

    private func setupEnhancements() {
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

    private func setupOrcaPolling() {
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
        let liveState: PetStateName = switch agentTracker.currentState {
        case .running where agentTracker.isHighConcurrencyActive: .workIntense
        case .failed where agentTracker.isRepeatedFailureAlertActive: .rainShelter
        default: agentTracker.currentState
        }
        let targetState = previewStateOverride ?? liveState
        if targetState != .idle { cancelPouting() }
        let currentAlertID = (previewStateOverride == nil && targetState.isFailureAlert)
            ? agentTracker.activeFailureAlert?.id
            : nil
        let isNewFailureAlert = currentAlertID != nil && currentAlertID != lastAppliedFailureAlertID
        lastAppliedFailureAlertID = currentAlertID

        let oldBase = stateController.baseState
        let baseChanged = oldBase != targetState
        let now = monotonicNow()
        if baseChanged { stateController.setBaseState(targetState) }
        let isLive = previewStateOverride == nil
        director.noteBaseStateTransition(from: oldBase, to: targetState,
            hasActiveWorking: isLive && agentTracker.activeWorkingWorktreeCount > 0,
            highConcurrencyActive: isLive && agentTracker.isHighConcurrencyActive,
            isSnapshotTruncated: isLive && agentTracker.isLastSnapshotTruncated,
            fromBaselineReset: fromBaselineReset || !isLive, displayMode: preferences.displayMode,
            now: now, canStartIdleSequence: canRunIdleCompanion)
        if baseChanged {
            idleEngine.noteUserOrAgentActivity(now: now, context: currentIdleScheduleContext(now: now, process: observedProcess))
            stateController.cancelIdleActivity()
        }
        for event in agentTracker.consumeNarrativeEvents() {
            if isLive {
                switch event {
                case .reviewWitnessed: preferences.recordJournal { $0.recordCompletionWitnessed() }
                case .comebackReview: preferences.recordJournal { $0.recordComebackWitnessed() }
                default: break
                }
            }
            director.handleOrcaEvent(event, baseState: targetState, displayMode: preferences.displayMode,
                                     canStartSequence: canPresentDirector, now: now)
        }
        if baseChanged || isNewFailureAlert || forceSyncPresentation || director.currentStep != stateController.directorStep {
            syncPresentation(resetAnimationIfSame: isNewFailureAlert && stateController.interaction == nil && !stateController.isTyping)
        }
        syncIdleCompanion()
    }

    private func syncFailureDecayTimer() {
        stopFailureDecayTimer()
        guard previewStateOverride == nil,
              let alert = agentTracker.activeFailureAlert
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
        guard previewStateOverride == nil, agentTracker.currentState == .failed else {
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
            isPreviewOverrideActive: previewStateOverride != nil,
            isScreenLocked: orcaTracker.isScreenLocked,
            isSystemAsleep: orcaTracker.isSystemAsleep,
            isOrcaRunning: process.isRunning,
            isOrcaFrontmost: process.isFrontmost,
            isOrcaHidden: process.isHidden,
            isPanelVisible: isPanelVisible,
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

    private func syncKeyboardController(process: OrcaProcessStatus) {
        let context = KeyboardSyncContext(
            isEnabled: preferences.isKeyboardSyncEnabled,
            isManuallyHidden: manuallyHidden,
            isPanelVisible: isPanelVisible,
            isPreviewOverrideActive: previewStateOverride != nil,
            isScreenLocked: orcaTracker.isScreenLocked,
            isSystemAsleep: orcaTracker.isSystemAsleep,
            isOrcaFrontmost: process.isRunning && process.isFrontmost && !process.isHidden,
            orcaPID: process.pid
        )
        keyboardController.update(context: context)
    }

    private func handleKeyboardTap() {
        guard isPanelVisible,
              previewStateOverride == nil,
              !manuallyHidden,
              !orcaTracker.isScreenLocked,
              !orcaTracker.isSystemAsleep
        else {
            return
        }
        let now = monotonicNow()
        stopStrollTimer(persistOrigin: true)
        idleEngine.noteUserOrAgentActivity(now: now, context: currentIdleScheduleContext(now: now, process: observedProcess))
        stopIdleBehaviorTimer()
        if typingEngine.isActive, typingEngine.advance(now: now) == nil { director.noteTypingCancelled() }
        cancelPouting()
        let frame = typingEngine.registerTap(now: now)
        director.noteTypingTap(now: now, isBurst: frame == 5)
        stopDirectorTimer()
        stateController.setTypingFrame(frame)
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
        let nextFrame = typingEngine.advance(now: now)
        stateController.setTypingFrame(nextFrame)
        if nextFrame != nil {
            scheduleTypingTimerIfNeeded(now: now)
        } else {
            finishNaturalTyping(now: now)
        }
        syncPresentation(resetAnimationIfSame: false)
        if nextFrame == nil { syncIdleCompanion() }
    }

    private func advanceTypingStateIfNeeded() {
        guard typingEngine.isActive else { return }
        let now = monotonicNow()
        let nextFrame = typingEngine.advance(now: now)
        stateController.setTypingFrame(nextFrame)
        if nextFrame == nil {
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
        }
    }

    // MARK: - Animation & State Sync

    private var currentFailurePlaybackID: SpriteAnimator.FailurePlaybackID? {
        previewStateOverride == nil
            ? agentTracker.activeFailureAlert.map { .live($0.id) }
            : previewFailureID
    }

    private func syncPresentation(resetAnimationIfSame: Bool) {
        guard var animator else { return }
        let changedStep = director.currentStep != stateController.directorStep
        if changedStep { stateController.setDirectorStep(director.currentStep) }
        let restart = resetAnimationIfSame || (changedStep && stateController.directorStep != nil)
        let previousState = animator.state
        let changed = stateController.applyPresentation(to: &animator, resetIfSame: restart,
            failureAlertID: currentFailurePlaybackID, allowStandingNotice: canPresentDirector,
            allowLandingStumble: previewStateOverride == nil)
        grumpiness.noteSleeping(stateController.isSleeping, now: monotonicNow())
        self.animator = animator
        if canPresentLiveActivity, previousState != .drinking, animator.state == .drinking {
            preferences.recordJournal { $0.recordDrinkShared() }
        }

        if changed { stopFrameTimer() }
        renderCurrentFrame()
        scheduleNextFrameIfNeeded()
    }

    private func walkPaintOffset(_ motion: MikoWalk, cycle: Int) -> CGFloat {
        let windowX = panel.map { Double($0.frame.minX) } ?? motion.x
        return CGFloat(motion.x - windowX + miko_walk_paint_offset(motion, Int32(cycle)))
    }

    private func renderCurrentFrame() {
        guard isPanelVisible, let animator, let spriteSheet, let petView else { return }
        if activeEdgePeek != nil && !animator.isDisplayingEdgePeek { restoreEdgeOrigin() }
        let presentation = stateController.presentation
        var index = animator.displayedFrameIndex
        var offset = CGPoint.zero
        if stateController.isDragging, let neutral = animator.currentAnimation.dragNeutralFrame,
           let grids = animator.currentAnimation.dragGripOffsets {
            index = Int(miko_sway_frame(sway, Int32(neutral), Int32(grids.count)))
            dragPaintOffset = animator.currentAnimation.gripCompensation(at: dragGrip, frame: index, size: petView.bounds.size)
            dragPaintOffset.x += pickupOffset.x * petView.bounds.width
            dragPaintOffset.y += pickupOffset.y * petView.bounds.height
            placeDraggedPanel()
        } else if let walk, stateController.idleActivity?.isHorizontalMove == true,
                  let cycle = animator.currentAnimation.strollTurnStartFrame {
            index = Int(walk.frame)
            offset.x = walkPaintOffset(walk, cycle: cycle)
        }
        let frameImage = spriteSheet.frame(for: animator.displayedState, index: index)
        petView.update(frameImage: frameImage, state: animator.displayedState, badge: presentation.badge, spriteOffset: offset)
        if stateController.isPouting { petView.refreshHeadHover() }
    }

    private func scheduleNextFrameIfNeeded() {
        guard frameTimer == nil else { return }
        guard isPanelVisible, !orcaTracker.isScreenLocked, !orcaTracker.isSystemAsleep,
              let animator else { return }
        let durationMs: Int
        if stateController.isDragging, animator.currentAnimation.dragNeutralFrame != nil {
            guard lastSwayTick != nil else { return }
            durationMs = 17
        } else {
            if stateController.idleActivity?.isHorizontalMove == true, animator.currentAnimation.strollTurnStartFrame != nil {
                return // The window and its planted foot share the stroll tick.
            }
            guard let duration = animator.currentFrameDurationMs else { return }
            durationMs = duration
        }

        let timing = frameClock.schedule(now: monotonicNow(), frameDurationMs: durationMs)
        let timer = Timer(timeInterval: timing.interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.advanceAnimationTick()
            }
        }
        timer.tolerance = timing.tolerance
        RunLoop.main.add(timer, forMode: .common)
        frameTimer = timer
    }

    private func stopFrameTimer() {
        frameClock.reset()
        frameTimer?.invalidate()
        frameTimer = nil
    }

    private func advanceAnimationTick() {
        frameTimer = nil
        guard isPanelVisible,
              var animator
        else {
            return
        }

        if stateController.isDragging, animator.currentAnimation.dragNeutralFrame != nil,
           let previous = lastSwayTick, let panel,
           case let .dragging(direction) = stateController.interaction {
            let now = monotonicNow()
            let x = Double(dragPointerOrigin.x)
            miko_sway_step(&sway, x - lastDragX, direction == .right ? 1 : -1,
                           min(0.1, max(0.001, now - previous)), Double(panel.frame.width))
            if shake.noteLean(sway.lean, now: now) { noteRoughInterruption(dragging: true, shook: true) }
            lastDragX = x
            lastSwayTick = sway.lean == 0 && sway.velocity == 0 ? nil : now
            renderCurrentFrame()
            if lastSwayTick == nil { frameClock.reset() }
            scheduleNextFrameIfNeeded()
            return
        }

        let wasShowingNotice = animator.isShowingNotice
        let result = animator.advanceFrame()
        self.animator = animator

        let now = monotonicNow()
        let finishingDirectorStep = stateController.directorStep != nil
        switch result {
        case .frameChanged:
            if wasShowingNotice, !animator.isShowingNotice, stateController.idleActivity?.isHorizontalMove == true {
                startStrollTimerIfNeeded()
            }
            if stateController.handleFrameAdvanced(
                reachedLandingHold: animator.manifest.isLandingHoldFrame(
                    state: animator.displayedState, frameIndex: animator.frameIndex, durationMs: animator.currentFrameDurationMs
                )
            ) {
                if finishingDirectorStep { director.noteCurrentStepFinished(now: now) }
                advanceTypingStateIfNeeded()
                activatePendingPouting()
                syncPresentation(resetAnimationIfSame: false)
                syncIdleCompanion()
                return
            }
            renderCurrentFrame()
            scheduleNextFrameIfNeeded()

        case .finished:
            stopFrameTimer()
            let finishedStartled = stateController.interaction == .wakingStartled
            let finishedOneShotIdle = (stateController.interaction == nil && stateController.idleActivity?.isOneShot == true)
            if stateController.handleAnimationFinished() {
                if finishingDirectorStep { director.noteCurrentStepFinished(now: now) }
                if finishedOneShotIdle {
                    idleEngine.noteOneShotActivityFinished(now: now, context: currentIdleScheduleContext(now: now, process: observedProcess))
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
            } else {
                renderCurrentFrame()
            }

        case .unchanged:
            break
        }
    }

    // MARK: - Autonomous Idle Companion

    private var canRunIdleCompanion: Bool { canPresentDirector && stateController.baseState == .idle }

    private var canPresentDirector: Bool {
        canPresentLiveActivity && stateController.interaction == nil && !stateController.isTyping && !stateController.isPouting
    }

    private func currentIdleScheduleContext(now: TimeInterval, process: OrcaProcessStatus) -> IdleScheduleContext {
        return .current(isLowPower: powerTracker.current.isLowBattery,
                        isSustainedAudioActive: audioTracker.isSustainedActive(now: now),
                        isOrcaFrontmost: process.isRunning && process.isFrontmost && !process.isHidden)
    }

    private func noteIdleActivityAnchor() {
        let now = monotonicNow()
        idleEngine.noteUserOrAgentActivity(now: now, context: currentIdleScheduleContext(now: now, process: observedProcess))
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
        let context = currentIdleScheduleContext(now: now, process: observedProcess)
        syncDirector(now: now, context: context)
        if director.hasActiveOrPendingSequence {
            stopIdleBehaviorTimer()
            stopStrollTimer(persistOrigin: true)
            return
        }
        guard canRunIdleCompanion else {
            stopIdleBehaviorTimer()
            stopStrollTimer(persistOrigin: stateController.isDragging == false && preferences.displayMode == .alwaysOnDesktop)
            if !isPanelVisible || previewStateOverride != nil || orcaTracker.isScreenLocked || orcaTracker.isSystemAsleep {
                idleEngine.reset()
                stateController.cancelIdleActivity()
            }
            return
        }

        let wasMoving = stateController.idleActivity?.isHorizontalMove == true
        let needsStrollCancel = wasMoving && (preferences.displayMode == .dockToOrca || context.isOrcaFrontmost)
        if advanceNow || needsStrollCancel || idleEngine.nextDeadline(now: now, context: context) == nil && stateController.idleActivity == nil {
            let nextActivity = idleEngine.advance(now: now, displayMode: preferences.displayMode, context: context)
            if stateController.idleActivity != nextActivity {
                if wasMoving && nextActivity?.isHorizontalMove != true {
                    stopStrollTimer(persistOrigin: true)
                }
                stateController.setIdleActivity(nextActivity)
                syncPresentation(resetAnimationIfSame: nextActivity?.isOneShot == true)
            }
        }

        if preferences.displayMode == .alwaysOnDesktop, stateController.idleActivity?.isHorizontalMove == true {
            startStrollTimerIfNeeded()
        } else {
            stopStrollTimer(persistOrigin: false)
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

    private func startStrollTimerIfNeeded() {
        guard strollTimer == nil, animator?.isShowingNotice != true else { return }
        lastStrollTickTime = monotonicNow()
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleStrollTick()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        strollTimer = timer
        handleStrollTick()
    }

    private func stopStrollTimer(persistOrigin: Bool) {
        let wasRunning = strollTimer != nil
        strollTimer?.invalidate()
        strollTimer = nil
        lastStrollTickTime = nil
        walk = nil
        if persistOrigin && wasRunning && preferences.displayMode == .alwaysOnDesktop, let panel {
            preferences.desktopOrigin = panel.frame.origin
        }
    }

    private func handleStrollTick() {
        guard canRunIdleCompanion,
              preferences.displayMode == .alwaysOnDesktop,
              let panel,
              let activity = stateController.idleActivity, let direction = activity.strollDirection
        else {
            stopStrollTimer(persistOrigin: false)
            return
        }

        let now = monotonicNow()
        let dt = min(0.1, max(0.0, now - (lastStrollTickTime ?? now)))
        lastStrollTickTime = now
        if petView?.isTrackingLeftMouse == true { return }

        let screens = orcaTracker.currentScreens()
        let currentFrame = panel.frame
        let center = CGPoint(x: currentFrame.midX, y: currentFrame.midY)
        let screenVisible = screens.first(where: { $0.frame.contains(center) })?.visibleFrame
            ?? screens.first?.visibleFrame
        guard let screenVisible else { return }

        let speed = activity.animation.isTiptoe ? idleEngine.tiptoeSpeedPointsPerSecond : idleEngine.strollSpeedPointsPerSecond
        if let animation = animator?.currentAnimation, let cycle = animation.strollTurnStartFrame {
            let bounds = IdleCompanionEngine.strollBounds(width: currentFrame.width, screen: screenVisible)
            let left = Double(bounds.lowerBound), right = Double(bounds.upperBound)
            let sign: Int32 = direction == .right ? 1 : -1
            var motion = walk ?? miko_walk_begin(Double(currentFrame.minX), left, right, sign,
                                                  Double(currentFrame.width), Int32(cycle))
            miko_walk_step(&motion, dt, speed, left, right,
                           Double(currentFrame.width), Int32(cycle), Int32(animation.frames - cycle),
                           Double(animation.frameDurationsMs[cycle]) / 1000)
            panel.setFrameOrigin(CGPoint(x: motion.x, y: currentFrame.minY))
            if motion.direction != sign {
                let next: PetIdleActivity.StrollDirection = motion.direction > 0 ? .right : .left
                let nextActivity = idleEngine.handleHorizontalEdgeReached(nextDirection: next, now: now, displayMode: preferences.displayMode)
                if let nextState = nextActivity?.animation, nextActivity?.isHorizontalMove == true,
                   let nextAnim = animator?.manifest.state(for: nextState),
                   let nextCycle = nextAnim.strollTurnStartFrame {
                    let turnFrames = nextAnim.frames - nextCycle
                    let turnSeconds = Double(nextAnim.frameDurationsMs[nextCycle]) / 1000
                    let pivot = Int(motion.turnTime / turnSeconds)
                    motion.frame = Int32(nextCycle + min(max(0, pivot), turnFrames - 1))
                    walk = motion
                } else {
                    walk = nil
                }
                finishWalkEdge(nextActivity)
            } else {
                walk = motion
                renderCurrentFrame()
            }
            return
        }

        let stepped = IdleCompanionEngine.stepStrollOrigin(
            currentOrigin: currentFrame.origin,
            size: currentFrame.size,
            direction: direction,
            deltaSeconds: dt,
            speedPointsPerSecond: speed,
            screenVisibleFrame: screenVisible
        )
        if stepped.origin != currentFrame.origin {
            panel.setFrameOrigin(stepped.origin)
        }
        if stepped.direction != direction {
            finishWalkEdge(idleEngine.handleHorizontalEdgeReached(nextDirection: stepped.direction, now: now, displayMode: preferences.displayMode))
        }
    }

    private func finishWalkEdge(_ activity: PetIdleActivity?) {
        if activity?.isHorizontalMove != true { stopStrollTimer(persistOrigin: true) }
        stateController.setIdleActivity(activity)
        syncPresentation(resetAnimationIfSame: false)
        syncIdleCompanion()
    }

    // MARK: - Mouse Interactions

    private func interruptCompanionForMouse(persistStrollOrigin: Bool = true) {
        stopStrollTimer(persistOrigin: persistStrollOrigin)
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
        if canPresentLiveActivity { preferences.recordJournal { $0.recordHeadPat() } }
        interruptCompanionForMouse()
        syncPresentation(resetAnimationIfSame: true)
    }

    private func handleHoverExit() {
        if stateController.isPouting {
            grumpiness.noteHeadHoverExited()
            syncPoutingTimer()
        }
        if stateController.handleHoverExit() {
            advanceTypingStateIfNeeded()
            activatePendingPouting()
            syncPresentation(resetAnimationIfSame: false)
            syncIdleCompanion()
        }
    }

    private func handleDragBegan(deltaX: Double, grip: CGPoint, cursorX: Double) {
        activeEdgePeek = nil
        grumpiness.beginDrag()
        stateController.setPouting(false)
        syncPoutingTimer()
        shake.beginDrag(cursorX: cursorX - deltaX, now: monotonicNow())
        noteRoughInterruption(dragging: true)
        sway = MikoSway()
        pickupOffset = .zero
        dragGrip = grip
        if let animator, let drag = animator.manifest.state(for: .dragged),
           let maps = drag.dragPickupOffsets?[animator.manifest.resolvedStateName(for: animator.displayedState).rawValue] {
            let index = maps.count == 1 ? 0 : (walk.map { Int($0.frame) } ?? animator.displayedFrameIndex)
            if maps.indices.contains(index) {
                // The walk layer may sit a fraction of a point off the panel's pixel origin.
                let paintX: CGFloat
                if let walk, let cycle = animator.currentAnimation.strollTurnStartFrame, let panel {
                    paintX = walkPaintOffset(walk, cycle: cycle) / panel.frame.width
                } else {
                    paintX = 0
                }
                let source = CGPoint(x: grip.x - paintX, y: grip.y)
                pickupOffset = AnimationState.gripCompensation(in: maps[index], at: source, size: CGSize(width: 1, height: 1))
                pickupOffset.x += paintX
                dragGrip = CGPoint(x: grip.x - pickupOffset.x, y: grip.y + pickupOffset.y)
            }
        }
        dragPaintOffset = .zero
        dragPointerOrigin = panel?.frame.origin ?? .zero
        lastDragX = Double(dragPointerOrigin.x)
        lastSwayTick = monotonicNow()
        interruptCompanionForMouse(persistStrollOrigin: false)
        dragStartOrcaWindowID = lastOrcaWindowID
        stateController.beginDrag(deltaX: deltaX)
        syncPresentation(resetAnimationIfSame: false)
    }

    private func clampOriginForCurrentMode(
        _ proposedOrigin: CGPoint,
        size: CGSize,
        screens: [ScreenMetrics],
        orcaFrame: CGRect?
    ) -> CGPoint {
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
        // Move the transparent window itself. A large compensation when a tail tip
        // is held must not clip the rest of the character at the window border.
        let target = CGPoint(x: dragPointerOrigin.x + dragPaintOffset.x,
                             y: dragPointerOrigin.y + dragPaintOffset.y)
        let origin = clampOriginForCurrentMode(target, size: panel.frame.size,
                                               screens: orcaTracker.currentScreens(), orcaFrame: lastOrcaWindowFrame)
        if panel.frame.origin != origin { panel.setFrameOrigin(origin) }
    }

    private func handleDragMoved(proposedOrigin: CGPoint, deltaX: Double, cursorX: Double) {
        if shake.noteCursor(x: cursorX, now: monotonicNow()) { noteRoughInterruption(dragging: true, shook: true) }
        dragPointerOrigin = proposedOrigin
        stateController.updateDrag(deltaX: deltaX)
        placeDraggedPanel()
        if lastSwayTick == nil && Double(proposedOrigin.x) != lastDragX {
            lastSwayTick = monotonicNow()
            scheduleNextFrameIfNeeded()
        }
    }

    typealias DockResolution = (process: OrcaProcessStatus, screens: [ScreenMetrics], resolution: OrcaWindowResolution)

    func handleDragEnded(finalOrigin: CGPoint, precomputedDockResolution: DockResolution? = nil) {
        if shake.noteLean(0, now: monotonicNow()) { noteRoughInterruption(dragging: true, shook: true) }
        shake.endDrag()
        lastSwayTick = nil
        guard let panel else { return }
        let screens = precomputedDockResolution?.screens ?? orcaTracker.currentScreens()
        let startedWindowID = dragStartOrcaWindowID
        dragStartOrcaWindowID = nil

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

            let eligible = canPresentLiveActivity && stateController.baseState == .idle && !stateController.isTyping &&
                !grumpiness.pendingPouting && !stateController.isPouting
            let decision: EdgePeekDecision = eligible
                ? WindowPlacement.evaluateEdgePeek(clampedOrigin: clampedOrigin, size: panel.frame.size, screens: screens) : .none
            finishDragPresentation(edgeDecision: decision)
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
                finishDragPresentation(allowLanding: false)
                refreshPlacementAndVisibility(
                    precomputedDockResolution: (process: process, screens: screens, resolution: resolution)
                )
            }
        }
    }

    private func finishDragPresentation(allowLanding: Bool = true, edgeDecision: EdgePeekDecision = .none) {
        let playLanding = allowLanding && previewStateOverride == nil && spriteSheet?.manifest.hasDeclaredState(.landing) == true
        stateController.endDrag(playLanding: playLanding && edgeDecision == .none)
        advanceTypingStateIfNeeded()
        if edgeDecision != .none && canRunIdleCompanion {
            let now = monotonicNow()
            switch edgeDecision {
            case let .peek(side, flush, restore):
                if spriteSheet?.manifest.hasDeclaredState(side == .left ? .edgePeekLeft : .edgePeekRight) == true {
                    activeEdgePeek = (side, flush, restore)
                    panel?.setFrameOrigin(flush)
                }
                idleEngine.startEdgePeek(side: side, now: now)
            case .degradedSitting: idleEngine.startDegradedEdgeSitting(now: now)
            case .none: break
            }
            stateController.setIdleActivity(idleEngine.currentActivity)
        }
        activatePendingPouting()
        syncPresentation(resetAnimationIfSame: false)
    }

    private func restoreEdgeOrigin(screens: [ScreenMetrics]? = nil) {
        guard let edge = activeEdgePeek, let panel else { return }
        activeEdgePeek = nil
        panel.setFrameOrigin(WindowPlacement.clampOrigin(edge.restore, size: panel.frame.size,
                                                         across: screens ?? orcaTracker.currentScreens()))
    }

    private func cancelEdgePeek(screens: [ScreenMetrics]? = nil) {
        guard activeEdgePeek != nil else { return }
        restoreEdgeOrigin(screens: screens)
        noteIdleActivityAnchor()
        stateController.cancelIdleActivity()
        animator?.cancelEdgePeek()
        syncPresentation(resetAnimationIfSame: false)
    }

    private var canPresentLiveActivity: Bool {
        isPanelVisible && !manuallyHidden && !orcaTracker.isScreenLocked && !orcaTracker.isSystemAsleep && previewStateOverride == nil
    }

    private func noteRoughInterruption(dragging: Bool, shook: Bool = false) {
        grumpiness.noteInterruption(preFirstSip: animator?.isInPreFirstSipDrinking == true, shook: shook,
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
                    if outcome == .soothed, self.stateController.handleHoverEnter(now: now), self.canPresentLiveActivity {
                        self.preferences.recordJournal { $0.recordHeadPat() }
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
        spaceChanged: Bool = false,
        precomputedDockResolution: DockResolution? = nil
    ) {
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
        observedProcess = process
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
        accessibilityController.update(context: axContext)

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
            syncKeyboardController(process: process)
            syncOrcaPoller(
                process: process,
                triggerImmediate: !fromAccessibilityInvalidation && triggerImmediatePollIfEligible
            )
            return
        }

        let petSize = CGSize(width: preferences.sizePreset.points, height: preferences.sizePreset.points)
        let decision = WindowPlacement.resolve(
            mode: mode,
            manuallyHidden: manuallyHidden,
            petSize: petSize,
            savedDesktopOrigin: strollTimer == nil ? preferences.desktopOrigin : panel.frame.origin,
            orcaDockOffset: preferences.orcaDockOffset,
            screens: screens,
            orca: snapshot,
            screensHaveSeparateSpaces: orcaTracker.screensHaveSeparateSpaces
        )

        var placedFrame = decision.frame
        if let edge = activeEdgePeek {
            if mode == .alwaysOnDesktop, canPresentLiveActivity, !lockedOrAsleep, petSize == panel.frame.size,
               animator?.isDisplayingEdgePeek == true,
               WindowPlacement.canMaintainEdgePeek(side: edge.side, flushOrigin: edge.flush, size: petSize, screens: screens) {
                placedFrame?.origin = edge.flush
            } else {
                cancelEdgePeek(screens: screens)
            }
        }

        if !lockedOrAsleep, decision.isVisible, let targetFrame = placedFrame {
            if panel.frame != targetFrame {
                if stateController.interaction == .landing {
                    stateController.handleAnimationFinished()
                    activatePendingPouting()
                    syncPresentation(resetAnimationIfSame: false)
                }
                panel.setFrame(targetFrame, display: true)
            }
            if !isPanelVisible {
                isPanelVisible = true
                recordVisibleJournalDay()
                panel.orderFrontRegardless()
                renderCurrentFrame()
                scheduleNextFrameIfNeeded()
            }
        } else if isPanelVisible {
            hidePanel()
        }

        syncKeyboardController(process: process)
        syncOrcaPoller(
            process: process,
            triggerImmediate: !fromAccessibilityInvalidation && triggerImmediatePollIfEligible
        )
        if isPanelVisible && pendingPresenceGreetingCheck {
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
        syncIdleCompanion()
    }

    @objc private func recordVisibleJournalDay() {
        if canPresentLiveActivity { preferences.recordJournal { $0.recordVisibleDay(at: Date()) } }
    }

    private func recordVisiblePresenceIfNeeded() {
        if isPanelVisible && !presenceHistoryClearedInSession { preferences.recordVisiblePresence(at: Date()) }
    }

    private func hidePanel() {
        recordVisiblePresenceIfNeeded()
        isPanelVisible = false
        resetGrumpiness()
        resetDirector()
        stopFrameTimer()
        stopIdleBehaviorTimer()
        stopStrollTimer(persistOrigin: false)
        idleEngine.reset()
        resetTypingState(syncUI: false)
        petView?.cancelActiveDrag()
        dragStartOrcaWindowID = nil
        stateController.cancelIdleActivity()
        stateController.cancelTransientInteraction()
        if var animator {
            stateController.applyPresentation(to: &animator, failureAlertID: currentFailurePlaybackID)
            self.animator = animator
        }
        panel?.orderOut(nil)
        petView?.update(frameImage: nil, state: .idle, badge: nil)
    }

    // MARK: - Menus

    private var currentStrings: AppStrings {
        AppStrings(language: preferences.language.resolved())
    }

    private func refreshEnhancementStatusesForMenu() {
        keyboardController.refreshPermissionStatus()
        accessibilityController.refreshPermissionStatus()
        if keyboardController.status != .permissionNeeded && keyboardController.status != .unavailable {
            inputMonitoringSettingsFallbackHint = false
        }
        if accessibilityController.status != .permissionNeeded {
            accessibilitySettingsFallbackHint = false
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        populateMenu(menu)
    }

    private func populateMenu(_ menu: NSMenu) {
        menu.removeAllItems()
        let strings = currentStrings

        if let assetErrorDescription {
            let statusLine = NSMenuItem(title: strings.assetErrorTitle, action: nil, keyEquivalent: "")
            statusLine.isEnabled = false
            menu.addItem(statusLine)

            let detailLine = NSMenuItem(title: assetErrorDescription, action: nil, keyEquivalent: "")
            detailLine.isEnabled = false
            menu.addItem(detailLine)

            menu.addItem(.separator())
            addQuitItem(to: menu, strings: strings)
            return
        }

        refreshEnhancementStatusesForMenu()

        let syncLabel = strings.syncStatusTitle(
            syncStatus,
            isPreview: previewStateOverride != nil,
            isPaused: preferences.isOrcaSyncPaused
        )
        let header = NSMenuItem(
            title: strings.headerTitle(
                state: stateController.baseState,
                syncStatus: syncLabel,
                displayMode: preferences.displayMode
            ),
            action: nil,
            keyEquivalent: ""
        )
        header.isEnabled = false
        menu.addItem(header)

        let visibilityItem = NSMenuItem(
            title: manuallyHidden ? strings.showMiko : strings.hideMiko,
            action: #selector(toggleManualVisibility),
            keyEquivalent: ""
        )
        visibilityItem.target = self
        menu.addItem(visibilityItem)

        menu.addItem(.separator())

        let allWorkspacesItem = NSMenuItem(
            title: strings.allWorkspaces,
            action: #selector(selectAllWorkspaces),
            keyEquivalent: ""
        )
        allWorkspacesItem.target = self
        allWorkspacesItem.state = preferences.agentScope == .allWorkspaces ? .on : .off
        menu.addItem(allWorkspacesItem)

        let focusedWorkspaceItem = NSMenuItem(
            title: strings.focusedWorkspaceOnly,
            action: #selector(selectFocusedWorkspace),
            keyEquivalent: ""
        )
        focusedWorkspaceItem.target = self
        focusedWorkspaceItem.state = preferences.agentScope == .focusedWorkspace ? .on : .off
        menu.addItem(focusedWorkspaceItem)

        let syncToggleItem = NSMenuItem(
            title: preferences.isOrcaSyncPaused ? strings.resumeOrcaSync : strings.pauseOrcaSync,
            action: #selector(toggleOrcaSyncPaused),
            keyEquivalent: ""
        )
        syncToggleItem.target = self
        menu.addItem(syncToggleItem)

        menu.addItem(.separator())

        let alwaysDesktopItem = NSMenuItem(
            title: strings.alwaysOnDesktop,
            action: #selector(selectAlwaysOnDesktop),
            keyEquivalent: ""
        )
        alwaysDesktopItem.target = self
        alwaysDesktopItem.state = preferences.displayMode == .alwaysOnDesktop ? .on : .off
        menu.addItem(alwaysDesktopItem)

        let dockToOrcaItem = NSMenuItem(
            title: strings.dockToOrcaAutoHide,
            action: #selector(selectDockToOrca),
            keyEquivalent: ""
        )
        dockToOrcaItem.target = self
        dockToOrcaItem.state = preferences.displayMode == .dockToOrca ? .on : .off
        menu.addItem(dockToOrcaItem)

        let resetPosItem = NSMenuItem(
            title: strings.resetPosition,
            action: #selector(resetPosition),
            keyEquivalent: ""
        )
        resetPosItem.target = self
        menu.addItem(resetPosItem)

        menu.addItem(.separator())

        let optionalRoot = NSMenuItem(title: strings.optionalFeaturesMenuTitle, action: nil, keyEquivalent: "")
        optionalRoot.submenu = buildOptionalFeaturesMenu(strings: strings)
        menu.addItem(optionalRoot)

        let sizeRoot = NSMenuItem(title: strings.sizeMenuTitle, action: nil, keyEquivalent: "")
        let sizeMenu = NSMenu()
        for preset in PetSizePreset.allCases {
            let item = NSMenuItem(
                title: strings.sizePresetTitle(preset),
                action: #selector(selectSizePreset(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.tag = preset.rawValue
            item.state = preferences.sizePreset == preset ? .on : .off
            sizeMenu.addItem(item)
        }
        sizeRoot.submenu = sizeMenu
        menu.addItem(sizeRoot)

        let languageRoot = NSMenuItem(title: strings.languageMenuTitle, action: nil, keyEquivalent: "")
        let languageMenu = NSMenu()
        for option in AppLanguage.allCases {
            let item = NSMenuItem(
                title: strings.languageOptionTitle(option),
                action: #selector(selectLanguage(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = option.rawValue
            item.state = preferences.language == option ? .on : .off
            languageMenu.addItem(item)
        }
        languageRoot.submenu = languageMenu
        menu.addItem(languageRoot)

        let previewRoot = NSMenuItem(title: strings.previewStateMenuTitle, action: nil, keyEquivalent: "")
        let previewMenu = NSMenu()
        let liveItem = NSMenuItem(
            title: strings.liveAutoFromOrca,
            action: #selector(selectLiveMode),
            keyEquivalent: ""
        )
        liveItem.target = self
        liveItem.state = previewStateOverride == nil ? .on : .off
        previewMenu.addItem(liveItem)
        previewMenu.addItem(.separator())

        for stateName in spriteSheet?.manifest.declaredSupportedStates ?? PetStateName.coreCases {
            let item = NSMenuItem(
                title: strings.stateTitle(stateName),
                action: #selector(selectPreviewState(_:)),
                keyEquivalent: ""
            )
            item.target = self
            item.representedObject = stateName.rawValue
            item.state = previewStateOverride == stateName ? .on : .off
            previewMenu.addItem(item)
        }
        previewRoot.submenu = previewMenu
        menu.addItem(previewRoot)
        menu.addItem(.separator())
        let clearHistory = menu.addItem(withTitle: strings.clearGreetingHistory, action: #selector(clearGreetingHistory), keyEquivalent: "")
        clearHistory.target = self

        let journalRoot = menu.addItem(withTitle: strings.companionJournal, action: nil, keyEquivalent: "")
        let journal = NSMenu()
        for line in strings.journalStatistics(preferences.companionJournal) {
            journal.addItem(withTitle: line, action: nil, keyEquivalent: "").isEnabled = false
        }
        journal.addItem(.separator())
        let record = journal.addItem(withTitle: strings.recordCompanionJournal, action: #selector(toggleJournal), keyEquivalent: "")
        record.target = self
        record.state = preferences.isJournalEnabled ? .on : .off
        journal.addItem(withTitle: strings.clearCompanionJournal, action: #selector(clearJournal), keyEquivalent: "").target = self
        journalRoot.submenu = journal

        menu.addItem(.separator())
        addQuitItem(to: menu, strings: strings)
    }

    private func buildOptionalFeaturesMenu(strings: AppStrings) -> NSMenu {
        let submenu = NSMenu()

        let keyboardToggle = NSMenuItem(
            title: strings.keyboardRhythmSync,
            action: #selector(toggleKeyboardSync),
            keyEquivalent: ""
        )
        keyboardToggle.target = self
        keyboardToggle.state = preferences.isKeyboardSyncEnabled ? .on : .off
        submenu.addItem(keyboardToggle)

        let keyboardStatusItem = NSMenuItem(
            title: strings.statusLine(strings.keyboardStatusTitle(keyboardController.status)),
            action: nil,
            keyEquivalent: ""
        )
        keyboardStatusItem.isEnabled = false
        submenu.addItem(keyboardStatusItem)

        if preferences.isKeyboardSyncEnabled {
            switch keyboardController.status {
            case .permissionNeeded:
                let requestItem = NSMenuItem(
                    title: strings.requestInputMonitoringAccess,
                    action: #selector(requestInputMonitoringPermission),
                    keyEquivalent: ""
                )
                requestItem.target = self
                submenu.addItem(requestItem)

                let settingsItem = NSMenuItem(
                    title: strings.openInputMonitoringSettings,
                    action: #selector(openInputMonitoringSettings),
                    keyEquivalent: ""
                )
                settingsItem.target = self
                submenu.addItem(settingsItem)

                let reopenHint = NSMenuItem(
                    title: strings.inputMonitoringReopenHint,
                    action: nil,
                    keyEquivalent: ""
                )
                reopenHint.isEnabled = false
                submenu.addItem(reopenHint)

                if inputMonitoringSettingsFallbackHint {
                    let pathHint = NSMenuItem(
                        title: strings.inputMonitoringSettingsPathHint,
                        action: nil,
                        keyEquivalent: ""
                    )
                    pathHint.isEnabled = false
                    submenu.addItem(pathHint)
                }

            case .unavailable:
                let retryItem = NSMenuItem(
                    title: strings.retryKeyboardRhythmSync,
                    action: #selector(retryKeyboardSync),
                    keyEquivalent: ""
                )
                retryItem.target = self
                submenu.addItem(retryItem)

                let settingsItem = NSMenuItem(
                    title: strings.openInputMonitoringSettings,
                    action: #selector(openInputMonitoringSettings),
                    keyEquivalent: ""
                )
                settingsItem.target = self
                submenu.addItem(settingsItem)

                let reopenHint = NSMenuItem(
                    title: strings.inputMonitoringReopenHint,
                    action: nil,
                    keyEquivalent: ""
                )
                reopenHint.isEnabled = false
                submenu.addItem(reopenHint)

                if inputMonitoringSettingsFallbackHint {
                    let pathHint = NSMenuItem(
                        title: strings.inputMonitoringSettingsPathHint,
                        action: nil,
                        keyEquivalent: ""
                    )
                    pathHint.isEnabled = false
                    submenu.addItem(pathHint)
                }

            case .off, .standby, .active, .pausedSecureInput:
                break
            }
        }

        submenu.addItem(.separator())

        let accessibilityToggle = NSMenuItem(
            title: strings.enhancedOrcaTracking,
            action: #selector(toggleAccessibilityTracking),
            keyEquivalent: ""
        )
        accessibilityToggle.target = self
        accessibilityToggle.state = preferences.isAccessibilityTrackingEnabled ? .on : .off
        submenu.addItem(accessibilityToggle)

        let accessibilityStatusItem = NSMenuItem(
            title: strings.statusLine(strings.accessibilityStatusTitle(accessibilityController.status)),
            action: nil,
            keyEquivalent: ""
        )
        accessibilityStatusItem.isEnabled = false
        submenu.addItem(accessibilityStatusItem)

        if preferences.isAccessibilityTrackingEnabled && accessibilityController.status == .permissionNeeded {
            let requestItem = NSMenuItem(
                title: strings.requestAccessibilityAccess,
                action: #selector(requestAccessibilityPermission),
                keyEquivalent: ""
            )
            requestItem.target = self
            submenu.addItem(requestItem)

            let settingsItem = NSMenuItem(
                title: strings.openAccessibilitySettings,
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            settingsItem.target = self
            submenu.addItem(settingsItem)

            if accessibilitySettingsFallbackHint {
                let pathHint = NSMenuItem(
                    title: strings.accessibilitySettingsPathHint,
                    action: nil,
                    keyEquivalent: ""
                )
                pathHint.isEnabled = false
                submenu.addItem(pathHint)
            }
        }

        submenu.addItem(.separator())
        let audio = submenu.addItem(withTitle: strings.audioActivityHint, action: #selector(toggleAudioHint), keyEquivalent: "")
        audio.target = self
        audio.state = preferences.isAudioHintEnabled ? .on : .off
        return submenu
    }

    private func addQuitItem(to menu: NSMenu, strings: AppStrings) {
        let quitItem = NSMenuItem(
            title: strings.quitMikoPet,
            action: #selector(quitApp),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)
    }

    // MARK: - Menu Actions

    @objc private func toggleAudioHint() {
        preferences.isAudioHintEnabled.toggle()
        syncAudioMonitor()
    }

    @objc private func toggleJournal() {
        preferences.isJournalEnabled.toggle()
        recordVisibleJournalDay()
    }

    @objc private func clearJournal() { preferences.clearCompanionJournal() }

    @objc private func clearGreetingHistory() {
        preferences.clearGreetingHistory()
        presenceHistoryClearedInSession = true
        pendingPresenceGreetingCheck = false
    }

    @objc private func toggleManualVisibility() {
        manuallyHidden.toggle()
        refreshPlacementAndVisibility()
    }

    @objc private func selectAllWorkspaces() {
        setAgentScope(.allWorkspaces)
    }

    @objc private func selectFocusedWorkspace() {
        setAgentScope(.focusedWorkspace)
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
    }

    @objc private func selectAlwaysOnDesktop() {
        preferences.displayMode = .alwaysOnDesktop
        manuallyHidden = false
        refreshPlacementAndVisibility()
    }

    @objc private func selectDockToOrca() {
        stopStrollTimer(persistOrigin: true)
        preferences.displayMode = .dockToOrca
        manuallyHidden = false
        refreshPlacementAndVisibility()
    }

    @objc private func resetPosition() {
        cancelEdgePeek()
        stopStrollTimer(persistOrigin: false)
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

    @objc private func selectSizePreset(_ sender: NSMenuItem) {
        guard let preset = PetSizePreset(rawValue: sender.tag) else { return }
        cancelEdgePeek()
        stopStrollTimer(persistOrigin: true)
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

    @objc private func selectLanguage(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let language = AppLanguage(rawValue: raw)
        else {
            return
        }
        preferences.language = language
    }

    @objc private func toggleKeyboardSync() {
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

    @objc private func requestInputMonitoringPermission() {
        keyboardController.requestPermissionAndRefresh()
    }

    @objc private func openInputMonitoringSettings() {
        let openedDeepLink = PrivacyPermissions.openInputMonitoringSettings()
        inputMonitoringSettingsFallbackHint = !openedDeepLink
    }

    @objc private func retryKeyboardSync() {
        keyboardController.retryAfterUnavailable()
    }

    @objc private func toggleAccessibilityTracking() {
        preferences.isAccessibilityTrackingEnabled.toggle()
        accessibilitySettingsFallbackHint = false
        refreshPlacementAndVisibility()
        if preferences.isAccessibilityTrackingEnabled && accessibilityController.status == .permissionNeeded {
            accessibilityController.requestPermissionAndRefresh()
        }
    }

    @objc private func requestAccessibilityPermission() {
        accessibilityController.requestPermissionAndRefresh()
    }

    @objc private func openAccessibilitySettings() {
        let openedDeepLink = PrivacyPermissions.openAccessibilitySettings()
        accessibilitySettingsFallbackHint = !openedDeepLink
    }

    @objc private func selectLiveMode() {
        cancelEdgePeek()
        previewStateOverride = nil
        recordVisibleJournalDay()
        resetDirector()
        stopIdleBehaviorTimer()
        stopStrollTimer(persistOrigin: false)
        idleEngine.reset()
        resetTypingState(syncUI: false)
        stateController.cancelTransientInteraction()
        stateController.cancelIdleActivity()
        applyEffectiveBaseState(forceSyncPresentation: true)
        refreshPlacementAndVisibility(triggerImmediatePollIfEligible: true)
    }

    @objc private func selectPreviewState(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let state = PetStateName(rawValue: raw)
        else {
            return
        }
        cancelEdgePeek()
        previewStateOverride = state
        resetGrumpiness()
        resetDirector()
        previewFailureID = state.isFailureAlert ? .preview(UUID()) : nil
        stopFailureDecayTimer()
        stopIdleBehaviorTimer()
        stopStrollTimer(persistOrigin: false)
        idleEngine.reset()
        lastAppliedFailureAlertID = nil
        resetTypingState(syncUI: false)
        stateController.cancelTransientInteraction()
        stateController.cancelIdleActivity()
        stateController.setBaseState(state)
        syncPresentation(resetAnimationIfSame: true)
        refreshPlacementAndVisibility()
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
        let verify = args.count == 3 && args[1] == "--verify-assets"
        let package = args.count == 4 && args[1] == "--package-assets"
        if verify || package {
            do {
                let directory = URL(fileURLWithPath: package ? args[3] : args[2], isDirectory: true)
                if package {
                    let source = URL(fileURLWithPath: args[2], isDirectory: true)
                    try AssetResolver.packageAssets(from: source, to: directory)
                }
                let assets = try AssetResolver.loadAssets(in: directory)
                let sheet = try SpriteSheet(assets: assets)
                try sheet.verifyDeclaredAssets()
                print("Verified manifest v\(assets.manifest.version), \(assets.manifest.states.count) states, \(sheet.badgeImages.count) badges.")
            } catch {
                FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
                exit(1)
            }
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)

        let delegate = AppDelegate()
        app.delegate = delegate

        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}
