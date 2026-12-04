import Foundation

public enum SpriteRenderingMode: String, Codable, Equatable, Sendable {
    case pixelated
    case smooth
}

public enum PetStateName: String, CaseIterable, Codable, Hashable, Sendable {
    case idle = "idle"
    case runningRight = "running-right"
    case runningLeft = "running-left"
    case jumping = "jumping"
    case waiting = "waiting"
    case running = "running"
    case review = "review"
    case waving = "waving"
    case failed = "failed"
    case dragged = "dragged"
    case petted = "petted"
    case sleeping = "sleeping"
    case startled = "startled"
    case stretching = "stretching"
    case drinking = "drinking"
    case listening = "listening"
    case peeking = "peeking"
    case sitting = "sitting"
    case notice
    case workIntense = "work-intense"
    case landing
    case drowsySit = "drowsy-sit"
    case pouting
    case rainShelter = "rain-shelter"
    case cheerJump = "cheer-jump"
    case tailGrooming = "tail-grooming"
    case sneakSnack = "sneak-snack"
    case edgePeekLeft = "edge-peek-left"
    case edgePeekRight = "edge-peek-right"
    case tiptoeLeft = "tiptoe-left"
    case tiptoeRight = "tiptoe-right"

    public static let v1CoreCases: [Self] = [.idle, .runningRight, .runningLeft, .jumping, .waiting, .running, .review, .waving, .failed]
    public static let coreCases = v1CoreCases + [.dragged, .petted, .sleeping, .startled, .stretching, .drinking, .listening, .peeking, .sitting]
    public static let optionalV4Cases: [Self] = [.notice, .workIntense, .landing, .drowsySit, .pouting,
        .rainShelter, .cheerJump, .tailGrooming, .sneakSnack, .edgePeekLeft, .edgePeekRight, .tiptoeLeft, .tiptoeRight]

    public var isSeatedWork: Bool { self == .running || self == .workIntense }

    public var isFailureAlert: Bool { self == .failed || self == .rainShelter }
    public var isEdgePeek: Bool { self == .edgePeekLeft || self == .edgePeekRight }
    public var isTiptoe: Bool { self == .tiptoeLeft || self == .tiptoeRight }
    var mustPlayOnce: Bool { [.landing, .notice, .cheerJump, .rainShelter].contains(self) }

    fileprivate var fallback: Self? {
        switch self {
        case .notice, .landing: .idle
        case .workIntense: .running
        case .drowsySit, .pouting, .tailGrooming: .sitting
        case .rainShelter: .failed
        case .cheerJump: .jumping
        case .sneakSnack, .edgePeekLeft, .edgePeekRight: .peeking
        case .tiptoeLeft: .runningLeft
        case .tiptoeRight: .runningRight
        default: nil
        }
    }
}

public struct AnimationSlice: Codable, Equatable, Sendable {
    public let startFrame: Int
    public let frames: Int
    public let clip: String?
    public init(startFrame: Int, frames: Int, clip: String? = nil) {
        self.startFrame = startFrame
        self.frames = frames
        self.clip = clip
    }

    public var endFrame: Int { startFrame + frames }
    public var frameRange: Range<Int> { startFrame..<endFrame }
}

public struct HeadHitRegion: Codable, Equatable, Sendable {
    public let centerX, centerY, radiusX, radiusY, maxY: Double
    public let earMinX, earMaxX, earMaxY: Double?

    public init(centerX: Double, centerY: Double, radiusX: Double, radiusY: Double, maxY: Double,
                earMinX: Double? = nil, earMaxX: Double? = nil, earMaxY: Double? = nil) {
        self.centerX = centerX
        self.centerY = centerY
        self.radiusX = radiusX
        self.radiusY = radiusY
        self.maxY = maxY
        self.earMinX = earMinX
        self.earMaxX = earMaxX
        self.earMaxY = earMaxY
    }

