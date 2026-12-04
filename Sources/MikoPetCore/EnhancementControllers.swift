import Foundation

public enum KeyboardSyncStatus: Equatable, Sendable {
    case off, permissionNeeded, standby, active, pausedSecureInput, unavailable
}

public struct KeyboardSyncContext: Equatable, Sendable {
    public var isEnabled: Bool
    public var isManuallyHidden: Bool
    public var isPanelVisible: Bool
    public var isPreviewOverrideActive: Bool
    public var isScreenLocked: Bool
    public var isSystemAsleep: Bool
    public var isOrcaFrontmost: Bool
    public var orcaPID: Int32?

    public init(isEnabled: Bool = false, isManuallyHidden: Bool = false, isPanelVisible: Bool = false,
                isPreviewOverrideActive: Bool = false, isScreenLocked: Bool = false, isSystemAsleep: Bool = false,
                isOrcaFrontmost: Bool = false, orcaPID: Int32? = nil) {
        self.isEnabled = isEnabled
        self.isManuallyHidden = isManuallyHidden
        self.isPanelVisible = isPanelVisible
        self.isPreviewOverrideActive = isPreviewOverrideActive
        self.isScreenLocked = isScreenLocked
        self.isSystemAsleep = isSystemAsleep
        self.isOrcaFrontmost = isOrcaFrontmost
        self.orcaPID = orcaPID
    }

    fileprivate var eligiblePID: Int32? {
        guard isEnabled, !isManuallyHidden, isPanelVisible, !isPreviewOverrideActive,
              !isScreenLocked, !isSystemAsleep, isOrcaFrontmost else { return nil }
        return orcaPID
    }
}

@MainActor
public protocol KeyboardTapDriver: AnyObject {
    func isPermissionGranted() -> Bool
    func requestPermission()
    func isSecureInputEnabled() -> Bool
    func startTap(onTap: @escaping @MainActor () -> Void,
                  onTimeoutDisabled: @escaping @MainActor () -> Void,
                  onUserInputDisabled: @escaping @MainActor () -> Void) -> Bool
    func reenableTap() -> Bool
    func stopTap()
    func startSecureInputWatch(interval: TimeInterval, onTick: @escaping @MainActor () -> Void)
    func stopSecureInputWatch()
}

@MainActor
public final class KeyboardSyncController {
    public private(set) var status: KeyboardSyncStatus = .off {
        didSet { if oldValue != status { onStatusChanged?(status) } }
    }
    public var onTypingTap: (() -> Void)?
    public var onTypingShouldReset: (() -> Void)?
    public var onStatusChanged: ((KeyboardSyncStatus) -> Void)?

    private let driver: any KeyboardTapDriver
    private let currentFrontmostPID: @MainActor () -> Int32?
    private var context = KeyboardSyncContext()
    private var tapGeneration: UInt64 = 0
    private var watchGeneration: UInt64 = 0
    private var hasTap = false
    private var hasWatch = false
    private var attemptedRecovery = false
    private var unavailable = false

    public init(driver: any KeyboardTapDriver, currentFrontmostPID: @escaping @MainActor () -> Int32?) {
        self.driver = driver
        self.currentFrontmostPID = currentFrontmostPID
    }

    public func update(context newContext: KeyboardSyncContext, refreshPermission: Bool = false) {
        guard context != newContext else {
            if refreshPermission {
                refreshPermissionStatus()
            } else if status == .standby, let pid = context.eligiblePID, currentFrontmostPID() == pid {
                refreshPermissionStatus()
            }
            return
        }
        let old = context
        context = newContext
        if old.eligiblePID != context.eligiblePID || !context.isEnabled {
            stopResources()
            attemptedRecovery = false
        }
        if !context.isEnabled || old.orcaPID != context.orcaPID { unavailable = false }
        refreshPermissionStatus()
    }

    public func refreshPermissionStatus() {
        guard context.isEnabled else { status = .off; return }
        guard verifyPermission() else { return }
        guard !unavailable else {
            stopResources()
            status = .unavailable
            return
        }
        guard verifyForeground() else { return }
        if !hasWatch {
            hasWatch = true
            let generation = watchGeneration
            driver.startSecureInputWatch(interval: 1) { [weak self] in
                guard let self, self.hasWatch, self.watchGeneration == generation else { return }
                self.refreshPermissionStatus()
            }
        }
        if driver.isSecureInputEnabled() {
            pauseForSecureInput()
            return
        }
        guard !hasTap else { return }
        let generation = tapGeneration
        hasTap = driver.startTap(onTap: { [weak self] in
            guard let self, self.hasTap, self.tapGeneration == generation else { return }
            guard self.verifyForeground(), self.verifyPermission() else { return }
            if self.driver.isSecureInputEnabled() {
                self.pauseForSecureInput()
            } else {
                self.onTypingTap?()
            }
        }, onTimeoutDisabled: { [weak self] in
            self?.handleDisabled(generation: generation, timedOut: true)
        }, onUserInputDisabled: { [weak self] in
            self?.handleDisabled(generation: generation, timedOut: false)
        })
        if hasTap { status = .active } else { markUnavailable() }
    }

