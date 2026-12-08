import Foundation

public struct VideoPlaybackCommand: Equatable, Sendable {
    public enum SpeechCue: Sendable { case slotChange, action, silent }
    public let speechCue: SpeechCue
    public let clipPath: String
    public let shouldLoop: Bool
    public let crossfadeMs: Int
    public let reason: VideoSlot
    public let playbackRate: Double
}

public struct VideoDirectorEngine: Sendable {
    private enum Phase { case intro, loop, outro, single }
    private let slots: VideoSlots
    private let playbackRates: VideoPlaybackRates?
    public private(set) var tempo: VideoPlaybackTempo
    private var random: UInt64
    private var recent: [VideoSlot: [String]] = [:]
    private var relay: VideoRelay?
    private var phase = Phase.single
    private var desired = VideoSlot.idle
    private var preferredClipHint: String?
    private var forceOneShot = false
    private var desiredTyping = false
    private var typingWork = false
    private var queued = false
    private var pendingExitAt: TimeInterval?
    private var completedLoops = 0, idleThreshold = 1
    public private(set) var command: VideoPlaybackCommand?

    public var isPlayingOneShot: Bool { phase == .single && command != nil }

    public init(manifest: VideoPackManifest, seed: UInt64, tempo: VideoPlaybackTempo = .lively) {
        slots = manifest.slots
        playbackRates = manifest.playbackRates
        self.tempo = tempo
        random = seed
    }

    @discardableResult
    public mutating func setTempo(_ newTempo: VideoPlaybackTempo) -> VideoPlaybackCommand? {
        tempo = newTempo
        guard let current = command else { return nil }
        command = VideoPlaybackCommand(speechCue: current.speechCue, clipPath: current.clipPath, shouldLoop: current.shouldLoop,
                                       crossfadeMs: current.crossfadeMs, reason: current.reason,
                                       playbackRate: resolvedRate(path: current.clipPath, phase: phase, slot: current.reason))
        return command
    }

    private func resolvedRate(path: String, phase: Phase, slot: VideoSlot) -> Double {
        VideoPlaybackRateResolver.rate(path: path, slot: slot, tempo: tempo, playbackRates: playbackRates,
                                       isTransition: phase == .intro || phase == .outro || (phase == .single && slot == .sleeping))
    }

    public mutating func request(_ slot: VideoSlot, interrupt: Bool = false, restart: Bool = false,
                                 preferredClipHint hint: String? = nil, forceOneShot: Bool = false,
                                 isTypingDriven: Bool = false, now: TimeInterval = 0) -> VideoPlaybackCommand? {
        let same = desired == slot && preferredClipHint == hint && self.forceOneShot == forceOneShot
        desired = slot; preferredClipHint = hint; self.forceOneShot = forceOneShot
        desiredTyping = isTypingDriven && slot == .working
        if !interrupt, command?.reason == .working, slot == .working, phase == .loop || phase == .intro {
            typingWork = desiredTyping
            queued = false; pendingExitAt = nil
            return nil
        }
        if command != nil, same, !restart, !interrupt { return nil }
        if !interrupt {
            if phase == .outro {
                // A wake arriving while sleep-end is already playing consumes that same completion.
                if command?.reason == .sleeping && slot == .sleeping && forceOneShot { phase = .single }
                return nil
            }
            if typingWork {
                if slot == .idle || slot == .idleVignette {
                    queued = true
                    if pendingExitAt == nil { pendingExitAt = now + 1.5 }
                    return advance(now: now)
                }
                typingWork = false
                pendingExitAt = nil
            }
            if phase == .intro { queued = true; return nil }
            if phase == .loop { return exitLoop() }
        }
        return enter(fade: interrupt ? 120 : 150)
    }

    public func nextDeadline(now: TimeInterval = 0) -> TimeInterval? {
        guard let pendingExitAt, pendingExitAt > now || (phase == .loop && completedLoops > 0) else { return nil }
        return pendingExitAt
    }

    public mutating func advance(now: TimeInterval = 0) -> VideoPlaybackCommand? {
        guard let pendingExitAt, now >= pendingExitAt, phase == .loop, completedLoops >= 1 else { return nil }
        return exitLoop()
    }

    public func peekNextLoopCommand(now: TimeInterval = 0) -> VideoPlaybackCommand? {
        var copy = self
        return copy.loopCompleted(now: now)
    }

    public mutating func loopCompleted(now: TimeInterval = 0) -> VideoPlaybackCommand? {
        guard phase == .loop, let current = command else { return nil }
        completedLoops += 1
        if pendingExitAt != nil { return advance(now: now) }
        guard current.reason == .idle, completedLoops >= idleThreshold,
              let idle = slots.loops["idle"], let primary = idle.first else { return nil }
        if current.clipPath != primary { return play(primary, .loop, .idle, 0, rotatingIdle: true) }
        let variants = idle.filter { $0 != primary }, vignettes = slots.oneShots["idleVignette"] ?? []
        if !vignettes.isEmpty && (variants.isEmpty || draw(4) == 0), let index = select(vignettes, for: .idleVignette) {
            return play(vignettes[index], .single, .idleVignette, 0, rotatingIdle: true)
        }
        guard let index = select(variants, for: .idle) else { return nil }
        return play(variants[index], .loop, .idle, 0, rotatingIdle: true)
    }

