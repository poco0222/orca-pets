import Foundation

/// Whitelisted remote Orca lineage edge emitted by the read-only SSH collector.
/// Contains only opaque ASCII identifiers (no prompts, titles, paths, or user text).
public struct SpeedOrcaRemoteLink: Equatable, Hashable, Sendable {
    public var host: String
    public var childNativeId: String
    public var parentNativeIds: [String]
    public var hasUnseenInternalParent: Bool
    public var dispatchId: String?
    public var taskId: String?
    public var homeRunId: String?
    public var peerRunId: String?
    public var conversationId: String?

    public init(
        host: String,
        childNativeId: String,
        parentNativeIds: [String] = [],
        hasUnseenInternalParent: Bool = false,
        dispatchId: String? = nil,
        taskId: String? = nil,
        homeRunId: String? = nil,
        peerRunId: String? = nil,
        conversationId: String? = nil
    ) {
        self.host = host
        self.childNativeId = childNativeId
        self.parentNativeIds = parentNativeIds
        self.hasUnseenInternalParent = hasUnseenInternalParent
        self.dispatchId = dispatchId
        self.taskId = taskId
        self.homeRunId = homeRunId
        self.peerRunId = peerRunId
        self.conversationId = conversationId
    }

    public static func decode(from data: Data, host: String) -> SpeedOrcaRemoteLink? {
        guard !data.isEmpty,
              let wire = try? JSONDecoder().decode(Wire.self, from: data),
              let child = validatedIdentifier(wire.child) else { return nil }

        var parents: [String] = []
        func appendParent(_ raw: String?) {
            guard let id = validatedIdentifier(raw), id != child, !parents.contains(id) else { return }
            parents.append(id)
        }
        for raw in wire.parents ?? [] { appendParent(raw) }
        appendParent(wire.parent)

        let unseen = wire.unseenParent == true
        let dispatchId = validatedIdentifier(wire.dispatchId)
        let taskId = validatedIdentifier(wire.taskId)
        let homeRun = validatedIdentifier(wire.homeRunId)
        let peerRun = validatedIdentifier(wire.peerRunId)
        let conv = validatedIdentifier(wire.conversationId)

        guard !parents.isEmpty || unseen || dispatchId != nil || taskId != nil || homeRun != nil || peerRun != nil || conv != nil else {
            return nil
        }

        return SpeedOrcaRemoteLink(
            host: host,
            childNativeId: child,
            parentNativeIds: parents,
            hasUnseenInternalParent: unseen && parents.isEmpty,
            dispatchId: (parents.isEmpty && !unseen) ? dispatchId : nil,
            taskId: (parents.isEmpty && !unseen) ? taskId : nil,
            homeRunId: (parents.isEmpty && !unseen) ? homeRun : nil,
            peerRunId: (parents.isEmpty && !unseen) ? peerRun : nil,
            conversationId: (parents.isEmpty && !unseen) ? conv : nil
        )
    }

    private struct Wire: Decodable {
        let child: String?
        let parent: String?
        let parents: [String]?
        let unseenParent: Bool?
        let dispatchId: String?
        let taskId: String?
        let homeRunId: String?
        let peerRunId: String?
        let conversationId: String?

        enum CodingKeys: String, CodingKey {
            case child, parent, parents, unseenParent, dispatchId, taskId, homeRunId, peerRunId, conversationId
        }
    }

    static func validatedIdentifier(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty, raw.utf8.count <= 128 else { return nil }
        let valid = raw.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
        return valid ? raw : nil
    }
}

/// Host-side Orca parent-child lineage extracted strictly from ID columns of local Orca databases.
public struct SpeedOrcaHostLineage: Equatable, Sendable {
    public var parentSessionCandidatesByChildSessionKey: [String: [String]]
    public var parentSessionCandidatesByRemoteDispatchId: [String: [String]]
    public var parentSessionCandidatesByRemoteTaskId: [String: [String]]
    public var parentSessionCandidatesByHomeRunId: [String: [String]]
    public var parentSessionCandidatesByPeerRunId: [String: [String]]
    public var parentSessionCandidatesByConversationId: [String: [String]]

    public init(
        parentSessionCandidatesByChildSessionKey: [String: [String]] = [:],
        parentSessionCandidatesByRemoteDispatchId: [String: [String]] = [:],
        parentSessionCandidatesByRemoteTaskId: [String: [String]] = [:],
        parentSessionCandidatesByHomeRunId: [String: [String]] = [:],
        parentSessionCandidatesByPeerRunId: [String: [String]] = [:],
        parentSessionCandidatesByConversationId: [String: [String]] = [:]
    ) {
        self.parentSessionCandidatesByChildSessionKey = parentSessionCandidatesByChildSessionKey
        self.parentSessionCandidatesByRemoteDispatchId = parentSessionCandidatesByRemoteDispatchId
        self.parentSessionCandidatesByRemoteTaskId = parentSessionCandidatesByRemoteTaskId
        self.parentSessionCandidatesByHomeRunId = parentSessionCandidatesByHomeRunId
        self.parentSessionCandidatesByPeerRunId = parentSessionCandidatesByPeerRunId
        self.parentSessionCandidatesByConversationId = parentSessionCandidatesByConversationId
    }

    public static let empty = SpeedOrcaHostLineage()

