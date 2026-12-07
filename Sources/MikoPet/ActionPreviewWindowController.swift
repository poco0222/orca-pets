import AppKit
import MikoPetCore
import MikoVideoCore
import MikoVideo

enum PreviewBackdrop: Int, CaseIterable { case light, dark, transparent }

@MainActor
private final class PreviewWindow: SettingsWindow {
    var visibilityChanged: (() -> Void)?
    override func order(_ place: NSWindow.OrderingMode, relativeTo otherWin: Int) {
        super.order(place, relativeTo: otherWin)
        visibilityChanged?()
    }

    override func cancelOperation(_ sender: Any?) { performClose(sender) }
}

@MainActor
final class ActionPreviewWindowController: NSWindowController, NSWindowDelegate {
    let video = VideoPetView(frame: .zero)
    private(set) var state: VideoPreviewPlaybackState
    private var pack: ResolvedVideoPack
    private var strings: AppStrings
    private var suspended: Bool
    private var closed = false
    private var generation: UInt64 = 0
    var onClose: ((CGRect) -> Void)?
    private let name = NSTextField(labelWithString: "")
    private let detail = NSTextField(labelWithString: "")
    private let replay = NSButton()
    private let ending = NSButton()
    private let backgrounds = NSSegmentedControl()
    private(set) var backdrop = PreviewBackdrop.light

