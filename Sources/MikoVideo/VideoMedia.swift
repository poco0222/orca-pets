@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import MikoVideoCore
import VideoToolbox

struct DecodedFrame {
    let pixels: ChromaFrame
    let time, duration: CMTime

    init(_ sample: CMSampleBuffer) throws {
        guard let image = sample.imageBuffer else { throw VideoError("Decoder returned no image") }
        pixels = try ChromaFrame(buffer: image)
        time = sample.presentationTimeStamp
        duration = sample.duration
    }
}

final class VideoReader {
    let track: AVAssetTrack
    let duration: CMTime
    let fps: Double
    let transform: CGAffineTransform
    private let reader: AVAssetReader
    private let read: () async throws -> DecodedFrame?

    init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError("No video in \(url.lastPathComponent)") }
        self.track = track
        duration = try await track.load(.timeRange).duration
        fps = Double(try await track.load(.nominalFrameRate))
        transform = try await track.load(.preferredTransform)
        let reader = try AVAssetReader(asset: asset)
        self.reader = reader
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw VideoError("Unsupported video track") }
        if #available(macOS 26.0, *) {
            let provider = reader.outputProvider(for: output)
            try reader.start()
            read = {
                guard let sample = try await provider.next() else { return nil }
                return try sample.withUnsafeSampleBuffer { try DecodedFrame($0) }
            }
        } else {
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? VideoError("Cannot start decoder") }
            read = { try output.copyNextSampleBuffer().map(DecodedFrame.init) }
        }
    }

    func next() async throws -> DecodedFrame? {
        let frame = try await read()
        if frame == nil, reader.status != .completed { throw reader.error ?? VideoError("Incomplete video track") }
        return frame
    }
}

final class MovieWriter {
    let writer: AVAssetWriter
    private let appendFrame: (ChromaFrame, CMTime) async throws -> Void
    private let finishInput: () -> Void

    init(url: URL, width: Int, height: Int, fps: Double, codec: AVVideoCodecType = .hevcWithAlpha) throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov)
        self.writer = writer
        var settings: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height]
        if codec == .hevcWithAlpha {
            settings[AVVideoEncoderSpecificationKey] = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: true]
            settings[AVVideoCompressionPropertiesKey] = [
                kVTCompressionPropertyKey_TargetQualityForAlpha as String: 0.95,
                AVVideoExpectedSourceFrameRateKey: fps, AVVideoQualityKey: 0.9
            ]
        }
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw VideoError("Hardware encoder rejected settings") }
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        guard writer.canAdd(input) else { throw VideoError("Cannot attach video encoder") }
        if #available(macOS 26.0, *) {
            let receiver = writer.inputPixelBufferReceiver(for: input, pixelBufferAttributes: nil)
            try writer.start()
            appendFrame = { frame, time in
                try await receiver.append(CVReadOnlyPixelBuffer(unsafeBuffer: frame.pixelBuffer()), with: time)
            }
            finishInput = { receiver.finish() }
        } else {
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? VideoError("Cannot start encoder") }
            appendFrame = { frame, time in
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw writer.error ?? VideoError("Encoder stopped") }
                    try await Task.sleep(for: .milliseconds(2))
                }
                guard try adaptor.append(frame.pixelBuffer(), withPresentationTime: time) else { throw writer.error ?? VideoError("Cannot append frame") }
            }
            finishInput = { input.markAsFinished() }
        }
        writer.startSession(atSourceTime: .zero)
    }

    func append(_ frame: ChromaFrame, at time: CMTime) async throws { try await appendFrame(frame, time) }
    func finish(at end: CMTime) async throws {
        writer.endSession(atSourceTime: end)
        finishInput()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? VideoError("Incomplete movie") }
    }
}

public struct VideoInspection: Codable, Sendable {
    public let frames, width, height: Int
    public let hasAlpha: Bool
}

enum MovieInspection {
    static func inspect(_ url: URL, width: Int? = nil, height: Int? = nil, preview: ((ChromaFrame) throws -> Void)? = nil) async throws -> VideoInspection {
        let reader = try await VideoReader(url)
        let formats = try await reader.track.load(.formatDescriptions)
        guard formats.contains(where: { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_HEVC }),
              try await reader.track.load(.mediaCharacteristics).contains(.containsAlphaChannel) else {
            throw VideoError("Expected HEVC with alpha in \(url.lastPathComponent)")
        }
        var count = 0, w = 0, h = 0
        var transparent = false, solid = false
        var samples: [CGImage] = [], last: CGImage?
        var firstTime: CMTime?
        while let sample = try await reader.next() {
            let frame = try sample.pixels.oriented(reader.transform)
            if let width, width != frame.width { throw VideoError("Canvas width mismatch: \(url.lastPathComponent)") }
            if let height, height != frame.height { throw VideoError("Canvas height mismatch: \(url.lastPathComponent)") }
            w = frame.width; h = frame.height
            if !transparent || !solid {
                for i in stride(from: 3, to: frame.bytes.count, by: 4) {
                    if frame.bytes[i] <= 8 { transparent = true }
                    if frame.bytes[i] >= 128 { solid = true }
                    if transparent && solid { break }
                }
            }
            if preview != nil {
                if firstTime == nil { firstTime = sample.time }
                let elapsed = (sample.time - (firstTime ?? .zero)).seconds
                let image = try frame.image()
                while samples.count < 4, elapsed >= Double(samples.count) * reader.duration.seconds / 4 {
                    samples.append(image)
                }
                last = image
            }
            count += 1
        }
        guard count > 0, transparent, solid else { throw VideoError("Clip lacks visible subject or transparent background: \(url.lastPathComponent)") }
        if let preview, let last {
            while samples.count < 5 { samples.append(last) }
            try preview(contactSheet(samples))
        }
        return VideoInspection(frames: count, width: w, height: h, hasAlpha: true)
    }

    private static func contactSheet(_ samples: [CGImage]) throws -> ChromaFrame {
        var sheet = ChromaFrame(width: 256, height: 128 * samples.count)
        try sheet.draw { ctx in
            for (i, image) in samples.enumerated() {
                for col in 0..<2 {
                    let rect = CGRect(x: col*128, y: (samples.count-1-i)*128, width: 128, height: 128)
                    let rgb = col == 0 ? [38,42,48] : [230,232,236]
                    ctx.setFillColor(red: CGFloat(rgb[0])/255, green: CGFloat(rgb[1])/255, blue: CGFloat(rgb[2])/255, alpha: 1)
                    ctx.fill(rect)
                    let scale = min(128 / CGFloat(image.width), 128 / CGFloat(image.height))
                    let w = CGFloat(image.width) * scale, h = CGFloat(image.height) * scale
                    ctx.draw(image, in: CGRect(x: rect.midX-w/2, y: rect.midY-h/2, width: w, height: h))
                }
            }
        }
        return sheet
    }
}
