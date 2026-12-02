import AppKit
@preconcurrency import var ApplicationServices.kAXTrustedCheckOptionPrompt
import func ApplicationServices.AXIsProcessTrusted
import func ApplicationServices.AXIsProcessTrustedWithOptions
import Carbon.HIToolbox
import CoreGraphics

@MainActor
enum PrivacyPermissions {
    static func hasInputMonitoring() -> Bool { CGPreflightListenEventAccess() }
    static func requestInputMonitoring() { _ = CGRequestListenEventAccess() }
    static func isSecureInputEnabled() -> Bool { IsSecureEventInputEnabled() }
    static func hasAccessibility() -> Bool { AXIsProcessTrusted() }

    static func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        _ = AXIsProcessTrustedWithOptions(options as CFDictionary)
    }

    @discardableResult
    static func openInputMonitoringSettings() -> Bool { openPrivacyPane("Privacy_ListenEvent") }

    @discardableResult
    static func openAccessibilitySettings() -> Bool { openPrivacyPane("Privacy_Accessibility") }

    private static func openPrivacyPane(_ pane: String) -> Bool {
        let workspace = NSWorkspace.shared
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)"),
           workspace.open(url) { return true }
        if let settings = workspace.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            _ = workspace.open(settings)
        }
        return false
    }
}