    /// Converts an Orca `(provider, nativeId)` pair to the canonical `SpeedAgentState.sessionKey` format.
    public static func sessionKey(provider rawProvider: String, nativeId rawId: String, host: String = "local") -> String? {
        guard let nativeId = SpeedOrcaRemoteLink.validatedIdentifier(rawId) else { return nil }
        switch rawProvider.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "antigravity":
            return "antigravity:\(host):\(nativeId)"
        case "codex":
            return "codex:\(host):\(nativeId)"
        case "claude", "claude-code", "claudecode":
            return "claude:\(host):\(nativeId)"
        default:
            return nil
        }
    }

    /// Strict whitelist decode of Orca's `providerHandleChain` JSON array.
    /// Returns unique `(provider, nativeId)` pairs ordered most-recent first (reversed chain order).
    public static func decodeProviderHandleChain(_ data: Data, fallbackProvider: String?) -> [(provider: String, nativeId: String)] {
        guard !data.isEmpty,
              let entries = try? JSONDecoder().decode([HandleChainEntry].self, from: data) else { return [] }
        var seen: Set<String> = []
        var results: [(provider: String, nativeId: String)] = []
        for entry in entries.reversed() {
            guard let handle = entry.handle else { continue }
            let rawId = handle.nativeId ?? handle.sessionId ?? handle.threadId
            guard let nativeId = SpeedOrcaRemoteLink.validatedIdentifier(rawId) else { continue }
            let rawProvider = handle.provider ?? handle.agent ?? fallbackProvider
            guard let provider = rawProvider?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                  !provider.isEmpty else { continue }
            let dedupKey = "\(provider):\(nativeId)"
            if seen.insert(dedupKey).inserted {
                results.append((provider: provider, nativeId: nativeId))
            }
        }
        return results
    }

    private struct HandleChainEntry: Decodable {
        let handle: Handle?
        enum CodingKeys: String, CodingKey { case handle }
    }

    private struct Handle: Decodable {
        let provider: String?
        let agent: String?
        let nativeId: String?
        let sessionId: String?
        let threadId: String?

        enum CodingKeys: String, CodingKey {
            case provider, agent, nativeId, sessionId, threadId
        }
    }
}

/// Unified pure parent lookup used by `SpeedEngine` to attach Orca-dispatched workers
/// (local and remote) under their parent sessions without overriding native subagent lineage.
public struct SpeedOrcaLineageMap: Equatable, Sendable {
    public var parentCandidatesByChildSessionKey: [String: [String]]

    public init(parentCandidatesByChildSessionKey: [String: [String]] = [:]) {
        self.parentCandidatesByChildSessionKey = parentCandidatesByChildSessionKey
    }

    public static let empty = SpeedOrcaLineageMap()

    public static func build(
        host: SpeedOrcaHostLineage,
        remoteLinksByHost: [String: [SpeedOrcaRemoteLink]] = [:]
    ) -> SpeedOrcaLineageMap {
        var map = host.parentSessionCandidatesByChildSessionKey
        for hostName in remoteLinksByHost.keys.sorted() {
            guard let links = remoteLinksByHost[hostName] else { continue }
            // Links are ordered most-recent first; first matching ownership for a child wins.
            var resolvedForHost: [String: [String]] = [:]
            for link in links {
                let childKey = "claude:\(hostName):\(link.childNativeId)"
                if resolvedForHost[childKey] != nil { continue }

                var candidates: [String] = []
                func appendUnique(_ key: String) {
                    guard key != childKey, !candidates.contains(key) else { return }
                    candidates.append(key)
                }

                if !link.parentNativeIds.isEmpty {
                    for remoteParent in link.parentNativeIds {
                        appendUnique("claude:\(hostName):\(remoteParent)")
                    }
                } else if link.hasUnseenInternalParent {
                    // Known internal remote parent without a visible Claude native ID:
                    // keep orphan-subagent identity and never fall back to host grandparent.
                    candidates.append("orca-unseen:\(hostName):\(link.childNativeId)")
                } else {
                    // Resolve host creator in strict specificity order:
                    // exact per-dispatch -> per-task -> unambiguous peerRun -> conversation -> homeRun.
                    if let dispatchId = link.dispatchId,
                       let hostParents = host.parentSessionCandidatesByRemoteDispatchId[dispatchId] {
                        for key in hostParents { appendUnique(key) }
                    } else if let taskId = link.taskId,
                              let hostParents = host.parentSessionCandidatesByRemoteTaskId[taskId] {
                        for key in hostParents { appendUnique(key) }
                    } else if let peerRunId = link.peerRunId,
                              let hostParents = host.parentSessionCandidatesByPeerRunId[peerRunId] {
                        for key in hostParents { appendUnique(key) }
                    } else if let conversationId = link.conversationId,
                              let hostParents = host.parentSessionCandidatesByConversationId[conversationId] {
                        for key in hostParents { appendUnique(key) }
                    } else if let homeRunId = link.homeRunId,
                              let hostParents = host.parentSessionCandidatesByHomeRunId[homeRunId] {
                        for key in hostParents { appendUnique(key) }
                    }
                }

                if !candidates.isEmpty {
                    resolvedForHost[childKey] = candidates
                }
            }
            for (childKey, candidates) in resolvedForHost {
                map[childKey] = candidates
            }
        }
        return SpeedOrcaLineageMap(parentCandidatesByChildSessionKey: map)
    }

    public func resolveParent(
        forChildSessionKey childSessionKey: String,
        availableSessionKeys: Set<String>
    ) -> String? {
        guard let candidates = parentCandidatesByChildSessionKey[childSessionKey], !candidates.isEmpty else {
            return nil
        }
        if let active = candidates.first(where: { $0 != childSessionKey && availableSessionKeys.contains($0) }) {
            return active
        }
        return candidates.first(where: { $0 != childSessionKey })
    }
}