    public func contains(normalizedPoint point: CGPoint) -> Bool {
        guard point.x.isFinite, point.y.isFinite, point.y <= maxY else { return false }
        let dx = (point.x - centerX) / radiusX
        let dy = (point.y - centerY) / radiusY
        if dx * dx + dy * dy < 1 { return true }
        guard let earMinX, let earMaxX, let earMaxY else { return false }
        return point.y < earMaxY && point.x >= earMinX && point.x <= earMaxX
    }

    fileprivate var isValid: Bool {
        let unit = 0.0...1.0
        guard [centerX, centerY, maxY, radiusX, radiusY].allSatisfy(unit.contains),
              radiusX > 0, radiusY > 0 else { return false }
        switch (earMinX, earMaxX, earMaxY) {
        case (nil, nil, nil): return true
        case let (lo?, hi?, y?): return unit.contains(lo) && unit.contains(hi) && lo <= hi && unit.contains(y)
        default: return false
        }
    }

    public static func fallback(for state: PetStateName) -> Self {
        let chin: Double = switch state {
        case .running, .workIntense, .waiting, .review, .failed, .rainShelter: 0.625
        case .sleeping, .startled: 0.59
        case .sitting, .drinking, .drowsySit: 0.565
        default: 0.52
        }
        return Self(centerX: 0.48, centerY: chin - 0.22, radiusX: 0.28, radiusY: 0.23,
                    maxY: chin, earMinX: 0.24, earMaxX: 0.65, earMaxY: chin - 0.24)
    }
}

public struct AnimationState: Codable, Equatable, Sendable {
    public let row: Int?
    public let sheet: String?
    public let columns: Int?
    public let rows: Int?
    public let frameWidth: Int?
    public let frameHeight: Int?
    public let typingPoseFrames: [Int]?
    public let typingRecoilFrames: [Int]?
    public let workEntryStartFrame: Int?
    public let loopStartFrame: Int?
    public let holdsPreviousWorkFrame: Bool?
    public let strollTurnStartFrame: Int?
    public let dragNeutralFrame: Int?
    /// Row-major little-endian Int16 x/y displacements in source pixels, sampled on a square grid.
    public let dragGripOffsets: [Data]?
    public let dragPickupOffsets: [String: [Data]]?
    public let idleBlinkStartFrame: Int?
    public let slices: [String: AnimationSlice]?
    public let headHitRegion: HeadHitRegion?
    public let firstSipCompleteFrame: Int?
    public let landingHoldFrameIndex: Int?
    public let frames: Int
    public let frameDurationsMs: [Int]
    public let loop: Bool

    public var primaryFrameCount: Int {
        guard loop else { return frames }
        let start = loopStartFrame ?? idleBlinkStartFrame ?? 0
        return slices?.values.map(\.startFrame).filter { $0 > start }.min() ?? frames
    }

    public init(
        row: Int? = nil, sheet: String? = nil, columns: Int? = nil, rows: Int? = nil,
        frameWidth: Int? = nil, frameHeight: Int? = nil,
        frames: Int, frameDurationsMs: [Int], loop: Bool,
        typingPoseFrames: [Int]? = nil, landingHoldFrameIndex: Int? = nil,
        typingRecoilFrames: [Int]? = nil, workEntryStartFrame: Int? = nil, idleBlinkStartFrame: Int? = nil,
        loopStartFrame: Int? = nil, holdsPreviousWorkFrame: Bool? = nil,
        strollTurnStartFrame: Int? = nil, dragNeutralFrame: Int? = nil, dragGripOffsets: [Data]? = nil,
        dragPickupOffsets: [String: [Data]]? = nil, slices: [String: AnimationSlice]? = nil,
        headHitRegion: HeadHitRegion? = nil, firstSipCompleteFrame: Int? = nil
    ) {
        self.strollTurnStartFrame = strollTurnStartFrame
        self.dragNeutralFrame = dragNeutralFrame
        self.dragGripOffsets = dragGripOffsets
        self.dragPickupOffsets = dragPickupOffsets
        self.slices = slices
        self.headHitRegion = headHitRegion
        self.firstSipCompleteFrame = firstSipCompleteFrame
        self.sheet = sheet
        self.columns = columns
        self.rows = rows
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.typingPoseFrames = typingPoseFrames
        self.typingRecoilFrames = typingRecoilFrames
        self.workEntryStartFrame = workEntryStartFrame
        self.loopStartFrame = loopStartFrame
        self.holdsPreviousWorkFrame = holdsPreviousWorkFrame
        self.idleBlinkStartFrame = idleBlinkStartFrame
        self.landingHoldFrameIndex = landingHoldFrameIndex
        self.row = row
        self.frames = frames
        self.frameDurationsMs = frameDurationsMs
        self.loop = loop
    }
}

