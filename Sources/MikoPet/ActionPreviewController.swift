import AppKit
import Combine
import MikoPetCore
import MikoVideoCore
import MikoVideo

extension AppAppearance {
    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

@MainActor
final class ActionPreviewController: ObservableObject {
    let video = VideoPetView(frame: .zero)
    @Published private(set) var state: VideoPreviewPlaybackState?
    private(set) var isActive = false
    private var pack: ResolvedVideoPack?
    private var lastSelectedItemID: String?
    private var tempo: VideoPlaybackTempo
    private var bubbles: Bool
    private var windowVisible = false
    private var suspended: Bool
    private var closed = false
    private var generation: UInt64 = 0
    var onStateChanged: (() -> Void)?

    init(tempo: VideoPlaybackTempo, bubbles: Bool, suspended: Bool) {
        self.tempo = tempo
        self.bubbles = bubbles
        self.suspended = suspended
        video.showsSpeechBubble = bubbles
        video.successor = { [weak self] in self?.state?.successor }
    }

    func activate(pack: ResolvedVideoPack?) {
        guard !closed else { return }
        self.pack = pack
        isActive = true
        guard let pack else {
            unloadPlayback()
            return
        }
        let items = VideoPreviewCatalog(slots: pack.manifest.slots).items
        let preferredID = state?.item.id ?? lastSelectedItemID
        if let item = items.first(where: { $0.id == preferredID })
            ?? items.first(where: { $0.slot == .idle })
            ?? items.first {
            select(item, pack: pack)
        } else {
            unloadPlayback()
        }
    }

    func select(_ item: VideoPreviewItem, pack: ResolvedVideoPack) {
        guard !closed else { return }
        self.pack = pack
        isActive = true
        lastSelectedItemID = item.id
        let nextState = VideoPreviewPlaybackState(item: item, tempo: tempo, rates: pack.manifest.playbackRates)
        state = nextState
        generation &+= 1
        let selectedGeneration = generation
        video.onFinished = { [weak self] completed in
            guard let self, !self.closed, self.isActive, self.generation == selectedGeneration,
                  var current = self.state else { return }
            let next = current.finished(completed)
            self.state = current
            if let next, let activePack = self.pack {
                self.video.play(next, root: activePack.root)
            }
            self.onStateChanged?()
        }
        syncVisibility()
        video.play(nextState.command, root: pack.root)
        onStateChanged?()
    }

    func restart() {
        guard !closed, isActive, let item = state?.item, let pack else { return }
        select(item, pack: pack)
    }

    func playEnding() {
        guard !closed, isActive, var current = state, let pack else { return }
        let ending = current.end()
        state = current
        if let ending {
            video.play(ending, root: pack.root)
        } else {
            video.prepareSuccessor()
        }
        onStateChanged?()
    }

    func update(tempo: VideoPlaybackTempo, bubbles: Bool) {
        self.bubbles = bubbles
        video.showsSpeechBubble = bubbles
        if tempo != self.tempo {
            self.tempo = tempo
            if var current = state {
                current.setTempo(tempo)
                state = current
                if isActive {
                    video.updateActiveCommand(current.command)
                }
            }
        }
    }

    func replacePack(_ nextPack: ResolvedVideoPack?) {
        pack = nextPack
        guard !closed else { return }
        guard let nextPack else {
            unloadPlayback()
            return
        }
        guard isActive else { return }
        let items = VideoPreviewCatalog(slots: nextPack.manifest.slots).items
        let preferredID = state?.item.id ?? lastSelectedItemID
        if let item = items.first(where: { $0.id == preferredID })
            ?? items.first(where: { $0.slot == .idle })
            ?? items.first {
            select(item, pack: nextPack)
        } else {
            unloadPlayback()
        }
    }

    func setWindowVisible(_ value: Bool) {
        windowVisible = value
        syncVisibility()
    }

    func setSuspended(_ value: Bool) {
        suspended = value
        syncVisibility()
    }

    func deactivate() {
        isActive = false
        unloadPlayback()
    }

    func close() {
        closed = true
        isActive = false
        unloadPlayback()
        video.removeFromSuperview()
    }

    private func syncVisibility() {
        video.setVisible(!closed && isActive && !suspended && windowVisible)
    }

    private func unloadPlayback() {
        generation &+= 1
        video.onFinished = nil
        video.unload()
        if state != nil {
            state = nil
            onStateChanged?()
        }
    }
}
