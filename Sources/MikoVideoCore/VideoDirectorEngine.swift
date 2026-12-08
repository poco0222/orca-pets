import Foundation

public enum VideoTimePhase: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case morning, daytime, evening, lateNight
}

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
    private let manifest: VideoPackManifest
    private var slots: VideoSlots { manifest.slots }
    private let playbackRates: VideoPlaybackRates?
    public private(set) var tempo: VideoPlaybackTempo
    private var random: UInt64
    private var recent: [VideoSlot: [String]] = [:]
    private var relay: VideoRelay?
    private var phase = Phase.single
    private var desired = VideoSlot.idle
    private var preferredClipHint: String?
    private var forceOneShot = false
    private var timePhase: VideoTimePhase?
    private var rotatingIdlePool: [String] = []
    private var queued = false
    private var completedLoops = 0, idleThreshold = 1
    public private(set) var command: VideoPlaybackCommand?

    public var isPlayingOneShot: Bool { phase == .single && command != nil }

    public init(manifest: VideoPackManifest, seed: UInt64, tempo: VideoPlaybackTempo = .lively) {
        self.manifest = manifest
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
                                 timePhase: VideoTimePhase? = nil) -> VideoPlaybackCommand? {
        let samePhase = self.timePhase == timePhase
        let same = desired == slot && preferredClipHint == hint && self.forceOneShot == forceOneShot
            && (hint != nil || samePhase)
        desired = slot
        preferredClipHint = hint
        self.forceOneShot = forceOneShot
        self.timePhase = timePhase
        if !interrupt, let command, command.reason == .working, slot == .working, hint == nil, !forceOneShot,
           phase == .loop || phase == .intro, isAllowed(relay?.loop ?? command.clipPath) {
            queued = false
            return nil
        }
        if command != nil, same, !restart, !interrupt { return nil }
        if !interrupt {
            if phase == .outro {
                // A wake arriving while the matching sleep-end is playing consumes that completion.
                if let command, command.reason == .sleeping && slot == .sleeping && forceOneShot,
                   hint.map({ Self.matches(command.clipPath, hint: $0) }) ?? true {
                    phase = .single
                }
                return nil
            }
            if phase == .intro { queued = true; return nil }
            if phase == .loop { return exitLoop() }
        }
        return enter(fade: interrupt ? 120 : 150)
    }

    public func peekNextLoopCommand() -> VideoPlaybackCommand? {
        var copy = self
        return copy.loopCompleted()
    }

    public mutating func loopCompleted() -> VideoPlaybackCommand? {
        guard phase == .loop, let current = command, current.reason == .idle,
              let primary = rotatingIdlePool.first, rotatingIdlePool.count > 1 else { return nil }
        completedLoops += 1
        guard completedLoops >= idleThreshold else { return nil }
        if current.clipPath != primary { return play(primary, .loop, .idle, 0, rotatingIdle: true) }
        let variants = Array(rotatingIdlePool.dropFirst())
        guard let index = select(variants, for: .idle) else { return nil }
        return play(variants[index], .loop, .idle, 0, rotatingIdle: true)
    }

    public mutating func finished(returningTo successor: VideoSlot = .idle, preferredClipHint hint: String? = nil,
                                  forceOneShot: Bool = false, timePhase: VideoTimePhase? = nil) -> VideoPlaybackCommand? {
        guard let current = command else { return nil }
        switch phase {
        case .intro:
            guard let relay else { return nil }
            if queued { return exitLoop() }
            return play(relay.loop, .loop, current.reason, 0)
        case .outro: return enter()
        case .single:
            desired = successor
            preferredClipHint = hint
            self.forceOneShot = forceOneShot
            self.timePhase = timePhase
            return enter(rotatingIdle: current.speechCue == .silent && successor == .idle)
        case .loop: return nil
        }
    }

    private static func matches(_ path: String, hint: String) -> Bool {
        URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent.lowercased() == hint.lowercased()
    }

    private func isAllowed(_ path: String) -> Bool {
        guard let timePhase else { return true }
        return manifest.allowedPhases(for: path)?.contains(timePhase) ?? true
    }

    private mutating func exitLoop() -> VideoPlaybackCommand? {
        queued = false
        if command?.reason == .sleeping && desired == .sleeping && forceOneShot { return enter(fade: 0) }
        if let end = relay?.end, let current = command?.reason { return play(end, .outro, current, 0) }
        return enter()
    }

    private mutating func enter(fade: Int = 150, rotatingIdle: Bool = false) -> VideoPlaybackCommand? {
        let slot = desired
        let previousRelay = relay
        relay = nil
        queued = false
        rotatingIdlePool = []
        if slot == .sleeping && forceOneShot {
            let currentEnd = command?.reason == .sleeping ? previousRelay?.end : nil
            let ends = [currentEnd].compactMap { $0 } + (slots.relays[slot.rawValue]?.compactMap(\.end) ?? [])
            if let hint = preferredClipHint {
                guard let path = ends.first(where: { Self.matches($0, hint: hint) }) else { return fallbackToIdle(fade: fade) }
                return play(path, .single, slot, fade)
            }
            if let end = ends.first(where: isAllowed) { return play(end, .single, slot, fade) }
            if timePhase != nil { return fallbackToIdle(fade: fade) }
            let path = slots.oneShots["cheer"]?.first ?? slots.loops["idle"]?.first
            return path.map { play($0, .single, slot, fade) }
        }
        if let pool = slots.relays[slot.rawValue] {
            if let hint = preferredClipHint {
                for item in pool {
                    if let start = item.start, Self.matches(start, hint: hint) {
                        relay = item
                        return play(start, forceOneShot ? .single : .intro, slot, fade)
                    }
                    if Self.matches(item.loop, hint: hint) {
                        relay = item
                        return play(item.loop, forceOneShot ? .single : .loop, slot, fade)
                    }
                    if forceOneShot, let end = item.end, Self.matches(end, hint: hint) {
                        return play(end, .single, slot, fade)
                    }
                }
                return fallbackToIdle(fade: fade)
            }
            let eligible = pool.filter { [$0.start, $0.loop, $0.end].compactMap { $0 }.allSatisfy(isAllowed) }
            guard let index = select(eligible.map(\.loop), for: slot) else { return fallbackToIdle(fade: fade) }
            let selected = eligible[index]
            relay = selected
            return play(selected.start ?? selected.loop, forceOneShot ? .single : (selected.start == nil ? .loop : .intro), slot, fade)
        }
        let pool = preferredClipHint == nil
            ? resolvedPool(for: slot).filter(isAllowed)
            : slots.loops[slot.rawValue] ?? slots.oneShots[slot.rawValue] ?? []
        let path: String
        if let hint = preferredClipHint {
            guard let exact = pool.first(where: { Self.matches($0, hint: hint) }) else { return fallbackToIdle(fade: fade) }
            path = exact
        } else {
            guard let index = select(pool, for: slot) else { return fallbackToIdle(fade: fade) }
            path = pool[index]
            if slot == .idle && !forceOneShot { rotatingIdlePool = pool }
        }
        return play(path, !forceOneShot && (slot.loops || slot.isRelay) ? .loop : .single, slot, fade, rotatingIdle: rotatingIdle)
    }

    private mutating func fallbackToIdle(fade: Int) -> VideoPlaybackCommand? {
        let idle = slots.loops[VideoSlot.idle.rawValue] ?? []
        let eligible = idle.filter(isAllowed)
        rotatingIdlePool = eligible.isEmpty ? idle : eligible
        guard let path = rotatingIdlePool.first else { return nil }
        return play(path, .loop, .idle, fade, rotatingIdle: true)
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
        if phase == .loop && slot == .idle { idleThreshold = path == rotatingIdlePool.first ? 2 + draw(3) : 1 }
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
