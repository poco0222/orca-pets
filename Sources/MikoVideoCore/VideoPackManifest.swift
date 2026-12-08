import Foundation

public struct VideoError: LocalizedError, Sendable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

public enum VideoSlot: String, CaseIterable, Sendable {
    case idle, clickWave, cheer, pokeBody, touchTail, idleVignette, dragged
    case remindWater, remindStand
    case working, waiting, review, failed, petted, sleeping, pouting

    public var isRelay: Bool { [.working, .waiting, .review, .failed, .petted, .sleeping, .pouting].contains(self) }
    public var loops: Bool { self == .idle || self == .dragged }
}

public enum VideoPlaybackTempo: String, CaseIterable, Codable, Equatable, Sendable {
    case original, lively, brisk
}

public struct VideoPlaybackRates: Codable, Equatable, Sendable {
    public static let validRange: ClosedRange<Double> = 0.25...4.0
    public var transitions: Double?
    public var slots: [String: Double]
    public var clips: [String: Double]

    public init(transitions: Double? = nil, slots: [String: Double] = [:], clips: [String: Double] = [:]) {
        self.transitions = transitions
        self.slots = slots
        self.clips = clips
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        transitions = try c.decodeIfPresent(Double.self, forKey: .transitions)
        slots = try c.decodeIfPresent([String: Double].self, forKey: .slots) ?? [:]
        clips = try c.decodeIfPresent([String: Double].self, forKey: .clips) ?? [:]
    }

    public func validate(validPaths: Set<String>) throws {
        func validateRate(_ rate: Double, for key: String) throws {
            guard rate.isFinite, Self.validRange.contains(rate) else { throw VideoError("Invalid playback rate for \(key)") }
        }
        if let transitions { try validateRate(transitions, for: "transitions") }
        for (slot, rate) in slots {
            guard VideoSlot(rawValue: slot) != nil else { throw VideoError("Unknown playback rate slot: \(slot)") }
            try validateRate(rate, for: slot)
        }
        for (path, rate) in clips {
            guard validPaths.contains(path) else { throw VideoError("Undeclared playback rate clip: \(path)") }
            try validateRate(rate, for: path)
        }
    }
}

public struct VideoRelay: Codable, Equatable, Sendable {
    public var start: String?
    public var loop: String
    public var end: String?
    public init(start: String? = nil, loop: String, end: String? = nil) {
        self.start = start
        self.loop = loop
        self.end = end
    }
}

public struct VideoSlots: Codable, Sendable {
    public var loops: [String: [String]] = [:]
    public var oneShots: [String: [String]] = [:]
    public var relays: [String: [VideoRelay]] = [:]
    public init() {}
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        loops = try c.decodeIfPresent([String: [String]].self, forKey: .loops) ?? [:]
        oneShots = try c.decodeIfPresent([String: [String]].self, forKey: .oneShots) ?? [:]
        relays = try c.decodeIfPresent([String: [VideoRelay]].self, forKey: .relays) ?? [:]
    }
}

public struct VideoReferenceAnchor: Codable, Equatable, Sendable {
    public let centerX, footY, subjectHeight: Double
    public let sourceWidth, sourceHeight: Int?
    public let sourceClip: String?

    public init(centerX: Double, footY: Double, subjectHeight: Double, sourceWidth: Int? = nil,
                sourceHeight: Int? = nil, sourceClip: String? = nil) {
        self.centerX = centerX; self.footY = footY; self.subjectHeight = subjectHeight
        self.sourceWidth = sourceWidth; self.sourceHeight = sourceHeight; self.sourceClip = sourceClip
    }

    public func validate() throws {
        guard [centerX, footY, subjectHeight].allSatisfy({ $0 > 0 && $0 <= 1 }),
              (sourceWidth == nil) == (sourceHeight == nil),
              sourceWidth ?? 1 > 0, sourceHeight ?? 1 > 0 else { throw VideoError("Invalid video reference anchor") }
    }
}

