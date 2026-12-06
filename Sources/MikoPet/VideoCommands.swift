import Foundation
import MikoVideoCore
import MikoPetCore
import MikoVideo

enum VideoCommands {
    static let offline = ["--ingest-video", "--ingest-batch", "--verify-video-pack", "--render-video-preview"]

    static func run(_ args: [String]) async throws {
        guard let command = args.first, offline.contains(command) else { throw VideoError("Unknown video command") }
        let count = command == "--verify-video-pack" ? 2 : 3
        guard args.count >= count else { throw VideoError("Missing path for \(command)") }
        let input = URL(fileURLWithPath: args[1])
        let output = count == 3 ? URL(fileURLWithPath: args[2]) : nil
        var options = VideoIngestOptions(), preview: URL?
        var i = count
        while i < args.count {
            let flag = args[i]
            guard command.hasPrefix("--ingest") else { throw VideoError("Unexpected option: \(flag)") }
            if flag == "--trim-corner-watermark" { options.trimCornerWatermark = true; i += 1; continue }
            guard i+1 < args.count else { throw VideoError("Missing value for \(flag)") }
            let value = args[i+1]
            switch flag {
            case "--key":
                guard let key = VideoKey(rawValue: value) else { throw VideoError("Unknown chroma key: \(value)") }
                options.key = key
            case "--size":
                guard let size = Int(value), (16...4096).contains(size) else { throw VideoError("Size must be 16...4096") }
                options.width = size; options.height = size
            case "--fps":
                guard let rate = Double(value), rate > 0, rate <= 240 else { throw VideoError("FPS must be in (0,240]") }
                options.fps = rate
            case "--scale-mode" where value == "uniform": break
            case "--preview" where command == "--ingest-video": preview = URL(fileURLWithPath: value)
            default: throw VideoError("Unsupported \(flag) \(value)")
            }
            i += 2
        }
        let json: Data
        switch command {
        case "--ingest-video": json = try await VideoChromaIngestor.json(VideoChromaIngestor.ingest(input, to: output!, options: options, preview: preview))
        case "--ingest-batch": json = try await VideoChromaIngestor.json(VideoPackLibrary.batch(input, to: output!, options: options))
        case "--verify-video-pack":
            let report = await VideoPackLibrary.validationReport(input)
            json = try VideoChromaIngestor.json(report)
            if !report.errors.isEmpty {
                print(String(decoding: json, as: UTF8.self))
                throw VideoError("Video pack verification failed")
            }
        default:
            try await VideoPackLibrary.renderPreview(input, to: output!)
            print(output!.path)
            return
        }
        print(String(decoding: json, as: UTF8.self))
    }
}

extension VideoSlot {
    init(animation: PetStateName, click: VideoSlot) {
        switch animation {
        case .idle, .landing, .sitting: self = .idle
        case .running, .workIntense: self = .working
        case .waiting: self = .waiting
        case .review: self = .review
        case .failed, .rainShelter: self = .failed
        case .petted: self = .petted
        case .sleeping, .drowsySit: self = .sleeping
        case .pouting: self = .pouting
        case .dragged: self = .dragged
        case .jumping, .cheerJump, .startled: self = .cheer
        case .waving, .notice: self = click
        default: self = .idleVignette
        }
    }
}
