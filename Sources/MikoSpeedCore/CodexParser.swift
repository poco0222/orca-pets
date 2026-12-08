import Foundation

/// Per-file Codex JSONL transcript state machine.
public struct CodexParser: Sendable {
    private static let copiedHistoryToleranceMs: Int64 = 2000
    private static let defaultAgentPath = "/root"

    public let agentId: String
    public private(set) var state: SpeedAgentState

    private var threadId: String?
    private var threadCreatedMs: Int64?
    private var myAgentPath = CodexParser.defaultAgentPath
    private var subagentStartOrdinal: Int64?
    private var pendingStartMs: Int64?
    private var streaming = false
    private var sawModernUsage = false
    private var previousLegacyOutputTotal: Int?
    private var previousLegacyTotal: Int?

    public init(agentId: String, host: String = "local") {
        self.agentId = agentId
        self.state = SpeedAgentState(id: agentId, source: .codex, host: host)
    }

    public mutating func consumeLine(_ lineData: Data, deduper: inout SpeedResponseDeduper, emit: (SpeedResponseRecord) -> Void) {
        guard !lineData.isEmpty,
              let line = try? JSONDecoder().decode(Line.self, from: lineData),
              let timestamp = TimestampParser.parseMs(line.timestamp) else { return }

        let payload = line.payload
        let ordinal = line.ordinal
        let envelope = line.type

        if envelope == "session_meta" {
            guard threadCreatedMs == nil else { return }
            state.noteLine(at: timestamp)
            threadCreatedMs = timestamp
            threadId = Self.nonEmpty(payload?.id)
            if let path = payload?.agentPath, path.hasPrefix(Self.defaultAgentPath + "/") {
                myAgentPath = path
            }
            subagentStartOrdinal = payload?.subagentHistoryStartOrdinal

            if let tid = threadId {
                state.sessionKey = "codex:\(state.host):\(tid)"
            }
            let subagentObj = payload?.source?.subagent
            let threadSpawn = subagentObj?.threadSpawn
            let explicitParent = Self.nonEmpty(payload?.parentThreadId)
                ?? Self.nonEmpty(threadSpawn?.parentThreadId)
            let fallbackParent: String?
            if explicitParent != nil {
                fallbackParent = explicitParent
            } else if subagentObj != nil {
                fallbackParent = Self.nonEmpty(payload?.forkedFromId) ?? Self.nonEmpty(payload?.sessionId)
            } else if myAgentPath != Self.defaultAgentPath {
                fallbackParent = Self.nonEmpty(payload?.sessionId)
            } else {
                fallbackParent = nil
            }
            if let parentId = fallbackParent, parentId != threadId {
                state.parentSessionKey = "codex:\(state.host):\(parentId)"
            }
            if state.parentSessionKey != nil {
                let pathLeaf = myAgentPath == Self.defaultAgentPath ? nil : (myAgentPath as NSString).lastPathComponent
                state.subagentName = Self.nonEmpty(payload?.agentNickname)
                    ?? Self.nonEmpty(threadSpawn?.agentNickname)
                    ?? Self.nonEmpty(pathLeaf)
                    ?? Self.nonEmpty(payload?.agentRole)
                    ?? Self.nonEmpty(threadSpawn?.agentRole)
            }
            return
        }

        if let created = threadCreatedMs, timestamp < created - Self.copiedHistoryToleranceMs { return }
        if let startOrd = subagentStartOrdinal, let ordinal, ordinal < startOrd { return }

        state.noteLine(at: timestamp)

        switch envelope {
        case "turn_context":
            if let model = Self.nonEmpty(payload?.model) {
                state.model = model
            }
            let collabSettings = payload?.collaborationMode?.settings
            let rawEffort = Self.nonEmpty(payload?.effort)
                ?? Self.nonEmpty(payload?.reasoningEffort)
                ?? Self.nonEmpty(collabSettings?.reasoningEffort)
            if let effort = EffortParser.normalize(rawEffort) {
                state.effort = effort
            }
            if let rawTier = Self.nonEmpty(payload?.serviceTier) {
                state.speedTier = SpeedTierParser.normalize(rawTier)
            }

        case "token_usage_record":
            sawModernUsage = true
            guard let usageObj = payload?.usage else { return }
            let output = Self.clampedInt(usageObj.outputTokens)
            let recordModel = Self.nonEmpty(payload?.model)
            if let recordModel { state.model = recordModel }
            let responseId = Self.nonEmpty(payload?.responseId)
            let tid = Self.nonEmpty(payload?.threadId) ?? threadId ?? agentId
            let key = responseId ?? "codex:\(tid):\(timestamp)"
            guard deduper.claim(key, owner: agentId) == .new else { return }
            complete(key: key, model: recordModel ?? state.model, outputTokens: output, at: timestamp, emit: emit)

        case "event_msg":
            guard let payloadType = payload?.type else { return }
            switch payloadType {
            case "token_count":
                if sawModernUsage {
                    if streaming { finishWithoutUsage(at: timestamp) }
                    return
                }
                guard let info = payload?.info,
                      let totalObj = info.totalTokenUsage else { return }
                let totalOut = Self.clampedInt(totalObj.outputTokens)
                let totalAll = Self.clampedInt(totalObj.totalTokens)
                let lastObj = info.lastTokenUsage
                let lastOut = Self.clampedInt(lastObj?.outputTokens)

                let deltaOut: Int
                if let prevOut = previousLegacyOutputTotal, let prevAll = previousLegacyTotal {
                    let dAll = totalAll - prevAll
                    let dOut = totalOut - prevOut
                    if dAll == 0 && dOut == 0 { return }
                    deltaOut = (dOut < 0 || dAll < 0) ? lastOut : dOut
                } else {
                    deltaOut = lastObj != nil ? lastOut : totalOut
                }
                previousLegacyOutputTotal = totalOut
                previousLegacyTotal = totalAll

                let tid = Self.nonEmpty(payload?.threadId) ?? threadId ?? agentId
                let key = "codex-legacy:\(tid):\(totalAll):\(totalOut)"
                guard deduper.claim(key, owner: agentId) == .new else { return }
                complete(key: key, model: state.model, outputTokens: deltaOut, at: timestamp, emit: emit)

            case "thread_settings_applied":
                if let settings = payload?.threadSettings {
                    if let model = Self.nonEmpty(settings.model) {
                        state.model = model
                    }
                    let collabSettings = settings.collaborationMode?.settings
                    let rawEffort = Self.nonEmpty(settings.reasoningEffort)
                        ?? Self.nonEmpty(settings.effort)
                        ?? Self.nonEmpty(collabSettings?.reasoningEffort)
                    if let effort = EffortParser.normalize(rawEffort) {
                        state.effort = effort
                    }
                    if let rawTier = Self.nonEmpty(settings.serviceTier) {
                        state.speedTier = SpeedTierParser.normalize(rawTier)
                    }
                }

            case "task_started", "user_message":
                markInput(at: timestamp)

            case "task_complete", "turn_aborted":
                state.setPhase(.idle, at: timestamp)
                pendingStartMs = nil
                streaming = false

            default:
                break
            }

        case "response_item":
            guard let payloadType = payload?.type else { return }
            if payloadType.hasSuffix("_output") {
                markInput(at: timestamp)
                return
            }
            switch payloadType {
            case "message":
                switch payload?.role {
                case "user", "developer", "system":
                    markInput(at: timestamp)
                case "assistant":
                    markOutput(at: timestamp)
                default:
                    break
                }
            case "agent_message":
                if let recipient = payload?.recipient, recipient == myAgentPath, !streaming {
                    pendingStartMs = timestamp
                }
            case "reasoning":
                markOutput(at: timestamp)
            default:
                if payloadType.hasSuffix("_call") {
                    markOutput(at: timestamp)
                }
            }

        default:
            break
        }
    }

