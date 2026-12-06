import AVFoundation
import Foundation
import MikoVideoCore

public struct VideoIngestOptions: Sendable {
    public var key = VideoKey.auto
    public var width = 512, height = 512
    public var footBaselineY = 0.90, standingHeightRatio = 0.74
    public var fps: Double?
    public var trimCornerWatermark = false
    public init() {}
}

public struct IngestReport: Codable, Sendable {
    public let source: String
    public let key: VideoKey
    public let frames, clippedFrameCount: Int
    public let loopSeamMAE, fps: Double
    public let inspection: VideoInspection
}

public enum VideoChromaIngestor {
    public static func ingest(_ source: URL, to output: URL, options: VideoIngestOptions = .init(), preview: URL? = nil) async throws -> IngestReport {
        let fm = FileManager.default
        let preview = preview ?? output.deletingPathExtension().appendingPathExtension("png")
        let reportURL = output.deletingPathExtension().appendingPathExtension("json")
        let destinations = [source, output, preview, reportURL].map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        guard Set(destinations).count == 4, ["mov", "mp4"].contains(source.pathExtension.lowercased()),
              output.pathExtension.lowercased() == "mov", preview.pathExtension.lowercased() == "png",
              (16...4096).contains(options.width), (16...4096).contains(options.height),
              options.footBaselineY > 0, options.footBaselineY <= 1, options.standingHeightRatio > 0,
              options.standingHeightRatio <= options.footBaselineY else { throw VideoError("Invalid ingestion paths or geometry") }
        var sourceInfo = stat()
        guard stat(source.path, &sourceInfo) == 0 else { throw VideoError("Unreadable source: \(source.path)") }
        for target in [output, preview, reportURL] {
            var info = stat()
            if stat(target.path, &info) == 0, info.st_dev == sourceInfo.st_dev, info.st_ino == sourceInfo.st_ino {
                throw VideoError("Output would replace the input video")
            }
        }
        let parent = output.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try fm.createDirectory(at: preview.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temp = parent.appendingPathComponent(".\(UUID()).mov")
        let tempPreview = preview.deletingLastPathComponent().appendingPathComponent(".\(UUID()).png")
        let tempReport = parent.appendingPathComponent(".\(UUID()).json")
        defer { for file in [temp, tempPreview, tempReport] { try? fm.removeItem(at: file) } }
        let reader = try await VideoReader(source)
        let fps = options.fps ?? (reader.fps > 0 ? reader.fps : 30)
        guard fps.isFinite, fps > 0, fps <= 240 else { throw VideoError("Frame rate must be in (0, 240]") }
        let interval = CMTime(seconds: 1/fps, preferredTimescale: 600_000)
        guard interval.isNumeric, interval > .zero, reader.duration.isNumeric, reader.duration > .zero else {
            throw VideoError("Invalid video duration or frame interval")
        }
        let writer = try await MovieWriter(url: temp, width: options.width, height: options.height, fps: fps)
        var key = options.key, anchor: ChromaFrame.Anchor?
        var first: ChromaFrame?, last: (frame: ChromaFrame, clipped: Bool)?, encodedLast: ChromaFrame?
        var sourceHasTransparency = false
        var count = 0, clipped = 0
        var origin: CMTime?, lastTime = CMTime.zero, lastDuration = CMTime.zero
        func append(_ normalized: (frame: ChromaFrame, clipped: Bool), _ time: CMTime) async throws {
            let frame = normalized.frame
            try await writer.append(frame, at: time)
            if first == nil { first = frame }
            encodedLast = frame
            if normalized.clipped { clipped += 1 }
            count += 1
        }
        func drain(until end: CMTime) async throws {
            guard let last else { return }
            while CMTimeMultiplyByFloat64(interval, multiplier: Double(count)) < end {
                try await append(last, CMTimeMultiplyByFloat64(interval, multiplier: Double(count)))
            }
        }
        while let sample = try await reader.next() {
            try Task.checkCancellation()
            var pixels = try sample.pixels.oriented(reader.transform)
            if key == .auto {
                // An alpha movie may open on a fully opaque frame. Confirm transparency in later frames before choosing chroma.
                if !pixels.hasTransparency, try await reader.track.load(.mediaCharacteristics).contains(.containsAlphaChannel) {
                    let probe = try await VideoReader(source)
                    while let next = try await probe.next() {
                        if next.pixels.hasTransparency { key = .alpha; break }
                    }
                }
                if key == .auto { key = try pixels.detectedKey() }
            }
            if key == .alpha && !sourceHasTransparency { sourceHasTransparency = pixels.hasTransparency }
            pixels.matte(key: key, trimCorners: options.trimCornerWatermark)
            if anchor == nil { anchor = try pixels.primaryAnchor() }
            guard sample.time.isNumeric else { throw VideoError("Invalid frame timestamp") }
            if origin == nil { origin = sample.time }
            let time = sample.time - (origin ?? .zero)
            if options.fps != nil { try await drain(until: time) }
            let frame = try pixels.normalized(anchor: anchor!, width: options.width, height: options.height,
                baseline: options.footBaselineY, ratio: options.standingHeightRatio)
            if options.fps == nil { try await append(frame, time) }
            last = frame; lastTime = time; lastDuration = sample.duration
        }
        let end = max(lastTime + (lastDuration.isNumeric && lastDuration > .zero ? lastDuration : interval), reader.duration)
        if options.fps != nil { try await drain(until: end) }
        guard key != .alpha || sourceHasTransparency else { throw VideoError("Alpha input contains no transparent pixels") }
        guard let first, let encodedLast, count > 0 else { throw VideoError("Empty input video") }
        try await writer.finish(at: end)
        let inspection = try await MovieInspection.inspect(temp, width: options.width, height: options.height) { try $0.writePNG(to: tempPreview) }
        guard inspection.frames == count else { throw VideoError("Decoded frame count differs from encoded frame count") }
        let report = IngestReport(source: source.lastPathComponent, key: key, frames: count, clippedFrameCount: clipped,
                                  loopSeamMAE: first.mae(to: encodedLast), fps: fps, inspection: inspection)
        try json(report).write(to: tempReport)
        try publish([(tempPreview, preview), (tempReport, reportURL), (temp, output)])
        return report
    }

    /// Each rename is atomic. Keep the previous files until the complete movie, report and preview are installed.
    private static func publish(_ files: [(URL, URL)]) throws {
        let parent = files.last!.1.deletingLastPathComponent()
        let fd = open(parent.path, O_RDONLY)
        guard fd >= 0 else { throw VideoError("Cannot open output directory") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw VideoError("Cannot lock output directory") }
        var installed: [(URL, URL, Bool)] = []
        do {
            for (stage, target) in files {
                var info = stat()
                let exists = lstat(target.path, &info) == 0
                guard !exists || (info.st_mode & S_IFMT) == S_IFREG else { throw VideoError("Expected regular output file: \(target.path)") }
                let result = exists ? renameatx_np(AT_FDCWD, stage.path, AT_FDCWD, target.path, UInt32(RENAME_SWAP)) : rename(stage.path, target.path)
                guard result == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
                installed.append((stage, target, exists))
            }
        } catch {
            for (stage, target, existed) in installed.reversed() {
                if existed { _ = renameatx_np(AT_FDCWD, stage.path, AT_FDCWD, target.path, UInt32(RENAME_SWAP)) }
                else { _ = rename(target.path, stage.path) }
            }
            throw error
        }
    }

    public static func json<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }
}
