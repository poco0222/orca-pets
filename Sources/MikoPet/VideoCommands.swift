import Foundation
import MikoVideoCore
import MikoPetCore
import MikoVideo

enum VideoCommands {
    static let usage = "Usage: MikoPet [--video-pack <directory>] | --verify-video-pack <pack> | --package-video-pack <source> <destination> | --render-video-preview <pack> <png> | --ingest-video <source> <movie> [options] | --ingest-batch <directory> <pack> [options]"
    static let offline = ["--ingest-video", "--ingest-batch", "--verify-video-pack", "--render-video-preview", "--package-video-pack"]

    static func run(_ args: [String]) async throws {
        guard let command = args.first, offline.contains(command) else { throw VideoError("Unknown video command") }
        let count = command == "--verify-video-pack" ? 2 : 3
        guard args.count >= count else { throw VideoError("Missing path for \(command)") }
        let input = URL(fileURLWithPath: args[1])
        let output = count == 3 ? URL(fileURLWithPath: args[2]) : nil
        var options = VideoIngestOptions(), preview: URL?, referenceClip: URL?
        var i = count
        while i < args.count {
            let flag = args[i]
            guard command.hasPrefix("--ingest") else { throw VideoError("Unexpected option: \(flag)") }
            if flag == "--strict-quality" { options.enforceQualityGate = true; i += 1; continue }
            if flag == "--trim-corner-watermark" { options.trimCornerWatermark = true; i += 1; continue }
            guard i+1 < args.count else { throw VideoError("Missing value for \(flag)") }
            let value = args[i+1]
            switch flag {
            case "--reference-clip": referenceClip = URL(fileURLWithPath: value)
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
        if let referenceClip { options.referenceAnchor = try await VideoChromaIngestor.measureReferenceAnchor(from: referenceClip, options: options) }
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
        case "--package-video-pack":
            try await VideoPackLibrary.package(input, to: output!)
            return
        default:
            try await VideoPackLibrary.renderPreview(input, to: output!)
            print(output!.path)
            return
        }
        print(String(decoding: json, as: UTF8.self))
    }
}

struct VideoActivityRequest: Equatable {
    let animation: PetStateName
    let slot: VideoSlot
    var preferredClipHint: String?
    var forceOneShot = false
    let ritual: DailyRitualKind?

    var expectsOneShot: Bool { forceOneShot || (!slot.loops && !slot.isRelay) }

    init(animation: PetStateName, click: VideoSlot = .clickWave, ritual: DailyRitualKind? = nil) {
        self.animation = animation
        self.ritual = ritual
        switch animation {
        case .idle, .sitting: slot = .idle
        case .running, .workIntense: slot = .working
        case .waiting: slot = .waiting
        case .review: slot = .review
        case .failed, .rainShelter: slot = .failed
        case .petted: slot = .petted
        case .sleeping, .drowsySit: slot = .sleeping
        case .pouting: slot = .pouting
        case .dragged: slot = .dragged
        case .jumping, .cheerJump: slot = .cheer
        case .waving: slot = click
        case .drinking: slot = .idleVignette; preferredClipHint = "drinking-tea"
        case .sneakSnack: slot = .idleVignette; preferredClipHint = "sneak-snack"
        case .peeking, .listening, .tailGrooming, .stretching:
            slot = .idle; preferredClipHint = "idle-ear-play"; forceOneShot = animation == .stretching
        case .startled: slot = .sleeping; forceOneShot = true
        case .remindWater: slot = .remindWater
        case .remindStand: slot = .remindStand
        }
    }
}