public struct AnimationManifest: Codable, Equatable, Sendable {
    public static let defaultFilename = "miko-animations.json"
    public static let requiredStateNames: [String] = PetStateName.coreCases.map(\.rawValue)

    public let version: Int
    public let spritesheet: String?
    public let renderingMode: SpriteRenderingMode?
    public let frameWidth: Int
    public let frameHeight: Int
    public let columns: Int?
    public let rows: Int?
    public let states: [String: AnimationState]
    public let badges: [String: String]?

    public init(
        version: Int,
        spritesheet: String? = nil,
        renderingMode: SpriteRenderingMode? = nil,
        frameWidth: Int,
        frameHeight: Int,
        columns: Int? = nil,
        rows: Int? = nil,
        states: [String: AnimationState],
        badges: [String: String]? = nil
    ) {
        self.version = version
        self.spritesheet = spritesheet
        self.renderingMode = renderingMode
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.columns = columns
        self.rows = rows
        self.states = states
        self.badges = badges
    }

    public var effectiveRenderingMode: SpriteRenderingMode {
        renderingMode ?? (version >= 2 ? .smooth : .pixelated)
    }

    public var expectedSheetWidth: Int {
        (columns ?? 0) * frameWidth
    }

    public var expectedSheetHeight: Int {
        (rows ?? 0) * frameHeight
    }

    public var declaredSupportedStates: [PetStateName] { PetStateName.allCases.filter(hasDeclaredState) }

    public func hasDeclaredState(_ name: PetStateName) -> Bool { states[name.rawValue] != nil }

    public func resolvedStateName(for name: PetStateName) -> PetStateName {
        if hasDeclaredState(name) { return name }
        let target = name.fallback ?? name
        if hasDeclaredState(target) || version != 1 { return target }
        return target == .stretching || target == .startled ? .waving : .idle
    }

    public func state(for name: PetStateName) -> AnimationState? {
        states[resolvedStateName(for: name).rawValue]
    }

    public func resolvedFrameWidth(for name: PetStateName) -> Int { state(for: name)?.frameWidth ?? frameWidth }
    public func resolvedFrameHeight(for name: PetStateName) -> Int { state(for: name)?.frameHeight ?? frameHeight }

    public func resolvedHeadHitRegion(for name: PetStateName) -> HeadHitRegion {
        let resolved = resolvedStateName(for: name)
        return states[resolved.rawValue]?.headHitRegion ?? .fallback(for: resolved)
    }

    public func resolvedFirstSipCompleteFrame() -> Int {
        guard let drinking = states[PetStateName.drinking.rawValue] else { return 0 }
        return drinking.firstSipCompleteFrame ?? max(0, drinking.frames - 4)
    }

    public func resolvedTypingFrameIndex(forLegacyFrame legacyFrame: Int) -> Int {
        resolvedTypingFrameIndex(forLegacyFrame: legacyFrame, recoil: false)
    }

    public func resolvedTypingFrameIndex(forLegacyFrame legacyFrame: Int, recoil: Bool) -> Int {
        guard let running = state(for: .running), running.frames > 0 else { return 0 }
        if let poses = (recoil ? running.typingRecoilFrames : nil) ?? running.typingPoseFrames, poses.count == 5,
           let slot = [0, 1, 2, 3, 5].firstIndex(of: legacyFrame) {
            return poses[slot]
        }
        let last = running.frames - 1
        if running.frames <= 6 || version < 3 { return min(max(legacyFrame, 0), last) }
        let step = min(max(legacyFrame, 0), 5)
        return (last / 5) * step + ((last % 5) * step + 2) / 5
    }

