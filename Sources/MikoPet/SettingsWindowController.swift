import AppKit
import SwiftUI
import MikoVideoCore
import MikoPetCore

@MainActor
class SettingsWindow: NSWindow {
    private lazy var closeShortcut: NSMenu = {
        let menu = NSMenu()
        let close = menu.addItem(withTitle: "MikoPet", action: #selector(performClose(_:)), keyEquivalent: "w")
        close.target = self
        return menu
    }()

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        closeShortcut.performKeyEquivalent(with: event) || super.performKeyEquivalent(with: event)
            || NSApp.mainMenu?.performKeyEquivalent(with: event) == true
    }

    override func keyDown(with event: NSEvent) { interpretKeyEvents([event]) }

    override func cancelOperation(_ sender: Any?) {}
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let model: SettingsViewModel
    var onFocus: () -> Void = {}
    var onPreviewChanged: () -> Void = {}
    private(set) var preview: ActionPreviewWindowController?
    var previewFrame: CGRect?
    var onClose: (CGRect) -> Void = { _ in }
    private var hadFocus = false
    private let sidebarItem: NSSplitViewItem
    private let detail: NSHostingController<SettingsDetail>

    init(model: SettingsViewModel, screen: NSScreen?, previousFrame: CGRect?) {
        self.model = model
        let window = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
        detail = NSHostingController(rootView: SettingsDetail(model: model, page: .general))
        let thumbnail: NSImage?
        if Bundle.main.bundleURL.pathExtension == "app" {
            thumbnail = NSApp.applicationIconImage ?? NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "MikoPet")
        } else {
            let candidates = VideoPackResolver(bundled: nil, packaged: false, searchFrom: [
                URL(fileURLWithPath: FileManager.default.currentDirectoryPath), Bundle.main.executableURL?.deletingLastPathComponent() ?? Bundle.main.bundleURL
            ]).development
            thumbnail = candidates.lazy.compactMap { NSImage(contentsOf: $0.deletingLastPathComponent().appendingPathComponent("AppIcon.png")) }.first
                ?? NSImage(systemSymbolName: "pawprint.fill", accessibilityDescription: "MikoPet")
        }
        let sidebar = NSHostingController(rootView: SettingsSidebar(model: model, thumbnail: thumbnail) { [weak detail, weak window] page in
            detail?.rootView = SettingsDetail(model: model, page: page)
            window?.title = model.snapshot.strings[page.title]
        })
        sidebar.sizingOptions = []
        detail.sizingOptions = []
        let split = NSSplitViewController()
        split.splitView.isVertical = true
        sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebar)
        sidebarItem.canCollapse = false
        split.addSplitViewItem(sidebarItem)
        let detailItem = NSSplitViewItem(viewController: detail)
        detailItem.titlebarSeparatorStyle = .none
        if #available(macOS 26.0, *) { detailItem.automaticallyAdjustsSafeAreaInsets = true }
        split.addSplitViewItem(detailItem)

        window.isReleasedWhenClosed = false
        window.title = model.snapshot.strings[.general]
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        window.collectionBehavior = [.moveToActiveSpace]
        window.level = .normal
        let screens = NSScreen.screens
        let restoredScreen = previousFrame.flatMap { frame in
            screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
        }
        let bounds = (restoredScreen ?? screen ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 660, height: 500)
        window.contentViewController = split
        super.init(window: window)
        let toolbar = NSToolbar(identifier: "MikoPetSettings")
        toolbar.delegate = self
        window.toolbar = toolbar
        sizeWindow(window, in: bounds, origin: restoredScreen == nil ? nil : previousFrame?.origin)
        window.delegate = self
    }

    required init?(coder: NSCoder) { fatalError("SettingsWindowController requires a model") }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        guard identifier == .sidebarTrackingSeparator,
              let split = window?.contentViewController as? NSSplitViewController else { return nil }
        return NSTrackingSeparatorToolbarItem(identifier: identifier, splitView: split.splitView, dividerIndex: 0)
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.sidebarTrackingSeparator]
    }

    func update(_ snapshot: SettingsSnapshot) {
        if snapshot.strings != model.snapshot.strings {
            window?.title = snapshot.strings[detail.rootView.page.title]
        }
        model.update(snapshot)
        preview?.update(strings: snapshot.strings, tempo: snapshot.tempo, bubbles: snapshot.bubbles)
    }

    private func sizeWindow(_ window: NSWindow, in bounds: CGRect, origin: CGPoint?, screenChanged: Bool = false) {
        let size = CGSize(width: min(660, bounds.width), height: min(500, bounds.height))
        if screenChanged && size == window.frame.size { return }
        let width = min(196, floor(size.width * 0.35))
        sidebarItem.minimumThickness = 0
        sidebarItem.maximumThickness = width
        sidebarItem.minimumThickness = width
        let x = origin?.x ?? bounds.midX - size.width / 2
        let y = origin?.y ?? bounds.midY - size.height / 2
        window.setFrame(CGRect(x: min(max(bounds.minX, x), bounds.maxX - size.width),
                               y: min(max(bounds.minY, y), bounds.maxY - size.height),
                               width: size.width, height: size.height), display: window.isVisible)
    }

    func present() {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        focusChanged()
    }

    func focusChanged() {
        if !NSApp.isActive { hadFocus = false; return }
        guard !hadFocus, window?.isKeyWindow == true, window?.isVisible == true else { return }
        hadFocus = true
        onFocus()
    }

    func windowDidBecomeKey(_ notification: Notification) { focusChanged() }
    func windowDidResignKey(_ notification: Notification) { focusChanged() }
    func windowDidChangeScreen(_ notification: Notification) {
        if let window, let bounds = window.screen?.visibleFrame {
            sizeWindow(window, in: bounds, origin: window.frame.origin, screenChanged: true)
        }
    }

    func showPreview(_ item: VideoPreviewItem, pack: ResolvedVideoPack, suspended: Bool) {
        guard let window else { return }
        if let preview {
            preview.select(item, pack: pack)
            preview.present()
        } else {
            let controller = ActionPreviewWindowController(item: item, pack: pack, settings: model.snapshot,
                beside: window, previousFrame: previewFrame, suspended: suspended)
            controller.onClose = { [weak self] frame in
                self?.previewFrame = frame
                self?.preview = nil
                self?.onPreviewChanged()
            }
            preview = controller
            controller.present()
        }
        onPreviewChanged()
    }

    func replacePreviewPack(_ pack: ResolvedVideoPack) {
        guard let preview else { return }
        let items = VideoPreviewCatalog(slots: pack.manifest.slots).items
        if let item = items.first(where: { $0.id == preview.state.item.id }) ?? items.first(where: { $0.slot == .idle }) {
            preview.select(item, pack: pack)
        }
    }

    func closePreview() { preview?.close() }
    func setPreviewSuspended(_ suspended: Bool) { preview?.setSuspended(suspended) }

    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        closePreview()
        window.delegate = nil
        onClose(window.frame)
        window.contentViewController = nil
    }
}
