import AppKit
import MikoPetCore
import SwiftUI
import MikoVideoCore
@testable import MikoVideo

// Standalone native-window probe. Pass a verified video pack directory.
@main @MainActor
struct SettingsWindowProbe {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.prohibited)
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let manifest = try VideoPackManifest.load(in: root)
        let pack = ResolvedVideoPack(root: root, source: .bundled, manifest: manifest)
        let items = VideoPreviewCatalog(slots: manifest.slots)
        let item = items.items.first { $0.slot == .idle }!
        func settings() -> SettingsWindowController {
            let model = SettingsViewModel(snapshot: snapshot(catalog: items)) { _ in }
            return SettingsWindowController(model: model, screen: NSScreen.main, previousFrame: nil)
        }
        let controller = settings()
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
        func key(_ window: NSWindow, close: Bool) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: close ? .command : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: close ? "w" : "\u{1b}", charactersIgnoringModifiers: close ? "w" : "\u{1b}", isARepeat: false,
                keyCode: close ? 13 : 53)!
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
        let sidebarHost = split.splitViewItems[0].viewController as! NSHostingController<SettingsSidebar>
        precondition(sidebarHost.rootView.thumbnail != nil)
        for responder in responders {
            precondition(window.makeFirstResponder(responder) && window.firstResponder === responder)
            key(window, close: false)
            precondition(!closed && window.contentViewController === split)
            print("Settings Escape: \(type(of: responder)) preserved")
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
                let state = snapshot(catalog: items, language: language)
                controller.update(state)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05))
                precondition(host.rootView.page == page && table.selectedRow == row)
                precondition(window.title == state.strings[page.title] && window.frame == initialFrame)
                print("row=\(row) language=\(language.rawValue) title=\(window.title)")
            }
        }
        for close in [false, true] {
            controller.showPreview(item, pack: pack, suspended: false)
            let preview = controller.preview!, stage = preview.window!
            precondition((window.screen ?? NSScreen.main)!.visibleFrame.contains(stage.frame))
            for backdrop in PreviewBackdrop.allCases {
                preview.setBackdrop(backdrop)
                precondition(stage.isOpaque == (backdrop != .transparent))
                precondition(stage.backgroundColor!.alphaComponent == (backdrop == .transparent ? 0 : 1))
                if backdrop != .transparent {
                    let white = stage.backgroundColor!.usingColorSpace(.deviceRGB)!.redComponent
                    precondition(backdrop == .light ? white > 0.9 : white < 0.2)
                }
            }
            let deadline = Date(timeIntervalSinceNow: 5)
            while !preview.video.isPlaybackActive && Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02)) }
            precondition(preview.video.isPlaybackActive)
            key(stage, close: close)
            precondition(controller.preview == nil && preview.video.slotCount == 0 && !closed)
            print("Preview \(close ? "Command-W" : "Escape"): closed, slots=0; settings preserved; backgrounds and placement passed")
        }
        for index in 0..<4 {
            let next = settings(), w = next.window!
            w.contentView?.layoutSubtreeIfNeeded()
            let split = w.contentViewController as! NSSplitViewController
            let side = split.splitViewItems[0].viewController.view, detail = split.splitViewItems[1].viewController.view
            let targets: [NSResponder] = [w, descendant(in: side, matching: { $0 is NSTableView })!,
                                          detail, descendant(in: detail, matching: { $0 is NSScroller })!]
            next.showPreview(item, pack: pack, suspended: false)
            let video = next.preview!.video
            var didClose = false
            next.onClose = { _ in didClose = true }
            precondition(w.makeFirstResponder(targets[index]) && w.firstResponder === targets[index])
            key(w, close: true)
            precondition(didClose && next.preview == nil && video.slotCount == 0)
            print("Settings Command-W: \(type(of: targets[index])) closed both windows, slots=0")
        }
        window.close()
        precondition(closed)
    }

    private static func descendant(in view: NSView, matching: (NSView) -> Bool) -> NSView? {
        if matching(view) { return view }
        for child in view.subviews {
            if let match = descendant(in: child, matching: matching) { return match }
        }
        return nil
    }

    private static func snapshot(catalog: VideoPreviewCatalog, language: ResolvedLanguage = .en) -> SettingsSnapshot {
        SettingsSnapshot(strings: AppStrings(language: language), language: .system, mode: .dockToOrca, size: .medium,
                         manuallyHidden: false, scope: .allWorkspaces, syncPaused: false,
                         syncStatus: .paused, baseState: .idle, displayedState: .idle, catalog: catalog, preview: nil, packName: "Miko", packPath: nil,
                         packSource: .bundled, packError: nil, canRestore: false, tempo: .lively, bubbles: true,
                         keyboardEnabled: false, keyboardStatus: .off, keyboardPathHint: false,
                         axEnabled: false, axStatus: .off, axPathHint: false, audioHintEnabled: true,
                         hasGreetingHistory: false, journal: .init())
    }
}
