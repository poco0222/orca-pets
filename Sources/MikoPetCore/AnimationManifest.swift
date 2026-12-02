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
    public let row: Int
    public let frames: Int
    public let frameDurationsMs: [Int]
    public let loop: Bool

    public init(row: Int, frames: Int, frameDurationsMs: [Int], loop: Bool) {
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
    public let spritesheet: String
    public let renderingMode: SpriteRenderingMode?
    public let frameWidth: Int
    public let frameHeight: Int
    public let columns: Int
    public let rows: Int
    public let states: [String: AnimationState]

    public init(
        version: Int,
        spritesheet: String,
        renderingMode: SpriteRenderingMode? = nil,
        frameWidth: Int,
        frameHeight: Int,
        columns: Int,
        rows: Int,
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
        columns * frameWidth
    }

    public var expectedSheetHeight: Int {
        rows * frameHeight
    }

    public func state(for name: PetStateName) -> AnimationState? {
        states[name.rawValue]
    }

    public enum ValidationError: Error, Equatable, LocalizedError, Sendable {
        case invalidVersion(Int)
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

        guard !spritesheet.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ValidationError.emptySpritesheetName
        }

        guard frameWidth > 0, frameHeight > 0, columns > 0, rows > 0 else {
            throw ValidationError.nonPositiveDimensions(
                frameWidth: frameWidth,
                frameHeight: frameHeight,
                columns: columns,
                rows: rows
            )
        }

        let missing = Self.requiredStateNames.filter { states[$0] == nil }
        if !missing.isEmpty {
            throw ValidationError.missingRequiredStates(missing)
        }

        var rowOwners: [Int: String] = [:]
        let validRowRange = 0..<rows

        for stateName in states.keys.sorted() {
            guard let state = states[stateName] else { continue }

            guard validRowRange.contains(state.row) else {
                throw ValidationError.rowOutOfBounds(
                    state: stateName,
                    row: state.row,
                    validRange: validRowRange
                )
            }

            if let existingOwner = rowOwners[state.row] {
                throw ValidationError.duplicateRow(
                    row: state.row,
                    states: [existingOwner, stateName]
                )
            }
            rowOwners[state.row] = stateName

            guard (1...columns).contains(state.frames) else {
                throw ValidationError.invalidFrameCount(
                    state: stateName,
                    frames: state.frames,
                    maxColumns: columns
                )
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
    case missingSpritesheet(expectedURL: URL)

    public var errorDescription: String? {
        switch self {
        case let .assetDirectoryNotFound(manifestFilename):
            return "Could not locate asset directory containing '\(manifestFilename)'."
        case let .missingSpritesheet(expectedURL):
            return "Spritesheet file not found at '\(expectedURL.path)'."
        }
    }
}

public struct ResolvedAssets: Equatable, Sendable {
    public let directory: URL
    public let manifestURL: URL
    public let spritesheetURL: URL
    public let manifest: AnimationManifest

    public init(
        directory: URL,
        manifestURL: URL,
        spritesheetURL: URL,
        manifest: AnimationManifest
    ) {
        self.directory = directory
        self.manifestURL = manifestURL
        self.spritesheetURL = spritesheetURL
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

        let manifestURL = directory.appendingPathComponent(manifestFilename)
        let manifest = try AnimationManifest.load(from: manifestURL)

        let spritesheetURL = directory.appendingPathComponent(manifest.spritesheet)
        guard fileManager.fileExists(atPath: spritesheetURL.path) else {
            throw AssetResolverError.missingSpritesheet(expectedURL: spritesheetURL)
        }

        return ResolvedAssets(
            directory: directory,
            manifestURL: manifestURL,
            spritesheetURL: spritesheetURL,
            manifest: manifest
        )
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
