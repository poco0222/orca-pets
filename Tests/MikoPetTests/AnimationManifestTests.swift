import Foundation
import ImageIO
import MikoPetCore
import Testing

@Suite("AnimationManifest & Assets")
struct AnimationManifestTests {
    private var repoRootDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // MikoPetTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private var repoAssetsDirectory: URL {
        repoRootDirectory.appendingPathComponent("Assets", isDirectory: true)
    }

    @Test("Decodes and validates Assets/miko-animations.json with all 9 required states")
    func decodeAndValidateRepoManifest() throws {
        let manifestURL = repoAssetsDirectory.appendingPathComponent(AnimationManifest.defaultFilename)
        let manifest = try AnimationManifest.load(from: manifestURL)

        #expect(manifest.version == 1)
        #expect(manifest.spritesheet == "miko-spritesheet.png")
        #expect(manifest.frameWidth == 512)
        #expect(manifest.frameHeight == 512)
        #expect(manifest.columns == 6)
        #expect(manifest.rows == 9)
        #expect(manifest.expectedSheetWidth == 3072)
        #expect(manifest.expectedSheetHeight == 4608)

        for stateName in AnimationManifest.requiredStateNames {
            #expect(manifest.states[stateName] != nil, "Expected required state '\(stateName)'")
        }

        try manifest.validate()
    }

    @Test("Loads Assets/miko-spritesheet.png via ImageIO and verifies exact 3072x4608 pixel dimensions")
    func repoSpritesheetPixelDimensionsMatchManifest() throws {
        let assets = try AssetResolver.loadAssets(overrideDirectory: repoAssetsDirectory)
        let manifest = assets.manifest

        let imageSource = try #require(
            CGImageSourceCreateWithURL(assets.spritesheetURL as CFURL, nil),
            "Failed to open spritesheet via CGImageSource at \(assets.spritesheetURL.path)"
        )

        let properties = try #require(
            CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any],
            "Failed to read image properties from \(assets.spritesheetURL.path)"
        )

        let pixelWidth = try #require(properties[kCGImagePropertyPixelWidth] as? Int)
        let pixelHeight = try #require(properties[kCGImagePropertyPixelHeight] as? Int)

        #expect(pixelWidth == manifest.expectedSheetWidth)
        #expect(pixelHeight == manifest.expectedSheetHeight)
        #expect(pixelWidth == 3072)
        #expect(pixelHeight == 4608)

        let cgImage = try #require(
            CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
            "Expected spritesheet PNG to decode into a CGImage"
        )
        #expect(cgImage.width == 3072)
        #expect(cgImage.height == 4608)
    }

    @Test("AssetResolver finds repo Assets/ from working directory")
    func assetResolverFindsRepoAssetsFromWorkingDirectory() {
        let resolved = AssetResolver.resolveAssetDirectory(
            overrideDirectory: nil,
            workingDirectory: repoRootDirectory
        )
        #expect(resolved?.standardizedFileURL == repoAssetsDirectory.standardizedFileURL)
    }

    @Test("Validation fails when a required state is missing")
    func validationFailsWhenRequiredStateIsMissing() {
        var states = makeValidStates()
        states.removeValue(forKey: PetStateName.waving.rawValue)

        let manifest = makeValidManifest(states: states)

        #expect(throws: AnimationManifest.ValidationError.missingRequiredStates([PetStateName.waving.rawValue])) {
            try manifest.validate()
        }
    }

    @Test("Validation fails when frameDurationsMs count mismatches frames")
    func validationFailsWhenFrameDurationsCountMismatches() {
        var states = makeValidStates()
        states[PetStateName.idle.rawValue] = AnimationState(
            row: 0,
            frames: 6,
            frameDurationsMs: [120, 120, 120],
            loop: true
        )

        let manifest = makeValidManifest(states: states)

        #expect(throws: AnimationManifest.ValidationError.mismatchedFrameDurationsCount(
            state: "idle",
            expected: 6,
            actual: 3
        )) {
            try manifest.validate()
        }
    }

    @Test("Validation fails on duplicate row, out-of-bounds row, non-positive duration, and invalid dimensions")
    func validationFailsOnStructuralErrors() {
        var duplicateRowStates = makeValidStates()
        duplicateRowStates[PetStateName.failed.rawValue] = AnimationState(
            row: 0,
            frames: 4,
            frameDurationsMs: [150, 150, 150, 150],
            loop: false
        )
        #expect(throws: AnimationManifest.ValidationError.duplicateRow(row: 0, states: ["failed", "idle"])) {
            try makeValidManifest(states: duplicateRowStates).validate()
        }

        var outOfBoundsStates = makeValidStates()
        outOfBoundsStates[PetStateName.failed.rawValue] = AnimationState(
            row: 9,
            frames: 4,
            frameDurationsMs: [150, 150, 150, 150],
            loop: false
        )
        #expect(throws: AnimationManifest.ValidationError.rowOutOfBounds(state: "failed", row: 9, validRange: 0..<9)) {
            try makeValidManifest(states: outOfBoundsStates).validate()
        }

        var zeroDurationStates = makeValidStates()
        zeroDurationStates[PetStateName.waiting.rawValue] = AnimationState(
            row: 4,
            frames: 4,
            frameDurationsMs: [150, 0, 150, 150],
            loop: true
        )
        #expect(throws: AnimationManifest.ValidationError.nonPositiveFrameDuration(
            state: "waiting",
            frameIndex: 1,
            durationMs: 0
        )) {
            try makeValidManifest(states: zeroDurationStates).validate()
        }

        let badDimensions = AnimationManifest(
            version: 1,
            spritesheet: "miko-spritesheet.png",
            frameWidth: 0,
            frameHeight: 512,
            columns: 6,
            rows: 9,
            states: makeValidStates()
        )
        #expect(throws: AnimationManifest.ValidationError.nonPositiveDimensions(
            frameWidth: 0,
            frameHeight: 512,
            columns: 6,
            rows: 9
        )) {
            try badDimensions.validate()
        }
    }

    private func makeValidStates() -> [String: AnimationState] {
        [
            "idle": AnimationState(row: 0, frames: 6, frameDurationsMs: Array(repeating: 150, count: 6), loop: true),
            "running-right": AnimationState(row: 1, frames: 4, frameDurationsMs: Array(repeating: 120, count: 4), loop: true),
            "running-left": AnimationState(row: 2, frames: 4, frameDurationsMs: Array(repeating: 120, count: 4), loop: true),
            "jumping": AnimationState(row: 3, frames: 6, frameDurationsMs: Array(repeating: 100, count: 6), loop: false),
            "waiting": AnimationState(row: 4, frames: 4, frameDurationsMs: Array(repeating: 180, count: 4), loop: true),
            "running": AnimationState(row: 5, frames: 6, frameDurationsMs: Array(repeating: 110, count: 6), loop: true),
            "review": AnimationState(row: 6, frames: 4, frameDurationsMs: Array(repeating: 160, count: 4), loop: true),
            "waving": AnimationState(row: 7, frames: 6, frameDurationsMs: Array(repeating: 130, count: 6), loop: false),
            "failed": AnimationState(row: 8, frames: 4, frameDurationsMs: Array(repeating: 160, count: 4), loop: false),
        ]
    }

    private func makeValidManifest(states: [String: AnimationState]) -> AnimationManifest {
        AnimationManifest(
            version: 1,
            spritesheet: "miko-spritesheet.png",
            frameWidth: 512,
            frameHeight: 512,
            columns: 6,
            rows: 9,
            states: states
        )
    }
}
