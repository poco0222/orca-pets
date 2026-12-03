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
    public let landingHoldFrameIndex: Int?
    public let frames: Int
    public let frameDurationsMs: [Int]
    public let loop: Bool

    public init(
        row: Int? = nil, sheet: String? = nil, columns: Int? = nil, rows: Int? = nil,
        frameWidth: Int? = nil, frameHeight: Int? = nil,
        frames: Int, frameDurationsMs: [Int], loop: Bool,
        typingPoseFrames: [Int]? = nil, landingHoldFrameIndex: Int? = nil,
        typingRecoilFrames: [Int]? = nil, workEntryStartFrame: Int? = nil, idleBlinkStartFrame: Int? = nil,
        loopStartFrame: Int? = nil, holdsPreviousWorkFrame: Bool? = nil,
        strollTurnStartFrame: Int? = nil, dragNeutralFrame: Int? = nil, dragGripOffsets: [Data]? = nil,
        dragPickupOffsets: [String: [Data]]? = nil
    ) {
        self.strollTurnStartFrame = strollTurnStartFrame
        self.dragNeutralFrame = dragNeutralFrame
        self.dragGripOffsets = dragGripOffsets
        self.dragPickupOffsets = dragPickupOffsets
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
    public static let requiredStateNames: [String] = PetStateName.allCases.map(\.rawValue)

    public let version: Int
    public let spritesheet: String?
    public let renderingMode: SpriteRenderingMode?
    public let frameWidth: Int
    public let frameHeight: Int
    public let columns: Int?
    public let rows: Int?
    public let states: [String: AnimationState]

    public init(
        version: Int,
        spritesheet: String? = nil,
        renderingMode: SpriteRenderingMode? = nil,
        frameWidth: Int,
        frameHeight: Int,
        columns: Int? = nil,
        rows: Int? = nil,
        states: [String: AnimationState]
    ) {
        self.version = version
        self.spritesheet = spritesheet
        self.renderingMode = renderingMode
        self.frameWidth = frameWidth
        self.frameHeight = frameHeight
        self.columns = columns
        self.rows = rows
        self.states = states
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

    public func state(for name: PetStateName) -> AnimationState? {
        if let animation = states[name.rawValue] { return animation }
        // The original nine-row v1 pack predates autonomous activities and drag/hover costumes.
        guard version == 1 else { return nil }
        let fallback: PetStateName = (name == .stretching || name == .startled) ? .waving : .idle
        return states[fallback.rawValue]
    }

    public func resolvedFrameWidth(for state: PetStateName) -> Int {
        states[state.rawValue]?.frameWidth ?? frameWidth
    }

    public func resolvedFrameHeight(for state: PetStateName) -> Int {
        states[state.rawValue]?.frameHeight ?? frameHeight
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
        guard state == .jumping, let jumping = self.state(for: state) else { return false }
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
        guard frameWidth > 0, frameHeight > 0,
              (columns ?? (usesSharedSheet ? 0 : 1)) > 0, (rows ?? (usesSharedSheet ? 0 : 1)) > 0,
              !frameWidth.multipliedReportingOverflow(by: columns ?? 1).overflow,
              !frameHeight.multipliedReportingOverflow(by: rows ?? 1).overflow else {
            throw ValidationError.nonPositiveDimensions(frameWidth: frameWidth, frameHeight: frameHeight,
                                                        columns: columns ?? 0, rows: rows ?? 0)
        }

        let required = version == 1 ? Array(Self.requiredStateNames.prefix(9)) : Self.requiredStateNames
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
            if let first = state.strollTurnStartFrame {
                guard ["running-left", "running-right"].contains(stateName), (1..<state.frames).contains(first),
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

    public var errorDescription: String? {
        switch self {
        case let .assetDirectoryNotFound(manifestFilename):
            return "Could not locate asset directory containing '\(manifestFilename)'."
        case let .invalidManifestFile(expectedURL):
            return "Expected a regular animation manifest inside the asset directory at '\(expectedURL.path)'."
        case let .missingSpritesheet(expectedURL):
            return "Spritesheet file not found at '\(expectedURL.path)'."
        }
    }
}

public struct ResolvedAssets: Equatable, Sendable {
    public let directory: URL
    public let manifestURL: URL
    public let spritesheetURL: URL?
    public let stateSheetURLs: [PetStateName: URL]
    public let manifest: AnimationManifest

    public init(
        directory: URL,
        manifestURL: URL,
        spritesheetURL: URL? = nil,
        stateSheetURLs: [PetStateName: URL] = [:],
        manifest: AnimationManifest
    ) {
        self.directory = directory
        self.manifestURL = manifestURL
        self.spritesheetURL = spritesheetURL
        self.stateSheetURLs = stateSheetURLs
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
        var urls: [PetStateName: URL] = [:]
        for (name, state) in manifest.states {
            let url = try state.sheet.map(resolve) ?? sharedURL
            if let stateName = PetStateName(rawValue: name) { urls[stateName] = url }
        }

        let assets = ResolvedAssets(
            directory: directory,
            manifestURL: manifestURL,
            spritesheetURL: sharedURL,
            stateSheetURLs: urls,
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