    public func isLandingHoldFrame(state: PetStateName, frameIndex: Int, durationMs: Int?) -> Bool {
        guard state == .jumping || state == .cheerJump, let jumping = self.state(for: state) else { return false }
        if let hold = jumping.landingHoldFrameIndex { return frameIndex == hold }
        return frameIndex == jumping.frames - 1 && (durationMs ?? 0) >= 1000
    }

    public enum ValidationError: Error, Equatable, LocalizedError, Sendable {
        case invalidVersion(Int)
        case invalidLayout(String)
        case emptySpritesheetName
        case nonPositiveDimensions(frameWidth: Int, frameHeight: Int, columns: Int, rows: Int)
        case missingRequiredStates([String])
        case rowOutOfBounds(state: String, row: Int, validRange: Range<Int>)
        case duplicateRow(row: Int, states: [String])
        case invalidFrameCount(state: String, frames: Int, maxColumns: Int)
        case mismatchedFrameDurationsCount(state: String, expected: Int, actual: Int)
        case nonPositiveFrameDuration(state: String, frameIndex: Int, durationMs: Int)

        public var errorDescription: String? {
            switch self {
            case let .invalidVersion(version):
                return "Manifest version must be positive (got \(version))."
            case let .invalidLayout(message): return message
            case .emptySpritesheetName:
                return "Manifest spritesheet filename must not be empty."
            case let .nonPositiveDimensions(frameWidth, frameHeight, columns, rows):
                return "Manifest dimensions must be positive (frameWidth=\(frameWidth), frameHeight=\(frameHeight), columns=\(columns), rows=\(rows))."
            case let .missingRequiredStates(missing):
                return "Manifest is missing required states: \(missing.joined(separator: ", "))."
            case let .rowOutOfBounds(state, row, validRange):
                return "State '\(state)' has row \(row) outside valid range \(validRange.lowerBound)..<\(validRange.upperBound)."
            case let .duplicateRow(row, states):
                return "Row \(row) is assigned to multiple states: \(states.joined(separator: ", "))."
            case let .invalidFrameCount(state, frames, maxColumns):
                return "State '\(state)' has invalid frame count \(frames) (must be in 1...\(maxColumns))."
            case let .mismatchedFrameDurationsCount(state, expected, actual):
                return "State '\(state)' expects \(expected) frame durations, got \(actual)."
            case let .nonPositiveFrameDuration(state, frameIndex, durationMs):
                return "State '\(state)' frame \(frameIndex) has non-positive duration \(durationMs)ms."
            }
        }
    }

