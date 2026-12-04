import AppKit
import SwiftUI
import MikoPetCore

@MainActor
private final class SettingsWindow: NSWindow {
    var endPreview: (() -> Void)?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        super.performKeyEquivalent(with: event) || NSApp.mainMenu?.performKeyEquivalent(with: event) == true
    }

    override func keyDown(with event: NSEvent) {
        interpretKeyEvents([event])
    }

    override func cancelOperation(_ sender: Any?) {
        endPreview?()
    }
}

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate {
    let model: SettingsViewModel
    var onContextChange: (_ regainedFocus: Bool) -> Void = { _ in }
    var onMove: () -> Void = {}
    var onClose: (CGRect) -> Void = { _ in }
    private var hadFocus = false
    private let sidebarItem: NSSplitViewItem
    private let detail: NSHostingController<SettingsDetail>

    /// Copy the already decoded launch frame so a sidebar icon cannot retain an evicted sprite sheet.
    static func thumbnail(from image: CGImage?) -> CGImage? {
        guard let image, let context = CGContext(data: nil, width: 72, height: 72, bitsPerComponent: 8,
                                                 bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = 72 / CGFloat(max(image.width, image.height))
        let width = CGFloat(image.width) * scale, height = CGFloat(image.height) * scale
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: (72 - width) / 2, y: (72 - height) / 2, width: width, height: height))
        return context.makeImage()
    }

    init(model: SettingsViewModel, thumbnail: CGImage?, screen: NSScreen?, previousFrame: CGRect?) {
        self.model = model
        let window = SettingsWindow(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView],
                                    backing: .buffered, defer: false)
        detail = NSHostingController(rootView: SettingsDetail(model: model, page: .general))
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
        window.endPreview = { [weak model] in
            if let model, model.snapshot.preview != nil { model.send(.endPreview) }
        }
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

    var anchor: SettingsWindowAnchor? {
        guard let window, let screen = window.screen else { return nil }
        return SettingsWindowAnchor(window: window.frame, screen: screen.visibleFrame, appActive: NSApp.isActive,
                                    windowKey: window.isKeyWindow, visible: window.isVisible, onActiveSpace: window.isOnActiveSpace)
    }

    func present() {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        focusChanged()
    }

    func focusChanged() {
        let focused = anchor != nil
        guard focused != hadFocus else { return }
        hadFocus = focused
        onContextChange(focused)
    }

    func windowDidBecomeKey(_ notification: Notification) { focusChanged() }
    func windowDidResignKey(_ notification: Notification) { focusChanged() }
    func windowDidMove(_ notification: Notification) { onMove() }
    func windowDidChangeScreen(_ notification: Notification) {
        if let window, let bounds = window.screen?.visibleFrame {
            sizeWindow(window, in: bounds, origin: window.frame.origin, screenChanged: true)
        }
        onContextChange(false)
    }

    func windowWillClose(_ notification: Notification) {
        guard let window else { return }
        window.delegate = nil
        onClose(window.frame)
        window.contentViewController = nil
    }
}
