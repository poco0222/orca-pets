public struct VideoPlaybackCommand: Equatable, Sendable {
    public let clipPath: String
    public let shouldLoop: Bool
    public let crossfadeMs: Int
    public let reason: VideoSlot
}

public struct VideoDirectorEngine: Sendable {
    private enum Phase { case intro, loop, outro, single }
    private let slots: VideoSlots
    private var random: UInt64
    private var recent: [VideoSlot: [String]] = [:]
    private var relay: VideoRelay?
    private var phase = Phase.single
    private var desired = VideoSlot.idle
    public private(set) var command: VideoPlaybackCommand?

    public var isPlayingOneShot: Bool { phase == .single && command != nil }

    public init(manifest: VideoPackManifest, seed: UInt64) {
        slots = manifest.slots
        random = seed
    }

    public mutating func request(_ slot: VideoSlot, interrupt: Bool = false, restart: Bool = false) -> VideoPlaybackCommand? {
        if command != nil, desired == slot, !restart { return nil }
        desired = slot
        if !interrupt {
            if phase == .outro { return nil }
            if let end = relay?.end, let current = command?.reason {
                return play(end, .outro, current)
            }
        }
        return enter(shortFade: interrupt)
    }

    public mutating func finished(returningTo successor: VideoSlot = .idle) -> VideoPlaybackCommand? {
        guard let current = command else { return nil }
        switch phase {
        case .intro:
            guard let relay else { return nil }
            return play(relay.loop, .loop, current.reason)
        case .outro: return enter()
        case .single:
            desired = successor
            return enter()
        case .loop: return nil
        }
    }

    private mutating func enter(shortFade: Bool = false) -> VideoPlaybackCommand? {
        let slot = desired
        relay = nil
        if let pool = slots.relays[slot.rawValue], let index = select(pool.map(\.loop), for: slot) {
            let selected = pool[index]
            relay = selected
            return play(selected.start ?? selected.loop, selected.start == nil ? .loop : .intro, slot, shortFade)
        }
        let pool = slots.loops[slot.rawValue] ?? slots.oneShots[slot.rawValue] ?? slots.loops["idle"] ?? []
        guard let index = select(pool, for: slot) else { return nil }
        return play(pool[index], slot.loops || slot.isRelay ? .loop : .single, slot, shortFade)
    }

    private mutating func select(_ names: [String], for slot: VideoSlot) -> Int? {
        guard !names.isEmpty else { return nil }
        var history = recent[slot, default: []]
        var indices = names.indices.filter { !history.contains(names[$0]) }
        while indices.isEmpty, !history.isEmpty {
            history.removeFirst()
            indices = names.indices.filter { !history.contains(names[$0]) }
        }
        random = random &* 6364136223846793005 &+ 1442695040888963407
        let index = indices[Int((random >> 32) % UInt64(indices.count))]
        recent[slot] = Array((history + [names[index]]).suffix(2))
        return index
    }

    private mutating func play(_ path: String, _ phase: Phase, _ slot: VideoSlot, _ short: Bool = false) -> VideoPlaybackCommand {
        self.phase = phase
        let next = VideoPlaybackCommand(clipPath: path, shouldLoop: phase == .loop, crossfadeMs: short ? 120 : 150, reason: slot)
        command = next
        return next
    }
}
