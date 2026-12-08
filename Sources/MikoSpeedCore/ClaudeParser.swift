import Foundation

/// Per-file Claude Code JSONL transcript state machine (used for both local files and remote SSH stream).
public struct ClaudeParser: Sendable {
    private static let syntheticModel = "<synthetic>"
    private static let mergeMemory = 512

    public let agentId: String
    public private(set) var state: SpeedAgentState

    private var pendingStartMs: Int64?
    private var preciseStart = false
    private var responses: [String: SpeedResponseRecord] = [:]
    private var messageSpeeds: [String: String] = [:]
    private var speedUpdatedMs: Int64 = .min
    private var speedOwnerKey: String?
    private var responseOrder: [String] = []

    public init(agentId: String, lineageHint: String? = nil, host: String = "local") {
        self.agentId = agentId
        var initialState = SpeedAgentState(id: agentId, source: .claudeCode, host: host)
        let parsed = Self.parseLineage(fromPath: lineageHint ?? "", host: host)
        initialState.sessionKey = parsed.sessionKey
        initialState.parentSessionKey = parsed.parentSessionKey
        initialState.subagentName = parsed.subagentName
        self.state = initialState
    }

    /// Clears transient in-flight state on SSH reconnect while preserving seen response records for replay safety.
    public mutating func resetSessionState() {
        pendingStartMs = nil
        preciseStart = false
        state.phase = .idle
        state.inFlightStartMs = nil
    }

    public mutating func consumeLine(_ lineData: Data, deduper: inout SpeedResponseDeduper, emit: (SpeedResponseRecord) -> Void) {
        guard !lineData.isEmpty,
              let obj = try? JSONDecoder().decode(Line.self, from: lineData),
              let timestamp = TimestampParser.parseMs(obj.timestamp) else { return }

        state.noteLine(at: timestamp)
        updateLineageAndEffort(from: obj, at: timestamp, applyTopLevelSpeed: obj.type != "assistant")

        switch obj.type {
        case "api-request":
            pendingStartMs = timestamp
            preciseStart = true
            state.setPhase(.generating, at: timestamp, inFlightStartMs: timestamp)

        case "user":
            if obj.toolEndsTurn == true {
                state.setPhase(.idle, at: timestamp)
                pendingStartMs = nil
                preciseStart = false
            } else {
                if !preciseStart { pendingStartMs = timestamp }
                state.setPhase(.generating, at: timestamp, inFlightStartMs: pendingStartMs)
            }

        case "system":
            if obj.subtype == "api_error", state.phase == .generating {
                state.inFlightStartMs = nil
            }

        case "assistant":
            consumeAssistant(obj, at: timestamp, deduper: &deduper, emit: emit)

        default:
            break
        }
    }