    private func verifyForeground() -> Bool {
        guard let pid = context.eligiblePID, currentFrontmostPID() == pid else {
            stopResources()
            status = .standby
            return false
        }
        return true
    }

    private func handleDisabled(generation: UInt64, timedOut: Bool) {
        guard hasTap, tapGeneration == generation, verifyForeground(), verifyPermission() else { return }
        if driver.isSecureInputEnabled() {
            pauseForSecureInput()
        } else if timedOut && !attemptedRecovery {
            attemptedRecovery = true
            if !driver.reenableTap() { markUnavailable() }
        } else {
            markUnavailable()
        }
    }

    private func verifyPermission() -> Bool {
        guard driver.isPermissionGranted() else {
            stopResources()
            status = .permissionNeeded
            return false
        }
        return true
    }

    private func pauseForSecureInput() {
        guard status != .pausedSecureInput else { return }
        if hasTap { stopTap() } else { onTypingShouldReset?() }
        status = .pausedSecureInput
    }

    private func markUnavailable() {
        unavailable = true
        stopResources()
        status = .unavailable
    }

    private func stopTap() {
        tapGeneration &+= 1
        guard hasTap else { return }
        hasTap = false
        driver.stopTap()
        onTypingShouldReset?()
    }

    private func stopResources() {
        stopTap()
        if hasWatch {
            hasWatch = false
            watchGeneration &+= 1
            driver.stopSecureInputWatch()
        }
    }

    public func requestPermissionAndRefresh() {
        guard context.isEnabled else { return }
        if !driver.isPermissionGranted() { driver.requestPermission() }
        refreshPermissionStatus()
    }

    public func retryAfterUnavailable() {
        guard context.isEnabled, unavailable else { return }
        unavailable = false
        attemptedRecovery = false
        refreshPermissionStatus()
    }

    public func stop() { update(context: KeyboardSyncContext()) }
}

public enum AccessibilityTrackingStatus: Equatable, Sendable {
    case off, permissionNeeded, onlyInDockMode, standby, active, fallbackL0
}

public struct AccessibilityTrackingContext: Equatable, Sendable {
    public var displayMode: DisplayMode
    public var isEnabled: Bool
    public var isManuallyHidden: Bool
    public var isScreenLocked: Bool
    public var isSystemAsleep: Bool
    public var isOrcaRunning: Bool
    public var isOrcaFrontmost: Bool
    public var isOrcaHidden: Bool
    public var orcaPID: Int32?

    public init(displayMode: DisplayMode = .alwaysOnDesktop, isEnabled: Bool = false, isManuallyHidden: Bool = false,
                isScreenLocked: Bool = false, isSystemAsleep: Bool = false, isOrcaRunning: Bool = false,
                isOrcaFrontmost: Bool = false, isOrcaHidden: Bool = false, orcaPID: Int32? = nil) {
        self.displayMode = displayMode
        self.isEnabled = isEnabled
        self.isManuallyHidden = isManuallyHidden
        self.isScreenLocked = isScreenLocked
        self.isSystemAsleep = isSystemAsleep
        self.isOrcaRunning = isOrcaRunning
        self.isOrcaFrontmost = isOrcaFrontmost
        self.isOrcaHidden = isOrcaHidden
        self.orcaPID = orcaPID
    }

    fileprivate var eligiblePID: Int32? {
        guard isEnabled, displayMode == .dockToOrca, !isManuallyHidden, !isScreenLocked, !isSystemAsleep,
              isOrcaRunning, isOrcaFrontmost, !isOrcaHidden else { return nil }
        return orcaPID
    }
}

public enum AXWindowProbeResult: Equatable, Sendable {
    case window(CGRect), none, failed

    public static func acceptsWindow(pid: Int32, targetPID: Int32, hasWindowRole: Bool,
                                     hasStandardSubrole: Bool, minimized: Bool?) -> Bool {
        pid == targetPID && hasWindowRole && hasStandardSubrole && minimized == false
    }

    public static func focusedOrMain(_ focused: Self, main: () -> Self) -> Self {
        if case .window = focused { return focused }
        let fallback = main()
        if case .none = fallback, focused == .failed { return .failed }
        return fallback
    }
}

@MainActor
public protocol OrcaAccessibilityDriver: AnyObject {
    func isPermissionGranted() -> Bool
    func requestPermission()
    func startObserver(pid: Int32, onInvalidate: @escaping @MainActor () -> Void) -> Bool
    func stopObserver()
    func probeFocusedOrMainWindow(pid: Int32, completion: @escaping @MainActor (AXWindowProbeResult) -> Void)
}

@MainActor
public final class AccessibilityTrackingController {
    public private(set) var status: AccessibilityTrackingStatus = .off {
        didSet { if oldValue != status { onStatusChanged?(status) } }
    }
    public private(set) var cachedAXCGFrame: CGRect?
    public private(set) var trackedWindowID: UInt32?
    public var onGeometryInvalidated: (() -> Void)?
    public var onStatusChanged: ((AccessibilityTrackingStatus) -> Void)?

