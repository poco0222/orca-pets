@preconcurrency import AVFoundation
import CoreVideo
import Foundation
import MikoVideoCore
import VideoToolbox

private extension DispatchQueue {
    func performMediaIO<T: Sendable>(_ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            async {
                continuation.resume(with: autoreleasepool { Result(catching: operation) })
            }
        }
    }
}

struct DecodedFrame: Sendable {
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
    // Only readerQueue uses the decoder, and takes final ownership during teardown.
    private struct Session: @unchecked Sendable {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
    }
    private let readerQueue = DispatchQueue(label: "com.mikopet.video.reader", qos: .userInitiated)
    private var session: Session?

    init(_ url: URL) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw VideoError("No video in \(url.lastPathComponent)") }
        self.track = track
        duration = try await track.load(.timeRange).duration
        fps = Double(try await track.load(.nominalFrameRate))
        transform = try await track.load(.preferredTransform)
        session = try await readerQueue.performMediaIO {
            let reader = try AVAssetReader(asset: asset)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            output.alwaysCopiesSampleData = false
            guard reader.canAdd(output) else { throw VideoError("Unsupported video track") }
            reader.add(output)
            guard reader.startReading() else { throw reader.error ?? VideoError("Cannot start decoder") }
            return Session(reader: reader, output: output)
        }
    }

    func next() async throws -> DecodedFrame? {
        try Task.checkCancellation()
        return try await readerQueue.performMediaIO { [session = session!] in
            if let sample = session.output.copyNextSampleBuffer() { return try DecodedFrame(sample) }
            guard session.reader.status == .completed else { throw session.reader.error ?? VideoError("Incomplete video track") }
            return nil
        }
    }

    deinit {
        readerQueue.async { [session = session.take()] in
            if let session, session.reader.status == .reading { session.reader.cancelReading() }
        }
    }
}

final class MovieWriter {
    // writerQueue owns synchronous encoder operations and takes final ownership during teardown.
    private struct Session: @unchecked Sendable {
        let writer: AVAssetWriter
        let adaptor: AVAssetWriterInputPixelBufferAdaptor
    }
    private let writerQueue = DispatchQueue(label: "com.mikopet.video.writer", qos: .userInitiated)
    private var session: Session?

