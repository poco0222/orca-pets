import Foundation

public enum VideoPreviewGroup: String, CaseIterable, Sendable {
    case work, interaction, daily

    var slots: [VideoSlot] {
        switch self {
        case .work: [.working, .waiting, .review, .failed]
        case .interaction: [.clickWave, .pokeBody, .touchTail, .cheer, .petted, .dragged, .sleeping, .pouting]
        case .daily: [.idle, .idleVignette, .remindWater, .remindStand]
        }
    }
}

public struct VideoPreviewItem: Identifiable, Equatable, Sendable {
    public enum Mode: Equatable, Sendable { case loop, oneShot, relay(VideoRelay) }
    public let id: String
    public let group: VideoPreviewGroup
    public let slot: VideoSlot
    public let path: String
    public let mode: Mode

    public func name(chinese: Bool) -> String {
        let file = URL(fileURLWithPath: path).lastPathComponent
        let known: (String, String, String) = switch slot {
        case .idle where file == "idle-ear-play.mov": ("动耳", "Ear play", file)
        case .idle: ("呼吸待机", "Breathing", "idle-breathe.mov")
        case .idleVignette where file == "sneak-snack.mov": ("偷吃", "Sneak a snack", file)
        case .idleVignette: ("喝茶", "Tea break", "drinking-tea.mov")
        case .working: ("工作", "Working", "work-loop.mov")
        case .waiting: ("等待", "Waiting", "waiting.mov")
        case .review: ("待审", "Review", "review-cheer.mov")
        case .failed: ("避雨", "Rain shelter", "failed-rain.mov")
        case .clickWave: ("挥手", "Wave", "click-wave.mov")
        case .pokeBody: ("戳身体", "Body poke", "poke-body.mov")
        case .touchTail: ("碰尾巴", "Tail touch", "touch-tail.mov")
        case .cheer: ("欢呼", "Cheer", "cheer.mov")
        case .petted: ("摸头", "Head pat", "pet-loop.mov")
        case .dragged: ("拖动", "Dragged", "dragged.mov")
        case .sleeping: ("睡觉", "Sleeping", "sleep-loop.mov")
        case .pouting: ("赌气", "Pouting", "pouting-loop.mov")
        case .remindWater: ("提醒喝水", "Water reminder", "remind-water.mov")
        case .remindStand: ("提醒站起", "Stand reminder", "remind-stand.mov")
        }
        if file == known.2 { return chinese ? known.0 : known.1 }
        let title: String = switch slot {
        case .idle: chinese ? "待机" : "Idle"
        case .idleVignette: chinese ? "日常小剧场" : "Idle vignette"
        default: chinese ? known.0 : known.1
        }
        return "\(title) · \(file)"
    }
}

public struct VideoPreviewCatalog: Equatable, Sendable {
    public let items: [VideoPreviewItem]
    public init(slots: VideoSlots) {
        items = VideoPreviewGroup.allCases.flatMap { group in
            group.slots.flatMap { slot -> [VideoPreviewItem] in
                let key = slot.rawValue
                let variants: [(String, VideoPreviewItem.Mode)]
                if slot.isRelay { variants = (slots.relays[key] ?? []).map { ($0.loop, .relay($0)) } }
                else if slot.loops { variants = (slots.loops[key] ?? []).map { ($0, .loop) } }
                else { variants = (slots.oneShots[key] ?? []).map { ($0, .oneShot) } }
                return variants.enumerated().map { index, variant in
                    .init(id: "\(group.rawValue)/\(key)/\(index)", group: group, slot: slot, path: variant.0, mode: variant.1)
                }
            }
        }
    }
}

public struct VideoPreviewPlaybackState: Sendable {
    public enum Phase: Sendable { case single, intro, looping, outro, finished }
    public let item: VideoPreviewItem
    public private(set) var phase: Phase
    public private(set) var tempo: VideoPlaybackTempo
    public private(set) var endingQueued = false
    private let rates: VideoPlaybackRates?

    public init(item: VideoPreviewItem, tempo: VideoPlaybackTempo, rates: VideoPlaybackRates?) {
        self.item = item
        self.tempo = tempo
        self.rates = rates
        switch item.mode {
        case .loop: phase = .looping
        case .oneShot: phase = .single
        case let .relay(relay): phase = relay.start == nil ? .looping : .intro
        }
    }

    public var canEnd: Bool {
        if case let .relay(relay) = item.mode { return relay.end != nil && (phase == .intro || phase == .looping) && !endingQueued }
        return false
    }

    public var command: VideoPlaybackCommand {
        let path: String
        if case let .relay(relay) = item.mode {
            switch phase {
            case .intro: path = relay.start ?? relay.loop
            case .outro, .finished: path = relay.end ?? relay.loop
            default: path = relay.loop
            }
        } else { path = item.path }
        return .init(speechCue: phase == .single ? .action : .slotChange, clipPath: path,
                     shouldLoop: phase == .looping, crossfadeMs: 0, reason: item.slot,
                     playbackRate: VideoPlaybackRateResolver.rate(path: path, slot: item.slot, tempo: tempo, playbackRates: rates,
                                                                  isTransition: phase == .intro || phase == .outro))
    }

    public var successor: VideoPlaybackCommand? {
        guard phase == .intro else { return nil }
        var next = self
        return next.finished(command)
    }

    public mutating func setTempo(_ value: VideoPlaybackTempo) { tempo = value }

    public mutating func end() -> VideoPlaybackCommand? {
        guard canEnd else { return nil }
        if phase == .intro { endingQueued = true; return nil }
        phase = .outro
        return command
    }

    public mutating func finished(_ completed: VideoPlaybackCommand) -> VideoPlaybackCommand? {
        guard command == completed else { return nil }
        switch phase {
        case .intro: phase = endingQueued ? .outro : .looping; return command
        case .single, .outro: phase = .finished; return nil
        case .looping, .finished: return nil
        }
    }
}
