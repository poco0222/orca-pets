import AppKit
@preconcurrency import AVFoundation
import MikoMotion
import MikoVideoCore

@MainActor
public final class VideoPetView: NSView {
    @MainActor
    private final class Slot {
        let player = AVQueuePlayer()
        let layer = AVPlayerLayer()
        let command: VideoPlaybackCommand
        let root: URL
        var looper: AVPlayerLooper?
        var ready: NSKeyValueObservation?
        var itemChanged: NSKeyValueObservation?
        var looperStatus: NSKeyValueObservation?
        var end: NSObjectProtocol?
        weak var sampledItem: AVPlayerItem?
        var lastSample: CVPixelBuffer?
        var transform: CGAffineTransform?
        var loadTransform: Task<Void, Never>?

        init(root: URL, command: VideoPlaybackCommand) {
            self.command = command
            self.root = root
            let item = AVPlayerItem(url: root.appendingPathComponent(command.clipPath))
            let asset = item.asset
            loadTransform = Task { [weak self] in
                guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                      let transform = try? await track.load(.preferredTransform), !Task.isCancelled else { return }
                self?.transform = transform
            }
            player.isMuted = true
            player.actionAtItemEnd = command.shouldLoop ? .advance : .pause
            player.automaticallyWaitsToMinimizeStalling = false
            layer.videoGravity = .resizeAspect
            layer.backgroundColor = NSColor.clear.cgColor
            layer.opacity = 0
            if command.shouldLoop {
                let looper = AVPlayerLooper(player: player, templateItem: item)
                self.looper = looper
                looperStatus = looper.observe(\.status, options: [.initial, .new]) { @Sendable [weak self] _, _ in
                    self?.loopItemsChanged()
                }
                itemChanged = player.observe(\.currentItem, options: [.initial, .new]) { @Sendable [weak self] _, _ in
                    self?.loopItemsChanged()
                }
            } else {
                attachOutput(to: item)
                player.insert(item, after: nil)
                layer.player = player
            }
        }
        func stop() {
            loadTransform?.cancel()
            ready = nil; itemChanged = nil; looperStatus = nil
            if let end { NotificationCenter.default.removeObserver(end); self.end = nil }
            player.pause()
            looper?.disableLooping()
            looper = nil
            layer.player = nil
            player.removeAllItems()
            layer.removeFromSuperlayer()
            lastSample = nil
        }

        private nonisolated func loopItemsChanged() {
            if Thread.isMainThread {
                MainActor.assumeIsolated { attachOutput() }
            } else {
                DispatchQueue.main.async { [weak self] in self?.attachOutput() }
            }
        }

        private func attachOutput() {
            guard let replicas = looper?.loopingPlayerItems, !replicas.isEmpty else { return }
            for item in replicas where item.outputs.isEmpty { attachOutput(to: item) }
            // Let the layer decode its first frame only after the replicas have their sampling outputs.
            if layer.player == nil { layer.player = player }
        }