    init(url: URL, width: Int, height: Int, fps: Double, codec: AVVideoCodecType = .hevcWithAlpha,
         enableHardwareAcceleration: Bool = true) async throws {
        session = try await writerQueue.performMediaIO {
            let writer = try AVAssetWriter(outputURL: url, fileType: url.pathExtension.lowercased() == "mp4" ? .mp4 : .mov)
            var settings: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: width, AVVideoHeightKey: height]
            if codec == .hevcWithAlpha {
                settings[AVVideoEncoderSpecificationKey] = [
                    kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: enableHardwareAcceleration
                ]
                settings[AVVideoColorPropertiesKey] = [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                ]
                settings[AVVideoCompressionPropertiesKey] = [
                    kVTCompressionPropertyKey_AlphaChannelMode as String: kVTAlphaChannelMode_PremultipliedAlpha,
                    kVTCompressionPropertyKey_TargetQualityForAlpha as String: 0.95,
                    AVVideoExpectedSourceFrameRateKey: fps, AVVideoQualityKey: 0.9
                ]
            }
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw VideoError("Video encoder rejected settings") }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            guard writer.canAdd(input) else { throw VideoError("Cannot attach video encoder") }
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? VideoError("Cannot start encoder") }
            writer.startSession(atSourceTime: .zero)
            return Session(writer: writer, adaptor: adaptor)
        }
    }

    func append(_ frame: ChromaFrame, at time: CMTime) async throws {
        while true {
            try Task.checkCancellation()
            let appended = try await writerQueue.performMediaIO { [session = session!] in
                let writer = session.writer, adaptor = session.adaptor
                guard writer.status == .writing else { throw writer.error ?? VideoError("Encoder stopped") }
                guard adaptor.assetWriterInput.isReadyForMoreMediaData else { return false }
                guard try adaptor.append(frame.pixelBuffer(), withPresentationTime: time) else { throw writer.error ?? VideoError("Cannot append frame") }
                return true
            }
            if appended { return }
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    func finish(at end: CMTime) async throws {
        let session = session!
        try await writerQueue.performMediaIO {
            guard session.writer.status == .writing else { throw session.writer.error ?? VideoError("Encoder stopped") }
            session.writer.endSession(atSourceTime: end)
            session.adaptor.assetWriterInput.markAsFinished()
        }
        await session.writer.finishWriting()
        try await writerQueue.performMediaIO {
            guard session.writer.status == .completed else { throw session.writer.error ?? VideoError("Incomplete movie") }
        }
    }

    deinit {
        writerQueue.async { [session = session.take()] in
            if let session, session.writer.status == .writing { session.writer.cancelWriting() }
        }
    }
}

public struct VideoChromaQualityGate: Codable, Equatable, Sendable {
    public var maxInteriorResidualPixels, maxEdgeSpillPixels: Int
    public init(maxInteriorResidualPixels: Int = 12, maxEdgeSpillPixels: Int = 64) {
        self.maxInteriorResidualPixels = maxInteriorResidualPixels
        self.maxEdgeSpillPixels = maxEdgeSpillPixels
    }
}

public struct ChromaQualityStats: Codable, Equatable, Sendable {
    public let maxInteriorResidualPixels, maxEdgeSpillPixels: Int
    public let meanInteriorResidualPixels, meanEdgeSpillPixels: Double
    public let worstFrameIndex: Int
    public let passedGate: Bool
}

public struct VideoInspection: Codable, Sendable {
    public let frames, width, height: Int
    public let hasAlpha: Bool
}

enum MovieInspection {
    static func inspect(_ url: URL, width: Int? = nil, height: Int? = nil, firstSip: Double? = nil,
                        preview: ((ChromaFrame) throws -> Void)? = nil) async throws -> VideoInspection {
        try await inspect(url, width: width, height: height, key: .alpha, firstSip: firstSip, preview: preview).inspection
    }

    static func inspect(_ url: URL, width: Int? = nil, height: Int? = nil, key: VideoKey, firstSip: Double? = nil,
                        qualityGate: VideoChromaQualityGate = .init(), preview: ((ChromaFrame) throws -> Void)? = nil)
                        async throws -> (inspection: VideoInspection, chromaQuality: ChromaQualityStats) {
        let reader = try await VideoReader(url)
        if let firstSip, firstSip > reader.duration.seconds { throw VideoError("First sip exceeds movie duration") }
        let formats = try await reader.track.load(.formatDescriptions)
        guard formats.contains(where: { CMFormatDescriptionGetMediaSubType($0) == kCMVideoCodecType_HEVC }),
              try await reader.track.load(.mediaCharacteristics).contains(.containsAlphaChannel) else {
            throw VideoError("Expected HEVC with alpha in \(url.lastPathComponent)")
        }
        var count = 0, w = 0, h = 0
        var transparent = false, solid = false
        var samples: [CGImage] = [], last: CGImage?
        var firstTime: CMTime?
        var maxInterior = 0, maxEdge = 0, totalInterior = 0, totalEdge = 0, worstIndex = 0, worstCount = 0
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
            if key != .alpha {
                let (interior, edge) = frame.chromaResidualMetrics(for: key)
                maxInterior = max(maxInterior, interior); maxEdge = max(maxEdge, edge)
                totalInterior += interior; totalEdge += edge
                if interior + edge > worstCount { worstCount = interior + edge; worstIndex = count }
            }
            count += 1
        }
        guard count > 0, transparent, solid else { throw VideoError("Clip lacks visible subject or transparent background: \(url.lastPathComponent)") }
        if let preview, let last {
            while samples.count < 5 { samples.append(last) }
            try preview(contactSheet(samples))
        }
        let stats = ChromaQualityStats(maxInteriorResidualPixels: maxInterior, maxEdgeSpillPixels: maxEdge,
            meanInteriorResidualPixels: Double(totalInterior)/Double(count), meanEdgeSpillPixels: Double(totalEdge)/Double(count),
            worstFrameIndex: worstIndex, passedGate: key == .alpha || (maxInterior <= qualityGate.maxInteriorResidualPixels && maxEdge <= qualityGate.maxEdgeSpillPixels))
        return (VideoInspection(frames: count, width: w, height: h, hasAlpha: true), stats)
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
