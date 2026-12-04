import AppKit
import MikoPetCore
import SwiftUI

// Standalone AppKit probe. Compile with SettingsView.swift, SettingsWindowController.swift and MikoPetCore.
@main @MainActor
struct SettingsWindowProbe {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let manifest = try AssetResolver.loadAssets(in: URL(fileURLWithPath: CommandLine.arguments[1])).manifest
        var ends = 0
        let model = SettingsViewModel(snapshot: snapshot(preview: nil), manifest: manifest) { command in
            if case .endPreview = command { ends += 1 }
        }
        let controller = SettingsWindowController(model: model, thumbnail: nil, screen: NSScreen.main, previousFrame: nil)
        guard let window = controller.window, let split = window.contentViewController as? NSSplitViewController else {
            fatalError("Missing settings window")
        }
        var closed = false
        controller.onClose = { _ in closed = true }
        window.contentView?.layoutSubtreeIfNeeded()
        let sidebar = split.splitViewItems[0].viewController.view
        let detail = split.splitViewItems[1].viewController.view
        guard let list = descendant(in: sidebar, matching: { $0 is NSTableView }),
              let scroller = descendant(in: detail, matching: { $0 is NSScroller }) else {
            fatalError("Missing sidebar list or detail scroller")
        }
        let responders: [NSResponder] = [window, list, detail, scroller]
        var failures = 0
        for responder in responders {
            for preview: PetStateName? in [.running, nil] {
                model.update(snapshot(preview: preview))
                window.contentView?.layoutSubtreeIfNeeded()
                guard window.makeFirstResponder(responder), window.firstResponder === responder else {
                    fatalError("Could not set actual first responder to \(type(of: responder))")
                }
                let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                             timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil,
                                             characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
                                             isARepeat: false, keyCode: 53)!
                let before = ends
                window.sendEvent(event)
                let delivered = ends - before
                print("\(type(of: responder)) preview=\(preview != nil) endPreview=\(delivered) closed=\(closed)")
                if delivered != (preview == nil ? 0 : 1) || closed || window.contentViewController !== split {
                    failures += 1
                }
            }
        }
        guard let toolbar = window.toolbar, toolbar.items.map(\.itemIdentifier) == [.sidebarTrackingSeparator],
              let separator = toolbar.items.first as? NSTrackingSeparatorToolbarItem,
              separator.splitView === split.splitView, separator.dividerIndex == 0,
              let table = list as? NSTableView, table.numberOfRows == SettingsPage.allCases.count + 1,
              let host = split.splitViewItems[1].viewController as? NSHostingController<SettingsDetail> else {
            fatalError("Missing native tracking separator or sidebar rows")
        }
        let header = table.convert(table.rect(ofRow: 0), to: nil)
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = window.standardWindowButton(type), !button.isHidden {
                precondition(header.maxY <= button.convert(button.bounds, to: nil).minY)
            }
        }
        let initialFrame = window.frame
        for (index, page) in SettingsPage.allCases.enumerated() {
            let row = index + 1
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            for language in [ResolvedLanguage.zhHans, .en] {
                let state = snapshot(preview: nil, language: language)
                controller.update(state)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                precondition(host.rootView.page == page && table.selectedRow == row)
                precondition(window.title == state.strings[page.title] && window.frame == initialFrame)
                print("row=\(row) language=\(language.rawValue) title=\(window.title)")
            }
        }
        window.close()
        guard failures == 0 && closed else { exit(1) }
    }

    private static func descendant(in view: NSView, matching: (NSView) -> Bool) -> NSView? {
        if matching(view) { return view }
        for child in view.subviews {
            if let match = descendant(in: child, matching: matching) { return match }
        }
        return nil
    }

    private static func snapshot(preview: PetStateName?, language: ResolvedLanguage = .en) -> SettingsSnapshot {
        SettingsSnapshot(strings: AppStrings(language: language), language: .system, mode: .dockToOrca, size: .medium,
                         manuallyHidden: false, temporary: false, scope: .allWorkspaces, syncPaused: false,
                         syncStatus: .paused, baseState: .idle, displayedState: preview ?? .idle, preview: preview,
                         keyboardEnabled: false, keyboardStatus: .off, keyboardPathHint: false,
                         axEnabled: false, axStatus: .off, axPathHint: false, audioHintEnabled: true,
                         hasGreetingHistory: false, journal: .init())
    }
}
