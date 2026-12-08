import AppKit
import SwiftUI
import MikoVideoCore
import MikoPetCore

@MainActor
class SettingsWindow: NSWindow {
    var visibilityChanged: (() -> Void)?

    private lazy var closeShortcut: NSMenu = {
        let menu = NSMenu()
        let close = menu.addItem(withTitle: "MikoPet", action: #selector(performClose(_:)), keyEquivalent: "w")
        close.target = self
        return menu
    }()

    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        visibilityChanged?()
    }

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
    let preview: ActionPreviewController
    var onFocus: () -> Void = {}
    var onPageChanged: () -> Void = {}
    var onPreviewChanged: () -> Void = {}
    var onClose: (CGRect) -> Void = { _ in }
    private(set) var currentPage: SettingsPage = .general
    private var pack: ResolvedVideoPack?
    private var hadFocus = false
    private let sidebarItem: NSSplitViewItem
    private let detail: NSHostingController<SettingsDetail>
    private let isWindowUnoccluded: @MainActor (NSWindow) -> Bool
    nonisolated(unsafe) private var appObservers: [NSObjectProtocol] = []

    init(model: SettingsViewModel, pack: ResolvedVideoPack? = nil, suspended: Bool = false,
         screen: NSScreen?, previousFrame: CGRect?,
         isWindowUnoccluded: @escaping @MainActor (NSWindow) -> Bool = { $0.occlusionState.contains(.visible) }) {
        self.model = model
        self.pack = pack
        self.isWindowUnoccluded = isWindowUnoccluded
        preview = ActionPreviewController(tempo: model.snapshot.tempo, bubbles: model.snapshot.bubbles, suspended: suspended)
        let window = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
        detail = NSHostingController(rootView: SettingsDetail(model: model, preview: preview, page: .general))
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
        var handleSelect: ((SettingsPage) -> Void)?
        let sidebar = NSHostingController(rootView: SettingsSidebar(model: model, thumbnail: thumbnail) { page in
            handleSelect?(page)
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
        window.appearance = model.snapshot.appearance.nsAppearance
        window.collectionBehavior = [.moveToActiveSpace]
        window.level = .normal
        let screens = NSScreen.screens
        let restoredScreen = previousFrame.flatMap { frame in
            screens.first { $0.frame.contains(CGPoint(x: frame.midX, y: frame.midY)) }
        }
        let bounds = (restoredScreen ?? screen ?? NSScreen.main)?.visibleFrame
            ?? CGRect(x: 0, y: 0, width: 860, height: 540)
        window.contentViewController = split
        super.init(window: window)
        handleSelect = { [weak self] page in self?.selectPage(page) }
        window.visibilityChanged = { [weak self] in self?.syncPreviewVisibility() }
        preview.onStateChanged = { [weak self] in self?.onPreviewChanged() }
        let toolbar = NSToolbar(identifier: "MikoPetSettings")
        toolbar.delegate = self
        window.toolbar = toolbar
        sizeWindow(window, in: bounds, origin: restoredScreen == nil ? nil : previousFrame?.origin)
        window.delegate = self
        for name in [NSApplication.didHideNotification, NSApplication.didUnhideNotification] {
            appObservers.append(NotificationCenter.default.addObserver(forName: name, object: NSApp, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.syncPreviewVisibility() }
            })
        }
    }

    required init?(coder: NSCoder) { fatalError("SettingsWindowController requires a model") }

    deinit {
        for observer in appObservers { NotificationCenter.default.removeObserver(observer) }
    }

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

    func selectPage(_ page: SettingsPage) {
        guard page != currentPage else { return }
        currentPage = page
        model.selectedPage = page
        detail.rootView = SettingsDetail(model: model, preview: preview, page: page)
        window?.title = model.snapshot.strings[page.title]
        if page == .animations {
            syncPreviewVisibility()
            preview.activate(pack: pack)
        } else {
            preview.deactivate()
        }
        onPageChanged()
    }

    func update(_ snapshot: SettingsSnapshot) {
        if snapshot.strings != model.snapshot.strings {
            window?.title = snapshot.strings[currentPage.title]
        }
        if snapshot.appearance != model.snapshot.appearance {
            window?.appearance = snapshot.appearance.nsAppearance
        }
        model.update(snapshot)
        preview.update(tempo: snapshot.tempo, bubbles: snapshot.bubbles)
    }

    private func sizeWindow(_ window: NSWindow, in bounds: CGRect, origin: CGPoint?, screenChanged: Bool = false) {
        let size = CGSize(width: min(860, bounds.width), height: min(540, bounds.height))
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
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        syncPreviewVisibility()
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
    func windowDidChangeOcclusionState(_ notification: Notification) { syncPreviewVisibility() }
    func windowDidMiniaturize(_ notification: Notification) { syncPreviewVisibility() }
    func windowDidDeminiaturize(_ notification: Notification) { syncPreviewVisibility() }

    func windowDidChangeScreen(_ notification: Notification) {
        if let window, let bounds = window.screen?.visibleFrame {
            sizeWindow(window, in: bounds, origin: window.frame.origin, screenChanged: true)
        }
    }

    func showPreview(_ item: VideoPreviewItem, pack: ResolvedVideoPack, suspended: Bool) {
        self.pack = pack
        preview.setSuspended(suspended)
        if currentPage != .animations {
            currentPage = .animations
            model.selectedPage = .animations
            detail.rootView = SettingsDetail(model: model, preview: preview, page: .animations)
            window?.title = model.snapshot.strings[.animations]
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        if window?.isVisible == false { window?.orderFront(nil) }
        syncPreviewVisibility()
        preview.select(item, pack: pack)
    }

    func replacePreviewPack(_ pack: ResolvedVideoPack?) {
        self.pack = pack
        syncPreviewVisibility()
        preview.replacePack(pack)
    }

    func closePreview() { preview.deactivate() }
    func setPreviewSuspended(_ suspended: Bool) { preview.setSuspended(suspended) }

    private func syncPreviewVisibility() {
        let visible = window.map {
            $0.isVisible && isWindowUnoccluded($0) && !$0.isMiniaturized && !NSApp.isHidden
        } ?? false
        preview.setWindowVisible(visible)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        for observer in appObservers { NotificationCenter.default.removeObserver(observer) }
        appObservers.removeAll()
        preview.close()
        window.delegate = nil
        onClose(window.frame)
        window.contentViewController = nil
    }
}
