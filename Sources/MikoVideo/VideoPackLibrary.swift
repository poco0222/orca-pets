import CoreGraphics
import Foundation
import MikoVideoCore

public enum VideoPackLibrary {
    struct ClipName {
        let slot: VideoSlot
        let variant, part: String
        init(_ url: URL, unknown: VideoSlot? = nil) throws {
            let stem = url.deletingPathExtension().lastPathComponent.lowercased()
            let aliases: [(String, VideoSlot)] = [
                ("remind-water", .remindWater), ("remind-stand", .remindStand),
                ("tail-grooming", .idleVignette), ("sneak-snack", .idleVignette), ("drinking", .idleVignette),
                ("stretch", .idleVignette), ("idle-vignette", .idleVignette), ("idlevignette", .idleVignette), ("click-wave", .clickWave),
                ("poke-body", .pokeBody), ("touch-tail", .touchTail), ("working", .working), ("work", .working),
                ("sleeping", .sleeping), ("sleep", .sleeping), ("petted", .petted), ("pet", .petted)
            ] + VideoSlot.allCases.map { ($0.rawValue.lowercased(), $0) }
            guard let (prefix, slot) = aliases.first(where: { stem.hasPrefix($0.0) }) else {
                guard let unknown else { throw VideoError("Unrecognized clip name: \(url.lastPathComponent)") }
                self.slot = unknown; variant = stem; part = "loop"; return
            }
            self.slot = slot
            let tokens = stem.dropFirst(prefix.count).split(whereSeparator: { "-_ ".contains($0) }).map(String.init)
            let parts = tokens.filter { ["start", "loop", "end"].contains($0) }
            guard parts.count <= 1 else { throw VideoError("Ambiguous relay phase: \(stem)") }
            part = parts.first ?? "loop"
            variant = tokens.filter { $0 != parts.first }.joined(separator: "-")
        }
    }

    public struct ValidationReport: Codable, Sendable {
        public var clips: [String: VideoInspection] = [:]
        public var errors: [String: String] = [:]
    }

    public static func validationReport(_ root: URL) async -> ValidationReport {
        var report = ValidationReport()
        do {
            let manifest = try VideoPackManifest.load(in: root)
            for path in manifest.paths {
                do {
                    report.clips[path] = try await MovieInspection.inspect(root.appendingPathComponent(path),
                        width: manifest.canvasWidth, height: manifest.canvasHeight,
                        firstSip: path == manifest.drinkingClip ? manifest.drinkingFirstSipSeconds : nil)
                } catch { report.errors[path] = error.localizedDescription }
            }
        } catch { report.errors["manifest.json"] = error.localizedDescription }
        return report
    }

    public static func verify(_ root: URL) async throws -> [String: VideoInspection] {
        let report = await validationReport(root)
        if !report.errors.isEmpty {
            throw VideoError(report.errors.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n"))
        }
        return report.clips
    }

    private static func copyDeclaredFiles(from root: URL, into stage: URL) throws {
        let manifest = try VideoPackManifest.load(in: root)
        for path in ["manifest.json"] + manifest.paths {
            let source = root.appendingPathComponent(path).resolvingSymlinksInPath()
            let target = stage.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contentsOf: source, options: .mappedIfSafe).write(to: target, options: .withoutOverwriting)
        }
    }

    public static func package(_ source: URL, to destination: URL) async throws {
        let fm = FileManager.default
        try VideoPackResolver.requireWritableOutput(destination)
        let target = destination.standardizedFileURL
        let parent = target.deletingLastPathComponent()
        guard !VideoPackResolver.overlap(source, target),
              (try? fm.destinationOfSymbolicLink(atPath: target.path)) == nil else {
            throw VideoError("Source and destination must be separate directories")
        }
        if fm.fileExists(atPath: target.path), !(try fm.contentsOfDirectory(atPath: target.path)).isEmpty {
            throw VideoError("Destination must be empty")
        }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let stage = parent.appendingPathComponent(".miko-package-\(UUID())")
        defer { try? fm.removeItem(at: stage) }
        try copyDeclaredFiles(from: source, into: stage)
        _ = try await verify(stage)
        // rename also refuses a destination that became nonempty during verification.
        guard rename(stage.path, target.path) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
    }