    public func validate() throws {
        guard version > 0 else {
            throw ValidationError.invalidVersion(version)
        }

        let usesSharedSheet = version < 3 || states.values.contains { $0.sheet == nil }
        if usesSharedSheet && spritesheet == nil { throw ValidationError.emptySpritesheetName }
        if let spritesheet { try Self.validateSheetPath(spritesheet) }
        for (name, path) in badges ?? [:] {
            guard PetBadge(rawValue: name) != nil else {
                throw ValidationError.invalidLayout("Unknown badge '\(name)'.")
            }
            try Self.validateSheetPath(path)
        }
        guard frameWidth > 0, frameHeight > 0,
              (columns ?? (usesSharedSheet ? 0 : 1)) > 0, (rows ?? (usesSharedSheet ? 0 : 1)) > 0,
              !frameWidth.multipliedReportingOverflow(by: columns ?? 1).overflow,
              !frameHeight.multipliedReportingOverflow(by: rows ?? 1).overflow else {
            throw ValidationError.nonPositiveDimensions(frameWidth: frameWidth, frameHeight: frameHeight,
                                                        columns: columns ?? 0, rows: rows ?? 0)
        }

        let required = version == 1 ? PetStateName.v1CoreCases.map(\.rawValue) : Self.requiredStateNames
        let missing = required.filter { states[$0] == nil }
        if !missing.isEmpty {
            throw ValidationError.missingRequiredStates(missing)
        }

        var rowOwners: [Int: String] = [:]
        let validRowRange = 0..<(rows ?? 0)

        for stateName in states.keys.sorted() {
            guard let state = states[stateName] else { continue }

            let width = state.frameWidth ?? frameWidth
            let height = state.frameHeight ?? frameHeight
            let capacity: Int
            if let path = state.sheet {
                try Self.validateSheetPath(path)
                guard version >= 3, let cols = state.columns, let rows = state.rows,
                      width > 0, height > 0, cols > 0, rows > 0,
                      !cols.multipliedReportingOverflow(by: rows).overflow,
                      !cols.multipliedReportingOverflow(by: width).overflow,
                      !rows.multipliedReportingOverflow(by: height).overflow else {
                    throw ValidationError.invalidLayout("Invalid per-state grid for '\(stateName)'.")
                }
                capacity = cols * rows
            } else {
                let row = state.row ?? -1
                guard validRowRange.contains(row) else {
                    throw ValidationError.rowOutOfBounds(state: stateName, row: row, validRange: validRowRange)
                }
                if let owner = rowOwners.updateValue(stateName, forKey: row) {
                    throw ValidationError.duplicateRow(row: row, states: [owner, stateName])
                }
                guard width > 0, height > 0, width <= frameWidth, height <= frameHeight else {
                    throw ValidationError.invalidLayout("Invalid shared-sheet frame dimensions for '\(stateName)'.")
                }
                capacity = columns ?? 0
            }
            guard state.frames > 0, state.frames <= capacity else {
                throw ValidationError.invalidFrameCount(state: stateName, frames: state.frames, maxColumns: capacity)
            }
            if state.loop && PetStateName(rawValue: stateName)?.mustPlayOnce == true {
                throw ValidationError.invalidLayout("State '\(stateName)' must play once.")
            }
            if let slices = state.slices {
                let needsLoopStart = (stateName == "sleeping" && slices["yawn"] != nil) ||
                    (stateName == "sneak-snack" && slices["hide"] != nil)
                if needsLoopStart && (!state.loop || state.loopStartFrame == nil) {
                    throw ValidationError.invalidLayout("Tail slice for '\(stateName)' requires a loop and loopStartFrame.")
                }
                let stitched = slices.values.contains { $0.clip != nil }
                var previousEnd: Int?
                for (key, slice) in slices.sorted(by: { $0.value.startFrame < $1.value.startFrame }) {
                    guard !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                          slice.startFrame >= (previousEnd ?? 0), slice.frames > 0,
                          slice.startFrame <= state.frames - slice.frames,
                          slice.startFrame >= (state.idleBlinkStartFrame ?? 0),
                          slice.startFrame > (state.loopStartFrame ?? -1),
                          slice.clip?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true else {
                        throw ValidationError.invalidLayout("Invalid slice '\(key)' for '\(stateName)'.")
                    }
                    if stitched, let previousEnd, slice.startFrame != previousEnd {
                        throw ValidationError.invalidLayout("Gap before slice '\(key)' for '\(stateName)'.")
                    }
                    previousEnd = slice.endFrame
                }
                if stitched && previousEnd != state.frames {
                    throw ValidationError.invalidLayout("Stitched slices for '\(stateName)' must reach the last frame.")
                }
            }
            if state.headHitRegion?.isValid == false {
                throw ValidationError.invalidLayout("Invalid head hit region for '\(stateName)'.")
            }
            if let sip = state.firstSipCompleteFrame, stateName != "drinking" || !(0..<state.frames).contains(sip) {
                throw ValidationError.invalidLayout("Invalid first sip frame for '\(stateName)'.")
            }
            if let first = state.strollTurnStartFrame {
                guard ["running-left", "running-right", "tiptoe-left", "tiptoe-right"].contains(stateName), (1..<state.frames).contains(first),
                      Set(state.frameDurationsMs.dropFirst(first)).count == 1 else {
                    throw ValidationError.invalidLayout("Invalid stroll turn for '\(stateName)'.")
                }
            }
            if state.dragGripOffsets != nil || state.dragNeutralFrame != nil {
                guard stateName == "dragged", let neutral = state.dragNeutralFrame,
                      neutral > 0, neutral < state.frames - 1,
                      let grid = state.dragGripOffsets, grid.count == state.frames,
                      grid.allSatisfy({ $0.count == 25 * 25 * 4 }) else {
                    throw ValidationError.invalidLayout("Invalid drag pose map for '\(stateName)'.")
                }
            }
            if let pickup = state.dragPickupOffsets {
                guard state.dragNeutralFrame != nil, pickup.allSatisfy({ name, maps in
                    guard let count = states[name]?.frames else { return false }
                    return (maps.count == 1 || maps.count == count) && maps.allSatisfy { $0.count == 25 * 25 * 4 }
                }) else { throw ValidationError.invalidLayout("Invalid grip at pickup for '\(stateName)'.") }
            }
            if let poses = state.typingPoseFrames,
               poses.count != 5 || !poses.allSatisfy((0..<state.frames).contains) {
                throw ValidationError.invalidLayout("Invalid typingPoseFrames for '\(stateName)'.")
            }
            if let start = state.workEntryStartFrame,
               stateName != "running" || !state.loop || !(1..<state.frames).contains(start) ||
               !(state.typingPoseFrames?.allSatisfy { $0 < start } ?? false) {
                throw ValidationError.invalidLayout("Invalid work entry frames for '\(stateName)'.")
            }
            if let recoil = state.typingRecoilFrames,
               stateName != "running" || state.typingPoseFrames == nil || recoil.count != 5 ||
               !recoil.allSatisfy((0..<(state.workEntryStartFrame ?? state.frames)).contains) {
                throw ValidationError.invalidLayout("Invalid typing recoil frames for '\(stateName)'.")
            }
            if let start = state.loopStartFrame,
               !state.loop || !(0..<(state.workEntryStartFrame ?? state.frames)).contains(start) {
                throw ValidationError.invalidLayout("Invalid loop start for '\(stateName)'.")
            }
            if let start = state.idleBlinkStartFrame,
               stateName != "idle" || !state.loop || !(1..<state.frames).contains(start) {
                throw ValidationError.invalidLayout("Invalid idle blink frames for '\(stateName)'.")
            }
            if let hold = state.landingHoldFrameIndex, !(1..<state.frames).contains(hold) {
                throw ValidationError.invalidLayout("landingHoldFrameIndex for '\(stateName)' must be in 1..<\(state.frames) (got \(hold)).")
            }

            guard state.frameDurationsMs.count == state.frames else {
                throw ValidationError.mismatchedFrameDurationsCount(
                    state: stateName,
                    expected: state.frames,
                    actual: state.frameDurationsMs.count
                )
            }

            for (index, durationMs) in state.frameDurationsMs.enumerated() where durationMs <= 0 {
                throw ValidationError.nonPositiveFrameDuration(
                    state: stateName,
                    frameIndex: index,
                    durationMs: durationMs
                )
            }
        }
    }

