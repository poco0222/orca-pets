import Foundation

public enum SpeedSourceKind: String, CaseIterable, Codable, Hashable, Sendable {
    case antigravity
    case codex
    case claudeCode

    public var displayName: String {
        switch self {
        case .antigravity: "Antigravity"
        case .codex: "Codex"
        case .claudeCode: "Claude Code"
        }
    }
}

public enum SpeedAgentPhase: String, Equatable, Sendable {
    case idle
    case generating
    case tools
}

public struct SpeedResponseRecord: Equatable, Sendable {
    public var key: String
    public var source: SpeedSourceKind
    public var host: String
    public var agentId: String
    public var model: String?
    public var startMs: Int64?
    public var endMs: Int64
    public var outputTokens: Int
    public var isFinal: Bool

    public init(
        key: String,
        source: SpeedSourceKind,
        host: String = "local",
        agentId: String,
        model: String? = nil,
        startMs: Int64?,
        endMs: Int64,
        outputTokens: Int,
        isFinal: Bool = true
    ) {
        self.key = key
        self.source = source
        self.host = host
        self.agentId = agentId
        self.model = model
        self.startMs = startMs
        self.endMs = endMs
        self.outputTokens = outputTokens
        self.isFinal = isFinal
    }
}

public struct SpeedAgentState: Equatable, Sendable {
    public var id: String
    public var source: SpeedSourceKind
    public var host: String
    public var model: String?
    public var effort: String?
    public var speedTier: String?
    public var sessionKey: String?
    public var parentSessionKey: String?
    public var subagentName: String?
    public var phase: SpeedAgentPhase = .idle
    public var inFlightStartMs: Int64?
    public var lastLineMs: Int64?

    public init(id: String, source: SpeedSourceKind, host: String = "local") {
        self.id = id
        self.source = source
        self.host = host
    }

    public mutating func noteLine(at timestampMs: Int64) {
        if let existing = lastLineMs {
            if timestampMs > existing { lastLineMs = timestampMs }
        } else {
            lastLineMs = timestampMs
        }
    }

    public mutating func setPhase(_ phase: SpeedAgentPhase, at timestampMs: Int64, inFlightStartMs: Int64? = nil) {
        self.phase = phase
        self.inFlightStartMs = phase == .generating ? inFlightStartMs : nil
        noteLine(at: timestampMs)
    }
}

public struct SpeedAgentSummary: Equatable, Sendable {
    public var id: String
    public var source: SpeedSourceKind
    public var host: String
    public var model: String?
    public var effort: String?
    public var effortFilled: Int = 0
    public var effortTotal: Int = 0
    public var speedTier: String?
    public var sessionKey: String?
    public var parentSessionKey: String?
    public var subagentName: String?
    public var depth: Int = 0
    public var isSubagent: Bool = false
    public var isLastChild: Bool = false
    public var ancestorHasNextSibling: [Bool] = []
    public var phase: SpeedAgentPhase
    public var liveOutputRate: Double
    public var lastTurnRate: Double?
    public var lastTurnTokens: Int
    public var lastTurnDurationMs: Int64
    public var lastActivityMs: Int64

    public var sourceLabel: String {
        host == "local" ? source.displayName : "\(source.displayName) [\(host)]"
    }
}

/// Read-only lookup of per-model ordered reasoning effort ladders loaded from local Codex `models_cache.json`.
public struct CodexEffortCatalog: Equatable, Sendable {
    public var levelsBySlug: [String: [String]]

    public init(levelsBySlug: [String: [String]] = [:]) {
        self.levelsBySlug = levelsBySlug
    }

    public static let empty = CodexEffortCatalog()