    public static func renderPreview(_ root: URL, to output: URL) async throws {
        try VideoPackResolver.requireWritableOutput(output)
        let manifest = try VideoPackManifest.load(in: root)
        guard output.pathExtension.lowercased() == "png" else { throw VideoError("Expected preview PNG path") }
        let paths = manifest.paths
        // Each column pair shows one clip, in the same sorted order as the verification report.
        var sheet = ChromaFrame(width: 256 * min(4, paths.count), height: 640 * ((paths.count + 3) / 4))
        for (i, path) in paths.enumerated() {
            _ = try await MovieInspection.inspect(root.appendingPathComponent(path), width: manifest.canvasWidth, height: manifest.canvasHeight) { tile in
                let image = try tile.image()
                let y = sheet.height - 640 * (i / 4 + 1)
                try sheet.draw { $0.draw(image, in: CGRect(x: 256 * (i % 4), y: y, width: 256, height: 640)) }
            }
        }
        try sheet.writePNG(to: output)
    }

    public static func batch(_ input: URL, to root: URL, options: VideoIngestOptions = .init()) async throws -> [String: IngestReport] {
        let files = try FileManager.default.contentsOfDirectory(at: input, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
            .filter { ["mp4","mov"].contains($0.pathExtension.lowercased()) && (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
        return try await update(files: files, root: root, options: options, single: false)
    }

    public static func importClip(_ file: URL, to root: URL, baseline: URL? = nil, protectedBy resolver: VideoPackResolver? = nil) async throws {
        _ = try await update(files: [file], root: root, options: .init(), single: true, baseline: baseline, resolver: resolver)
    }

    /// Open the optional report relative to the pack itself. Validate and read the same descriptor.
    private static func openExistingReport(in root: URL) throws -> FileHandle? {
        let directory = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard directory >= 0 else { throw VideoError("Cannot open video pack directory") }
        defer { close(directory) }
        let fd = openat(directory, "ingest-report.json", O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw VideoError("Unsafe or unreadable ingest-report.json") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw VideoError("Expected regular ingest-report.json") }
        return file
    }

    private static func update(files: [URL], root: URL, options: VideoIngestOptions, single: Bool, baseline: URL? = nil, resolver: VideoPackResolver? = nil) async throws -> [String: IngestReport] {
        guard !files.isEmpty else { throw VideoError("No MOV or MP4 clips found") }
        let fm = FileManager.default
        let target = VideoPackResolver.resolvedDirectory(root)
        let parent = target.deletingLastPathComponent()
        try VideoPackResolver.requireWritableOutput(root)
        guard resolver?.isReadOnly(target) != true, baseline.map({ !VideoPackResolver.overlap($0, target) }) ?? true else { throw VideoError("Read-only video pack") }
        guard target.path != "/", files.allSatisfy({ !$0.resolvingSymlinksInPath().path.hasPrefix(target.path + "/") }) else {
            throw VideoError("Keep the source clips outside the output pack")
        }
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let fd = open(parent.path, O_RDONLY)
        guard fd >= 0 else { throw VideoError("Cannot open output directory") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw VideoError("An import is already updating this directory") }
        let stage = parent.appendingPathComponent(".miko-pack-\(UUID())")
        defer { try? fm.removeItem(at: stage) }
        let existing = fm.fileExists(atPath: target.path)
        var manifest = VideoPackManifest(name: target.lastPathComponent)
        manifest.canvasWidth = options.width; manifest.canvasHeight = options.height
        manifest.footBaselineY = options.footBaselineY; manifest.standingHeightRatio = options.standingHeightRatio
        if existing, !fm.isWritableFile(atPath: target.path) { throw VideoError("Video pack is not writable") }
        let empty = try !existing || fm.contentsOfDirectory(atPath: target.path).isEmpty
        if empty, let baseline {
            try copyDeclaredFiles(from: baseline, into: stage)
            manifest = try VideoPackManifest.load(in: stage)
        } else if existing {
            if !empty {
                manifest = try VideoPackManifest.load(in: target)
                if baseline != nil { _ = try await verify(target) }
            }
            try openExistingReport(in: target)?.close()
            try fm.copyItem(at: target, to: stage)
        } else { try fm.createDirectory(at: stage, withIntermediateDirectories: false) }
        let clips = stage.appendingPathComponent("clips")
        guard clips.resolvingSymlinksInPath().standardizedFileURL.path == clips.standardizedFileURL.path else { throw VideoError("Unsafe clips directory") }
        try fm.createDirectory(at: clips, withIntermediateDirectories: true)

        var opts = options
        opts.width = manifest.canvasWidth; opts.height = manifest.canvasHeight
        opts.footBaselineY = manifest.footBaselineY; opts.standingHeightRatio = manifest.standingHeightRatio
        let sortedFiles = files.sorted { $0.lastPathComponent < $1.lastPathComponent }
        func outputPath(_ file: URL) -> String {
            "clips/" + file.deletingPathExtension().lastPathComponent + ".mov"
        }
        if let reference = opts.referenceAnchor {
            try reference.validate()
            manifest.referenceAnchor = reference
        } else if manifest.referenceAnchor == nil || (!single && Set(manifest.paths).isSubset(of: sortedFiles.map(outputPath))) {
            let idle = sortedFiles.filter { (try? ClipName($0))?.slot == .idle }
            if let source = idle.first(where: { $0.lastPathComponent.lowercased().contains("idle-breathe") }) ?? idle.first {
                manifest.referenceAnchor = try await VideoChromaIngestor.measureReferenceAnchor(from: source, options: opts)
            }
        }
        opts.referenceAnchor = manifest.referenceAnchor
        let reportURL = stage.appendingPathComponent("ingest-report.json")
        var reports: [String: IngestReport] = [:]
        if let file = try openExistingReport(in: stage) {
            defer { try? file.close() }
            reports = try JSONDecoder().decode([String: IngestReport].self, from: file.readToEnd() ?? Data())
        }
        var relayParts: [String: [String: [String: String]]] = [:]
        var seen = Set<String>()
        for file in sortedFiles {
            let parsed = try ClipName(file, unknown: single ? .idle : nil)
            let path = outputPath(file)
            if path.caseInsensitiveCompare(manifest.drinkingClip ?? "") == .orderedSame { manifest.drinkingFirstSipSeconds = nil }
            let output = stage.appendingPathComponent(path)
            let filename = output.lastPathComponent
            guard !filename.contains(":"), !filename.contains("\\"), seen.insert(path.lowercased()).inserted else { throw VideoError("Invalid or duplicate output name: \(filename)") }
            reports[path] = try await VideoChromaIngestor.ingest(file, to: output, options: opts)
            let key = parsed.slot.rawValue
            if parsed.slot.isRelay {
                guard relayParts[key]?[parsed.variant]?[parsed.part] == nil else { throw VideoError("Duplicate relay phase: \(filename)") }
                relayParts[key, default: [:]][parsed.variant, default: [:]][parsed.part] = path
            } else if parsed.slot.loops {
                if manifest.slots.loops[key]?.contains(path) != true { manifest.slots.loops[key, default: []].append(path) }
            } else if manifest.slots.oneShots[key]?.contains(path) != true { manifest.slots.oneShots[key, default: []].append(path) }
        }
        for (slot, variants) in relayParts {
            var pool = manifest.slots.relays[slot] ?? []
            for variant in variants.keys.sorted() {
                let parts = variants[variant]!
                let index = pool.firstIndex { (try? ClipName(URL(fileURLWithPath: $0.loop)).variant) == variant }
                let previous = index.map { pool[$0] }
                guard let loop = parts["loop"] ?? previous?.loop else { throw VideoError("Missing \(slot) loop for variant '\(variant)'") }
                let relay = VideoRelay(start: parts["start"] ?? previous?.start, loop: loop, end: parts["end"] ?? previous?.end)
                if let index { pool[index] = relay } else { pool.append(relay) }
            }
            manifest.slots.relays[slot] = pool
        }
        if single, manifest.slots.loops["idle"] == nil, let path = seen.first, let clip = reports.keys.first(where: { $0.lowercased() == path }) {
            manifest.slots.loops["idle"] = [clip]
        }
        try manifest.validate()
        try VideoChromaIngestor.json(manifest).write(to: stage.appendingPathComponent("manifest.json"), options: .atomic)
        try VideoChromaIngestor.json(reports).write(to: reportURL, options: .atomic)
        _ = try await verify(stage)
        let status = existing
            ? renameatx_np(AT_FDCWD, stage.path, AT_FDCWD, target.path, UInt32(RENAME_SWAP))
            : rename(stage.path, target.path)
        guard status == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        return reports
    }
}