    private mutating func consumeAssistant(
        _ obj: Line,
        at timestamp: Int64,
        deduper: inout SpeedResponseDeduper,
        emit: (SpeedResponseRecord) -> Void
    ) {
        let message = obj.message
        let model = Self.nonEmpty(message?.model)

        if model == Self.syntheticModel {
            if obj.isApiErrorMessage == true {
                state.setPhase(.idle, at: timestamp)
                pendingStartMs = nil
                preciseStart = false
            }
            return
        }

        let key = Self.nonEmpty(message?.id) ?? Self.nonEmpty(obj.requestId) ?? Self.nonEmpty(obj.uuid)
        guard let key else { return }

        let stopReason = Self.nonEmpty(message?.stopReason)
        let hasStopReason = stopReason != nil
        let hasToolUse = obj.hasToolUse ?? message?.content?.hasToolUse ?? false
        let activeStart = state.inFlightStartMs ?? pendingStartMs
        let belongsToCurrentTurn = activeStart.map { timestamp >= $0 } ?? true

        let claim = deduper.claim(key, owner: agentId)
        if claim == .otherOwner {
            // Copied history from another file: keep usage deduplicated. Only settle the current
            // turn's phase when this terminal event is not older than the active in-flight turn.
            guard belongsToCurrentTurn else { return }
            pendingStartMs = nil
            preciseStart = false
            if let model { state.model = model }
            if stopReason == "tool_use" || (stopReason == nil && hasToolUse) {
                state.setPhase(.tools, at: timestamp)
            } else if hasStopReason && stopReason != "pause_turn" {
                state.setPhase(.idle, at: timestamp)
            }
            return
        }

        let usageObj = message?.usage
        let outputTokens = Self.clampedInt(usageObj?.outputTokens)

        let record: SpeedResponseRecord
        var replay = false
        if claim == .sameOwner, var existing = responses[key] {
            // Replayed lines of an already-finalized message keep usage unchanged.
            // Never let a stale replay older than a newer in-flight turn cancel that turn.
            replay = existing.isFinal && timestamp <= existing.endMs
            existing.endMs = max(existing.endMs, timestamp)
            existing.outputTokens = max(existing.outputTokens, outputTokens)
            if let model { existing.model = model }
            existing.isFinal = existing.isFinal || hasStopReason
            record = existing
            if replay && hasStopReason && belongsToCurrentTurn {
                pendingStartMs = nil
                preciseStart = false
            }
        } else {
            record = SpeedResponseRecord(
                key: key,
                source: .claudeCode,
                host: state.host,
                agentId: agentId,
                model: model,
                startMs: pendingStartMs,
                endMs: timestamp,
                outputTokens: outputTokens,
                isFinal: hasStopReason
            )
            pendingStartMs = nil
            preciseStart = false
            remember(key)
        }

        responses[key] = record
        if !replay {
            if let model { state.model = model }
            if let rawSpeed = Self.nonEmpty(usageObj?.speed) ?? Self.nonEmpty(obj.speed) {
                let normalized = SpeedTierParser.normalize(rawSpeed)
                messageSpeeds[key] = normalized ?? "standard"
                applySessionSpeed(normalized, at: timestamp, ownerKey: key)
            } else if let fastMode = obj.fastMode {
                messageSpeeds[key] = fastMode ? "fast" : "standard"
                applySessionSpeed(fastMode ? "fast" : nil, at: timestamp, ownerKey: key)
            } else if hasStopReason && record.outputTokens > 0 {
                // Keep fast if an earlier chunk of this same response explicitly reported fast;
                // otherwise clear stale fast once a newer finalized turn completes without fast.
                let resolved: String? = (messageSpeeds[key] == "fast") ? "fast" : nil
                applySessionSpeed(resolved, at: timestamp, ownerKey: key)
            }
        }

        if !replay || (state.phase == .generating && belongsToCurrentTurn && (hasStopReason || hasToolUse)) {
            switch stopReason {
            case "tool_use":
                state.setPhase(.tools, at: timestamp)
            case nil where hasToolUse:
                state.setPhase(.tools, at: timestamp)
            case nil, "pause_turn":
                if !replay {
                    state.setPhase(.generating, at: timestamp, inFlightStartMs: record.startMs ?? timestamp)
                }
            default:
                state.setPhase(.idle, at: timestamp)
            }
        }

        emit(record)
    }

    private mutating func remember(_ key: String) {
        responseOrder.append(key)
        guard responseOrder.count > Self.mergeMemory * 2 else { return }
        let dropCount = responseOrder.count - Self.mergeMemory
        for old in responseOrder.prefix(dropCount) {
            responses.removeValue(forKey: old)
            messageSpeeds.removeValue(forKey: old)
        }
        responseOrder.removeFirst(dropCount)
    }

    private mutating func applySessionSpeed(_ tier: String?, at timestamp: Int64, ownerKey: String?) {
        if timestamp < speedUpdatedMs { return }
        if timestamp == speedUpdatedMs {
            if ownerKey == nil && speedOwnerKey != nil { return }
            if let ownerKey, let currentOwner = speedOwnerKey, ownerKey != currentOwner { return }
        }
        speedUpdatedMs = timestamp
        speedOwnerKey = ownerKey
        state.speedTier = tier
    }