    private static func validateSheetPath(_ path: String) throws {
        guard !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.emptySpritesheetName
        }
        guard !path.hasPrefix("/"), !path.hasPrefix("~"), !path.contains("\\"),
              !path.contains("\0"), !path.split(separator: "/").contains("..") else {
            throw ValidationError.invalidLayout("Unsafe sheet path '\(path)'.")
        }
    }

    public static func decode(from data: Data) throws -> AnimationManifest {
        try JSONDecoder().decode(AnimationManifest.self, from: data)
    }

    public static func load(from url: URL) throws -> AnimationManifest {
        let data = try Data(contentsOf: url)
        let manifest = try decode(from: data)
        try manifest.validate()
        return manifest
    }

    public static func load(
        fromAssetDirectory directory: URL,
        filename: String = defaultFilename
    ) throws -> AnimationManifest {
        try load(from: directory.appendingPathComponent(filename))
    }
}

public enum AssetResolverError: Error, Equatable, LocalizedError, Sendable {
    case assetDirectoryNotFound(manifestFilename: String)
    case invalidManifestFile(expectedURL: URL)
    case missingSpritesheet(expectedURL: URL)
    case missingBadgeImage(badge: String, expectedURL: URL)

    public var errorDescription: String? {
        switch self {
        case let .assetDirectoryNotFound(manifestFilename):
            return "Could not locate asset directory containing '\(manifestFilename)'."
        case let .invalidManifestFile(expectedURL):
            return "Expected a regular animation manifest inside the asset directory at '\(expectedURL.path)'."
        case let .missingSpritesheet(expectedURL):
            return "Spritesheet file not found at '\(expectedURL.path)'."
        case let .missingBadgeImage(badge, expectedURL):
            return "Expected a regular image for badge '\(badge)' inside the asset directory at '\(expectedURL.path)'."
        }
    }
}

