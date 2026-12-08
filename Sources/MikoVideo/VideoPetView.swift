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
        var command: VideoPlaybackCommand
        let root: URL
        var looper: AVPlayerLooper?
        var ready: NSKeyValueObservation?
        var itemChanged: NSKeyValueObservation?
        var looperStatus: NSKeyValueObservation?
        var loopObservation: NSKeyValueObservation?
        var prerollStatus: NSKeyValueObservation?
        var prerollStarted = false
        var finished = false
        var finishDelivered = false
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
            player.defaultRate = Float(command.playbackRate)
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
        func startPlaying() {
            guard !finished else { return }
            player.defaultRate = Float(command.playbackRate)
            player.play()
        }

        func prerollIfReady() {
            guard !prerollStarted, player.status == .readyToPlay, player.rate == 0 else { return }
            prerollStarted = true
            player.preroll(atRate: Float(command.playbackRate)) { _ in }
        }

        func stop() {
            player.cancelPendingPrerolls()
            loopObservation = nil; prerollStatus = nil
            loadTransform?.cancel()
            ready = nil; itemChanged = nil; looperStatus = nil
            if let end { NotificationCenter.default.removeObserver(end); self.end = nil }
            player.pause()
            looper?.disableLooping()
            looper = nil
            layer.player = nil
            player.removeAllItems()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAllAnimations()
            layer.removeFromSuperlayer()
            CATransaction.commit()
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
    private let bubbleFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    private var phrases = VideoSpeechBubble(seed: .random(in: 0...UInt64.max))
    private var preparedForHover = false
    private var gripAnchor = CGPoint(x: 0.5, y: 0.5)
    private var visible = false
    private var sway = MikoSway()
    private var swayTimer: Timer?
    private var lastSwayTime = 0.0
    private var horizontalTravel = 0.0
    private var dragHeld = false
    private var lastDragMotion = 0.0
    private var dragIsStill: Bool { dragHeld && swayTimer == nil }
    public var onSwayLeanChanged: ((Double) -> Void)?
    public var onClipDisplayed: ((VideoPlaybackCommand) -> Void)?
    public var displayedMedia: (slot: VideoSlot, path: String, seconds: Double)? {
        guard visible, let current, let slot = slots[current], let item = slot.player.currentItem else { return nil }
        return (slot.command.reason, slot.command.clipPath, item.currentTime().seconds)
    }
    public var successor: (() -> VideoPlaybackCommand?)?
    public var onLoopCompleted: ((VideoPlaybackCommand) -> Void)?
    public var onFinished: ((VideoPlaybackCommand) -> Void)?
    public var hitZones = VideoHitZones()
    public var speechLanguage: VideoSpeechLanguage = .zhHans
    public var timePhase: VideoTimePhase = .daytime
    public var showsSpeechBubble = false { didSet { if oldValue != showsSpeechBubble { updateBubble() } } }
    public var isPlaybackActive: Bool { visible && slots.contains { ($0?.player.rate ?? 0) > 0 } }
    var activeCommand: VideoPlaybackCommand? { current.flatMap { slots[$0]?.command } }
    var loopCount: Int { current.flatMap { slots[$0]?.looper?.loopCount } ?? 0 }
    public var slotCount: Int { slots.compactMap { $0 }.count }
    var isSwayActive: Bool { swayTimer != nil }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        layer?.addSublayer(canvas)
        layer?.addSublayer(bubble)
        bubble.font = bubbleFont; bubble.opacity = 0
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
        positionCanvas(at: dragHeld && isSwayActive ? gripAnchor : CGPoint(x: 0.5, y: 0.5))
        for slot in slots.compactMap({ $0 }) { slot.layer.frame = canvas.bounds }
        layoutBubble()
        bubble.contentsScale = window?.backingScaleFactor ?? 2
        CATransaction.commit()
    }

    public func play(_ command: VideoPlaybackCommand, root: URL) {
        guard visible else { deferred = (command, root); return }
        let index = current == 0 ? 1 : 0
        if prepared == index, slots[index]?.command == command, slots[index]?.root == root {
            slots[index]?.prerollStatus = nil
            slots[index]?.player.cancelPendingPrerolls()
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
        guard visible, pending == nil, let current, let playing = slots[current] else { return }
        guard let command = successor?() else {
            if let prepared, !preparedForHover { slots[prepared]?.stop(); slots[prepared] = nil; self.prepared = nil }
            return
        }
        preload(command, root: playing.root, hover: false)
    }

    public func updateActiveCommand(_ command: VideoPlaybackCommand) {
        if let deferred, deferred.0.clipPath == command.clipPath, deferred.0.reason == command.reason {
            self.deferred = (command, deferred.1)
        }
        if let index = pending ?? current, let slot = slots[index],
           slot.command.clipPath == command.clipPath, slot.command.reason == command.reason {
            slot.command = command
            slot.player.defaultRate = Float(command.playbackRate)
            if pending == nil, visible, !dragIsStill, slot.player.rate > 0 {
                slot.player.rate = Float(command.playbackRate)
            }
        }
        if preparedForHover {
            if let prepared { slots[prepared]?.stop(); slots[prepared] = nil; self.prepared = nil }
            preparedForHover = false
        }
        prepareSuccessor()
    }

    public func preloadHover(_ command: VideoPlaybackCommand, root: URL) {
        guard visible, pending == nil, activeCommand?.shouldLoop == true, successor?() == nil else { return }
        preload(command, root: root, hover: true)
    }

    private func preload(_ command: VideoPlaybackCommand, root: URL, hover: Bool) {
        guard let current else { return }
        let spare = 1-current
        guard slots[spare] == nil || prepared == spare else { return }
        preparedForHover = hover
        if let slot = slots[spare], slot.root == root, slot.command.clipPath == command.clipPath,
           slot.command.shouldLoop == command.shouldLoop {
            if slot.command != command {
                slot.command = command
                slot.player.defaultRate = Float(command.playbackRate)
                slot.player.cancelPendingPrerolls()
                slot.prerollStarted = false
                slot.prerollIfReady()
            }
            return
        }
        prepared = spare
        load(command, root: root, at: spare)
    }

    private func load(_ command: VideoPlaybackCommand, root: URL, at index: Int) {
        slots[index]?.stop()
        let slot = Slot(root: root, command: command)
        slots[index] = slot
        slot.layer.frame = canvas.bounds
        if prepared == index, let current, let active = slots[current] {
            canvas.insertSublayer(slot.layer, below: active.layer)
        } else {
            canvas.addSublayer(slot.layer)
        }
        if let looper = slot.looper {
            slot.loopObservation = looper.observe(\.loopCount, options: [.old, .new]) { @Sendable [weak self, weak slot] _, change in
                guard let old = change.oldValue, let new = change.newValue, new > old else { return }
                Task { @MainActor in
                    for _ in old..<new {
                        guard let self, let slot, self.visible, self.current == index, self.slots[index] === slot,
                              self.pending == nil else { return }
                        self.onLoopCompleted?(slot.command)
                        self.prepareSuccessor()
                    }
                }
            }
        }
        if prepared == index {
            slot.prerollStatus = slot.player.observe(\.status, options: [.initial, .new]) { @Sendable [weak self, weak slot] _, _ in
                Task { @MainActor in
                    guard let self, let slot, self.visible, self.pending == nil, self.prepared == index,
                          self.slots[index] === slot else { return }
                    slot.prerollIfReady()
                }
            }
        }
        if !command.shouldLoop {
            slot.end = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: slot.player.currentItem, queue: .main) { [weak self, weak slot] _ in
                MainActor.assumeIsolated {
                    guard let self, let slot, self.current == index, self.slots[index] === slot,
                          self.pending == nil, self.deferred == nil else { return }
                    slot.finished = true
                    self.deliverFinishIfVisible(slot)
                }
            }
        }
        slot.ready = slot.layer.observe(\.isReadyForDisplay, options: [.initial, .new]) { @Sendable [weak self] _, _ in
            Task { @MainActor in self?.revealIfReady() }
        }
    }

    private func revealIfReady() {
        guard visible, let next = pending, let slot = slots[next], slot.layer.isReadyForDisplay else { return }
        let oldIndex = current
        let old = oldIndex.flatMap { slots[$0] }
        pending = nil; current = next; slot.ready = nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let duration = dragIsStill ? 0 : Double(slot.command.crossfadeMs) / 1000
        if canvas.sublayers?.last !== slot.layer { canvas.addSublayer(slot.layer) }
        if let old, duration > 0 {
            old.layer.removeAnimation(forKey: "transition")
            old.layer.opacity = 1
            CATransaction.setCompletionBlock { [weak self, weak old] in
                Task { @MainActor in
                    guard let self, let old, let oldIndex, self.slots[oldIndex] === old, self.current != oldIndex else { return }
                    old.stop(); self.slots[oldIndex] = nil
                    self.prepareSuccessor()
                }
            }
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(0); fade.toValue = Float(1); fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            slot.layer.add(fade, forKey: "transition")
            slot.layer.opacity = 1
        } else {
            slot.layer.opacity = 1
            if let oldIndex { old?.stop(); slots[oldIndex] = nil }
        }
        CATransaction.commit()
        if !dragIsStill { slot.startPlaying() }
        onClipDisplayed?(slot.command)
        if !dragIsStill, slot.command.speechCue != .silent, old?.command.reason != slot.command.reason || slot.command.speechCue == .action {
            updateBubble()
        }
        prepareSuccessor()
    }

    private func deliverFinishIfVisible(_ slot: Slot) {
        guard visible, slot.finished, !slot.finishDelivered else { return }
        slot.finishDelivered = true
        onFinished?(slot.command)
    }

    public func setVisible(_ value: Bool) {
        guard value != visible else { return }
        visible = value
        if value {
            if let deferred {
                self.deferred = nil
                play(deferred.0, root: deferred.1)
            } else if let current, let slot = slots[current] {
                if !dragIsStill { slot.startPlaying() }
                deliverFinishIfVisible(slot)
                prepareSuccessor()
            }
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
            canvas.removeAllAnimations()
            bubble.removeAllAnimations()
            stopSway()
        }
    }

    public func unload() {
        setVisible(false)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for slot in slots.compactMap({ $0 }) { slot.stop() }
        slots = [nil, nil]; current = nil; pending = nil; prepared = nil; deferred = nil
        canvas.removeAllAnimations()
        bubble.removeAllAnimations()
        CATransaction.commit()
    }

    private func updateBubble() {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        bubble.removeAllAnimations()
        guard visible, showsSpeechBubble, let current = activeCommand else { bubble.isHidden = true; return }
        bubble.string = phrases.next(for: current.reason, language: speechLanguage, phase: timePhase)
        layoutBubble()
        bubble.opacity = 0; bubble.isHidden = false
        let animation = CAKeyframeAnimation(keyPath: "opacity")
        animation.values = [Float(0), Float(1), Float(1), Float(0)]
        animation.keyTimes = [0, 0.06, 0.86, 1]
        animation.duration = 2.8
        bubble.add(animation, forKey: "speech")
    }

    private func layoutBubble() {
        let text = (bubble.string as? String ?? "") as NSString
        let size = text.size(withAttributes: [.font: bubbleFont])
        let width = min(bounds.width, ceil(size.width)+12), height = ceil(size.height)+3
        bubble.frame = CGRect(x: bounds.midX-width/2, y: bounds.maxY-height-1, width: width, height: height)
    }

    private func positionCanvas(at anchor: CGPoint) {
        canvas.anchorPoint = anchor
        canvas.position = CGPoint(x: bounds.minX+bounds.width*anchor.x, y: bounds.minY+bounds.height*anchor.y)
    }

    public func beginDrag(at gripFraction: CGPoint) {
        gripAnchor = .init(x: max(0.15, min(0.85, gripFraction.x)), y: max(0.15, min(0.85, 1-gripFraction.y)))
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.removeAllAnimations()
        positionCanvas(at: gripAnchor)
        CATransaction.commit()
    }

    private func squash(_ scales: [CGFloat], duration: Double, key: String) {
        guard visible else { return }
        let animation = CAKeyframeAnimation(keyPath: "transform")
        animation.values = scales.map { sy in
            var transform = CATransform3DMakeScale(1/sy, sy, 1)
            transform.m42 = (sy-1)*bounds.height*(canvas.anchorPoint.y-0.1)
            return NSValue(caTransform3D: transform)
        }
        animation.duration = duration
        animation.calculationMode = .cubic
        canvas.add(animation, forKey: key)
    }

    public func playClickSquash() { squash([1, 0.94, 1.02, 1], duration: 0.12, key: "click") }
    public func playLandingBounce() { squash([1, 0.92, 1.04, 0.99, 1], duration: 0.28, key: "landing") }

    public func playPetWiggle() {
        guard visible else { return }
        let wiggle = CAKeyframeAnimation(keyPath: "transform.rotation.z")
        let radians = 2.5 * Double.pi / 180
        wiggle.values = [0, radians, -radians, radians/2, 0]
        wiggle.duration = 0.40
        wiggle.calculationMode = .cubic
        canvas.add(wiggle, forKey: "pet")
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
        else if visible {
            if let current { slots[current]?.startPlaying() }
            playLandingBounce()
        }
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
        if dragHeld, let current { slots[current]?.startPlaying() }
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
        onSwayLeanChanged?(sway.lean)
        horizontalTravel = 0; lastSwayTime = now
        if sway.lean == 0 && sway.velocity == 0 {
            // A vertical drag has no tilt. Let successive pointer events keep its video moving.
            if dragHeld && now - lastDragMotion < 0.10 { return }
            stopSway()
            if dragHeld {
                bubble.removeAllAnimations()
                canvas.removeAllAnimations()
                for slot in slots.compactMap({ $0 }) { slot.player.pause() }
            }
            return
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        if dragHeld { positionCanvas(at: gripAnchor) }
        canvas.setAffineTransform(CGAffineTransform(rotationAngle: max(-1,min(1,sway.lean)) * 14 * .pi / 180))
        CATransaction.commit()
    }

    private func stopSway() {
        swayTimer?.invalidate(); swayTimer = nil
        sway = MikoSway(); horizontalTravel = 0
        onSwayLeanChanged?(0)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        canvas.setAffineTransform(.identity)
        positionCanvas(at: .init(x: 0.5, y: 0.5))
        CATransaction.commit()
    }
}