public struct VideoPackManifest: Codable, Sendable {
    public var version = 1
    public var name: String
    public var canvasWidth = 512, canvasHeight = 512
    public var footBaselineY = 0.90, standingHeightRatio = 0.74
    public var referenceAnchor: VideoReferenceAnchor?
    public var drinkingFirstSipSeconds: Double?
    public var playbackRates: VideoPlaybackRates?
    public var hitZones = VideoHitZones()
    public var slots = VideoSlots()
    public var clipTimePhases: [String: [String]]?
    public init(name: String) { self.name = name }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        name = try c.decode(String.self, forKey: .name)
        canvasWidth = try c.decodeIfPresent(Int.self, forKey: .canvasWidth) ?? 512
        canvasHeight = try c.decodeIfPresent(Int.self, forKey: .canvasHeight) ?? 512
        footBaselineY = try c.decodeIfPresent(Double.self, forKey: .footBaselineY) ?? 0.9
        standingHeightRatio = try c.decodeIfPresent(Double.self, forKey: .standingHeightRatio) ?? 0.74
        referenceAnchor = try c.decodeIfPresent(VideoReferenceAnchor.self, forKey: .referenceAnchor)
        drinkingFirstSipSeconds = try c.decodeIfPresent(Double.self, forKey: .drinkingFirstSipSeconds)
        playbackRates = try c.decodeIfPresent(VideoPlaybackRates.self, forKey: .playbackRates)
        hitZones = try c.decodeIfPresent(VideoHitZones.self, forKey: .hitZones) ?? .init()
        slots = try c.decode(VideoSlots.self, forKey: .slots)
        clipTimePhases = try c.decodeIfPresent([String: [String]].self, forKey: .clipTimePhases)
    }

    public var drinkingClip: String? {
        slots.oneShots["idleVignette"]?.first { URL(fileURLWithPath: $0).lastPathComponent.lowercased() == "drinking-tea.mov" }
    }

    public func isBeforeFirstSip(clip: String, seconds: Double) -> Bool {
        guard clip == drinkingClip, let marker = drinkingFirstSipSeconds else { return false }
        return seconds >= 0 && seconds < marker
    }

    public var paths: [String] {
        let singles = slots.oneShots.values.flatMap { $0 } + slots.loops.values.flatMap { $0 }
        let relay = slots.relays.values.flatMap { $0 }.flatMap { [$0.start, $0.loop, $0.end].compactMap { $0 } }
        return Set(singles + relay).sorted()
    }

    public func allowedPhases(for clipPath: String) -> Set<VideoTimePhase>? {
        clipTimePhases?[clipPath].map { Set($0.compactMap(VideoTimePhase.init(rawValue:))) }
    }

    public func validate() throws {
        if let marker = drinkingFirstSipSeconds {
            guard marker.isFinite, marker > 0, drinkingClip != nil else { throw VideoError("Invalid first sip marker") }
        }
        try referenceAnchor?.validate()
        let validPaths = Set(paths)
        try playbackRates?.validate(validPaths: validPaths)
        for (path, phases) in clipTimePhases ?? [:] {
            guard validPaths.contains(path), !phases.isEmpty, phases.allSatisfy({ VideoTimePhase(rawValue: $0) != nil }) else {
                throw VideoError("Invalid time phases for \(path)")
            }
        }
        guard version == 1, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...4096).contains(canvasWidth), (1...4096).contains(canvasHeight),
              footBaselineY > 0, footBaselineY <= 1, standingHeightRatio > 0, standingHeightRatio <= footBaselineY,
              hitZones.head.valid, hitZones.body.valid, hitZones.tail.valid,
              slots.loops["idle"]?.isEmpty == false else { throw VideoError("Invalid video pack dimensions, hit zones, or idle pool") }
        for (key, paths) in slots.loops {
            guard VideoSlot(rawValue: key)?.loops == true, !paths.isEmpty else { throw VideoError("Invalid loop pool: \(key)") }
        }
        for (key, paths) in slots.oneShots {
            guard let slot = VideoSlot(rawValue: key), !slot.isRelay, !slot.loops, !paths.isEmpty else {
                throw VideoError("Invalid one-shot pool: \(key)")
            }
        }
        for (key, relays) in slots.relays {
            guard VideoSlot(rawValue: key)?.isRelay == true, !relays.isEmpty else { throw VideoError("Invalid relay: \(key)") }
        }
        for path in paths {
            let components = path.components(separatedBy: "/")
            guard !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
                  !path.contains("\\"), !path.contains(":"), !path.contains("\0"),
                  path.lowercased().hasSuffix(".mov") else { throw VideoError("Unsafe clip path: \(path)") }
        }
    }

    public static func load(in root: URL) throws -> Self {
        let base = root.standardizedFileURL.resolvingSymlinksInPath()
        let url = base.appendingPathComponent("manifest.json").resolvingSymlinksInPath()
        guard url.path.hasPrefix(base.path + "/"),
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { throw VideoError("Manifest escapes video pack") }
        let manifest = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        try manifest.validate()
        for path in manifest.paths {
            let file = base.appendingPathComponent(path).resolvingSymlinksInPath()
            guard file.path.hasPrefix(base.path + "/"),
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw VideoError("Missing or unsafe clip: \(path)")
            }
        }
        return manifest
    }
}