    private let driver: any OrcaAccessibilityDriver
    private let now: @Sendable () -> TimeInterval
    private var context = AccessibilityTrackingContext()
    private var sessionPID: Int32?
    private var observerGeneration: UInt64 = 0
    private var probeGeneration: UInt64 = 0
    private var hasObserver = false
    private var probing = false
    private var invalidatedWhileProbing = false
    private var lastCGMatchFailed = false
    private var nextProbeAt: TimeInterval = .infinity
    private var failureDelay: TimeInterval = 0
    private var nextPermissionCheck: TimeInterval = 0

    public init(driver: any OrcaAccessibilityDriver,
                now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.driver = driver
        self.now = now
    }

    public func update(context newContext: AccessibilityTrackingContext, refreshPermission: Bool = false) {
        let changed = context != newContext
        context = newContext
        if changed || refreshPermission || (sessionPID != nil && now() >= nextPermissionCheck) {
            refreshPermissionStatus()
        } else {
            probeIfDue()
        }
    }

    public func refreshPermissionStatus() {
        guard context.isEnabled else { endSession(status: .off); return }
        nextPermissionCheck = now() + 1
        guard driver.isPermissionGranted() else { endSession(status: .permissionNeeded); return }
        guard context.displayMode == .dockToOrca else { endSession(status: .onlyInDockMode); return }
        guard let pid = context.eligiblePID else { endSession(status: .standby); return }

        if pid != sessionPID {
            endSession(status: .standby)
            sessionPID = pid
            let generation = observerGeneration
            hasObserver = driver.startObserver(pid: pid) { [weak self] in
                guard let self, self.observerGeneration == generation, self.sessionPID == pid else { return }
                self.invalidateGeometry(resetBackoff: false)
            }
            nextProbeAt = now()
        }
        probeIfDue()
    }

    private func endSession(status newStatus: AccessibilityTrackingStatus) {
        if sessionPID != nil {
            observerGeneration &+= 1
            probeGeneration &+= 1
            sessionPID = nil
            if hasObserver { driver.stopObserver() }
            hasObserver = false
            cachedAXCGFrame = nil
            trackedWindowID = nil
            lastCGMatchFailed = false
            failureDelay = 0
            nextProbeAt = .infinity
            // An old physical probe keeps its slot until its completion, including across PID changes.
        }
        status = newStatus
    }

    private func invalidateGeometry(resetBackoff: Bool) {
        let hadGeometry = cachedAXCGFrame != nil || trackedWindowID != nil
        if resetBackoff { probeGeneration &+= 1 }
        if probing { invalidatedWhileProbing = true }
        cachedAXCGFrame = nil
        trackedWindowID = nil
        lastCGMatchFailed = false
        if resetBackoff { failureDelay = 0 }
        if failureDelay == 0 { nextProbeAt = now() }
        probeIfDue()
        if hadGeometry { onGeometryInvalidated?() }
    }

    public func noteSpaceChanged() {
        guard sessionPID != nil else { return }
        invalidateGeometry(resetBackoff: true)
    }

    public func recordMatchedWindowID(_ id: UInt32?, forPID pid: Int32) {
        guard sessionPID == pid, cachedAXCGFrame != nil else { return }
        trackedWindowID = id
        lastCGMatchFailed = (id == nil)
        status = (id == nil) ? .fallbackL0 : .active
    }

    private func probeIfDue() {
        guard let pid = sessionPID, !probing, now() >= nextProbeAt else { return }
        probing = true
        invalidatedWhileProbing = false
        let generation = probeGeneration
        driver.probeFocusedOrMainWindow(pid: pid) { [weak self] result in
            guard let self else { return }
            self.probing = false
            if self.probeGeneration == generation && (!self.invalidatedWhileProbing || result == .failed) {
                self.apply(result)
            } else {
                self.probeIfDue()
            }
        }
    }

    private func apply(_ result: AXWindowProbeResult) {
        let previous = cachedAXCGFrame
        switch result {
        case let .window(frame) where WindowPlacement.isValidOrcaWindowFrame(frame):
            cachedAXCGFrame = frame
            if previous != frame {
                trackedWindowID = nil
                lastCGMatchFailed = false
            }
            failureDelay = 0
            // The geometry tick also reconciles missed/unsupported notifications (e.g. Electron).
            nextProbeAt = now() + (hasObserver ? 2.5 : 1)
            status = lastCGMatchFailed ? .fallbackL0 : .active
        case .failed, .none, .window:
            cachedAXCGFrame = nil
            trackedWindowID = nil
            lastCGMatchFailed = false
            failureDelay = result == .failed ? min(10, max(1, failureDelay * 2)) : 0
            nextProbeAt = now() + max(1, failureDelay)
            status = .fallbackL0
        }
        if previous != cachedAXCGFrame { onGeometryInvalidated?() }
    }

    public func requestPermissionAndRefresh() {
        guard context.isEnabled else { return }
        if !driver.isPermissionGranted() { driver.requestPermission() }
        refreshPermissionStatus()
    }

    public func stop() { update(context: AccessibilityTrackingContext()) }
}
