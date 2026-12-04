import Foundation
import MikoPetCore
import Testing

@MainActor private final class KeyboardDriverSpy: KeyboardTapDriver {
    var granted = true
    var secure = false
    var canStart = true
    var canReenable = true
    var frontPID: Int32? = 42
    var calls: [String] = []
    var onTap: (@MainActor () -> Void)?
    var timeout: (@MainActor () -> Void)?
    var disabled: (@MainActor () -> Void)?
    var tick: (@MainActor () -> Void)?

    func isPermissionGranted() -> Bool { calls.append("preflight"); return granted }
    func requestPermission() { calls.append("request") }
    func isSecureInputEnabled() -> Bool { calls.append("secure"); return secure }
    func startTap(onTap: @escaping @MainActor () -> Void, onTimeoutDisabled: @escaping @MainActor () -> Void,
                  onUserInputDisabled: @escaping @MainActor () -> Void) -> Bool {
        calls.append("startTap")
        #expect(self.onTap == nil)
        guard canStart else { return false }
        self.onTap = onTap
        timeout = onTimeoutDisabled
        disabled = onUserInputDisabled
        return true
    }
    func reenableTap() -> Bool { calls.append("reenable"); return canReenable }
    func stopTap() { calls.append("stopTap"); onTap = nil; timeout = nil; disabled = nil }
    func startSecureInputWatch(interval: TimeInterval, onTick: @escaping @MainActor () -> Void) {
        calls.append("watch")
        #expect(tick == nil && interval == 1)
        tick = onTick
    }
    func stopSecureInputWatch() { calls.append("unwatch"); tick = nil }
}

@MainActor private final class AXDriverSpy: OrcaAccessibilityDriver {
    var granted = true
    var supportsObserver = true
    var time: TimeInterval = 0
    var calls: [String] = []
    var probePIDs: [Int32] = []
    var invalidate: (@MainActor () -> Void)?
    var completion: (@MainActor (AXWindowProbeResult) -> Void)?

    func isPermissionGranted() -> Bool { calls.append("preflight"); return granted }
    func requestPermission() { calls.append("request") }
    func startObserver(pid: Int32, onInvalidate: @escaping @MainActor () -> Void) -> Bool {
        calls.append("observe")
        #expect(invalidate == nil)
        guard supportsObserver else { return false }
        invalidate = onInvalidate
        return true
    }
    func stopObserver() { calls.append("unobserve"); invalidate = nil }
    func probeFocusedOrMainWindow(pid: Int32, completion: @escaping @MainActor (AXWindowProbeResult) -> Void) {
        calls.append("probe")
        #expect(self.completion == nil, "A physical AX probe is already in flight")
        probePIDs.append(pid)
        self.completion = completion
    }
    func finish(_ result: AXWindowProbeResult) {
        let pending = completion
        #expect(pending != nil)
        completion = nil
        pending?(result)
    }
}

@Suite("Optional system enhancements")
@MainActor struct EnhancementControllersTests {
    private let keyboardContext = KeyboardSyncContext(isEnabled: true, isPanelVisible: true, isOrcaFrontmost: true, orcaPID: 42)
    private let axContext = AccessibilityTrackingContext(displayMode: .dockToOrca, isEnabled: true, isOrcaRunning: true,
                                                         isOrcaFrontmost: true, orcaPID: 42)
    private let frame = CGRect(x: 10, y: 20, width: 700, height: 400)

    private func keyboard(_ driver: KeyboardDriverSpy) -> KeyboardSyncController {
        KeyboardSyncController(driver: driver, currentFrontmostPID: { driver.frontPID })
    }
    private func accessibility(_ driver: AXDriverSpy) -> AccessibilityTrackingController {
        AccessibilityTrackingController(driver: driver, now: { MainActor.assumeIsolated { driver.time } })
    }

    @Test("Disabled features make zero driver calls, even during menu refreshes or unrelated context changes")
    func disabledFeatures() {
        let key = KeyboardDriverSpy(), ax = AXDriverSpy()
        let keyboard = keyboard(key), tracker = accessibility(ax)
        var k = keyboardContext, a = axContext
        k.isEnabled = false
        a.isEnabled = false
        for i in 0..<100 {
            k.isScreenLocked = i.isMultiple(of: 2)
            a.isSystemAsleep = i.isMultiple(of: 3)
            keyboard.update(context: k)
            keyboard.refreshPermissionStatus()
            keyboard.requestPermissionAndRefresh()
            keyboard.retryAfterUnavailable()
            tracker.update(context: a)
            tracker.noteSpaceChanged()
            tracker.refreshPermissionStatus()
            tracker.requestPermissionAndRefresh()
        }
        keyboard.stop()
        tracker.stop()
        #expect(key.calls.isEmpty && ax.calls.isEmpty)
        #expect(keyboard.status == .off && tracker.status == .off)
    }

