#!/usr/bin/env swift

import CoreGraphics
import Foundation
import ImageIO

// MARK: - CLI Configuration

struct Config {
    var newDir: URL
    var oldDir: URL
    var apngPath: URL
    var outputDir: URL

    static func parse(arguments: [String], scriptPath: String) throws -> Config {
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let resolvedScript = URL(fileURLWithPath: scriptPath, relativeTo: cwd).standardizedFileURL
        let repoRoot = resolvedScript.deletingLastPathComponent().deletingLastPathComponent()

        var config = Config(
            newDir: URL(fileURLWithPath: "/Users/poco/orca/projects/对话/miko-fox.codex-pet", isDirectory: true),
            oldDir: URL(
                fileURLWithPath: "/Users/poco/Library/Application Support/Orca/sidekicks/custom/8863e44d-10d8-44a5-9ba6-4aae39dc3f22",
                isDirectory: true
            ),
            apngPath: URL(fileURLWithPath: "/Users/poco/orca/projects/对话/miko-fox-animated.png"),
            outputDir: repoRoot.appendingPathComponent("Assets", isDirectory: true)
        )

        var idx = 1
        while idx < arguments.count {
            let arg = arguments[idx]
            switch arg {
            case "-h", "--help":
                printUsage()
                exit(0)
            case "--new-dir":
                config.newDir = try nextURL(arguments, &idx, flag: arg, isDirectory: true)
            case "--old-dir":
                config.oldDir = try nextURL(arguments, &idx, flag: arg, isDirectory: true)
            case "--apng":
                config.apngPath = try nextURL(arguments, &idx, flag: arg, isDirectory: false)
            case "--output-dir":
                config.outputDir = try nextURL(arguments, &idx, flag: arg, isDirectory: true)
            default:
                throw ScriptError.invalidArgument("Unknown argument: \(arg)")
            }
            idx += 1
        }
        return config
    }

    private static func nextURL(_ args: [String], _ idx: inout Int, flag: String, isDirectory: Bool) throws -> URL {
        idx += 1
        guard idx < args.count else {
            throw ScriptError.invalidArgument("Missing value for \(flag)")
        }
        return URL(fileURLWithPath: args[idx], isDirectory: isDirectory).standardizedFileURL
    }

    private static func printUsage() {
        print("""
        Usage: swift Scripts/merge_miko_assets.swift [options]

        Losslessly merges Miko's 7-state and 9-state spritesheets into Assets/miko-spritesheet.png,
        generates Assets/miko-animations.json, copies Assets/miko-fox-animated.png, and runs
        pixel-exact self-verification.

        Options:
          --new-dir <dir>      Source 7-state pet directory (pet.json + spritesheet.png)
          --old-dir <dir>      Source 9-state pet directory (pet.json + spritesheet.png)
          --apng <file>        Reference animated PNG to copy verbatim
          --output-dir <dir>   Output Assets directory (default: <repo>/Assets)
          -h, --help           Show this help message
        """)
    }
}

// MARK: - Models & Errors

enum ScriptError: LocalizedError {
    case invalidArgument(String)
    case missingFile(String)
    case invalidManifest(String)
    case imageIOFailure(String)
    case verificationFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArgument(let msg),
             .missingFile(let msg),
             .invalidManifest(let msg),
             .imageIOFailure(let msg),
             .verificationFailed(let msg):
            return msg
        }
    }
}

struct SourcePetManifest: Decodable {
    struct FrameSize: Decodable, Equatable {
        let width: Int
        let height: Int
    }

    struct Animation: Decodable {
        let row: Int
        let frames: Int
        let frameDurationsMs: [Int]
    }

    let frame: FrameSize
    let spritesheetPath: String?
    let animations: [String: Animation]
}

struct OutputAnimationManifest: Codable, Equatable {
    struct State: Codable, Equatable {
        let row: Int
        let frames: Int
        let frameDurationsMs: [Int]
        let loop: Bool
    }

    let version: Int
    let spritesheet: String
    let frameWidth: Int
    let frameHeight: Int
    let columns: Int
    let rows: Int
    let states: [String: State]
}

enum SheetOrigin: String {
    case new7 = "7-state"
    case old9 = "9-state"
}