    public static func defaultCacheURL() -> URL {
        if let codexHome = ProcessInfo.processInfo.environment["CODEX_HOME"], !codexHome.isEmpty {
            return URL(fileURLWithPath: SpeedMonitorConfig.expandTilde(codexHome), isDirectory: true)
                .appendingPathComponent("models_cache.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("models_cache.json")
    }

    public static func load(from url: URL = defaultCacheURL()) -> CodexEffortCatalog {
        let limit = 4 * 1024 * 1024
        guard url.isFileURL,
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              values.isRegularFile == true, let size = values.fileSize, (1...limit).contains(size),
              let handle = try? FileHandle(forReadingFrom: url) else { return .empty }
        defer { try? handle.close() }
        guard let byteCount = try? handle.seekToEnd(), byteCount > 0, byteCount <= limit,
              (try? handle.seek(toOffset: 0)) != nil,
              let data = try? handle.read(upToCount: limit + 1), data.count <= limit else { return .empty }
        return decode(from: data)
    }

    public static func decode(from data: Data) -> CodexEffortCatalog {
        guard let cache = try? JSONDecoder().decode(Cache.self, from: data) else { return .empty }
        var map: [String: [String]] = [:]
        for model in cache.models {
            guard let slug = model.slug ?? model.id, !slug.isEmpty else { continue }
            var ordered: [String] = []
            for entry in model.levels ?? [] {
                guard let level = EffortParser.normalize(entry.effort),
                      level != "none", level != "off", !ordered.contains(level) else { continue }
                ordered.append(level)
            }
            if !ordered.isEmpty { map[slug.lowercased()] = ordered }
        }
        return CodexEffortCatalog(levelsBySlug: map)
    }

    private struct Cache: Decodable {
        let models: [Model]
        enum CodingKeys: String, CodingKey { case models }

        struct Model: Decodable {
            let slug: String?
            let id: String?
            let levels: [Level]?
            enum CodingKeys: String, CodingKey {
                case slug, id
                case levels = "supported_reasoning_levels"
            }

            init(from decoder: Decoder) throws {
                let values = try decoder.container(keyedBy: CodingKeys.self)
                slug = try? values.decode(String.self, forKey: .slug)
                id = try? values.decode(String.self, forKey: .id)
                levels = try? values.decode([Level].self, forKey: .levels)
            }
        }

        struct Level: Decodable {
            let effort: String?
            enum CodingKeys: String, CodingKey { case effort }

            init(from decoder: Decoder) throws {
                if let values = try? decoder.container(keyedBy: CodingKeys.self) {
                    effort = try? values.decode(String.self, forKey: .effort)
                } else {
                    effort = try? decoder.singleValueContainer().decode(String.self)
                }
            }
        }
    }
}

/// Normalizes reasoning/thinking effort values, model ceilings, and extracts embedded effort tags.
public enum EffortParser {
    private static let knownLevels: Set<String> = [
        "none", "off", "minimal", "low", "medium", "high", "xhigh", "max", "ultra", "ultracode", "thinking",
    ]
    private static let slugSuffixes: [String] = [
        "ultra", "xhigh", "minimal", "medium", "high", "low", "max",
    ]

    public static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty, cleaned.count <= 20 else { return nil }
        switch cleaned {
        case "extra_high", "extra-high", "extra high", "very_high":
            return "xhigh"
        case "med":
            return "medium"
        case "disabled", "default":
            return nil
        default:
            if knownLevels.contains(cleaned) { return cleaned }
            let valid = cleaned.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            return valid ? cleaned : nil
        }
    }

    /// Returns `(filled, total)` bar counts calibrated to the real supported effort ladder of `(source, model)`.
    /// Uses exact slug lookup from `codexCatalog` first for Codex, then explicit documented model ladders;
    /// unknown models return `(0, 0)` so the UI renders a truthful text-only pill rather than guessing a ceiling.
    public static func meter(
        effort raw: String,
        source: SpeedSourceKind,
        model: String?,
        codexCatalog: CodexEffortCatalog = .empty
    ) -> (filled: Int, total: Int) {
        let level = raw.lowercased()
        let slug = (model ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let ladder: [String]?
        switch source {
        case .codex:
            if !slug.isEmpty, let cached = codexCatalog.levelsBySlug[slug], !cached.isEmpty {
                ladder = cached
            } else {
                ladder = documentedCodexLadder(for: slug)
            }
        case .antigravity:
            ladder = documentedAntigravityLadder(for: slug)
        case .claudeCode:
            ladder = documentedClaudeLadder(for: slug)
        }

        guard let ladder, !ladder.isEmpty else {
            return (0, 0)
        }
        if level == "none" || level == "off" {
            return (0, ladder.count)
        }
        if let idx = ladder.firstIndex(of: level) {
            return (idx + 1, ladder.count)
        }
        if level == "ultracode", let idx = ladder.firstIndex(of: "xhigh") {
            return (idx + 1, ladder.count)
        }
        if level == "minimal", ladder.first == "low" {
            return (1, ladder.count)
        }
        return (0, 0)
    }

    private static func documentedAntigravityLadder(for slug: String) -> [String]? {
        guard !slug.isEmpty else { return nil }
        if slug.contains("carbon") || slug.contains("claude") {
            return ["low", "medium", "high"]
        }
        if slug.contains("neon") || slug.contains("hydrogen") {
            return ["low", "medium", "high", "xhigh"]
        }
        return nil
    }

    private static func documentedClaudeLadder(for slug: String) -> [String]? {
        guard !slug.isEmpty else { return nil }
        if slug.contains("4-6") || slug.contains("4.6") || slug.contains("4-5") || slug.contains("4.5") {
            return ["low", "medium", "high", "max"]
        }
        if slug.contains("fable-5") || slug.contains("fable 5")
            || slug.contains("mythos-5") || slug.contains("mythos 5")
            || slug.contains("opus-5") || slug.contains("opus 5")
            || slug.contains("opus-4-7") || slug.contains("opus-4.7")
            || slug.contains("opus-4-8") || slug.contains("opus-4.8")
            || slug.contains("sonnet-5") || slug.contains("sonnet 5")
            || slug.contains("haiku-5") || slug.contains("haiku 5") {
            return ["low", "medium", "high", "xhigh", "max"]
        }
        return nil
    }

    private static func documentedCodexLadder(for slug: String) -> [String]? {
        guard !slug.isEmpty else { return nil }
        let base = stripTrailingDateSuffix(slug)
        switch base {
        case "gpt-5.4-pro", "gpt-5-4-pro":
            return ["medium", "high", "xhigh"]
        case "gpt-5.2", "gpt-5.2-codex", "gpt-5-2", "gpt-5-2-codex",
             "gpt-5.3-codex", "gpt-5-3-codex",
             "gpt-5.4", "gpt-5.4-codex", "gpt-5.4-mini",
             "gpt-5-4", "gpt-5-4-codex", "gpt-5-4-mini",
             "gpt-5.5", "gpt-5.5-codex", "gpt-5-5", "gpt-5-5-codex":
            return ["low", "medium", "high", "xhigh"]
        case "gpt-5.6-luna", "gpt-6-luna":
            return ["low", "medium", "high", "xhigh", "max"]
        case "gpt-5.6-sol", "gpt-5.6-terra",
             "gpt-6-sol", "gpt-6-astra",
             "gpt-6.1-sol", "gpt-6.1-terra",
             "gpt-6.2-sol", "gpt-6.2-astra":
            return ["low", "medium", "high", "xhigh", "max", "ultra"]
        default:
            return nil
        }
    }

    /// Strips a trailing `-YYYY-MM-DD` snapshot suffix from a model slug when present.
    private static func stripTrailingDateSuffix(_ slug: String) -> String {
        let bytes = Array(slug.utf8)
        // Expected suffix length: 11 bytes ("-YYYY-MM-DD")
        guard bytes.count > 11 else { return slug }
        let start = bytes.count - 11
        guard bytes[start] == 45, bytes[start + 5] == 45, bytes[start + 8] == 45 else { return slug }
        let digitOffsets = [1, 2, 3, 4, 6, 7, 9, 10]
        for off in digitOffsets {
            let b = bytes[start + off]
            guard b >= 48 && b <= 57 else { return slug }
        }
        return String(slug.dropLast(11))
    }

    /// Extracts effort from a trailing parenthesized tag in `displayLabel` (e.g. `"Gemini 4 Neon (XHigh)"`)
    /// or a trailing slug suffix in `model` (e.g. `"claude-opus-5-5-medium"`), stripping any duplicate suffix from `model`.
    public static func splitModelAndEffort(model: String?, displayLabel: String?) -> (model: String?, effort: String?) {
        var resolvedEffort: String? = nil
        if let label = displayLabel {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") {
                let inside = String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)])
                if let parsed = normalize(inside), knownLevels.contains(parsed) {
                    resolvedEffort = parsed
                }
            }
        }

        var baseModel = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        if baseModel?.isEmpty == true { baseModel = nil }

        if let current = baseModel {
            let lower = current.lowercased()
            for suffix in slugSuffixes {
                let dash = "-" + suffix
                if lower.hasSuffix(dash), current.count > dash.count {
                    if resolvedEffort == nil { resolvedEffort = suffix }
                    if resolvedEffort == suffix {
                        baseModel = String(current.dropLast(dash.count))
                    }
                    break
                }
            }
        }

        if baseModel == nil, let label = displayLabel {
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
            if let eff = resolvedEffort, trimmed.hasSuffix(")"), let open = trimmed.lastIndex(of: "(") {
                let inside = String(trimmed[trimmed.index(after: open)..<trimmed.index(before: trimmed.endIndex)])
                if normalize(inside) == eff {
                    let prefix = trimmed[..<open].trimmingCharacters(in: .whitespacesAndNewlines)
                    baseModel = prefix.isEmpty ? trimmed : prefix
                } else {
                    baseModel = trimmed
                }
            } else if !trimmed.isEmpty {
                baseModel = trimmed
            }
        }

        return (baseModel, resolvedEffort)
    }
}

