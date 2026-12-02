import CoreGraphics
import Foundation
import MikoPetCore

@MainActor
final class CGEventTapKeyboardDriver: KeyboardTapDriver {
    private struct Handlers {
        let onTap: @MainActor () -> Void
        let onTimeout: @MainActor () -> Void
        let onUserDisabled: @MainActor () -> Void
    }

    @MainActor private final class CallbackBox {
        var handlers: Handlers?
        init(_ handlers: Handlers) { self.handlers = handlers }
    }

    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var box: CallbackBox?
    private var watch: Timer?

    func isPermissionGranted() -> Bool { PrivacyPermissions.hasInputMonitoring() }
    func requestPermission() { PrivacyPermissions.requestInputMonitoring() }
    func isSecureInputEnabled() -> Bool { PrivacyPermissions.isSecureInputEnabled() }

    func startTap(onTap: @escaping @MainActor () -> Void,
                  onTimeoutDisabled: @escaping @MainActor () -> Void,
                  onUserInputDisabled: @escaping @MainActor () -> Void) -> Bool {
        guard tap == nil else { return true }
        let box = CallbackBox(Handlers(onTap: onTap, onTimeout: onTimeoutDisabled, onUserDisabled: onUserInputDisabled))
        let callback: CGEventTapCallBack = { _, type, event, context in
            if let context {
                MainActor.assumeIsolated {
                    let box = Unmanaged<CallbackBox>.fromOpaque(context).takeUnretainedValue()
                    switch type {
                    case .keyDown: DispatchQueue.main.async { [weak box] in box?.handlers?.onTap() }
                    case .tapDisabledByTimeout: DispatchQueue.main.async { [weak box] in box?.handlers?.onTimeout() }
                    case .tapDisabledByUserInput: DispatchQueue.main.async { [weak box] in box?.handlers?.onUserDisabled() }
                    default: break
                    }
                }
            }
            return Unmanaged.passUnretained(event)
        }
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                                          eventsOfInterest: 1 << CGEventType.keyDown.rawValue, callback: callback,
                                          userInfo: Unmanaged.passUnretained(box).toOpaque()) else { return false }
        guard let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
            CFMachPortInvalidate(tap)
            return false
        }
        self.tap = tap
        self.box = box
        self.source = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        return true
    }

    func reenableTap() -> Bool {
        guard let tap, CFMachPortIsValid(tap) else { return false }
        CGEvent.tapEnable(tap: tap, enable: true)
        return CGEvent.tapIsEnabled(tap: tap)
    }

    func stopTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CFMachPortInvalidate(tap) }
        box?.handlers = nil
        source = nil
        tap = nil
        box = nil
    }

    func startSecureInputWatch(interval: TimeInterval, onTick: @escaping @MainActor () -> Void) {
        guard watch == nil else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { _ in MainActor.assumeIsolated { onTick() } }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    func stopSecureInputWatch() {
        watch?.invalidate()
        watch = nil
    }
}