    public mutating func finished(returningTo successor: VideoSlot = .idle, preferredClipHint hint: String? = nil,
                                  forceOneShot: Bool = false, isTypingDriven: Bool = false, now: TimeInterval = 0) -> VideoPlaybackCommand? {
        guard let current = command else { return nil }
        switch phase {
        case .intro:
            guard let relay else { return nil }
            if queued && !typingWork { return exitLoop() }
            return play(relay.loop, .loop, current.reason, 0)
        case .outro: return enter()
        case .single:
            desired = successor; preferredClipHint = hint; self.forceOneShot = forceOneShot
            desiredTyping = isTypingDriven
            return enter(rotatingIdle: current.speechCue == .silent && successor == .idle)
        case .loop: return nil
        }
    }

    private mutating func exitLoop() -> VideoPlaybackCommand? {
        pendingExitAt = nil; typingWork = false; queued = false
        if command?.reason == .sleeping && desired == .sleeping && forceOneShot { return enter(fade: 0) }
        if let end = relay?.end, let current = command?.reason { return play(end, .outro, current, 0) }
        return enter()
    }

    private mutating func enter(fade: Int = 150, rotatingIdle: Bool = false) -> VideoPlaybackCommand? {
        let slot = desired
        let previousRelay = relay
        relay = nil; queued = false; pendingExitAt = nil
        typingWork = desiredTyping && slot == .working
        if slot == .sleeping && forceOneShot {
            let end = command?.reason == .sleeping ? previousRelay?.end : nil
            let path = end ?? slots.relays["sleeping"]?.compactMap(\.end).first
                ?? slots.oneShots["cheer"]?.first ?? slots.loops["idle"]?.first
            return path.map { play($0, .single, slot, fade) }
        }
        if let pool = slots.relays[slot.rawValue], let index = select(pool.map(\.loop), for: slot) {
            let selected = pool[index]
            relay = selected
            return play(selected.start ?? selected.loop, selected.start == nil ? .loop : .intro, slot, fade)
        }
        let pool = resolvedPool(for: slot)
        let hinted = preferredClipHint.flatMap { hint in pool.first { $0.lowercased().contains(hint) } }
        let path: String
        if let hinted { path = hinted }
        else if let index = select(pool, for: slot) { path = pool[index] }
        else { return nil }
        return play(path, !forceOneShot && (slot.loops || slot.isRelay) ? .loop : .single, slot, fade, rotatingIdle: rotatingIdle)
    }

    private func resolvedPool(for slot: VideoSlot) -> [String] {
        func nonEmpty(_ list: [String]?) -> [String]? {
            guard let list, !list.isEmpty else { return nil }
            return list
        }
        if let pool = nonEmpty(slots.loops[slot.rawValue]) ?? nonEmpty(slots.oneShots[slot.rawValue]) {
            return pool
        }
        switch slot {
        case .remindWater:
            let tea = nonEmpty(slots.oneShots["idleVignette"]?.filter {
                URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "drinking-tea.mov"
            })
            return tea ?? nonEmpty(slots.oneShots["clickWave"]) ?? slots.loops["idle"] ?? []
        case .remindStand:
            return nonEmpty(slots.oneShots["clickWave"]) ?? slots.loops["idle"] ?? []
        default:
            return slots.loops["idle"] ?? []
        }
    }

    private mutating func draw(_ count: Int) -> Int {
        random = random &* 6364136223846793005 &+ 1442695040888963407
        return Int((random >> 32) % UInt64(count))
    }

    private mutating func select(_ names: [String], for slot: VideoSlot) -> Int? {
        guard !names.isEmpty else { return nil }
        var history = recent[slot, default: []]
        var indices = names.indices.filter { !history.contains(names[$0]) }
        while indices.isEmpty, !history.isEmpty {
            history.removeFirst()
            indices = names.indices.filter { !history.contains(names[$0]) }
        }
        let index = indices[draw(indices.count)]
        recent[slot] = Array((history + [names[index]]).suffix(2))
        return index
    }

    private mutating func play(_ path: String, _ phase: Phase, _ slot: VideoSlot, _ fade: Int, rotatingIdle: Bool = false) -> VideoPlaybackCommand {
        self.phase = phase
        completedLoops = 0
        if phase == .loop && slot == .idle { idleThreshold = path == slots.loops["idle"]?.first ? 2 + draw(3) : 1 }
        let cue: VideoPlaybackCommand.SpeechCue = rotatingIdle ? .silent : (phase == .single ? .action : .slotChange)
        let next = VideoPlaybackCommand(speechCue: cue, clipPath: path, shouldLoop: phase == .loop, crossfadeMs: fade,
                                        reason: slot, playbackRate: resolvedRate(path: path, phase: phase, slot: slot))
        command = next
        return next
    }
}

enum VideoPlaybackRateResolver {
    static func rate(path: String, slot: VideoSlot, tempo: VideoPlaybackTempo, playbackRates: VideoPlaybackRates?, isTransition: Bool) -> Double {
        guard tempo != .original else { return 1 }
        let brisk = tempo == .brisk
        if let base = playbackRates?.clips[path] ?? (isTransition ? playbackRates?.transitions : nil) ?? playbackRates?.slots[slot.rawValue] {
            guard brisk else { return base }
            let range = VideoPlaybackRates.validRange
            return min(range.upperBound, max(range.lowerBound, (base * 1.18 * 100).rounded() / 100))
        }
        if isTransition { return brisk ? 1.9 : 1.6 }
        switch slot {
        case .clickWave, .pokeBody, .touchTail, .cheer: return brisk ? 1.7 : 1.45
        case .sleeping: return brisk ? 1.1 : 1
        case .idle, .idleVignette: return brisk ? 1.3 : 1.15
        case .remindWater, .remindStand: return brisk ? 1.15 : 1.0
        case .working, .petted, .pouting, .dragged, .review, .failed, .waiting: return brisk ? 1.5 : 1.3
        }
    }
}