/// Normalizes inference speed tiers (`fast`, `ultrafast`, `flex`; returns `nil` for default/standard speed).
public enum SpeedTierParser {
    public static func normalize(_ raw: String?) -> String? {
        guard let raw else { return nil }
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "priority", "fast":
            return "fast"
        case "ultrafast", "ultra_fast", "ultra-fast":
            return "ultrafast"
        case "flex":
            return "flex"
        default:
            return nil
        }
    }
}

public struct SpeedLastTurnSummary: Equatable, Sendable {
    public var source: SpeedSourceKind
    public var host: String
    public var model: String?
    public var outputTokens: Int
    public var durationMs: Int64
    public var outputRate: Double
    public var endMs: Int64

    public var sourceLabel: String {
        host == "local" ? source.displayName : "\(source.displayName) [\(host)]"
    }
}

public enum SpeedRemoteDisconnectReason: Equatable, Sendable {
    case invalidConfig
    case launchFailed
    case connectionRefused
    case timedOut
    case authFailed
    case hostKeyUntrusted
    case missingPython3
    case connectionDropped
    case exitCode(Int32)
}

public enum SpeedRemoteHostStatus: Equatable, Sendable {
    case disconnected(SpeedRemoteDisconnectReason)
    case connecting
    case connected
}

public struct SpeedSnapshot: Equatable, Sendable {
    public var timestampMs: Int64
    public var liveOutputRate: Double
    public var isEstimated: Bool
    public var generatingCount: Int
    public var lastTurn: SpeedLastTurnSummary?
    public var holdRemainingMs: Int64
    public var agents: [SpeedAgentSummary]
    public var remoteStatuses: [String: SpeedRemoteHostStatus]