    private mutating func markInput(at timestamp: Int64) {
        guard !streaming else { return }
        pendingStartMs = timestamp
        state.setPhase(.generating, at: timestamp, inFlightStartMs: timestamp)
    }

    private mutating func markOutput(at timestamp: Int64) {
        streaming = true
        state.setPhase(.generating, at: timestamp, inFlightStartMs: pendingStartMs ?? timestamp)
    }

    private mutating func finishWithoutUsage(at timestamp: Int64) {
        pendingStartMs = timestamp
        streaming = false
        state.setPhase(.tools, at: timestamp)
    }

    private mutating func complete(key: String, model: String?, outputTokens: Int, at timestamp: Int64, emit: (SpeedResponseRecord) -> Void) {
        let record = SpeedResponseRecord(
            key: key,
            source: .codex,
            host: state.host,
            agentId: agentId,
            model: model,
            startMs: pendingStartMs,
            endMs: timestamp,
            outputTokens: outputTokens,
            isFinal: true
        )
        finishWithoutUsage(at: timestamp)
        emit(record)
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
        let ordinal: Int64?
        let payload: Payload?
        enum CodingKeys: String, CodingKey { case timestamp, type, ordinal, payload }
    }

    private struct Payload: Decodable {
        let id: String?
        let agentPath: String?
        let subagentHistoryStartOrdinal: Int64?
        let parentThreadId: String?
        let forkedFromId: String?
        let sessionId: String?
        let agentNickname: String?
        let agentRole: String?
        let source: Source?
        let model: String?
        let effort: String?
        let reasoningEffort: String?
        let collaborationMode: CollaborationMode?
        let serviceTier: String?
        let usage: OutputUsage?
        let responseId: String?
        let threadId: String?
        let type: String?
        let info: TokenInfo?
        let threadSettings: ThreadSettings?
        let role: String?
        let recipient: String?