public struct ResolvedAssets: Equatable, Sendable {
    public let directory: URL
    public let manifestURL: URL
    public let spritesheetURL: URL?
    public let declaredSheetURLs: [String: URL]
    public var stateSheetURLs: [PetStateName: URL] {
        Dictionary(uniqueKeysWithValues: declaredSheetURLs.compactMap { key, url in
            PetStateName(rawValue: key).map { ($0, url) }
        })
    }

    public func resolvedSheetURL(for name: PetStateName) -> URL? {
        declaredSheetURLs[manifest.resolvedStateName(for: name).rawValue]
    }
    public let badgeURLs: [PetBadge: URL]
    public let manifest: AnimationManifest

    public init(
        directory: URL,
        manifestURL: URL,
        spritesheetURL: URL? = nil,
        stateSheetURLs: [PetStateName: URL] = [:],
        declaredSheetURLs: [String: URL]? = nil,
        badgeURLs: [PetBadge: URL] = [:],
        manifest: AnimationManifest
    ) {
        self.directory = directory
        self.manifestURL = manifestURL
        self.spritesheetURL = spritesheetURL
        self.declaredSheetURLs = declaredSheetURLs ?? Dictionary(uniqueKeysWithValues: stateSheetURLs.map { ($0.key.rawValue, $0.value) })
        self.badgeURLs = badgeURLs
        self.manifest = manifest
    }
}

public enum AssetResolver {
    public static func resolveAssetDirectory(
        overrideDirectory: URL? = nil,
        bundle: Bundle = .main,
        workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        manifestFilename: String = AnimationManifest.defaultFilename,
        fileManager: FileManager = .default
    ) -> URL? {
        // 1. Prefer bundled Resources directory for packaged .app builds.
        if let resourceURL = bundle.resourceURL,
           containsManifest(in: resourceURL, filename: manifestFilename, fileManager: fileManager)
        {
            return resourceURL
        }

        // 2. Caller-supplied fallback directory (either direct asset dir or repo root containing Assets/).
        if let overrideDirectory {
            if containsManifest(in: overrideDirectory, filename: manifestFilename, fileManager: fileManager) {
                return overrideDirectory
            }
            let nestedAssets = overrideDirectory.appendingPathComponent("Assets", isDirectory: true)
            if containsManifest(in: nestedAssets, filename: manifestFilename, fileManager: fileManager) {
                return nestedAssets
            }
        }

        // 3. Development fallback: search upward from working directory and bundle location for repo Assets/.
        var searchRoots: [URL] = [workingDirectory.standardizedFileURL]
        let bundleParent = bundle.bundleURL.standardizedFileURL
        if !searchRoots.contains(bundleParent) {
            searchRoots.append(bundleParent)
        }

        for root in searchRoots {
            var cursor = root
            for _ in 0...6 {
                let candidate = cursor.appendingPathComponent("Assets", isDirectory: true)
                if containsManifest(in: candidate, filename: manifestFilename, fileManager: fileManager) {
                    return candidate
                }
                let parent = cursor.deletingLastPathComponent()
                if parent.path == cursor.path {
                    break
                }
                cursor = parent
            }
        }

        return nil
    }

