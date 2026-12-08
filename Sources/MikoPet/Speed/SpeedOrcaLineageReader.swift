import Foundation
import MikoSpeedCore
import SQLite3

/// Strictly read-only reader for Orca's local parent-child dispatch lineage.
/// Reads only opaque session/run/dispatch ID columns from `orchestration.db` and
/// `agent-session-domain.db` via `SpeedReadOnlySQLiteVFS` (`mikopet-speed-ro`, never creating WAL/SHM).
/// Never queries or decodes objectives, prompts, task titles, specs, or conversation names.
final class SpeedOrcaLineageReader {
    private static let maxRecentDispatches = 200
    private static let maxRecentDelegations = 100
    private static let maxRecentRemoteDispatches = 100
    private static let sessionBatchSize = 100

    private let orchestrationPath: String
    private let sessionDomainPath: String
    private var lastOrchestrationSig: SpeedSQLiteFileSignature?
    private var lastSessionDomainSig: SpeedSQLiteFileSignature?
    private(set) var currentLineage: SpeedOrcaHostLineage = .empty

    init(orcaDataDir: String) {
        self.orchestrationPath = orcaDataDir + "/orchestration.db"
        self.sessionDomainPath = orcaDataDir + "/agent-session-domain.db"
    }

    @discardableResult
    func refreshIfNeeded() -> Bool {
        guard let orchSig = SpeedReadOnlySQLite.fileSignature(orchestrationPath),
              let sessSig = SpeedReadOnlySQLite.fileSignature(sessionDomainPath) else {
            let hadData = currentLineage != .empty
            lastOrchestrationSig = nil
            lastSessionDomainSig = nil
            currentLineage = .empty
            return hadData
        }

        if orchSig == lastOrchestrationSig && sessSig == lastSessionDomainSig {
            return false
        }

        // Wait if either DB has an active WAL without its `-shm` index so we never create files
        // or read a stale pre-WAL image via `immutable=1`.
        if (orchSig.hasWAL && !orchSig.hasSHM) || (sessSig.hasWAL && !sessSig.hasSHM) {
            return false
        }

        guard let orchDB = SpeedReadOnlySQLite.openReadOnly(path: orchestrationPath, hasWAL: orchSig.hasWAL) else {
            return false
        }
        defer { sqlite3_close(orchDB) }

        let extracted = Self.readOrchestrationEdges(from: orchDB)
        if extracted.referencedOrcaSessionIds.isEmpty {
            lastOrchestrationSig = orchSig
            lastSessionDomainSig = sessSig
            let changed = currentLineage != .empty
            currentLineage = .empty
            return changed
        }

        guard let sessDB = SpeedReadOnlySQLite.openReadOnly(path: sessionDomainPath, hasWAL: sessSig.hasWAL) else {
            return false
        }
        defer { sqlite3_close(sessDB) }

        let sessionKeysByOrcaId = Self.readNativeSessionKeys(
            from: sessDB,
            orcaSessionIds: Array(extracted.referencedOrcaSessionIds).sorted()
        )

        var localParents: [String: [String]] = [:]
        for (childOrcaId, parentOrcaId) in extracted.parentByChildOrcaId {
            guard let childKeys = sessionKeysByOrcaId[childOrcaId], !childKeys.isEmpty else { continue }
            let parentKeys = sessionKeysByOrcaId[parentOrcaId] ?? []
            for childKey in childKeys {
                let candidates = parentKeys.filter { $0 != childKey }
                if !candidates.isEmpty {
                    localParents[childKey] = candidates
                } else {
                    localParents[childKey] = ["orca-unseen:local:\(parentOrcaId)"]
                }
            }
        }

        func mapUniqueParents(_ source: [String: String]) -> [String: [String]] {
            var out: [String: [String]] = [:]
            for (key, parentOrcaId) in source {
                if let parentKeys = sessionKeysByOrcaId[parentOrcaId], !parentKeys.isEmpty {
                    out[key] = parentKeys
                }
            }
            return out
        }

        func mapUnambiguousParents(_ owners: [String: Set<String>], ambiguous: Set<String> = []) -> [String: [String]] {
            var out: [String: [String]] = [:]
            for (key, parents) in owners where parents.count == 1 && !ambiguous.contains(key) {
                if let only = parents.first,
                   let parentKeys = sessionKeysByOrcaId[only],
                   !parentKeys.isEmpty {
                    out[key] = parentKeys
                }
            }
            return out
        }

        let next = SpeedOrcaHostLineage(
            parentSessionCandidatesByChildSessionKey: localParents,
            parentSessionCandidatesByRemoteDispatchId: mapUniqueParents(extracted.parentOrcaByRemoteDispatchId),
            parentSessionCandidatesByRemoteTaskId: mapUnambiguousParents(
                extracted.parentOrcasByRemoteTaskId,
                ambiguous: extracted.ambiguousRemoteTaskIds
            ),
            parentSessionCandidatesByHomeRunId: mapUnambiguousParents(
                extracted.parentOrcasByHomeRunId,
                ambiguous: extracted.ambiguousHomeRunIds
            ),
            parentSessionCandidatesByPeerRunId: mapUnambiguousParents(
                extracted.parentOrcasByPeerRunId,
                ambiguous: extracted.ambiguousPeerRunIds
            ),
            parentSessionCandidatesByConversationId: mapUnambiguousParents(
                extracted.parentOrcasByConversationId,
                ambiguous: extracted.ambiguousConversationIds
            )
        )

        lastOrchestrationSig = orchSig
        lastSessionDomainSig = sessSig
        let changed = next != currentLineage
        currentLineage = next
        return changed
    }