    @Test("Returning to Settings checks each enabled permission once and keeps background Orca drivers idle")
    func settingsFocus() {
        let key = KeyboardDriverSpy(), ax = AXDriverSpy()
        let keyboard = keyboard(key), tracker = accessibility(ax)
        var k = keyboardContext, a = axContext
        k.isPanelVisible = PetPlacementSource.temporaryBesideSettings.allowsRuntimeActivity
        k.isOrcaFrontmost = false
        a.isOrcaFrontmost = false
        key.frontPID = 7
        keyboard.update(context: k, refreshPermission: true)
        tracker.update(context: a, refreshPermission: true)
        #expect(key.calls == ["preflight"] && ax.calls == ["preflight"])
        #expect(keyboard.status == .standby && tracker.status == .standby)
        keyboard.update(context: k, refreshPermission: true)
        tracker.update(context: a, refreshPermission: true)
        #expect(key.calls == ["preflight", "preflight"] && ax.calls == ["preflight", "preflight"])
        k.isEnabled = false
        a.isEnabled = false
        key.calls = []
        ax.calls = []
        keyboard.update(context: k, refreshPermission: true)
        tracker.update(context: a, refreshPermission: true)
        #expect(key.calls.isEmpty && ax.calls.isEmpty)
    }

    @Test("Permission requests require an explicit action and each feature has its own grant")
    func missingPermissionsAndGrant() {
        let key = KeyboardDriverSpy(), ax = AXDriverSpy()
        let keyboard = keyboard(key), tracker = accessibility(ax)
        key.granted = false
        ax.granted = false
        keyboard.update(context: keyboardContext)
        tracker.update(context: axContext)
        #expect(key.calls == ["preflight"] && ax.calls == ["preflight"])
        #expect(keyboard.status == .permissionNeeded && tracker.status == .permissionNeeded)
        keyboard.requestPermissionAndRefresh()
        tracker.requestPermissionAndRefresh()
        #expect(key.calls.filter { $0 == "request" }.count == 1 && ax.calls.filter { $0 == "request" }.count == 1)
        key.granted = true
        keyboard.refreshPermissionStatus()
        #expect(keyboard.status == .active && tracker.status == .permissionNeeded)
        var desktop = axContext
        desktop.displayMode = .alwaysOnDesktop
        tracker.update(context: desktop)
        #expect(tracker.status == .permissionNeeded)
        ax.granted = true
        tracker.refreshPermissionStatus()
        #expect(tracker.status == .onlyInDockMode && ax.invalidate == nil && ax.probePIDs.isEmpty)
    }

    @Test("Each switch controls only its own system resources")
    func independentSwitches() {
        for keyEnabled in [false, true] {
            for axEnabled in [false, true] {
                let key = KeyboardDriverSpy(), ax = AXDriverSpy()
                let controller = keyboard(key), tracker = accessibility(ax)
                var k = keyboardContext, a = axContext
                k.isEnabled = keyEnabled
                a.isEnabled = axEnabled
                controller.update(context: k)
                tracker.update(context: a)
                #expect((key.onTap != nil) == keyEnabled && (ax.invalidate != nil) == axEnabled)
                #expect((key.tick != nil) == keyEnabled && (ax.completion != nil) == axEnabled)
                #expect(key.calls.isEmpty == !keyEnabled && ax.calls.isEmpty == !axEnabled)
            }
        }
    }

    @Test("A secure start remains asleep until the watch clears it, and revocation drops an already queued beat")
    func secureStartAndQueuedBeat() {
        let driver = KeyboardDriverSpy(), controller = keyboard(driver)
        var beats = 0, resets = 0
        controller.onTypingTap = { beats += 1 }
        controller.onTypingShouldReset = { resets += 1 }
        driver.secure = true
        controller.update(context: keyboardContext)
        driver.tick?()
        #expect(controller.status == .pausedSecureInput && driver.onTap == nil && resets == 1)
        driver.secure = false
        driver.tick?()
        let queued = driver.onTap
        driver.granted = false
        queued?()
        #expect(beats == 0 && resets == 2 && controller.status == .permissionNeeded && driver.tick == nil)
    }