    public static func loadAssets(
        overrideDirectory: URL? = nil,
        bundle: Bundle = .main,
        workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath),
        manifestFilename: String = AnimationManifest.defaultFilename,
        fileManager: FileManager = .default
    ) throws -> ResolvedAssets {
        guard let directory = resolveAssetDirectory(
            overrideDirectory: overrideDirectory,
            bundle: bundle,
            workingDirectory: workingDirectory,
            manifestFilename: manifestFilename,
            fileManager: fileManager
        ) else {
            throw AssetResolverError.assetDirectoryNotFound(manifestFilename: manifestFilename)
        }

        return try loadAssets(in: directory, manifestFilename: manifestFilename)
    }

    public static func loadAssets(in directory: URL, manifestFilename: String = AnimationManifest.defaultFilename) throws -> ResolvedAssets {
        try resolveAssets(in: directory, manifestFilename: manifestFilename).assets
    }

    public static func packageAssets(from source: URL, to destination: URL) throws {
        let (_, files) = try resolveAssets(in: source, manifestFilename: AnimationManifest.defaultFilename)
        let fm = FileManager.default
        for (path, url) in files {
            let target = destination.appendingPathComponent(path)
            if fm.fileExists(atPath: target.path), fm.contentsEqual(atPath: url.path, andPath: target.path) { continue }
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: url, to: target)
        }
    }

    private static func resolveAssets(in directory: URL, manifestFilename: String) throws -> (assets: ResolvedAssets, files: [String: URL]) {
        let root = directory.resolvingSymlinksInPath().standardizedFileURL
        var files: [String: URL] = [:]
        func resolve(_ path: String) throws -> URL {
            if let existing = files[path] { return existing }
            let candidate = root.appendingPathComponent(path)
            let url = candidate.resolvingSymlinksInPath().standardizedFileURL
            guard url.pathComponents.starts(with: root.pathComponents),
                  url.pathComponents.count > root.pathComponents.count,
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                if path == manifestFilename { throw AssetResolverError.invalidManifestFile(expectedURL: candidate) }
                throw AssetResolverError.missingSpritesheet(expectedURL: candidate)
            }
            files[path] = url
            return url
        }
        let manifestURL = try resolve(manifestFilename)
        let manifest = try AnimationManifest.load(from: manifestURL)
        let sharedURL = manifest.states.values.contains { $0.sheet == nil }
            ? try manifest.spritesheet.map(resolve) : nil
        var declaredURLs: [String: URL] = [:]
        for (name, state) in manifest.states {
            declaredURLs[name] = try state.sheet.map(resolve) ?? sharedURL
        }
        var badgeURLs: [PetBadge: URL] = [:]
        for badge in PetBadge.allCases {
            guard let path = manifest.badges?[badge.rawValue] else { continue }
            do {
                badgeURLs[badge] = try resolve(path)
            } catch {
                throw AssetResolverError.missingBadgeImage(badge: badge.rawValue, expectedURL: root.appendingPathComponent(path))
            }
        }

        let assets = ResolvedAssets(
            directory: directory,
            manifestURL: manifestURL,
            spritesheetURL: sharedURL,
            declaredSheetURLs: declaredURLs,
            badgeURLs: badgeURLs,
            manifest: manifest
        )
        return (assets, files)
    }

    private static func containsManifest(
        in directory: URL,
        filename: String,
        fileManager: FileManager
    ) -> Bool {
        let candidate = directory.appendingPathComponent(filename)
        return fileManager.fileExists(atPath: candidate.path)
    }
}