    private struct ExtractedOrchestration {
        var parentByChildOrcaId: [String: String] = [:]
        var parentOrcaByRemoteDispatchId: [String: String] = [:]
        var parentOrcasByRemoteTaskId: [String: Set<String>] = [:]
        var parentOrcasByHomeRunId: [String: Set<String>] = [:]
        var parentOrcasByPeerRunId: [String: Set<String>] = [:]
        var parentOrcasByConversationId: [String: Set<String>] = [:]
        var ambiguousRemoteTaskIds: Set<String> = []
        var ambiguousHomeRunIds: Set<String> = []
        var ambiguousPeerRunIds: Set<String> = []
        var ambiguousConversationIds: Set<String> = []
        var referencedOrcaSessionIds: Set<String> = []
    }

    private static func tableColumns(db: OpaquePointer, table: String) -> Set<String> {
        var cols: Set<String> = []
        forEachRow(db: db, sql: "PRAGMA table_info(\(table))") { stmt in
            if let name = readText(stmt, col: 1) {
                cols.insert(name)
            }
        }
        return cols
    }

    /// Builds a conservative SQL expression for resolving the creator Orca session ID.
    /// Never falls back to `r.coordinator_orca_session_id` when a non-structured `creator_pane_key`
    /// or `creator_handle` is present without proving it matches the run's coordinator.
    private static func resolvedCreatorExpression(
        alias: String,
        tableCols: Set<String>,
        runCols: Set<String>,
        parentDispatchFallback: String? = nil
    ) -> String {
        var clauses: [String] = []
        if tableCols.contains("creator_orca_session_id") {
            clauses.append("WHEN NULLIF(\(alias).creator_orca_session_id, '') IS NOT NULL THEN \(alias).creator_orca_session_id")
        }
        if let parentDispatchFallback {
            clauses.append("WHEN NULLIF(\(parentDispatchFallback), '') IS NOT NULL THEN \(parentDispatchFallback)")
        }
        if tableCols.contains("creator_pane_key") {
            if runCols.contains("coordinator_pane_key") {
                clauses.append("WHEN NULLIF(\(alias).creator_pane_key, '') IS NOT NULL AND (NULLIF(r.coordinator_pane_key, '') IS NULL OR \(alias).creator_pane_key != r.coordinator_pane_key) THEN NULL")
            } else {
                clauses.append("WHEN NULLIF(\(alias).creator_pane_key, '') IS NOT NULL THEN NULL")
            }
        }
        if tableCols.contains("creator_handle") {
            if runCols.contains("coordinator_handle") {
                clauses.append("WHEN NULLIF(\(alias).creator_handle, '') IS NOT NULL AND (NULLIF(r.coordinator_handle, '') IS NULL OR \(alias).creator_handle != r.coordinator_handle) THEN NULL")
            } else {
                clauses.append("WHEN NULLIF(\(alias).creator_handle, '') IS NOT NULL THEN NULL")
            }
        }
        let fallback = runCols.contains("coordinator_orca_session_id") ? "NULLIF(r.coordinator_orca_session_id, '')" : "NULL"
        return "CASE " + clauses.joined(separator: " ") + " ELSE \(fallback) END"
    }