    @Test("Secure Input enters and exits without any keyboard events and revocation tears down both resources")
    func secureInputAndRevocation() {
        let driver = KeyboardDriverSpy(), controller = keyboard(driver)
        var resets = 0, beats = 0
        controller.onTypingShouldReset = { resets += 1 }
        controller.onTypingTap = { beats += 1 }
        controller.update(context: keyboardContext)
        for _ in 0..<100 { controller.update(context: keyboardContext) }
        #expect(driver.calls == ["preflight", "watch", "secure", "startTap"])
        let oldTap = driver.onTap, oldTick = driver.tick
        oldTap?()
        driver.secure = true
        driver.tick?()
        #expect(controller.status == .pausedSecureInput && resets == 1 && driver.onTap == nil)
        driver.secure = false
        driver.tick?()
        oldTap?()
        #expect(controller.status == .active && beats == 1)
        driver.onTap?()
        #expect(beats == 2)
        driver.secure = true
        driver.onTap?()
        #expect(beats == 2 && controller.status == .pausedSecureInput)
        driver.granted = false
        driver.tick?()
        #expect(controller.status == .permissionNeeded && driver.tick == nil)
        let stoppedCalls = driver.calls
        oldTick?()
        oldTap?()
        #expect(driver.calls == stoppedCalls)
    }

    @Test("Focus, preview, hiding and both interlocks prevent delivery, including queued callbacks")
    func keyboardEligibility() {
        let driver = KeyboardDriverSpy(), controller = keyboard(driver)
        var c = keyboardContext
        var beats = 0
        controller.onTypingTap = { beats += 1 }
        controller.update(context: c)
        driver.frontPID = 7
        driver.onTap?()
        #expect(beats == 0)
        driver.frontPID = 42
        for field in [\KeyboardSyncContext.isManuallyHidden, \.isPreviewOverrideActive, \.isScreenLocked, \.isSystemAsleep,
                      \.isPanelVisible, \.isOrcaFrontmost] {
            let oldTap = driver.onTap
            c[keyPath: field].toggle()
            controller.update(context: c)
            #expect(driver.tick == nil && driver.onTap == nil && controller.status == .standby)
            oldTap?()
            c[keyPath: field].toggle()
            controller.update(context: c)
            oldTap?()
            #expect(controller.status == .active && beats == 0)
        }
        for unlockFirst in [false, true] {
            c.isScreenLocked = true
            c.isSystemAsleep = true
            controller.update(context: c)
            c.isScreenLocked = !unlockFirst
            c.isSystemAsleep = unlockFirst
            controller.update(context: c)
            #expect(driver.onTap == nil && driver.tick == nil)
            c.isScreenLocked = false
            c.isSystemAsleep = false
            controller.update(context: c)
        }
        let old = driver.onTap
        c.orcaPID = 77
        driver.frontPID = 77
        controller.update(context: c)
        old?()
        driver.onTap?()
        #expect(beats == 1)
        controller.stop()
        #expect(driver.tick == nil && driver.onTap == nil && controller.status == .off)
    }

    @Test("A disabled tap recovers at most once, retries explicitly and respects the reason for user disable")
    func disabledTapRecovery() {
        let driver = KeyboardDriverSpy(), controller = keyboard(driver)
        var statuses: [KeyboardSyncStatus] = []
        controller.onStatusChanged = { statuses.append($0) }
        controller.update(context: keyboardContext)
        let expiredTimeout = driver.timeout
        driver.timeout?()
        #expect(controller.status == .active)
        driver.timeout?()
        #expect(controller.status == .unavailable)
        for _ in 0..<100 { controller.update(context: keyboardContext); controller.refreshPermissionStatus() }
        #expect(driver.calls.filter { $0 == "reenable" }.count == 1 && driver.calls.filter { $0 == "startTap" }.count == 1)
        controller.retryAfterUnavailable()
        expiredTimeout?()
        driver.canReenable = false
        driver.timeout?()
        #expect(statuses == [.active, .unavailable, .active, .unavailable])
        driver.canStart = false
        controller.retryAfterUnavailable()
        #expect(controller.status == .unavailable && driver.tick == nil)
        driver.canStart = true
        controller.retryAfterUnavailable()
        driver.disabled?()
        #expect(controller.status == .unavailable && driver.onTap == nil)
        controller.retryAfterUnavailable()
        driver.secure = true
        driver.disabled?()
        #expect(controller.status == .pausedSecureInput)
        driver.secure = false
        driver.tick?()
        driver.granted = false
        driver.disabled?()
        #expect(controller.status == .permissionNeeded && driver.tick == nil)
    }