        enum CodingKeys: String, CodingKey {
            case id, source, model, effort, usage, type, info, role, recipient
            case agentPath = "agent_path"
            case subagentHistoryStartOrdinal = "subagent_history_start_ordinal"
            case parentThreadId = "parent_thread_id"
            case forkedFromId = "forked_from_id"
            case sessionId = "session_id"
            case agentNickname = "agent_nickname"
            case agentRole = "agent_role"
            case reasoningEffort = "reasoning_effort"
            case collaborationMode = "collaboration_mode"
            case serviceTier = "service_tier"
            case responseId = "response_id"
            case threadId = "thread_id"
            case threadSettings = "thread_settings"
        }
    }

    private struct Source: Decodable {
        let subagent: Subagent?
        enum CodingKeys: String, CodingKey { case subagent }

        // Codex also emits source and subagent variants as strings.
        init(from decoder: Decoder) {
            let values = try? decoder.container(keyedBy: CodingKeys.self)
            if let values, values.contains(.subagent), (try? values.decodeNil(forKey: .subagent)) == false {
                subagent = (try? values.decode(Subagent.self, forKey: .subagent)) ?? Subagent(threadSpawn: nil)
            } else {
                subagent = nil
            }
        }
    }

    private struct Subagent: Decodable {
        let threadSpawn: ThreadSpawn?
        enum CodingKeys: String, CodingKey { case threadSpawn = "thread_spawn" }
    }

    private struct ThreadSpawn: Decodable {
        let parentThreadId: String?
        let agentNickname: String?
        let agentRole: String?
        enum CodingKeys: String, CodingKey {
            case parentThreadId = "parent_thread_id"
            case agentNickname = "agent_nickname"
            case agentRole = "agent_role"
        }
    }

    private struct CollaborationMode: Decodable {
        let settings: Settings?
        enum CodingKeys: String, CodingKey { case settings }

        struct Settings: Decodable {
            let reasoningEffort: String?
            enum CodingKeys: String, CodingKey { case reasoningEffort = "reasoning_effort" }
        }
    }

    private struct ThreadSettings: Decodable {
        let model: String?
        let reasoningEffort: String?
        let effort: String?
        let serviceTier: String?
        let collaborationMode: CollaborationMode?
        enum CodingKeys: String, CodingKey {
            case model, effort
            case reasoningEffort = "reasoning_effort"
            case serviceTier = "service_tier"
            case collaborationMode = "collaboration_mode"
        }
    }

    private struct TokenInfo: Decodable {
        let totalTokenUsage: TokenTotals?
        let lastTokenUsage: OutputUsage?
        enum CodingKeys: String, CodingKey {
            case totalTokenUsage = "total_token_usage"
            case lastTokenUsage = "last_token_usage"
        }
    }

    private struct TokenTotals: Decodable {
        let outputTokens: Int64?
        let totalTokens: Int64?
        enum CodingKeys: String, CodingKey {
            case outputTokens = "output_tokens"
            case totalTokens = "total_tokens"
        }
    }

    private struct OutputUsage: Decodable {
        let outputTokens: Int64?
        enum CodingKeys: String, CodingKey { case outputTokens = "output_tokens" }
    }
}