    private static func readOrchestrationEdges(from db: OpaquePointer) -> ExtractedOrchestration {
        var out = ExtractedOrchestration()
        let runCols = tableColumns(db: db, table: "runs")
        let dcCols = tableColumns(db: db, table: "dispatch_contexts")
        let rdCols = tableColumns(db: db, table: "remote_dispatches")

        // 1. Local dispatches (most recent parent per child Orca session; skip self-bookkeeping rows).
        let localCreatorExpr = resolvedCreatorExpression(
            alias: "dc",
            tableCols: dcCols,
            runCols: runCols,
            parentDispatchFallback: "parent_dc.assignee_orca_session_id"
        )
        let dispatchSQL = """
        SELECT dc.assignee_orca_session_id,
               \(localCreatorExpr)
        FROM dispatch_contexts dc
        LEFT JOIN dispatch_contexts parent_dc ON parent_dc.id = dc.creator_dispatch_id
        LEFT JOIN runs r ON r.id = dc.run_id
        WHERE dc.assignee_orca_session_id IS NOT NULL AND dc.assignee_orca_session_id != ''
        ORDER BY dc.created_at DESC, dc.rowid DESC
        LIMIT \(maxRecentDispatches)
        """
        forEachRow(db: db, sql: dispatchSQL) { stmt in
            guard let child = readIdentifier(stmt, col: 0),
                  let parent = readIdentifier(stmt, col: 1),
                  child != parent,
                  out.parentByChildOrcaId[child] == nil else { return }
            out.parentByChildOrcaId[child] = parent
            out.referencedOrcaSessionIds.insert(child)
            out.referencedOrcaSessionIds.insert(parent)
        }

        // 2. Fallback direct dock delegations when no dispatch_contexts parent exists.
        let dockSQL = """
        SELECT target, source
        FROM worker_dock_delegations
        WHERE target IS NOT NULL AND target != '' AND source IS NOT NULL AND source != ''
        ORDER BY last_at DESC
        LIMIT \(maxRecentDelegations)
        """
        forEachRow(db: db, sql: dockSQL) { stmt in
            guard let child = readIdentifier(stmt, col: 0),
                  let parent = readIdentifier(stmt, col: 1),
                  child != parent,
                  out.parentByChildOrcaId[child] == nil else { return }
            out.parentByChildOrcaId[child] = parent
            out.referencedOrcaSessionIds.insert(child)
            out.referencedOrcaSessionIds.insert(parent)
        }

        // 3a. Remote dispatches (`--on <env>`): record exact per-dispatch ownership for recent dispatches.
        let remoteCreatorExpr = resolvedCreatorExpression(
            alias: "rd",
            tableCols: rdCols,
            runCols: runCols
        )
        let remoteDispatchSQL = """
        SELECT rd.dispatch_id,
               \(remoteCreatorExpr)
        FROM remote_dispatches rd
        LEFT JOIN runs r ON r.id = rd.run_id
        ORDER BY rd.created_at DESC, rd.rowid DESC
        LIMIT \(maxRecentRemoteDispatches)
        """
        forEachRow(db: db, sql: remoteDispatchSQL) { stmt in
            guard let dispatchId = readIdentifier(stmt, col: 0),
                  let parent = readIdentifier(stmt, col: 1),
                  out.parentOrcaByRemoteDispatchId[dispatchId] == nil else { return }
            out.parentOrcaByRemoteDispatchId[dispatchId] = parent
            out.referencedOrcaSessionIds.insert(parent)
        }

        // 3b. Full-table creator uniqueness across ALL remote_dispatches (never truncated by LIMIT)
        // so older or non-structured-pane dispatches in a shared run/conversation can never be misattributed.
        func aggregateRemoteCreators(
            groupColumn: String
        ) -> (ambiguous: Set<String>, owners: [String: Set<String>], referenced: Set<String>) {
            var ambiguous: Set<String> = []
            var owners: [String: Set<String>] = [:]
            var referenced: Set<String> = []
            let sql = """
            SELECT rd.\(groupColumn),
                   COUNT(DISTINCT \(remoteCreatorExpr)),
                   MIN(\(remoteCreatorExpr)),
                   SUM(CASE WHEN \(remoteCreatorExpr) IS NULL THEN 1 ELSE 0 END)
            FROM remote_dispatches rd
            LEFT JOIN runs r ON r.id = rd.run_id
            WHERE rd.\(groupColumn) IS NOT NULL AND rd.\(groupColumn) != ''
            GROUP BY rd.\(groupColumn)
            """
            forEachRow(db: db, sql: sql) { stmt in
                guard let key = readIdentifier(stmt, col: 0) else { return }
                let distinctCreators = sqlite3_column_int64(stmt, 1)
                let unknownCreators = sqlite3_column_int64(stmt, 3)
                if distinctCreators > 1 || unknownCreators > 0 {
                    ambiguous.insert(key)
                    return
                }
                if distinctCreators == 1, let onlyParent = readIdentifier(stmt, col: 2) {
                    owners[key, default: []].insert(onlyParent)
                    referenced.insert(onlyParent)
                }
            }
            return (ambiguous, owners, referenced)
        }
        let taskAgg = aggregateRemoteCreators(groupColumn: "task_id")
        out.ambiguousRemoteTaskIds = taskAgg.ambiguous
        out.parentOrcasByRemoteTaskId = taskAgg.owners
        out.referencedOrcaSessionIds.formUnion(taskAgg.referenced)

        let runAgg = aggregateRemoteCreators(groupColumn: "run_id")
        out.ambiguousHomeRunIds = runAgg.ambiguous
        out.parentOrcasByHomeRunId = runAgg.owners
        out.referencedOrcaSessionIds.formUnion(runAgg.referenced)

        let convAgg = aggregateRemoteCreators(groupColumn: "conversation_id")
        out.ambiguousConversationIds = convAgg.ambiguous
        out.parentOrcasByConversationId = convAgg.owners
        out.referencedOrcaSessionIds.formUnion(convAgg.referenced)

        // 4. Remote run links: map peer_run_id (and fill any missing run/conversation owners)
        // while propagating full-table ambiguity so multi-creator conversations stay unambiguous.
        let remoteLinksSQL = """
        SELECT rl.run_id, rl.conversation_id, rl.peer_run_id, r.coordinator_orca_session_id
        FROM remote_run_links rl
        LEFT JOIN runs r ON r.id = rl.run_id
        ORDER BY rl.created_at DESC, rl.rowid DESC
        LIMIT \(maxRecentRemoteDispatches)
        """
        forEachRow(db: db, sql: remoteLinksSQL) { stmt in
            let runId = readIdentifier(stmt, col: 0)
            let convId = readIdentifier(stmt, col: 1)
            let peerRunId = readIdentifier(stmt, col: 2)
            let coordParent = readIdentifier(stmt, col: 3)

            let convAmbiguous = convId.map { out.ambiguousConversationIds.contains($0) } ?? false
            let runAmbiguous = runId.map { out.ambiguousHomeRunIds.contains($0) } ?? false
            if convAmbiguous {
                if let peerRunId { out.ambiguousPeerRunIds.insert(peerRunId) }
                return
            }

            var parents: Set<String> = []
            if let convId, let fromConv = out.parentOrcasByConversationId[convId] {
                parents.formUnion(fromConv)
            } else if runAmbiguous {
                if let peerRunId { out.ambiguousPeerRunIds.insert(peerRunId) }
                if let convId { out.ambiguousConversationIds.insert(convId) }
                return
            } else if let runId, let fromRun = out.parentOrcasByHomeRunId[runId] {
                parents.formUnion(fromRun)
            } else if let coordParent {
                parents.insert(coordParent)
            }
            guard !parents.isEmpty else { return }
            out.referencedOrcaSessionIds.formUnion(parents)
            if let peerRunId {
                out.parentOrcasByPeerRunId[peerRunId, default: []].formUnion(parents)
            }
            if let runId, out.parentOrcasByHomeRunId[runId] == nil {
                out.parentOrcasByHomeRunId[runId] = parents
            }
            if let convId, out.parentOrcasByConversationId[convId] == nil {
                out.parentOrcasByConversationId[convId] = parents
            }
        }

        return out
    }