    @Test("Unavailable status survives Orca losing focus (e.g. opening System Settings) until explicit retry or permission revocation")
    func unavailablePersistsAcrossFocusLoss() {
        let driver = KeyboardDriverSpy(), controller = keyboard(driver)
        var c = keyboardContext
        controller.update(context: c)
        driver.timeout?()
        driver.timeout?()
        #expect(controller.status == .unavailable)

        // Opening System Settings deactivates Orca; status must stay .unavailable instead of flipping to .standby.
        c.isOrcaFrontmost = false
        driver.frontPID = 999
        controller.update(context: c)
        #expect(controller.status == .unavailable && driver.onTap == nil && driver.tick == nil)
        controller.refreshPermissionStatus()
        #expect(controller.status == .unavailable)

        // Explicit retry while backgrounded clears unavailable and moves cleanly to standby, then activates on return to Orca.
        controller.retryAfterUnavailable()
        #expect(controller.status == .standby)
        c.isOrcaFrontmost = true
        driver.frontPID = 42
        controller.update(context: c)
        #expect(controller.status == .active && driver.onTap != nil)

        // Permission revocation while unavailable still surfaces permissionNeeded.
        driver.timeout?()
        driver.timeout?()
        #expect(controller.status == .unavailable)
        c.isOrcaFrontmost = false
        driver.frontPID = 999
        controller.update(context: c)
        #expect(controller.status == .unavailable)
        driver.granted = false
        controller.refreshPermissionStatus()
        #expect(controller.status == .permissionNeeded)
    }

    @Test("Repeated geometry ticks keep one observer and notification bursts queue only one fresh probe")
    func coalescedAXProbes() {
        let driver = AXDriverSpy(), tracker = accessibility(driver)
        var changes = 0
        tracker.onGeometryInvalidated = { changes += 1 }
        tracker.update(context: axContext)
        for _ in 0..<100 { tracker.update(context: axContext); driver.invalidate?() }
        #expect(driver.calls == ["preflight", "observe", "probe"])
        driver.finish(.window(frame.offsetBy(dx: 200, dy: 100)))
        #expect(driver.probePIDs == [42, 42] && changes == 0)
        driver.finish(.window(frame))
        #expect(tracker.cachedAXCGFrame == frame && changes == 1 && tracker.status == .active)
        tracker.recordMatchedWindowID(7, forPID: 42)
        tracker.recordMatchedWindowID(11, forPID: 1)
        #expect(tracker.trackedWindowID == 7 && tracker.status == .active)
        // Failed or ambiguous CG matching reports fallbackL0 and preserves it across identical periodic AX re-probes.
        tracker.recordMatchedWindowID(nil, forPID: 42)
        #expect(tracker.trackedWindowID == nil && tracker.status == .fallbackL0)
        driver.time = 2.5
        tracker.update(context: axContext)
        driver.finish(.window(frame))
        #expect(tracker.status == .fallbackL0 && tracker.trackedWindowID == nil)
        tracker.recordMatchedWindowID(7, forPID: 42)
        #expect(tracker.status == .active && tracker.trackedWindowID == 7)
        driver.invalidate?()
        #expect(tracker.cachedAXCGFrame == nil && tracker.trackedWindowID == nil)
        driver.finish(.none)
        #expect(tracker.status == .fallbackL0)
        driver.time = 3.5
        tracker.update(context: axContext)
        driver.finish(.window(frame))
        #expect(tracker.status == .active)
    }

    @Test("PID, Space and disabled sessions discard stale completions while keeping a single physical slot")
    func staleAXSessions() {
        let driver = AXDriverSpy(), tracker = accessibility(driver)
        var c = axContext
        tracker.update(context: c)
        let oldObserver = driver.invalidate
        tracker.noteSpaceChanged()
        driver.finish(.window(frame))
        #expect(tracker.cachedAXCGFrame == nil && driver.probePIDs == [42, 42])
        c.orcaPID = 10
        tracker.update(context: c)
        oldObserver?()
        #expect(driver.probePIDs == [42, 42])
        driver.finish(.failed)
        #expect(driver.probePIDs == [42, 42, 10])
        driver.finish(.window(frame))
        tracker.recordMatchedWindowID(8, forPID: 10)
        tracker.noteSpaceChanged()
        #expect(tracker.trackedWindowID == nil && tracker.cachedAXCGFrame == nil)
        c.isEnabled = false
        tracker.update(context: c)
        driver.finish(.window(frame))
        oldObserver?()
        #expect(tracker.status == .off && tracker.cachedAXCGFrame == nil && driver.completion == nil)
    }

