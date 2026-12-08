import AppKit
import CoreGraphics
import Foundation
import MikoPetCore
import MikoVideo
import MikoVideoCore

@MainActor
class PetPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isReleasedWhenClosed = false
        level = .floating
        hidesOnDeactivate = false
        isMovable = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PetContentView: NSView {
    private(set) var video: VideoPetView?
    var onVideoZoneHover: ((VideoTouchZone) -> Void)?
    var onVideoClick: ((VideoTouchZone) -> Void)?
    var onDrop: ((URL) -> Void)?
    private var pressedZone = VideoTouchZone.transparent

    func installVideo(_ next: VideoPetView?) {
        video?.unload()
        video?.removeFromSuperview()
        video = next
        if let next {
            next.frame = bounds
            next.autoresizingMask = [.width, .height]
            addSubview(next)
        }
    }

    private func droppedFile(_ sender: NSDraggingInfo) -> URL? {
        guard let urls = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self],
              options: [.urlReadingFileURLsOnly: true]) as? [URL], urls.count == 1, let url = urls.first else { return nil }
        if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            return URL(fileURLWithPath: url.path, isDirectory: true)
        }
        return ["mov", "mp4"].contains(url.pathExtension.lowercased()) ? url : nil
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { droppedFile(sender) == nil ? [] : .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let file = droppedFile(sender), let onDrop else { return false }
        onDrop(file)
        return true
    }

    var onDoubleClick: (() -> Void)?
    var onPanelPointerEntered: (() -> Void)?
    var onHoverEnter: (() -> Void)?
    var onHoverExit: (() -> Void)?
    var onDragBegan: ((Double, CGPoint, Double) -> Void)?
    var onDragMoved: ((CGPoint, Double) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?
    var onRequestContextMenu: (() -> NSMenu)?
    var screenMouseLocation: () -> CGPoint = { NSEvent.mouseLocation }

    private var trackingArea: NSTrackingArea?
    private var headHoverSuppressedAt: CGPoint?
    private(set) var isTrackingLeftMouse = false
    private var didStartDragging = false
    private var dragStartScreenPoint: CGPoint = .zero
    private var dragStartWindowOrigin: CGPoint = .zero
    private var gripFraction = CGPoint.zero

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let rootLayer = CALayer()
        rootLayer.backgroundColor = NSColor.clear.cgColor
        self.layer = rootLayer
        self.wantsLayer = true
        registerForDraggedTypes([.fileURL])

    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    func cancelActiveDrag() {
        isTrackingLeftMouse = false
        didStartDragging = false
    }

    override func mouseEntered(with event: NSEvent) {
        trackHead(at: convert(event.locationInWindow, from: nil), pointerEvent: true)
    }

    override func mouseMoved(with event: NSEvent) {
        trackHead(at: convert(event.locationInWindow, from: nil), pointerEvent: true)
    }

    func refreshHeadHover() {
        guard let window else { return }
        trackHead(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    func suppressHeadHoverUntilPointerMoves() {
        // AppKit can restore tracking at the same pointer position when a menu closes.
        headHoverSuppressedAt = window.map { $0.convertPoint(toScreen: $0.mouseLocationOutsideOfEventStream) }
    }

    private func trackHead(at point: CGPoint, pointerEvent: Bool = false) {
        guard !didStartDragging else { return }
        if let heldPoint = headHoverSuppressedAt, pointerEvent, let window,
           window.convertPoint(toScreen: convert(point, to: nil)) != heldPoint {
            headHoverSuppressedAt = nil
        }
        let zone = video?.zone(at: point)
        if let zone { onVideoZoneHover?(zone) }
        if zone != .head {
            onHoverExit?()
            if pointerEvent && !isTrackingLeftMouse { onPanelPointerEntered?() }
        } else if !isTrackingLeftMouse && headHoverSuppressedAt == nil {
            onHoverEnter?()
        }
    }

    override func mouseExited(with event: NSEvent) {
        onHoverExit?()
    }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            presentContextMenu(with: event)
            return
        }
        guard let window else { return }
        let local = convert(event.locationInWindow, from: nil)
        guard let video else { return }
        pressedZone = video.zone(at: local)
        guard pressedZone != .transparent else { return }
        video.playClickSquash()
        isTrackingLeftMouse = true
        didStartDragging = false
        dragStartScreenPoint = screenMouseLocation()
        trackHead(at: local)
        gripFraction = CGPoint(x: local.x / bounds.width, y: 1 - local.y / bounds.height)
        dragStartWindowOrigin = window.frame.origin
    }

    override func mouseDragged(with event: NSEvent) {
        guard isTrackingLeftMouse, window != nil else { return }
        let currentPoint = screenMouseLocation()
        let totalDX = currentPoint.x - dragStartScreenPoint.x
        let totalDY = currentPoint.y - dragStartScreenPoint.y

        if !didStartDragging {
            let distance = hypot(Double(totalDX), Double(totalDY))
            guard distance >= PetStateController.defaultDragThreshold else {
                trackHead(at: convert(event.locationInWindow, from: nil))
                return
            }
            didStartDragging = true
            onDragBegan?(Double(totalDX), gripFraction, Double(currentPoint.x))
        }

        let proposedOrigin = CGPoint(
            x: dragStartWindowOrigin.x + totalDX,
            y: dragStartWindowOrigin.y + totalDY
        )
        onDragMoved?(proposedOrigin, Double(currentPoint.x))
    }

    override func mouseUp(with event: NSEvent) {
        guard isTrackingLeftMouse else { return }
        isTrackingLeftMouse = false

        if didStartDragging {
            didStartDragging = false
            let finalOrigin = window?.frame.origin ?? dragStartWindowOrigin
            onDragEnded?(finalOrigin)
            return
        }

        if event.clickCount >= 2 {
            onDoubleClick?()
        } else {
            onVideoClick?(pressedZone)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        presentContextMenu(with: event)
    }

    private func presentContextMenu(with event: NSEvent) {
        guard let menu = onRequestContextMenu?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}