        private func attachOutput(to item: AVPlayerItem) {
            item.add(AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]))
        }

        func zone(at point: CGPoint, hitZones: VideoHitZones) -> VideoTouchZone {
            guard let item = player.currentItem, let output = item.outputs.first as? AVPlayerItemVideoOutput else { return .transparent }
            if sampledItem !== item { sampledItem = item; lastSample = nil }
            let time = output.itemTime(forHostTime: CACurrentMediaTime())
            if let pixel = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) {
                lastSample = pixel
            }
            guard let pixel = lastSample, CVPixelBufferLockBaseAddress(pixel, .readOnly) == kCVReturnSuccess else { return .transparent }
            defer { CVPixelBufferUnlockBaseAddress(pixel, .readOnly) }
            guard let address = CVPixelBufferGetBaseAddress(pixel) else { return .transparent }
            guard let transform else { return .transparent }
            let raw = CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(pixel), height: CVPixelBufferGetHeight(pixel))
            let display = raw.applying(transform).standardized.integral
            guard display.width > 0, display.height > 0 else { return .transparent }
            let rect = AVMakeRect(aspectRatio: display.size, insideRect: layer.bounds)
            guard rect.width > 0, rect.height > 0, rect.contains(point) else { return .transparent }
            let x = (point.x - rect.minX) / rect.width, y = (rect.maxY - point.y) / rect.height
            // Map the center of the displayed pixel so a rotated edge samples its own texel.
            let column = min(display.width - 1, floor(x * display.width))
            let row = min(display.height - 1, floor(y * display.height))
            let source = CGPoint(x: display.minX + column + 0.5, y: display.minY + row + 0.5)
                .applying(transform.inverted())
            guard raw.contains(source) else { return .transparent }
            let offset = Int(source.y) * CVPixelBufferGetBytesPerRow(pixel) + Int(source.x) * 4 + 3
            return hitZones.zone(x: x, y: y, alpha: address.load(fromByteOffset: offset, as: UInt8.self))
        }
    }

    private var slots: [Slot?] = [nil, nil]
    private var current: Int?
    private var pending: Int?
    private var prepared: Int?
    private var deferred: (VideoPlaybackCommand, URL)?
    private let canvas = CALayer()
    private let bubble = CATextLayer()
    private var visible = false
    private var sway = MikoSway()
    private var swayTimer: Timer?
    private var lastSwayTime = 0.0
    private var horizontalTravel = 0.0
    private var dragHeld = false
    private var lastDragMotion = 0.0
    private var dragIsStill: Bool { dragHeld && swayTimer == nil }
    public var successor: (() -> VideoPlaybackCommand?)?
    public var onFinished: ((VideoPlaybackCommand) -> Void)?
    public var hitZones = VideoHitZones()
    public var showsSpeechBubble = false { didSet { updateBubble() } }
    public var isPlaybackActive: Bool { visible && slots.contains { ($0?.player.rate ?? 0) > 0 } }
    var activeCommand: VideoPlaybackCommand? { current.flatMap { slots[$0]?.command } }
    var loopCount: Int { current.flatMap { slots[$0]?.looper?.loopCount } ?? 0 }
    var slotCount: Int { slots.compactMap { $0 }.count }
    var isSwayActive: Bool { swayTimer != nil }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(canvas)
        layer?.addSublayer(bubble)
        bubble.fontSize = 11; bubble.alignmentMode = .center
        bubble.foregroundColor = NSColor.white.cgColor
        bubble.backgroundColor = NSColor.black.withAlphaComponent(0.68).cgColor
        bubble.cornerRadius = 6; bubble.isHidden = true
        canvas.frame = bounds
    }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    public override var isOpaque: Bool { false }
    public override func hitTest(_ point: NSPoint) -> NSView? { nil }

    public override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        canvas.bounds = CGRect(origin: .zero, size: bounds.size)
        canvas.position = CGPoint(x: bounds.midX, y: bounds.midY)
        for slot in slots.compactMap({ $0 }) { slot.layer.frame = canvas.bounds }
        bubble.frame = CGRect(x: max(0,bounds.midX-32), y: bounds.maxY-17, width: 64, height: 16)
        bubble.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }

    public func play(_ command: VideoPlaybackCommand, root: URL) {
        guard visible else { deferred = (command, root); return }
        let index = current == 0 ? 1 : 0
        if prepared == index, slots[index]?.command == command, slots[index]?.root == root {
            prepared = nil
            pending = index
            revealIfReady()
            return
        }
        prepared = nil
        pending = index
        if let current, let old = slots[current] {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            old.layer.removeAllAnimations()
            old.layer.opacity = 1
            CATransaction.commit()
        }
        load(command, root: root, at: index)
    }

    public func prepareSuccessor() {
        guard visible, pending == nil, let current, let playing = slots[current],
              !playing.command.shouldLoop else { return }
        let spare = 1-current
        guard slots[spare] == nil || prepared == spare, let command = successor?(),
              slots[spare]?.command != command else { return }
        prepared = spare
        load(command, root: playing.root, at: spare)
    }

    private func load(_ command: VideoPlaybackCommand, root: URL, at index: Int) {
        slots[index]?.stop()
        let slot = Slot(root: root, command: command)
        slots[index] = slot
        slot.layer.frame = canvas.bounds
        canvas.addSublayer(slot.layer)
        if !command.shouldLoop {
            slot.end = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: slot.player.currentItem, queue: .main) { [weak self, weak slot] _ in
                MainActor.assumeIsolated {
                    guard let self, let slot, self.visible, self.current == index, self.slots[index] === slot,
                          self.pending == nil else { return }
                    self.onFinished?(command)
                }
            }
        }
        slot.ready = slot.layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { @Sendable [weak self] _, _ in
            DispatchQueue.main.async { [weak self] in self?.revealIfReady() }
        }
    }

    private func revealIfReady() {
        guard visible, let next = pending, let slot = slots[next], slot.layer.isReadyForDisplay else { return }
        let oldIndex = current
        let old = oldIndex.flatMap { slots[$0] }
        pending = nil; current = next; slot.ready = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let duration = Double(slot.command.crossfadeMs) / 1000
        if let old {
            CATransaction.setCompletionBlock { [weak self, weak old] in
                DispatchQueue.main.async { [weak self, weak old] in
                    guard let self, let old, let oldIndex, self.slots[oldIndex] === old, self.current != oldIndex else { return }
                    old.stop(); self.slots[oldIndex] = nil
                    self.prepareSuccessor()
                }
            }
            for (layer, from, to) in [(old.layer, Float(1), Float(0)), (slot.layer, Float(0), Float(1))] {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = from; fade.toValue = to; fade.duration = duration
                layer.add(fade, forKey: "transition")
                layer.opacity = to
            }
        } else { slot.layer.opacity = 1 }
        CATransaction.commit()
        if !dragIsStill { slot.player.play() }
        updateBubble()
        prepareSuccessor()
    }

    public func setVisible(_ value: Bool) {
        guard value != visible else { return }
        visible = value
        if value {
            if let current, !dragIsStill { slots[current]?.player.play() }
            if let deferred {
                self.deferred = nil
                play(deferred.0, root: deferred.1)
            } else { prepareSuccessor() }
        } else {
            if let pending, let slot = slots[pending] { deferred = (slot.command, slot.root) }
            pending = nil; prepared = nil
            for i in slots.indices {
                if i == current {
                    slots[i]?.player.pause()
                    slots[i]?.layer.removeAllAnimations()
                    CATransaction.begin(); CATransaction.setDisableActions(true)
                    slots[i]?.layer.opacity = 1
                    CATransaction.commit()
                } else { slots[i]?.stop(); slots[i] = nil }
            }
            dragHeld = false
            stopSway()
        }
    }

    public func unload() {
        setVisible(false)
        for slot in slots.compactMap({ $0 }) { slot.stop() }
        slots = [nil, nil]; current = nil; pending = nil; prepared = nil; deferred = nil
    }

    private func updateBubble() {
        let messages: [VideoSlot: String] = [.working: "工作中", .waiting: "等你拍板", .review: "搞定啦！", .failed: "下雨啦",
            .petted: "再摸一下", .pokeBody: "嗯？", .touchTail: "是尾巴！", .cheer: "好耶！", .clickWave: "你好呀"]
        bubble.string = current.flatMap { slots[$0].flatMap { messages[$0.command.reason] } }
        bubble.isHidden = !showsSpeechBubble || bubble.string == nil
    }

    public func zone(at point: CGPoint) -> VideoTouchZone {
        guard visible, let current, let slot = slots[current] else { return .transparent }
        let local = slot.layer.convert(point, from: layer)
        return slot.zone(at: local, hitZones: hitZones)
    }

    public func setDragHeld(_ held: Bool) {
        guard dragHeld != held else { return }
        dragHeld = held
        if held { noteDragMotion(dx: 0) }
        else if visible, let current { slots[current]?.player.play() }
    }

    public func drag(by dx: Double, dy: Double = 0) {
        guard dx != 0 || dy != 0 else { return }
        noteDragMotion(dx: dx)
    }

    private func noteDragMotion(dx: Double) {
        guard visible else { return }
        horizontalTravel += dx
        lastDragMotion = ProcessInfo.processInfo.systemUptime
        guard swayTimer == nil else { return }
        if dragHeld, let current { slots[current]?.player.play() }
        lastSwayTime = lastDragMotion
        let timer = Timer(timeInterval: 1/60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tickSway() }
        }
        swayTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func tickSway() {
        let now = ProcessInfo.processInfo.systemUptime
        miko_sway_step(&sway, horizontalTravel, horizontalTravel >= 0 ? 1 : -1, min(0.1, now-lastSwayTime), max(1, bounds.width))
        horizontalTravel = 0; lastSwayTime = now
        if sway.lean == 0 && sway.velocity == 0 {
            // A vertical drag has no tilt. Let successive pointer events keep its video moving.
            if dragHeld && now - lastDragMotion < 0.10 { return }
            stopSway()
            if dragHeld { for slot in slots.compactMap({ $0 }) { slot.player.pause() } }
            return
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.setAffineTransform(CGAffineTransform(rotationAngle: max(-1,min(1,sway.lean)) * 14 * .pi / 180))
        CATransaction.commit()
    }

    private func stopSway() {
        swayTimer?.invalidate(); swayTimer = nil
        sway = MikoSway(); horizontalTravel = 0
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.setAffineTransform(.identity)
        CATransaction.commit()
    }
}