    public init(
        timestampMs: Int64,
        liveOutputRate: Double,
        isEstimated: Bool,
        generatingCount: Int,
        lastTurn: SpeedLastTurnSummary?,
        holdRemainingMs: Int64,
        agents: [SpeedAgentSummary],
        remoteStatuses: [String: SpeedRemoteHostStatus]
    ) {
        self.timestampMs = timestampMs
        self.liveOutputRate = liveOutputRate
        self.isEstimated = isEstimated
        self.generatingCount = generatingCount
        self.lastTurn = lastTurn
        self.holdRemainingMs = holdRemainingMs
        self.agents = agents
        self.remoteStatuses = remoteStatuses
    }

    public static let empty = SpeedSnapshot(
        timestampMs: 0,
        liveOutputRate: 0,
        isEstimated: false,
        generatingCount: 0,
        lastTurn: nil,
        holdRemainingMs: 0,
        agents: [],
        remoteStatuses: [:]
    )
}

public struct SpeedRemoteHostConfig: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    public var destination: String
    public var port: Int
    public var identityFile: String?
    public var claudeProjectsPath: String
    public var enabled: Bool

    public init(
        id: String = UUID().uuidString,
        name: String,
        destination: String,
        port: Int = 22,
        identityFile: String? = nil,
        claudeProjectsPath: String = "~/.claude/projects",
        enabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.destination = destination
        self.port = port
        self.identityFile = identityFile
        self.claudeProjectsPath = claudeProjectsPath
        self.enabled = enabled
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, destination, port, identityFile, claudeProjectsPath, enabled
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            id: try values.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString,
            name: try values.decode(String.self, forKey: .name),
            destination: try values.decode(String.self, forKey: .destination),
            port: try values.decodeIfPresent(Int.self, forKey: .port) ?? 22,
            identityFile: try values.decodeIfPresent(String.self, forKey: .identityFile),
            claudeProjectsPath: try values.decodeIfPresent(String.self, forKey: .claudeProjectsPath) ?? "~/.claude/projects",
            enabled: try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        )
    }

    public static func isValidDestination(_ value: String) -> Bool {
        !value.isEmpty && !value.hasPrefix("-")
            && value.unicodeScalars.allSatisfy {
                !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0)
            }
    }
}

