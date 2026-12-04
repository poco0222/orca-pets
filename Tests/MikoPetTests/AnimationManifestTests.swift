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

        #expect([2, 3, 4].contains(manifest.version))
        #expect(manifest.effectiveRenderingMode == .smooth)
        if manifest.version == 2 {
            #expect(manifest.spritesheet == "miko-spritesheet.png")
            #expect(manifest.frameWidth == 512 && manifest.frameHeight == 512)
            #expect(manifest.columns == 6 && manifest.rows == 18)
            #expect(manifest.expectedSheetWidth == 3072 && manifest.expectedSheetHeight == 9216)
        }

        for stateName in AnimationManifest.requiredStateNames {
            #expect(manifest.states[stateName] != nil, "Expected required state '\(stateName)'")
        }

        try manifest.validate()
    }

    @Test("Bundled sprite images decode at their declared dimensions")
    func repoSpritesheetPixelDimensionsMatchManifest() throws {
        let assets = try AssetResolver.loadAssets(overrideDirectory: repoAssetsDirectory)
        let manifest = assets.manifest
        var checked: Set<URL> = []
        for name in manifest.declaredSupportedStates {
            let url = try #require(assets.stateSheetURLs[name])
            guard checked.insert(url).inserted else { continue }
            let state = try #require(manifest.state(for: name))
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            if state.sheet == nil {
                #expect(image.width == manifest.expectedSheetWidth)
                #expect(image.height == manifest.expectedSheetHeight)
            } else {
                #expect(image.width == (state.columns ?? 0) * manifest.resolvedFrameWidth(for: name))
                #expect(image.height == (state.rows ?? 0) * manifest.resolvedFrameHeight(for: name))
            }
        }
    }

    @Test("The shipped pack supplies four transparent 128-pixel RGBA badges")
    func shippedBadges() throws {
        let assets = try AssetResolver.loadAssets(in: repoAssetsDirectory)
        #expect([3, 4].contains(assets.manifest.version))
        #expect(Set(assets.badgeURLs.keys) == Set(PetBadge.allCases))
        for badge in PetBadge.allCases {
            #expect(assets.manifest.badges?[badge.rawValue] == "badges/\(badge.rawValue).png")
            let url = try #require(assets.badgeURLs[badge])
            let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
            #expect(CGImageSourceGetType(source) as String? == "public.png")
            let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
            #expect(image.width == 128 && image.height == 128 && image.bitsPerComponent == 8)
            #expect([.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo))
        }
    }

    @Test("PNG badges require complete chunks, valid checksums and a final IEND")
    func badgePNGIntegrity() throws {
        // One RGBA pixel with IHDR, IDAT and IEND. Each slice includes its chunk's CRC.
        let png = try #require(Data(base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR4nGNgZGL+DwABFAEG1rmmRQAAAABJRU5ErkJggg=="))
        let signature = png.prefix(8)
        let header = png[8..<33]
        let pixels = png[33..<(png.count - 12)]
        let end = png.suffix(12)
        #expect(BadgePNG.hasValidChunks(png))
        var flipped = png
        flipped[45] ^= 1  // Inside the IDAT payload, leaving its stored CRC intact.
        let illegalHeader = try #require(Data(base64Encoded: "AAAADUlIRFIAAAABAAAAAQQGAAAA2uUpiA==")) // RGBA, 4-bit, correct CRC.
        func withChunks(_ chunks: Data...) -> Data { chunks.reduce(signature, +) }
        let malformed: [Data] = [
            png.dropFirst(), png.prefix(45), flipped, png.dropLast(12), png + Data([0]),
            withChunks(header, end), withChunks(pixels, header, end),
            withChunks(header, header, pixels, end), withChunks(illegalHeader, pixels, end)
        ]
        for invalid in malformed {
            #expect(!BadgePNG.hasValidChunks(invalid))
        }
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
        for (idx, state) in PetStateName.coreCases.enumerated() {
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