struct TargetRowSpec {
    let state: String
    let origin: SheetOrigin
    let outputRow: Int
    let loop: Bool
}

// MARK: - Image Helpers

func loadCGImage(at url: URL) throws -> CGImage {
    guard FileManager.default.fileExists(atPath: url.path) else {
        throw ScriptError.missingFile("Missing image: \(url.path)")
    }
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
        throw ScriptError.imageIOFailure("Failed to decode PNG at \(url.path)")
    }
    return image
}

/// Extracts top-down straight 8-bit RGBA pixels directly from CGImage's data provider
/// without premultiplication, resampling, or color conversion.
func extractStraightRGBA8(from image: CGImage, label: String) throws -> [UInt8] {
    guard image.bitsPerComponent == 8,
          image.bitsPerPixel == 32,
          image.alphaInfo == .last,
          image.byteOrderInfo == .orderDefault else {
        throw ScriptError.imageIOFailure(
            "\(label): expected 8-bit straight RGBA (bpc=8, bpp=32, alpha=.last, order=.orderDefault), " +
            "got bpc=\(image.bitsPerComponent), bpp=\(image.bitsPerPixel), " +
            "alpha=\(image.alphaInfo.rawValue), order=\(image.byteOrderInfo.rawValue)"
        )
    }

    let width = image.width
    let height = image.height
    let tightRowBytes = width * 4
    guard image.bytesPerRow >= tightRowBytes else {
        throw ScriptError.imageIOFailure("\(label): unexpected bytesPerRow \(image.bytesPerRow) < \(tightRowBytes)")
    }
    guard let provider = image.dataProvider,
          let cfData = provider.data else {
        throw ScriptError.imageIOFailure("\(label): unable to access raw pixel data")
    }

    let rawData = cfData as Data
    let minRequiredBytes = image.bytesPerRow * (height - 1) + tightRowBytes
    guard rawData.count >= minRequiredBytes else {
        throw ScriptError.imageIOFailure("\(label): raw buffer too small (\(rawData.count) < \(minRequiredBytes))")
    }

    if image.bytesPerRow == tightRowBytes && rawData.count == tightRowBytes * height {
        return Array(rawData)
    }

    var result = [UInt8](repeating: 0, count: tightRowBytes * height)
    rawData.withUnsafeBytes { srcRaw in
        let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress!
        result.withUnsafeMutableBytes { dstRaw in
            let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress!
            for y in 0..<height {
                memcpy(dstPtr + y * tightRowBytes, srcPtr + y * image.bytesPerRow, tightRowBytes)
            }
        }
    }
    return result
}

/// Decodes a CGImage into a standardized 8-bit sRGB premultiplied RGBA buffer via CoreGraphics
/// to cross-check orientation, color space, and alpha rendering.
func decodeViaCGContextRGBA8(from image: CGImage, label: String) throws -> [UInt8] {
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
        throw ScriptError.imageIOFailure("Unable to create sRGB color space")
    }
    let width = image.width
    let height = image.height
    let bytesPerRow = width * 4
    var buffer = [UInt8](repeating: 0, count: bytesPerRow * height)

    let ok = buffer.withUnsafeMutableBytes { raw -> Bool in
        guard let ctx = CGContext(
            data: raw.baseAddress,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: srgb,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return false
        }
        ctx.interpolationQuality = .none
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return true
    }

    guard ok else {
        throw ScriptError.imageIOFailure("\(label): failed to decode into CGContext")
    }
    return buffer
}

func writeStraightRGBA8PNG(_ pixels: [UInt8], width: Int, height: Int, colorSpace: CGColorSpace, to url: URL) throws {
    let bytesPerRow = width * 4
    guard pixels.count == bytesPerRow * height else {
        throw ScriptError.imageIOFailure("Buffer size mismatch for output PNG")
    }
    let data = Data(pixels)
    guard let provider = CGDataProvider(data: data as CFData),
          let cgImage = CGImage(
              width: width,
              height: height,
              bitsPerComponent: 8,
              bitsPerPixel: 32,
              bytesPerRow: bytesPerRow,
              space: colorSpace,
              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
              provider: provider,
              decode: nil,
              shouldInterpolate: false,
              intent: .defaultIntent
          ) else {
        throw ScriptError.imageIOFailure("Failed to build output CGImage")
    }

    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else {
        throw ScriptError.imageIOFailure("Failed to create PNG destination at \(url.path)")
    }
    CGImageDestinationAddImage(dest, cgImage, nil)
    guard CGImageDestinationFinalize(dest) else {
        throw ScriptError.imageIOFailure("Failed to write PNG to \(url.path)")
    }
}

