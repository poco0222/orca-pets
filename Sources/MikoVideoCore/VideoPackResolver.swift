import Foundation

public enum VideoPackSource: Sendable { case cliOverride, customExternal, bundled, devAssets }

public struct ResolvedVideoPack: Sendable {
    public let root: URL
    public let source: VideoPackSource
    public let manifest: VideoPackManifest
    public let diagnostic: String?

    public init(root: URL, source: VideoPackSource, manifest: VideoPackManifest, diagnostic: String? = nil) {
        self.root = root
        self.source = source
        self.manifest = manifest
        self.diagnostic = diagnostic
    }
}

public struct VideoPackResolver: Sendable {
    public let bundled: URL?
    public let development: [URL]
    public let packaged: Bool

    public init(bundled: URL?, packaged: Bool, searchFrom: [URL]) {
        self.bundled = bundled
        self.packaged = packaged
        var candidates: [URL] = []
        for start in searchFrom {
            var directory = start.standardizedFileURL
            while directory.path != "/" {
                let pack = directory.appendingPathComponent("Assets/VideoPack", isDirectory: true)
                if !candidates.contains(pack) { candidates.append(pack) }
                directory.deleteLastPathComponent()
            }
        }
        development = candidates
    }

    public func resolve(cli: URL?, saved: URL?,
                        load: @Sendable (URL, VideoPackSource) async throws -> VideoPackManifest) async throws -> ResolvedVideoPack {
        var errors: [String] = []
        var candidates: [(URL, VideoPackSource)] = []
        if let cli { candidates.append((cli, .cliOverride)) }
        if let saved { candidates.append((saved, .customExternal)) }
        if let bundled { candidates.append((bundled, .bundled)) }
        if !packaged { candidates += development.map { ($0, .devAssets) } }
        for (url, source) in candidates {
            do {
                let manifest = try await load(url, source)
                return .init(root: url, source: source, manifest: manifest,
                             diagnostic: errors.isEmpty ? nil : errors.joined(separator: "\n"))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if source != .devAssets { errors.append("\(url.path) — \(error.localizedDescription)") }
            }
        }
        throw VideoError((errors + ["VideoPack/manifest.json unavailable"]).joined(separator: "\n"))
    }

    public func isReadOnly(_ root: URL) -> Bool {
        let path = Self.resolvedDirectory(root)
        if let bundled, Self.overlap(path, bundled) { return true }
        if development.contains(where: { FileManager.default.fileExists(atPath: $0.path) && Self.overlap(path, $0) }) { return true }
        return Self.isBuiltinLocation(root)
    }

    public static func requireWritableOutput(_ url: URL) throws {
        guard !isBuiltinLocation(url) else { throw VideoError("Read-only video pack: \(url.path)") }
    }

    private static func isBuiltinLocation(_ url: URL) -> Bool {
        // A writer can replace a final symlink or write through it. Protect both the entry and its target.
        let entry = resolvedDirectory(url.deletingLastPathComponent()).appendingPathComponent(url.lastPathComponent)
        return [entry, resolvedDirectory(url), url.standardizedFileURL].contains(where: isResourcePath)
    }

    private static func isResourcePath(_ path: URL) -> Bool {
        let components = path.pathComponents.map { $0.lowercased() }
        return components.indices.contains { i in
            if components[i].hasSuffix(".app") { return components.dropFirst(i + 1).starts(with: ["contents", "resources"]) }
            guard components[i] == "assets", components.dropFirst(i + 1).first == "videopack" else { return false }
            let repo = NSString.path(withComponents: Array(path.pathComponents.prefix(i)))
            return FileManager.default.fileExists(atPath: repo + "/Sources/MikoPet")
        }
    }

    // Foundation resolves links only when the full path exists. Resolve the existing ancestor before appending new directories.
    public static func resolvedDirectory(_ url: URL) -> URL {
        var parent = url.absoluteURL
        var missing: [String] = []
        while parent.path != "/", !FileManager.default.fileExists(atPath: parent.path) {
            missing.append(parent.lastPathComponent)
            parent.deleteLastPathComponent()
        }
        return missing.reversed().reduce(parent.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.standardizedFileURL
    }

    public static func overlap(_ first: URL, _ second: URL) -> Bool {
        func contains(_ parent: URL, _ child: URL) -> Bool {
            let base = resolvedDirectory(parent)
            let id = try? base.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier
            var cursor = resolvedDirectory(child)
            while true {
                if cursor.path == base.path { return true }
                if let id, let other = try? cursor.resourceValues(forKeys: [.fileResourceIdentifierKey]).fileResourceIdentifier,
                   id.isEqual(other) { return true }
                guard cursor.path != "/" else { return false }
                cursor.deleteLastPathComponent()
            }
        }
        return contains(first, second) || contains(second, first)
    }
}