    private static func readNativeSessionKeys(
        from db: OpaquePointer,
        orcaSessionIds: [String]
    ) -> [String: [String]] {
        var result: [String: [String]] = [:]
        var index = 0
        while index < orcaSessionIds.count {
            let end = min(index + sessionBatchSize, orcaSessionIds.count)
            let batch = Array(orcaSessionIds[index..<end])
            index = end

            let placeholders = Array(repeating: "?", count: batch.count).joined(separator: ",")
            let sql = """
            SELECT session_id,
                   json_extract(record_json, '$.provider'),
                   json_extract(record_json, '$.providerHandleChain')
            FROM agent_session_records
            WHERE session_id IN (\(placeholders))
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { continue }
            defer { sqlite3_finalize(stmt) }

            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            for (offset, sid) in batch.enumerated() {
                sqlite3_bind_text(stmt, Int32(offset + 1), sid, -1, transient)
            }

            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let orcaId = readIdentifier(stmt, col: 0) else { continue }
                let provider = readText(stmt, col: 1)
                let chainText = readText(stmt, col: 2)

                var keys: [String] = []
                func appendUnique(_ key: String?) {
                    guard let key, !keys.contains(key) else { return }
                    keys.append(key)
                }

                if let chainText, !chainText.isEmpty {
                    let chainEntries = SpeedOrcaHostLineage.decodeProviderHandleChain(
                        Data(chainText.utf8),
                        fallbackProvider: provider
                    )
                    for entry in chainEntries {
                        appendUnique(SpeedOrcaHostLineage.sessionKey(provider: entry.provider, nativeId: entry.nativeId))
                    }
                }
                if !keys.isEmpty {
                    result[orcaId] = keys
                }
            }
        }
        return result
    }

    private static func forEachRow(db: OpaquePointer, sql: String, body: (OpaquePointer) -> Void) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            body(stmt)
        }
    }

    private static func readText(_ stmt: OpaquePointer, col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) == SQLITE_TEXT,
              let ptr = sqlite3_column_text(stmt, col) else { return nil }
        return String(cString: ptr)
    }

    private static func readIdentifier(_ stmt: OpaquePointer, col: Int32) -> String? {
        guard let raw = readText(stmt, col: col), !raw.isEmpty, raw.utf8.count <= 128 else { return nil }
        let valid = raw.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
        return valid ? raw : nil
    }
}
