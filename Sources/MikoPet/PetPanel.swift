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
        spriteLayer.isHidden = next != nil
        badgeLayer.isHidden = next != nil || currentBadge == nil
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

    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onPanelPointerEntered: (() -> Void)?
    var onHoverEnter: (() -> Void)?
    var onHoverExit: (() -> Void)?
    var onDragBegan: ((Double, CGPoint, Double) -> Void)?
    var onDragMoved: ((CGPoint, Double, Double) -> Void)?
    var onDragEnded: ((CGPoint) -> Void)?
    var onRequestContextMenu: (() -> NSMenu)?
    var screenMouseLocation: () -> CGPoint = { NSEvent.mouseLocation }

    private let spriteLayer = CALayer()
    private var spriteOffset = CGPoint.zero
    private let badgeLayer = CALayer()
    private var badgeImageCache: [PetBadge: CGImage] = [:]
    private var currentBadge: PetBadge?

    var manifest: AnimationManifest?
    private var hoverImage: CGImage?
    private(set) var displayedState: PetStateName = .idle
    private var trackingArea: NSTrackingArea?
    private(set) var isTrackingLeftMouse = false
    var allowsDragging = true
    private var didStartDragging = false
    private var dragStartScreenPoint: CGPoint = .zero
    private var dragStartWindowOrigin: CGPoint = .zero
    private var gripFraction = CGPoint.zero
    private var lastDirectionAnchorX: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let rootLayer = CALayer()
        rootLayer.backgroundColor = NSColor.clear.cgColor
        self.layer = rootLayer
        self.wantsLayer = true
        registerForDraggedTypes([.fileURL])

        let noImplicitAnimations: [String: CAAction] = [
            "contents": NSNull(),
            "bounds": NSNull(),
            "position": NSNull(),
            "frame": NSNull(),
            "hidden": NSNull(),
        ]

        spriteLayer.frame = NSRect(origin: .zero, size: frameRect.size)
        spriteLayer.contentsGravity = .resizeAspect
        spriteLayer.magnificationFilter = .linear
        spriteLayer.minificationFilter = .trilinear
        spriteLayer.actions = noImplicitAnimations
        rootLayer.addSublayer(spriteLayer)

        badgeLayer.contentsGravity = .resizeAspect
        badgeLayer.magnificationFilter = .linear
        badgeLayer.minificationFilter = .trilinear
        badgeLayer.actions = noImplicitAnimations
        badgeLayer.isHidden = true
        rootLayer.addSublayer(badgeLayer)
        updateBadgeFrame()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.frame = bounds.offsetBy(dx: spriteOffset.x, dy: spriteOffset.y)
        updateBadgeFrame()
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        spriteLayer.contentsScale = scale
        badgeLayer.contentsScale = scale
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

    func setRenderingMode(_ mode: SpriteRenderingMode) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        switch mode {
        case .pixelated:
            spriteLayer.magnificationFilter = .nearest
            spriteLayer.minificationFilter = .nearest
        case .smooth:
            spriteLayer.magnificationFilter = .linear
            spriteLayer.minificationFilter = .trilinear
        }
        CATransaction.commit()
    }

    func setBadgeImages(_ images: [PetBadge: CGImage]) {
        badgeImageCache = images
        if let currentBadge { badgeLayer.contents = renderedBadgeImage(for: currentBadge) }
    }

    func update(frameImage: CGImage?, state: PetStateName, badge: PetBadge?, spriteOffset: CGPoint = .zero) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        spriteLayer.frame = bounds.offsetBy(dx: spriteOffset.x, dy: spriteOffset.y)
        self.spriteOffset = spriteOffset
        spriteLayer.contents = frameImage
        hoverImage = frameImage
        displayedState = state
        if currentBadge != badge {
            currentBadge = badge
            if let badge {
                badgeLayer.contents = renderedBadgeImage(for: badge)
                badgeLayer.isHidden = false
                updateBadgeFrame()
            } else {
                badgeLayer.isHidden = true
                badgeLayer.contents = nil
            }
        }
        CATransaction.commit()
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

    private func trackHead(at point: CGPoint, pointerEvent: Bool = false) {
        guard !didStartDragging else { return }
        let zone = video?.zone(at: point)
        if let zone { onVideoZoneHover?(zone) }
        if !(zone.map { $0 == .head } ?? isPointInHead(at: point)) {
            onHoverExit?()
            if pointerEvent && !isTrackingLeftMouse { onPanelPointerEntered?() }
        } else if !isTrackingLeftMouse {
            onHoverEnter?()
        }
    }

    private func isPointInHead(at point: CGPoint) -> Bool {
        let frame = spriteLayer.frame
        guard frame.contains(point), let image = hoverImage else { return false }
        let x = (point.x - frame.minX) / frame.width
        let y = (frame.maxY - point.y) / frame.height
        let region = manifest?.resolvedHeadHitRegion(for: displayedState) ?? .fallback(for: displayedState)
        guard region.contains(normalizedPoint: CGPoint(x: x, y: y)),
              let pixel = image.cropping(to: CGRect(x: floor(x * CGFloat(image.width)),
                                                    y: floor(y * CGFloat(image.height)), width: 1, height: 1))
        else { return false }

        // Test the displayed HEIC's alpha so space between the ears and around the hair stays inert.
        var rgba = [UInt8](repeating: 0, count: 4)
        rgba.withUnsafeMutableBytes { bytes -> Void in
            let ctx = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
            ctx?.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return rgba[3] >= 128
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
        if let video {
            pressedZone = video.zone(at: local)
            guard pressedZone != .transparent else { return }
            video.playClickSquash()
        }
        isTrackingLeftMouse = true
        didStartDragging = false
        dragStartScreenPoint = screenMouseLocation()
        trackHead(at: local)
        gripFraction = CGPoint(x: local.x / bounds.width, y: 1 - local.y / bounds.height)
        dragStartWindowOrigin = window.frame.origin
        lastDirectionAnchorX = dragStartScreenPoint.x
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
            guard allowsDragging else {
                cancelActiveDrag()
                return
            }
            didStartDragging = true
            lastDirectionAnchorX = currentPoint.x
            onDragBegan?(Double(totalDX), gripFraction, Double(currentPoint.x))
        }

        let proposedOrigin = CGPoint(
            x: dragStartWindowOrigin.x + totalDX,
            y: dragStartWindowOrigin.y + totalDY
        )
        let incrementalDX = Double(currentPoint.x - lastDirectionAnchorX)
        if abs(incrementalDX) >= PetStateController.defaultDirectionDeadzone {
            lastDirectionAnchorX = currentPoint.x
        }
        onDragMoved?(proposedOrigin, incrementalDX, Double(currentPoint.x))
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
        } else if video != nil {
            onVideoClick?(pressedZone)
        } else {
            onSingleClick?()
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        presentContextMenu(with: event)
    }

    private func presentContextMenu(with event: NSEvent) {
        guard let menu = onRequestContextMenu?() else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    private func updateBadgeFrame() {
        let side = max(20, min(36, round(bounds.width * 0.24)))
        let insetX = max(4, round(bounds.width * 0.08))
        let insetY = max(4, round(bounds.height * 0.08))
        // Non-flipped AppKit coordinates: top-right corner is (maxX - side - insetX, maxY - side - insetY).
        badgeLayer.frame = CGRect(
            x: bounds.maxX - side - insetX,
            y: bounds.maxY - side - insetY,
            width: side,
            height: side
        )
    }

    private func renderedBadgeImage(for badge: PetBadge) -> CGImage? {
        if let cached = badgeImageCache[badge] {
            return cached
        }

        let px = 64
        let size = NSSize(width: px, height: px)
        let image = NSImage(size: size, flipped: false) { _ in
            let rect = NSRect(x: 4, y: 4, width: px - 8, height: px - 8)
            let circle = NSBezierPath(ovalIn: rect)

            let fillColor: NSColor
            let symbol: String
            switch badge {
            case .waiting:
                fillColor = NSColor(calibratedRed: 0.96, green: 0.68, blue: 0.14, alpha: 0.96)
                symbol = "?"
            case .failed:
                fillColor = NSColor(calibratedRed: 0.90, green: 0.25, blue: 0.25, alpha: 0.96)
                symbol = "!"
            case .review:
                fillColor = NSColor(calibratedRed: 0.16, green: 0.72, blue: 0.52, alpha: 0.96)
                symbol = "★"
            case .running:
                fillColor = NSColor(calibratedRed: 0.20, green: 0.56, blue: 0.94, alpha: 0.96)
                symbol = "⋯"
            }

            fillColor.setFill()
            circle.fill()

            NSColor(calibratedWhite: 1.0, alpha: 0.95).setStroke()
            circle.lineWidth = 4
            circle.stroke()

            let font = NSFont.systemFont(ofSize: 34, weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: NSColor.white,
            ]
            let attrString = NSAttributedString(string: symbol, attributes: attrs)
            let textSize = attrString.size()
            let textOrigin = NSPoint(
                x: (CGFloat(px) - textSize.width) * 0.5,
                y: (CGFloat(px) - textSize.height) * 0.5 - 1
            )
            attrString.draw(at: textOrigin)
            return true
        }

        var proposed = NSRect(origin: .zero, size: size)
        guard let cgImage = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
            return nil
        }
        badgeImageCache[badge] = cgImage
        return cgImage
    }
}
