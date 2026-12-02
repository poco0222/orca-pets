import ApplicationServices
import Foundation
import MikoPetCore

@MainActor
final class AXOrcaWindowDriver: OrcaAccessibilityDriver {
    @MainActor private final class ObserverBox {
        let onInvalidate: @MainActor () -> Void
        init(_ onInvalidate: @escaping @MainActor () -> Void) { self.onInvalidate = onInvalidate }
    }

    private let queue = DispatchQueue(label: "MikoPet.OrcaAX")
    private var observer: AXObserver?
    private var box: ObserverBox?

    func isPermissionGranted() -> Bool { PrivacyPermissions.hasAccessibility() }
    func requestPermission() { PrivacyPermissions.requestAccessibility() }

    func startObserver(pid: Int32, onInvalidate: @escaping @MainActor () -> Void) -> Bool {
        stopObserver()
        var newObserver: AXObserver?
        let result = AXObserverCreate(pid, { _, _, _, context in
            guard let context else { return }
            MainActor.assumeIsolated {
                let box = Unmanaged<ObserverBox>.fromOpaque(context).takeUnretainedValue()
                box.onInvalidate()
            }
        }, &newObserver)
        guard result == .success, let newObserver else { return false }
        let application = AXUIElementCreateApplication(pid)
        guard AXUIElementSetMessagingTimeout(application, 0.15) == .success else { return false }
        let box = ObserverBox(onInvalidate)
        let notifications = [
            kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowMovedNotification,
            kAXWindowResizedNotification, kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
        ]
        var registered = false
        for notification in notifications {
            let error = AXObserverAddNotification(newObserver, application, notification as CFString,
                                                  Unmanaged.passUnretained(box).toOpaque())
            if error == .success { registered = true }
        }
        guard registered else { return false }
        self.box = box
        observer = newObserver
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
        return true
    }

    func stopObserver() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        observer = nil
        box = nil
    }

    func probeFocusedOrMainWindow(pid: Int32, completion: @escaping @MainActor (AXWindowProbeResult) -> Void) {
        queue.async {
            let app = AXUIElementCreateApplication(pid)
            let result: AXWindowProbeResult
            if AXUIElementSetMessagingTimeout(app, 0.15) == .success {
                result = AXWindowProbeResult.focusedOrMain(Self.readWindow(kAXFocusedWindowAttribute, from: app, pid: pid)) {
                    Self.readWindow(kAXMainWindowAttribute, from: app, pid: pid)
                }
            } else {
                result = .failed
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    private struct MessagingFailure: Error {}

    nonisolated private static func attribute(_ name: String, of element: AXUIElement) throws -> CFTypeRef? {
        var value: CFTypeRef?
        switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
        case .success: return value
        case .noValue, .attributeUnsupported: return nil
        default: throw MessagingFailure()
        }
    }

    nonisolated private static func readWindow(_ name: String, from app: AXUIElement, pid: Int32) -> AXWindowProbeResult {
        do {
            guard let object = try attribute(name, of: app), CFGetTypeID(object) == AXUIElementGetTypeID() else { return .none }
            let window = object as! AXUIElement
            var owner: pid_t = 0
            guard AXUIElementSetMessagingTimeout(window, 0.15) == .success,
                  AXUIElementGetPid(window, &owner) == .success else { return .failed }
            let role = try attribute(kAXRoleAttribute, of: window) as? String
            let subrole = try attribute(kAXSubroleAttribute, of: window) as? String
            let minimized = try attribute(kAXMinimizedAttribute, of: window)
            guard let minimized, CFGetTypeID(minimized) == CFBooleanGetTypeID(),
                  AXWindowProbeResult.acceptsWindow(pid: owner, targetPID: pid, hasWindowRole: role == kAXWindowRole,
                                                    hasStandardSubrole: subrole == kAXStandardWindowSubrole,
                                                    minimized: minimized as? Bool) else { return .none }
            guard let position = try attribute(kAXPositionAttribute, of: window), CFGetTypeID(position) == AXValueGetTypeID(),
                  let size = try attribute(kAXSizeAttribute, of: window), CFGetTypeID(size) == AXValueGetTypeID() else { return .none }
            var point = CGPoint.zero
            var extent = CGSize.zero
            guard AXValueGetValue(position as! AXValue, .cgPoint, &point),
                  AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return .none }
            let frame = CGRect(origin: point, size: extent)
            return WindowPlacement.isValidOrcaWindowFrame(frame) ? .window(frame) : .none
        } catch {
            return .failed
        }
    }
}