    @Test("Exponential AX failure backoff survives notification storms; success, Space, PID and reactivation reset it")
    func axBackoff() {
        let driver = AXDriverSpy(), tracker = accessibility(driver)
        var c = axContext
        tracker.update(context: c)
        driver.finish(.window(frame))
        tracker.recordMatchedWindowID(17, forPID: 42)
        driver.invalidate?()
        for delay in [1.0, 2, 4, 8, 10, 10] {
            driver.invalidate?()
            driver.finish(.failed)
            #expect(tracker.status == .fallbackL0 && tracker.trackedWindowID == nil && tracker.cachedAXCGFrame == nil)
            let due = driver.time + delay
            driver.time = due - 0.001
            tracker.update(context: c)
            driver.invalidate?()
            #expect(driver.completion == nil)
            driver.time = due
            tracker.update(context: c)
            #expect(driver.completion != nil)
        }
        driver.finish(.window(frame))
        driver.invalidate?()
        driver.finish(.failed)
        driver.time += 1
        tracker.update(context: c)
        driver.finish(.failed)
        tracker.noteSpaceChanged()
        driver.finish(.failed)
        c.isOrcaFrontmost = false
        tracker.update(context: c)
        c.isOrcaFrontmost = true
        tracker.update(context: c)
        driver.finish(.failed)
        c.orcaPID = 13
        tracker.update(context: c)
        #expect(driver.probePIDs.last == 13)
        driver.finish(.window(frame))
        #expect(tracker.status == .active)
    }

    @Test("Unsupported observers retain polling recovery; lock, sleep, background and revocation stop AX")
    func axEligibilityAndPartialSupport() {
        let driver = AXDriverSpy(), tracker = accessibility(driver)
        driver.supportsObserver = false
        var c = axContext
        tracker.update(context: c)
        driver.finish(.none)
        driver.time = 1
        tracker.update(context: c)
        driver.finish(.window(frame))
        #expect(driver.calls.filter { $0 == "observe" }.count == 1 && tracker.status == .active)
        for field in [\AccessibilityTrackingContext.isManuallyHidden, \.isScreenLocked, \.isSystemAsleep, \.isOrcaHidden,
                      \.isOrcaRunning, \.isOrcaFrontmost] {
            c[keyPath: field].toggle()
            tracker.update(context: c)
            #expect(tracker.status == .standby && tracker.cachedAXCGFrame == nil)
            c[keyPath: field].toggle()
            tracker.update(context: c)
            driver.finish(.window(frame))
        }
        c.isSystemAsleep = true
        c.isScreenLocked = true
        tracker.update(context: c)
        c.isSystemAsleep = false
        tracker.update(context: c)
        #expect(driver.completion == nil)
        c.isScreenLocked = false
        tracker.update(context: c)
        driver.granted = false
        driver.time += 1
        tracker.update(context: c)
        driver.finish(.window(frame))
        #expect(tracker.status == .permissionNeeded && tracker.cachedAXCGFrame == nil && driver.invalidate == nil)
    }

    @Test("AX rejects sheets, helpers, minimized and unverifiable windows and falls back to main lazily")
    func standardWindowAndFallback() {
        #expect(AXWindowProbeResult.acceptsWindow(pid: 1, targetPID: 1, hasWindowRole: true,
                                                 hasStandardSubrole: true, minimized: false))
        for (owner, window, standard, minimized): (Int32, Bool, Bool, Bool?) in [
            (2, true, true, false), (1, false, true, false), (1, true, false, false),
            (1, true, true, true), (1, true, true, nil),
        ] {
            #expect(!AXWindowProbeResult.acceptsWindow(pid: owner, targetPID: 1, hasWindowRole: window,
                                                      hasStandardSubrole: standard, minimized: minimized))
        }
        var reads = 0
        func main() -> AXWindowProbeResult { reads += 1; return .window(frame) }
        #expect(AXWindowProbeResult.focusedOrMain(.window(frame), main: main) == .window(frame))
        #expect(reads == 0)
        #expect(AXWindowProbeResult.focusedOrMain(.none, main: main) == .window(frame))
        #expect(AXWindowProbeResult.focusedOrMain(.failed, main: main) == .window(frame))
        #expect(AXWindowProbeResult.focusedOrMain(.failed, main: { .none }) == .failed)
        #expect(reads == 2)
    }
}