    private mutating func updateLineageAndEffort(from obj: Line, at timestamp: Int64, applyTopLevelSpeed: Bool) {
        if let sid = obj.sessionId, Self.isIdentifier(sid) {
            let session = "claude:\(state.host):\(sid)"
            if obj.isSidechain == true {
                if state.parentSessionKey == nil, session != state.sessionKey {
                    state.parentSessionKey = session
                }
                if let subagent = obj.agentId, Self.isIdentifier(subagent) {
                    if state.subagentName == nil { state.subagentName = subagent }
                    if state.sessionKey == nil { state.sessionKey = "\(session)/agent-\(subagent)" }
                }
            } else if state.sessionKey == nil, state.parentSessionKey == nil {
                state.sessionKey = session
            }
        }
        let thinkingMeta = obj.thinkingMetadata
        let msg = obj.message
        let outputCfg = obj.outputConfig
        let rawEffort = Self.nonEmpty(obj.effortLevel)
            ?? Self.nonEmpty(obj.effort)
            ?? Self.nonEmpty(thinkingMeta?.level)
            ?? Self.nonEmpty(msg?.effort)
            ?? Self.nonEmpty(outputCfg?.effort)
        if let effort = EffortParser.normalize(rawEffort) {
            state.effort = effort
        } else if thinkingMeta?.disabled == true {
            state.effort = "off"
        }

        if applyTopLevelSpeed {
            if let rawSpeed = Self.nonEmpty(obj.speed) {
                applySessionSpeed(SpeedTierParser.normalize(rawSpeed), at: timestamp, ownerKey: nil)
            } else if let fastMode = obj.fastMode {
                applySessionSpeed(fastMode ? "fast" : nil, at: timestamp, ownerKey: nil)
            }
        }
    }

    public static func parseLineage(
        fromPath path: String,
        host: String
    ) -> (sessionKey: String?, parentSessionKey: String?, subagentName: String?) {
        let components = path.split(separator: "/")
        guard let file = components.last, file.hasSuffix(".jsonl") else { return (nil, nil, nil) }
        let stem = String(file.dropLast(6))
        let prefix = "claude:\(host):"
        if components.count >= 2, components[components.count - 2] == "subagents" {
            guard components.count >= 3,
                  UUID(uuidString: String(components[components.count - 3])) != nil,
                  stem.hasPrefix("agent-") else { return (nil, nil, nil) }
            let name = String(stem.dropFirst(6))
            guard isIdentifier(name) else { return (nil, nil, nil) }
            let parent = prefix + components[components.count - 3]
            return ("\(parent)/\(stem)", parent, name)
        }
        guard UUID(uuidString: stem) != nil else { return (nil, nil, nil) }
        return (prefix + stem, nil, nil)
    }

    private static func isIdentifier(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.count <= 128 && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private static func clampedInt(_ value: Int64?) -> Int {
        Int(min(max(0, value ?? 0), 100_000_000))
    }

    private struct Line: Decodable {
        let timestamp: String
        let type: String
        let subtype: String?
        let isSidechain: Bool?
        let sessionId: String?
        let agentId: String?
        let effort: String?
        let effortLevel: String?
        let speed: String?
        let fastMode: Bool?
        let toolEndsTurn: Bool?
        let hasToolUse: Bool?
        let isApiErrorMessage: Bool?
        let requestId: String?
        let uuid: String?
        let thinkingMetadata: ThinkingMetadata?
        let outputConfig: OutputConfig?
        let message: Message?

        enum CodingKeys: String, CodingKey {
            case timestamp, type, subtype, isSidechain, sessionId, agentId, effort, effortLevel, speed
            case fastMode, toolEndsTurn, hasToolUse, isApiErrorMessage, requestId, uuid, thinkingMetadata, message
            case outputConfig = "output_config"
        }
    }

    private struct ThinkingMetadata: Decodable {
        let level: String?
        let disabled: Bool?
        enum CodingKeys: String, CodingKey { case level, disabled }
    }

    private struct OutputConfig: Decodable {
        let effort: String?
        enum CodingKeys: String, CodingKey { case effort }
    }

    private struct Message: Decodable {
        let id: String?
        let model: String?
        let stopReason: String?
        let effort: String?
        let usage: Usage?
        let content: ToolUse?
        enum CodingKeys: String, CodingKey {
            case id, model, effort, usage, content
            case stopReason = "stop_reason"
        }

        struct Usage: Decodable {
            let outputTokens: Int64?
            let speed: String?
            enum CodingKeys: String, CodingKey {
                case outputTokens = "output_tokens"
                case speed
            }
        }
    }

    private struct ToolUse: Decodable {
        let hasToolUse: Bool
        enum CodingKeys: String, CodingKey { case type }

        init(from decoder: Decoder) throws {
            guard var blocks = try? decoder.unkeyedContainer() else {
                hasToolUse = false
                return
            }
            while !blocks.isAtEnd {
                // superDecoder advances even when the current block is not an object.
                let block = try blocks.superDecoder()
                let values = try? block.container(keyedBy: CodingKeys.self)
                if (try? values?.decode(String.self, forKey: .type)) == "tool_use" {
                    hasToolUse = true
                    return
                }
            }
            hasToolUse = false
        }
    }
}