public struct SpeedMonitorConfig: Codable, Equatable, Sendable {
    public var enabledSources: [SpeedSourceKind]
    public var holdSeconds: Double
    public var codexRoots: [String]?
    public var claudeRoots: [String]?
    public var antigravityRoots: [String]?
    public var orcaDataDir: String?
    public var remoteHosts: [SpeedRemoteHostConfig]

    public init(
        enabledSources: [SpeedSourceKind] = SpeedSourceKind.allCases,
        holdSeconds: Double = 15,
        codexRoots: [String]? = nil,
        claudeRoots: [String]? = nil,
        antigravityRoots: [String]? = nil,
        orcaDataDir: String? = nil,
        remoteHosts: [SpeedRemoteHostConfig] = []
    ) {
        self.enabledSources = enabledSources
        self.holdSeconds = holdSeconds
        self.codexRoots = codexRoots
        self.claudeRoots = claudeRoots
        self.antigravityRoots = antigravityRoots
        self.orcaDataDir = orcaDataDir
        self.remoteHosts = remoteHosts
    }

    public static let maxHoldSeconds: Double = 3600

    public var clampedHoldMs: Int64 {
        guard holdSeconds.isFinite, holdSeconds > 0 else { return 0 }
        return Int64((min(holdSeconds, Self.maxHoldSeconds) * 1000).rounded())
    }