    init(item: VideoPreviewItem, pack: ResolvedVideoPack, settings: SettingsSnapshot,
         beside parent: NSWindow, previousFrame: CGRect?, suspended: Bool) {
        self.pack = pack
        self.suspended = suspended
        strings = settings.strings
        state = .init(item: item, tempo: settings.tempo, rates: pack.manifest.playbackRates)
        let window = PreviewWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable],
                                   backing: .buffered, defer: false)
        super.init(window: window)
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.level = .normal
        window.delegate = self
        window.visibilityChanged = { [weak self] in self?.syncVisibility() }
        let screen = parent.screen?.visibleFrame ?? NSScreen.main?.visibleFrame ?? parent.frame
        var frame = PreviewWindowPlacement.initialFrame(beside: parent.frame, size: CGSize(width: 300, height: 360), in: screen)
        if let previousFrame, NSScreen.screens.contains(where: { $0.visibleFrame.contains(previousFrame) }) { frame = previousFrame }
        window.setFrame(frame, display: false)

        let stage = NSView()
        window.contentView = stage
        let controls = NSVisualEffectView()
        controls.material = .popover
        controls.blendingMode = .behindWindow
        controls.state = .active
        let buttons = NSStackView(views: [replay, ending])
        let stack = NSStackView(views: [name, detail, buttons, backgrounds])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        stage.addSubview(video)
        stage.addSubview(controls)
        controls.addSubview(stack)
        for view in [video, controls, stack] { view.translatesAutoresizingMaskIntoConstraints = false }
        NSLayoutConstraint.activate([
            video.topAnchor.constraint(equalTo: stage.topAnchor), video.bottomAnchor.constraint(equalTo: controls.topAnchor),
            video.leadingAnchor.constraint(equalTo: stage.leadingAnchor), video.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            controls.leadingAnchor.constraint(equalTo: stage.leadingAnchor), controls.trailingAnchor.constraint(equalTo: stage.trailingAnchor),
            controls.bottomAnchor.constraint(equalTo: stage.bottomAnchor), stack.centerXAnchor.constraint(equalTo: controls.centerXAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: controls.leadingAnchor, constant: 6),
            stack.topAnchor.constraint(equalTo: controls.topAnchor, constant: 6), stack.bottomAnchor.constraint(equalTo: controls.bottomAnchor, constant: -8)
        ])
        name.font = .boldSystemFont(ofSize: 13)
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = .secondaryLabelColor
        for label in [name, detail] { label.lineBreakMode = .byTruncatingMiddle }
        replay.target = self
        replay.action = #selector(restart)
        ending.target = self
        ending.action = #selector(playEnding)
        backgrounds.segmentCount = 3
        backgrounds.trackingMode = .selectOne
        backgrounds.target = self
        backgrounds.action = #selector(changeBackdrop)
        video.showsSpeechBubble = settings.bubbles
        video.successor = { [weak self] in self?.state.successor }
        setBackdrop(.light)
        select(item, pack: pack)
    }

    required init?(coder: NSCoder) { fatalError("A video pack is required") }

    func present() {
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        syncVisibility()
    }

    func select(_ item: VideoPreviewItem, pack: ResolvedVideoPack) {
        self.pack = pack
        state = .init(item: item, tempo: state.tempo, rates: pack.manifest.playbackRates)
        generation &+= 1
        let selectedGeneration = generation
        video.onFinished = { [weak self] completed in
            guard let self, !closed, generation == selectedGeneration else { return }
            if let next = state.finished(completed) { video.play(next, root: self.pack.root) }
            refreshLabels()
        }
        video.play(state.command, root: pack.root)
        refreshLabels()
    }

    @objc func restart() { select(state.item, pack: pack) }

    @objc func playEnding() {
        if let ending = state.end() { video.play(ending, root: pack.root) }
        else { video.prepareSuccessor() }
        refreshLabels()
    }

    func update(strings: AppStrings, tempo: VideoPlaybackTempo, bubbles: Bool) {
        if tempo != state.tempo {
            state.setTempo(tempo)
            video.updateActiveCommand(state.command)
        }
        video.showsSpeechBubble = bubbles
        if strings != self.strings { self.strings = strings; refreshLabels() }
    }

    func setBackdrop(_ value: PreviewBackdrop) {
        backdrop = value
        backgrounds.selectedSegment = value.rawValue
        window?.isOpaque = value != .transparent
        window?.backgroundColor = switch value {
        case .light: NSColor(white: 0.95, alpha: 1)
        case .dark: NSColor(white: 0.12, alpha: 1)
        case .transparent: .clear
        }
        window?.hasShadow = value != .transparent
    }

    @objc private func changeBackdrop() {
        if let value = PreviewBackdrop(rawValue: backgrounds.selectedSegment) { setBackdrop(value) }
    }

    private func refreshLabels() {
        let phase: SettingsText = switch state.phase {
        case .intro: .intro
        case .looping: .looping
        case .single: .single
        case .outro: .outro
        case .finished: .finished
        }
        window?.title = strings[.animations]
        name.stringValue = state.item.name(chinese: strings.language == .zhHans)
        detail.stringValue = "\(strings[phase]) · \(URL(fileURLWithPath: state.command.clipPath).lastPathComponent)"
        detail.toolTip = state.command.clipPath
        replay.title = strings[.replay]
        ending.title = strings[.demoEnd]
        ending.isHidden = !state.canEnd
        for (index, key) in [SettingsText.light, .dark, .transparent].enumerated() {
            backgrounds.setLabel(strings[key], forSegment: index)
        }
        backgrounds.setAccessibilityLabel(strings[.backdrop])
    }

    func setSuspended(_ value: Bool) { suspended = value; syncVisibility() }

    private func syncVisibility() {
        video.setVisible(!closed && !suspended && window?.isVisible == true && window?.isMiniaturized == false && NSApp.isHidden == false)
    }

    func windowDidChangeOcclusionState(_ notification: Notification) { syncVisibility() }
    func windowDidMiniaturize(_ notification: Notification) { syncVisibility() }
    func windowDidDeminiaturize(_ notification: Notification) { syncVisibility() }

    func windowWillClose(_ notification: Notification) {
        closed = true
        video.unload()
        video.removeFromSuperview()
        window?.delegate = nil
        if let frame = window?.frame { onClose?(frame) }
        window?.contentView = nil
    }
}
