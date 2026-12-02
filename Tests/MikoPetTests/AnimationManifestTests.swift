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

    @Test("Decodes and validates Assets/miko-animations.json with all 18 required states and smooth rendering")
    func decodeAndValidateRepoManifest() throws {
        let manifestURL = repoAssetsDirectory.appendingPathComponent(AnimationManifest.defaultFilename)
        let manifest = try AnimationManifest.load(from: manifestURL)

        #expect(manifest.version == 2)
        #expect(manifest.spritesheet == "miko-spritesheet.png")
        #expect(manifest.effectiveRenderingMode == .smooth)
        #expect(manifest.frameWidth == 512)
        #expect(manifest.frameHeight == 512)
        #expect(manifest.columns == 6)
        #expect(manifest.rows == 18)
        #expect(manifest.expectedSheetWidth == 3072)
        #expect(manifest.expectedSheetHeight == 9216)

        for stateName in AnimationManifest.requiredStateNames {
            #expect(manifest.states[stateName] != nil, "Expected required state '\(stateName)'")
        }

        try manifest.validate()
    }

    @Test("Loads Assets/miko-spritesheet.png via ImageIO and verifies exact 3072x9216 pixel dimensions")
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
        #expect(pixelHeight == 9216)

        let cgImage = try #require(
            CGImageSourceCreateImageAtIndex(imageSource, 0, nil),
            "Expected spritesheet PNG to decode into a CGImage"
        )
        #expect(cgImage.width == 3072)
        #expect(cgImage.height == 9216)
    }

    @Test("effectiveRenderingMode defaults to pixelated for v1 and smooth for v2 when omitted")
    func renderingModeDefaultsByVersion() {
        let v1 = AnimationManifest(
            version: 1,
            spritesheet: "miko-spritesheet.png",
            renderingMode: nil,
            frameWidth: 512,
            frameHeight: 512,
            columns: 6,
            rows: 18,
            states: makeValidStates()
        )
        let v2 = AnimationManifest(
            version: 2,
            spritesheet: "miko-spritesheet.png",
            renderingMode: nil,
            frameWidth: 512,
            frameHeight: 512,
            columns: 6,
            rows: 18,
            states: makeValidStates()
        )
        #expect(v1.effectiveRenderingMode == .pixelated)
        #expect(v2.effectiveRenderingMode == .smooth)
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
        states.removeValue(forKey: PetStateName.petted.rawValue)

        let manifest = makeValidManifest(states: states)

        #expect(throws: AnimationManifest.ValidationError.missingRequiredStates([PetStateName.petted.rawValue])) {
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
            row: 18,
            frames: 4,
            frameDurationsMs: [150, 150, 150, 150],
            loop: false
        )
        #expect(throws: AnimationManifest.ValidationError.rowOutOfBounds(state: "failed", row: 18, validRange: 0..<18)) {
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
            version: 2,
            spritesheet: "miko-spritesheet.png",
            renderingMode: .smooth,
            frameWidth: 0,
            frameHeight: 512,
            columns: 6,
            rows: 18,
            states: makeValidStates()
        )
        #expect(throws: AnimationManifest.ValidationError.nonPositiveDimensions(
            frameWidth: 0,
            frameHeight: 512,
            columns: 6,
            rows: 18
        )) {
            try badDimensions.validate()
        }
    }

    private func makeValidStates() -> [String: AnimationState] {
        var dict: [String: AnimationState] = [:]
        for (idx, state) in PetStateName.allCases.enumerated() {
            let frames = (state == .idle || state == .jumping || state == .running || state == .waving) ? 6 : 4
            let loop = !(state == .jumping || state == .waving || state == .failed || state == .startled || state == .stretching)
            dict[state.rawValue] = AnimationState(
                row: idx,
                frames: frames,
                frameDurationsMs: Array(repeating: 150, count: frames),
                loop: loop
            )
        }
        return dict
    }

    private func makeValidManifest(states: [String: AnimationState]) -> AnimationManifest {
        AnimationManifest(
            version: 2,
            spritesheet: "miko-spritesheet.png",
            renderingMode: .smooth,
            frameWidth: 512,
            frameHeight: 512,
            columns: 6,
            rows: 18,
            states: states
        )
    }
}