func assertRowBytesEqual(
    source: [UInt8],
    sourceRow: Int,
    output: [UInt8],
    outputRow: Int,
    rowByteCount: Int,
    width: Int,
    state: String,
    passName: String
) throws {
    let srcStart = sourceRow * rowByteCount
    let dstStart = outputRow * rowByteCount

    let equal = source.withUnsafeBytes { sRaw in
        output.withUnsafeBytes { dRaw in
            memcmp(sRaw.baseAddress! + srcStart, dRaw.baseAddress! + dstStart, rowByteCount) == 0
        }
    }
    if equal { return }

    // Locate first mismatched pixel for actionable diagnostics.
    for offset in 0..<rowByteCount {
        let sVal = source[srcStart + offset]
        let dVal = output[dstStart + offset]
        if sVal != dVal {
            let pixelIndex = offset / 4
            let channel = ["R", "G", "B", "A"][offset % 4]
            let x = pixelIndex % width
            let y = pixelIndex / width
            throw ScriptError.verificationFailed(
                "[\(passName)] Pixel mismatch in state '\(state)' (srcRow \(sourceRow) -> dstRow \(outputRow)) " +
                "at local (\(x), \(y)) channel \(channel): source=\(sVal), output=\(dVal)"
            )
        }
    }
}

func countNonEmptyFrames(in rgba: [UInt8], row: Int, columns: Int, frameWidth: Int, frameHeight: Int) -> Int {
    let sheetWidth = columns * frameWidth
    var nonEmpty = 0
    for col in 0..<columns {
        var hasOpaquePixel = false
        outer: for ly in 0..<frameHeight {
            let y = row * frameHeight + ly
            let rowBase = (y * sheetWidth + col * frameWidth) * 4
            for lx in 0..<frameWidth {
                if rgba[rowBase + lx * 4 + 3] > 0 {
                    hasOpaquePixel = true
                    break outer
                }
            }
        }
        if hasOpaquePixel {
            nonEmpty += 1
        }
    }
    return nonEmpty
}

func installBatchAtomically(
    _ items: [(staged: URL, destination: URL)],
    stagingDir: URL,
    fileManager: FileManager
) throws {
    let backupDir = stagingDir.appendingPathComponent("backup", isDirectory: true)
    try fileManager.createDirectory(at: backupDir, withIntermediateDirectories: false)

    var committed: [(destination: URL, backup: URL?)] = []
    do {
        for item in items {
            var st = stat()
            let destinationExists = lstat(item.destination.path, &st) == 0
            if destinationExists {
                let backupURL = backupDir.appendingPathComponent(item.destination.lastPathComponent)
                try fileManager.moveItem(at: item.destination, to: backupURL)
                do {
                    try fileManager.moveItem(at: item.staged, to: item.destination)
                } catch {
                    try? fileManager.moveItem(at: backupURL, to: item.destination)
                    throw error
                }
                committed.append((destination: item.destination, backup: backupURL))
            } else {
                try fileManager.moveItem(at: item.staged, to: item.destination)
                committed.append((destination: item.destination, backup: nil))
            }
        }
    } catch {
        for entry in committed.reversed() {
            if let backupURL = entry.backup {
                if (try? fileManager.replaceItemAt(entry.destination, withItemAt: backupURL)) == nil {
                    try? fileManager.removeItem(at: entry.destination)
                    try? fileManager.moveItem(at: backupURL, to: entry.destination)
                }
            } else {
                try? fileManager.removeItem(at: entry.destination)
            }
        }
        throw error
    }
}

// MARK: - Main