    public static var legacyTokSpeedConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("tokspeed.json")
    }

    private enum CodingKeys: String, CodingKey {
        case enabledSources, holdSeconds, codexRoots, claudeRoots, antigravityRoots, orcaDataDir, remoteHosts
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabledSources: try values.decodeIfPresent([SpeedSourceKind].self, forKey: .enabledSources)
                ?? SpeedSourceKind.allCases,
            holdSeconds: try values.decodeIfPresent(Double.self, forKey: .holdSeconds) ?? 15,
            codexRoots: try values.decodeIfPresent([String].self, forKey: .codexRoots),
            claudeRoots: try values.decodeIfPresent([String].self, forKey: .claudeRoots),
            antigravityRoots: try values.decodeIfPresent([String].self, forKey: .antigravityRoots),
            orcaDataDir: try values.decodeIfPresent(String.self, forKey: .orcaDataDir),
            remoteHosts: try values.decodeIfPresent([SpeedRemoteHostConfig].self, forKey: .remoteHosts) ?? []
        )
    }

    public enum LegacyConfigImportError: Error, Equatable, Sendable {
        case fileNotFound
        case unreadable
        case invalidFormat
    }

    public static func decodeLegacyTokSpeedJSON(_ data: Data) throws(LegacyConfigImportError) -> SpeedMonitorConfig {
        guard let legacy = try? JSONDecoder().decode(LegacyConfig.self, from: data) else { throw .invalidFormat }
        return legacy.config
    }

    private struct LegacyConfig: Decodable {
        let config: SpeedMonitorConfig

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            guard !values.allKeys.isEmpty else { throw LegacyConfigImportError.invalidFormat }
            config = try SpeedMonitorConfig(from: decoder)
        }
    }

    public static func importLegacyTokSpeedJSON(
        from url: URL = legacyTokSpeedConfigURL
    ) throws(LegacyConfigImportError) -> SpeedMonitorConfig {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            throw .fileNotFound
        } catch {
            throw .unreadable
        }
        return try decodeLegacyTokSpeedJSON(data)
    }

    public func resolvedCodexRoots() -> [String] {
        if let custom = codexRoots { return custom.map(Self.expandTilde) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.codex/sessions"]
    }

    public func resolvedClaudeRoots() -> [String] {
        if let custom = claudeRoots { return custom.map(Self.expandTilde) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["\(home)/.claude/projects"]
    }

    public func resolvedAntigravityRoots() -> [String] {
        if let custom = antigravityRoots { return custom.map(Self.expandTilde) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return [
            "\(home)/.gemini/antigravity/conversations",
            "\(home)/.gemini/antigravity-cli/conversations",
            "\(home)/Library/Application Support/orca/agy-sessions",
        ]
    }

    public func resolvedOrcaDataDir() -> String {
        if let custom = orcaDataDir { return Self.expandTilde(custom) }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return "\(home)/Library/Application Support/orca"
    }

    public static func expandTilde(_ path: String) -> String {
        guard path.hasPrefix("~") else { return path }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst()) }
        return path
    }
}

public enum SpeedFormat {
    private static let posix = Locale(identifier: "en_US_POSIX")

    public static func speed(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0" }
        if value < 10 {
            let rounded = (value * 10).rounded() / 10
            return rounded >= 10 ? "10" : String(format: "%.1f", locale: posix, rounded)
        }
        if value < 1000 {
            let rounded = value.rounded()
            return rounded >= 1000 ? "1.0k" : String(Int(rounded))
        }
        let k = value / 1000
        return String(format: k < 10 ? "%.2fk" : "%.1fk", locale: posix, k)
    }

    public static func duration(_ ms: Int64) -> String {
        let secs = Double(max(0, ms)) / 1000
        if secs < 10 { return String(format: "%.1fs", locale: posix, secs) }
        if secs < 60 { return String(format: "%.0fs", locale: posix, secs) }
        let mins = Int(secs) / 60
        let rem = Int(secs) % 60
        return "\(mins)m\(rem)s"
    }
}

/// Cross-file response deduplication so forked subagent transcripts never double-count parent messages.
public struct SpeedResponseDeduper: Sendable {
    public enum Claim: Equatable, Sendable {
        case new
        case sameOwner
        case otherOwner
    }

    private var owners: [String: String] = [:]
    private var order: [String] = []
    private let maxEntries: Int

    public init(maxEntries: Int = 8192) {
        self.maxEntries = max(0, min(maxEntries, Int.max / 2))
    }

    public func isOwnedByOther(_ key: String, owner: String) -> Bool {
        guard let existing = owners[key] else { return false }
        return existing != owner
    }

    public mutating func claim(_ key: String, owner: String) -> Claim {
        if let existing = owners[key] {
            return existing == owner ? .sameOwner : .otherOwner
        }
        owners[key] = owner
        order.append(key)
        if order.count > maxEntries * 2 {
            let dropCount = order.count - maxEntries
            for old in order.prefix(dropCount) { owners.removeValue(forKey: old) }
            order.removeFirst(dropCount)
        }
        return .new
    }
}