func run() throws {
    let config = try Config.parse(arguments: CommandLine.arguments, scriptPath: #filePath)
    let fm = FileManager.default

    let newManifestURL = config.newDir.appendingPathComponent("pet.json")
    let oldManifestURL = config.oldDir.appendingPathComponent("pet.json")
    guard fm.fileExists(atPath: newManifestURL.path) else {
        throw ScriptError.missingFile("Missing 7-state pet.json: \(newManifestURL.path)")
    }
    guard fm.fileExists(atPath: oldManifestURL.path) else {
        throw ScriptError.missingFile("Missing 9-state pet.json: \(oldManifestURL.path)")
    }
    guard fm.fileExists(atPath: config.apngPath.path) else {
        throw ScriptError.missingFile("Missing reference APNG: \(config.apngPath.path)")
    }
    let apngData = try Data(contentsOf: config.apngPath)

    let decoder = JSONDecoder()
    let newManifest = try decoder.decode(SourcePetManifest.self, from: Data(contentsOf: newManifestURL))
    let oldManifest = try decoder.decode(SourcePetManifest.self, from: Data(contentsOf: oldManifestURL))

    guard newManifest.frame == oldManifest.frame,
          newManifest.frame.width == 512,
          newManifest.frame.height == 512 else {
        throw ScriptError.invalidManifest(
            "Unexpected frame size: new=\(newManifest.frame), old=\(oldManifest.frame) (expected 512x512)"
        )
    }

    let frameWidth = newManifest.frame.width
    let frameHeight = newManifest.frame.height
    let columns = 6
    let outputRows = 9
    let outputWidth = columns * frameWidth
    let outputHeight = outputRows * frameHeight

    let newSheetURL = config.newDir.appendingPathComponent(newManifest.spritesheetPath ?? "spritesheet.png")
    let oldSheetURL = config.oldDir.appendingPathComponent(oldManifest.spritesheetPath ?? "spritesheet.png")

    let newImage = try loadCGImage(at: newSheetURL)
    let oldImage = try loadCGImage(at: oldSheetURL)

    guard newImage.width == outputWidth, newImage.height == 7 * frameHeight else {
        throw ScriptError.invalidManifest(
            "Unexpected 7-state sheet size: \(newImage.width)x\(newImage.height) (expected \(outputWidth)x\(7 * frameHeight))"
        )
    }
    guard oldImage.width == outputWidth, oldImage.height == 9 * frameHeight else {
        throw ScriptError.invalidManifest(
            "Unexpected 9-state sheet size: \(oldImage.width)x\(oldImage.height) (expected \(outputWidth)x\(9 * frameHeight))"
        )
    }

    let targetSpecs: [TargetRowSpec] = [
        .init(state: "idle",          origin: .new7, outputRow: 0, loop: true),
        .init(state: "running-right", origin: .new7, outputRow: 1, loop: true),
        .init(state: "running-left",  origin: .new7, outputRow: 2, loop: true),
        .init(state: "jumping",       origin: .new7, outputRow: 3, loop: false),
        .init(state: "waiting",       origin: .new7, outputRow: 4, loop: true),
        .init(state: "running",       origin: .new7, outputRow: 5, loop: true),
        .init(state: "review",        origin: .new7, outputRow: 6, loop: true),
        .init(state: "waving",        origin: .old9, outputRow: 7, loop: false),
        .init(state: "failed",        origin: .old9, outputRow: 8, loop: false),
    ]

    struct ResolvedRow {
        let spec: TargetRowSpec
        let sourceRow: Int
        let frames: Int
        let frameDurationsMs: [Int]
    }

    var resolvedRows: [ResolvedRow] = []
    var outputStates: [String: OutputAnimationManifest.State] = [:]

    for spec in targetSpecs {
        let srcManifest = (spec.origin == .new7) ? newManifest : oldManifest
        let maxSourceRows = (spec.origin == .new7) ? 7 : 9

        guard let srcAnim = srcManifest.animations[spec.state] else {
            throw ScriptError.invalidManifest("Missing state '\(spec.state)' in \(spec.origin.rawValue) pet.json")
        }
        guard (0..<maxSourceRows).contains(srcAnim.row) else {
            throw ScriptError.invalidManifest("State '\(spec.state)' row \(srcAnim.row) out of range 0..<\(maxSourceRows)")
        }
        if spec.origin == .new7 && srcAnim.row != spec.outputRow {
            throw ScriptError.invalidManifest(
                "Unexpected 7-state row order for '\(spec.state)': found row \(srcAnim.row), expected \(spec.outputRow)"
            )
        }
        guard (1...columns).contains(srcAnim.frames) else {
            throw ScriptError.invalidManifest("State '\(spec.state)' has invalid frame count \(srcAnim.frames)")
        }
        guard srcAnim.frameDurationsMs.count == srcAnim.frames,
              srcAnim.frameDurationsMs.allSatisfy({ $0 > 0 }) else {
            throw ScriptError.invalidManifest("State '\(spec.state)' has invalid frameDurationsMs: \(srcAnim.frameDurationsMs)")
        }

        resolvedRows.append(
            ResolvedRow(
                spec: spec,
                sourceRow: srcAnim.row,
                frames: srcAnim.frames,
                frameDurationsMs: srcAnim.frameDurationsMs
            )
        )
        outputStates[spec.state] = OutputAnimationManifest.State(
            row: spec.outputRow,
            frames: srcAnim.frames,
            frameDurationsMs: srcAnim.frameDurationsMs,
            loop: spec.loop
        )
    }

    // Decode source sheets losslessly into top-down straight RGBA8 buffers.
    let newStraight = try extractStraightRGBA8(from: newImage, label: "7-state sheet")
    let oldStraight = try extractStraightRGBA8(from: oldImage, label: "9-state sheet")

    let rowByteCount = frameHeight * outputWidth * 4
    var outputStraight = [UInt8](repeating: 0, count: outputRows * rowByteCount)

    outputStraight.withUnsafeMutableBytes { dstRaw in
        let dstPtr = dstRaw.bindMemory(to: UInt8.self).baseAddress!
        for item in resolvedRows {
            let srcBuf = (item.spec.origin == .new7) ? newStraight : oldStraight
            srcBuf.withUnsafeBytes { srcRaw in
                let srcPtr = srcRaw.bindMemory(to: UInt8.self).baseAddress!
                memcpy(
                    dstPtr + item.spec.outputRow * rowByteCount,
                    srcPtr + item.sourceRow * rowByteCount,
                    rowByteCount
                )
            }
        }
    }

    try fm.createDirectory(at: config.outputDir, withIntermediateDirectories: true)

    let stagingDir = config.outputDir.appendingPathComponent(".merge-staging-\(UUID().uuidString)", isDirectory: true)
    try fm.createDirectory(at: stagingDir, withIntermediateDirectories: false)
    defer {
        try? fm.removeItem(at: stagingDir)
    }

    let stagedSheetURL = stagingDir.appendingPathComponent("miko-spritesheet.png")
    let stagedManifestURL = stagingDir.appendingPathComponent("miko-animations.json")
    let stagedAPNGURL = stagingDir.appendingPathComponent("miko-fox-animated.png")

    let outputSheetURL = config.outputDir.appendingPathComponent("miko-spritesheet.png")
    let outputManifestURL = config.outputDir.appendingPathComponent("miko-animations.json")
    let outputAPNGURL = config.outputDir.appendingPathComponent("miko-fox-animated.png")

    // Stage all 3 output files before modifying any live destination file.
    guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else {
        throw ScriptError.imageIOFailure("Failed to create sRGB color space")
    }
    try writeStraightRGBA8PNG(
        outputStraight,
        width: outputWidth,
        height: outputHeight,
        colorSpace: newImage.colorSpace ?? srgb,
        to: stagedSheetURL
    )

    let outputManifest = OutputAnimationManifest(
        version: 1,
        spritesheet: "miko-spritesheet.png",
        frameWidth: frameWidth,
        frameHeight: frameHeight,
        columns: columns,
        rows: outputRows,
        states: outputStates
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    var jsonData = try encoder.encode(outputManifest)
    jsonData.append(0x0A)
    try jsonData.write(to: stagedManifestURL, options: .atomic)

    try apngData.write(to: stagedAPNGURL, options: .atomic)

    // Verify all staged files before committing to destination paths.
    let reloadedImage = try loadCGImage(at: stagedSheetURL)
    guard reloadedImage.width == outputWidth, reloadedImage.height == outputHeight else {
        throw ScriptError.verificationFailed(
            "Reloaded output dimensions \(reloadedImage.width)x\(reloadedImage.height) != \(outputWidth)x\(outputHeight)"
        )
    }

    let reloadedStraight = try extractStraightRGBA8(from: reloadedImage, label: "staged output sheet")
    let newCG = try decodeViaCGContextRGBA8(from: newImage, label: "7-state sheet")
    let oldCG = try decodeViaCGContextRGBA8(from: oldImage, label: "9-state sheet")
    let reloadedCG = try decodeViaCGContextRGBA8(from: reloadedImage, label: "staged output sheet")

    for item in resolvedRows {
        let srcStraight = (item.spec.origin == .new7) ? newStraight : oldStraight
        try assertRowBytesEqual(
            source: srcStraight,
            sourceRow: item.sourceRow,
            output: reloadedStraight,
            outputRow: item.spec.outputRow,
            rowByteCount: rowByteCount,
            width: outputWidth,
            state: item.spec.state,
            passName: "straight-RGBA8"
        )

        let srcCG = (item.spec.origin == .new7) ? newCG : oldCG
        try assertRowBytesEqual(
            source: srcCG,
            sourceRow: item.sourceRow,
            output: reloadedCG,
            outputRow: item.spec.outputRow,
            rowByteCount: rowByteCount,
            width: outputWidth,
            state: item.spec.state,
            passName: "CGContext-RGBA8"
        )

        let actualFrames = countNonEmptyFrames(
            in: reloadedStraight,
            row: item.spec.outputRow,
            columns: columns,
            frameWidth: frameWidth,
            frameHeight: frameHeight
        )
        guard actualFrames == item.frames else {
            throw ScriptError.verificationFailed(
                "State '\(item.spec.state)' row \(item.spec.outputRow): expected \(item.frames) non-empty frames, found \(actualFrames)"
            )
        }
    }

    let reloadedManifest = try decoder.decode(OutputAnimationManifest.self, from: Data(contentsOf: stagedManifestURL))
    guard reloadedManifest == outputManifest else {
        throw ScriptError.verificationFailed("Round-trip JSON verification failed")
    }

    let copiedAPNGData = try Data(contentsOf: stagedAPNGURL)
    guard copiedAPNGData == apngData else {
        throw ScriptError.verificationFailed("Copied APNG byte mismatch")
    }

    // All checks passed: transactionally install destination files with rollback on error.
    try installBatchAtomically(
        [
            (staged: stagedSheetURL, destination: outputSheetURL),
            (staged: stagedManifestURL, destination: outputManifestURL),
            (staged: stagedAPNGURL, destination: outputAPNGURL),
        ],
        stagingDir: stagingDir,
        fileManager: fm
    )
    try fm.removeItem(at: stagingDir)

    // Summary output.
    print("Generated Miko 9-state assets in \(config.outputDir.path):")
    print("  - \(outputSheetURL.lastPathComponent): \(outputWidth)x\(outputHeight) 8-bit straight RGBA sRGB PNG")
    print("  - \(outputManifestURL.lastPathComponent): \(outputStates.count) states (schema v\(outputManifest.version))")
    print("  - \(outputAPNGURL.lastPathComponent): \(copiedAPNGData.count) bytes (exact copy)")
    print("Row mapping & verification:")
    for item in resolvedRows {
        print(
            "  row \(item.spec.outputRow): \(item.spec.state.padding(toLength: 14, withPad: " ", startingAt: 0))" +
            " <- \(item.spec.origin.rawValue) row \(item.sourceRow)" +
            " | frames=\(item.frames) loop=\(item.spec.loop)" +
            " | durationsMs=\(item.frameDurationsMs)"
        )
    }
    print("Self-check PASSED: 9/9 rows byte-exact (straight-RGBA8 + CGContext-RGBA8, 0 mismatched bytes), frame occupancy verified, APNG byte-identical.")
}

do {
    try run()
} catch {
    fputs("error: \(error.localizedDescription)\n", stderr)
    exit(1)
}
