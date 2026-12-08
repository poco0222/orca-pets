import Foundation

/// Pure, deterministic throughput engine. Every time-dependent call takes an explicit `nowMs`.
public struct SpeedEngine: Sendable {
    public static let liveWindowMs: Int64 = 3_000
    public static let minDurationMs: Int64 = 500
    public static let maxIntervalMs: Int64 = 15 * 60_000
    public static let recentWindowMs: Int64 = 10 * 60_000
    public static let recentCount = 3
    public static let fallbackWindowMs: Int64 = 30 * 60_000
    public static let fallbackCount = 10
    public static let retentionMs: Int64 = fallbackWindowMs
    public static let staleMs: Int64 = 300_000
    public static let agentListWindowMs: Int64 = 10 * 60_000

    private struct TimedResponse {
        var record: SpeedResponseRecord
        var startMs: Int64
        var endMs: Int64 { record.endMs }
        var durationMs: Int64 { record.endMs - startMs }
        var output: Double { Double(record.outputTokens) }
        var rate: Double { output / (Double(durationMs) / 1000.0) }
    }

    private var agents: [String: SpeedAgentState] = [:]
    private var responses: [String: SpeedResponseRecord] = [:]
    public var holdMs: Int64

    public init(holdMs: Int64 = 15_000) {
        self.holdMs = max(0, holdMs)
    }

    public mutating func setAgent(_ agent: SpeedAgentState) {
        agents[agent.id] = agent
    }

    public mutating func removeAgent(id: String) {
        agents.removeValue(forKey: id)
    }

    /// Clears in-flight generation state for all agents belonging to `host` (e.g. on SSH disconnect/reconnect).
    public mutating func clearInFlight(host: String) {
        responses = responses.filter { $0.value.host != host || $0.value.isFinal }
        for (id, var agent) in agents where agent.host == host {
            if agent.phase != .idle || agent.inFlightStartMs != nil {
                agent.phase = .idle
                agent.inFlightStartMs = nil
                agents[id] = agent
            }
        }
    }

    public mutating func upsertResponse(_ record: SpeedResponseRecord) {
        if let existing = responses[record.key],
           existing.isFinal,
           existing.startMs != nil,
           record.startMs == nil {
            var merged = record
            merged.startMs = existing.startMs
            merged.outputTokens = max(existing.outputTokens, record.outputTokens)
            merged.endMs = max(existing.endMs, record.endMs)
            merged.model = record.model ?? existing.model
            merged.isFinal = true
            responses[record.key] = merged
            return
        }
        responses[record.key] = record
    }

    public mutating func prune(nowMs: Int64) {
        let cutoff = nowMs - Self.retentionMs
        responses = responses.filter { $0.value.endMs >= cutoff }
        let agentCutoff = nowMs - Self.retentionMs
        agents = agents.filter { _, agent in
            guard let last = agent.lastLineMs else { return true }
            return last >= agentCutoff
        }
    }

    public func snapshot(
        nowMs: Int64,
        remoteStatuses: [String: SpeedRemoteHostStatus] = [:],
        codexCatalog: CodexEffortCatalog = .empty,
        orcaLineage: SpeedOrcaLineageMap = .empty,
        maxVisibleAgents: Int = 12
    ) -> SpeedSnapshot {
        let windowStart = nowMs - Self.liveWindowMs
        let windowSec = Double(Self.liveWindowMs) / 1000.0

        var measured: [TimedResponse] = []
        var unmeasured: [TimedResponse] = []
        var latestEndByAgent: [String: Int64] = [:]
        var latestMeasuredByAgent: [String: TimedResponse] = [:]

        for record in responses.values {
            if let existing = latestEndByAgent[record.agentId] {
                if record.endMs > existing { latestEndByAgent[record.agentId] = record.endMs }
            } else {
                latestEndByAgent[record.agentId] = record.endMs
            }

            guard let start = Self.effectiveStart(startMs: record.startMs, endMs: record.endMs) else { continue }
            let timed = TimedResponse(record: record, startMs: start)
            if record.isFinal && record.outputTokens > 0 {
                measured.append(timed)
                if let current = latestMeasuredByAgent[record.agentId] {
                    if timed.endMs > current.endMs || (timed.endMs == current.endMs && record.key < current.record.key) {
                        latestMeasuredByAgent[record.agentId] = timed
                    }
                } else {
                    latestMeasuredByAgent[record.agentId] = timed
                }
            } else if !record.isFinal {
                unmeasured.append(timed)
            }
        }

        // Most recent first for reference speed lookup.
        measured.sort {
            if $0.endMs != $1.endMs { return $0.endMs > $1.endMs }
            return $0.record.key < $1.record.key
        }

        let refs = ReferenceSpeeds(measured: measured, nowMs: nowMs)

        var measuredTokensInWindow = 0.0
        var estimatedTokensInWindow = 0.0
        var agentTokensInWindow: [String: Double] = [:]

        for item in measured {
            let overlap = Self.overlap(windowStart, nowMs, item.startMs, item.endMs)
            guard overlap > 0 else { continue }
            let tokens = item.output * (Double(overlap) / Double(item.durationMs))
            measuredTokensInWindow += tokens
            agentTokensInWindow[item.record.agentId, default: 0] += tokens
        }

        for item in unmeasured.sorted(by: { $0.record.key < $1.record.key }) {
            let agent = agents[item.record.agentId] ?? SpeedAgentState(id: item.record.agentId, source: item.record.source, host: item.record.host)
            guard let refRate = refs.estimate(for: agent, modelOverride: item.record.model) else { continue }
            let overlapSec = Double(Self.overlap(windowStart, nowMs, item.startMs, item.endMs)) / 1000.0
            guard overlapSec > 0 else { continue }
            let tokens = refRate * overlapSec
            estimatedTokensInWindow += tokens
            agentTokensInWindow[item.record.agentId, default: 0] += tokens
        }

        var generatingCount = 0
        for agent in agents.values.sorted(by: { $0.id < $1.id }) {
            let effectivePhase = Self.effectivePhase(for: agent, nowMs: nowMs)
            if effectivePhase == .generating {
                generatingCount += 1
                if let inFlightStart = agent.inFlightStartMs,
                   let refRate = refs.estimate(for: agent, modelOverride: nil) {
                    let start = max(inFlightStart, latestEndByAgent[agent.id] ?? inFlightStart)
                    let overlapSec = Double(Self.overlap(windowStart, nowMs, start, nowMs)) / 1000.0
                    if overlapSec > 0 {
                        let tokens = refRate * overlapSec
                        estimatedTokensInWindow += tokens
                        agentTokensInWindow[agent.id, default: 0] += tokens
                    }
                }
            }
        }

        let liveOutputRate = (measuredTokensInWindow + estimatedTokensInWindow) / windowSec
        let isEstimated = measuredTokensInWindow == 0 && estimatedTokensInWindow > 0

        let lastTurn: SpeedLastTurnSummary? = measured.first.map { item in
            SpeedLastTurnSummary(
                source: item.record.source,
                host: item.record.host,
                model: item.record.model,
                outputTokens: item.record.outputTokens,
                durationMs: item.durationMs,
                outputRate: item.rate,
                endMs: item.endMs
            )
        }

        let holdRemainingMs: Int64
        if generatingCount == 0, let last = lastTurn, holdMs > 0 {
            let elapsed = nowMs - last.endMs
            holdRemainingMs = (elapsed >= 0 && elapsed < holdMs) ? (holdMs - elapsed) : 0
        } else {
            holdRemainingMs = 0
        }

        let listCutoff = nowMs - Self.agentListWindowMs
        var includedIds: Set<String> = []
        var allLastActivity: [String: Int64] = [:]

        for agent in agents.values {
            let lastTurnForAgent = latestMeasuredByAgent[agent.id]
            let lastActivity = max(agent.lastLineMs ?? 0, lastTurnForAgent?.endMs ?? 0)
            allLastActivity[agent.id] = lastActivity
            let phase = Self.effectivePhase(for: agent, nowMs: nowMs)
            let rate = (agentTokensInWindow[agent.id] ?? 0) / windowSec
            if phase != .idle || rate > 0 || lastActivity >= listCutoff {
                includedIds.insert(agent.id)
            }
        }

        let allSessionKeyToId = Self.buildSessionKeyMap(
            agentIds: agents.keys,
            sessionKey: { agents[$0]?.sessionKey },
            activity: { allLastActivity[$0] ?? 0 }
        )
        let allAvailableSessionKeys = Set(allSessionKeyToId.keys)

        func resolvedParentKey(for agent: SpeedAgentState) -> String? {
            if let native = agent.parentSessionKey { return native }
            guard let sk = agent.sessionKey else { return nil }
            return orcaLineage.resolveParent(forChildSessionKey: sk, availableSessionKeys: allAvailableSessionKeys)
        }

        // Pull in retained parent agents of any visible subagent so the parent-child tree stays intact.
        for id in Array(includedIds) {
            var curId = id
            var seen: Set<String> = [id]
            for _ in 0..<4 {
                guard let currentAgent = agents[curId],
                      let parentKey = resolvedParentKey(for: currentAgent),
                      let parentId = allSessionKeyToId[parentKey],
                      !seen.contains(parentId) else { break }
                seen.insert(parentId)
                includedIds.insert(parentId)
                curId = parentId
            }
        }

        var summariesById: [String: SpeedAgentSummary] = [:]
        for id in includedIds {
            guard let agent = agents[id] else { continue }
            let lastTurnForAgent = latestMeasuredByAgent[agent.id]
            let lastActivity = allLastActivity[agent.id] ?? 0
            let phase = Self.effectivePhase(for: agent, nowMs: nowMs)
            let rate = (agentTokensInWindow[agent.id] ?? 0) / windowSec
            let resolvedModel = agent.model ?? lastTurnForAgent?.record.model
            let effectiveParent = resolvedParentKey(for: agent)
            let meter: (filled: Int, total: Int)
            if let eff = agent.effort {
                meter = EffortParser.meter(
                    effort: eff,
                    source: agent.source,
                    model: resolvedModel,
                    codexCatalog: codexCatalog
                )
            } else {
                meter = (0, 0)
            }
            summariesById[id] = SpeedAgentSummary(
                id: agent.id,
                source: agent.source,
                host: agent.host,
                model: resolvedModel,
                effort: agent.effort,
                effortFilled: meter.filled,
                effortTotal: meter.total,
                speedTier: agent.speedTier,
                sessionKey: agent.sessionKey,
                parentSessionKey: effectiveParent,
                subagentName: agent.subagentName,
                depth: 0,
                isSubagent: effectiveParent != nil,
                isLastChild: false,
                ancestorHasNextSibling: [],
                phase: phase,
                liveOutputRate: rate,
                lastTurnRate: lastTurnForAgent?.rate,
                lastTurnTokens: lastTurnForAgent?.record.outputTokens ?? 0,
                lastTurnDurationMs: lastTurnForAgent?.durationMs ?? 0,
                lastActivityMs: lastActivity
            )
        }

        let selectedSummaries = Self.selectVisibleAgents(
            summariesById: summariesById,
            limit: maxVisibleAgents
        )
        let visibleSessionKeyToId = Self.buildSessionKeyMap(
            agentIds: selectedSummaries.keys,
            sessionKey: { selectedSummaries[$0]?.sessionKey },
            activity: { selectedSummaries[$0]?.lastActivityMs ?? 0 }
        )
        let agentSummaries = Self.orderAgentTree(
            summariesById: selectedSummaries,
            visibleSessionKeyToId: visibleSessionKeyToId
        )

        return SpeedSnapshot(
            timestampMs: nowMs,
            liveOutputRate: liveOutputRate,
            isEstimated: isEstimated,
            generatingCount: generatingCount,
            lastTurn: lastTurn,
            holdRemainingMs: holdRemainingMs,
            agents: agentSummaries,
            remoteStatuses: remoteStatuses
        )
    }

    private static func isPreferredOwner(
        _ candidateId: String,
        activity candidateActivity: Int64,
        over currentId: String,
        activity currentActivity: Int64
    ) -> Bool {
        if candidateActivity != currentActivity { return candidateActivity > currentActivity }
        return candidateId < currentId
    }

    private static func buildSessionKeyMap<S: Sequence>(
        agentIds: S,
        sessionKey: (String) -> String?,
        activity: (String) -> Int64
    ) -> [String: String] where S.Element == String {
        var map: [String: String] = [:]
        for id in agentIds {
            guard let sk = sessionKey(id) else { continue }
            let act = activity(id)
            if let existing = map[sk],
               !isPreferredOwner(id, activity: act, over: existing, activity: activity(existing)) {
                continue
            }
            map[sk] = id
        }
        return map
    }

    /// Selects up to `limit` agents so generating sessions are never crowded out by an earlier root's idle children:
    /// 1. Reserve slots for generating agents themselves (by live rate, activity, stable ID).
    /// 2. Use remaining slots for shared ancestors of those generating agents.
    /// 3. Fill remaining slots in full tree priority order.
    private static func selectVisibleAgents(
        summariesById: [String: SpeedAgentSummary],
        limit: Int
    ) -> [String: SpeedAgentSummary] {
        guard limit > 0, summariesById.count > limit else { return summariesById }

        let fullSessionMap = buildSessionKeyMap(
            agentIds: summariesById.keys,
            sessionKey: { summariesById[$0]?.sessionKey },
            activity: { summariesById[$0]?.lastActivityMs ?? 0 }
        )
        let parentOf = resolveParentLinks(summariesById: summariesById, sessionKeyToId: fullSessionMap)

        var selected: Set<String> = []

        // 1. Reserve slots for generating agents first.
        let generatingIds = summariesById.values
            .filter { $0.phase == .generating }
            .sorted { lhs, rhs in
                if lhs.liveOutputRate != rhs.liveOutputRate { return lhs.liveOutputRate > rhs.liveOutputRate }
                if lhs.lastActivityMs != rhs.lastActivityMs { return lhs.lastActivityMs > rhs.lastActivityMs }
                return lhs.id < rhs.id
            }
            .map(\.id)

        for id in generatingIds {
            if selected.count >= limit { break }
            selected.insert(id)
        }

        // 2. Pull in shared ancestors for selected generating agents while slots remain.
        if selected.count < limit {
            for id in generatingIds where selected.contains(id) {
                var cur = parentOf[id]
                var seen: Set<String> = [id]
                while let p = cur, !seen.contains(p), selected.count < limit {
                    seen.insert(p)
                    selected.insert(p)
                    cur = parentOf[p]
                }
                if selected.count >= limit { break }
            }
        }

        // 3. Fill remaining slots in tree priority pre-order, reusing `parentOf` and stopping
        // as soon as `limit` is reached so we never build the full tree or connector geometry.
        if selected.count < limit {
            var childrenByParent: [String: [String]] = [:]
            var rootIds: [String] = []
            for id in summariesById.keys {
                if let pId = parentOf[id] {
                    childrenByParent[pId, default: []].append(id)
                } else {
                    rootIds.append(id)
                }
            }

            var priorityCache: [String: (generating: Int, rate: Double, activity: Int64)] = [:]
            func subtreePriority(_ id: String) -> (generating: Int, rate: Double, activity: Int64) {
                if let cached = priorityCache[id] { return cached }
                guard let s = summariesById[id] else { return (0, 0, 0) }
                var best = (s.phase == .generating ? 1 : 0, s.liveOutputRate, s.lastActivityMs)
                for child in childrenByParent[id] ?? [] {
                    let cp = subtreePriority(child)
                    if cp.generating > best.0 { best.0 = cp.generating }
                    if cp.rate > best.1 { best.1 = cp.rate }
                    if cp.activity > best.2 { best.2 = cp.activity }
                }
                priorityCache[id] = best
                return best
            }

            func comesBefore(_ lhs: String, _ rhs: String) -> Bool {
                let lp = subtreePriority(lhs)
                let rp = subtreePriority(rhs)
                if lp.generating != rp.generating { return lp.generating > rp.generating }
                if lp.rate != rp.rate { return lp.rate > rp.rate }
                if lp.activity != rp.activity { return lp.activity > rp.activity }
                return lhs < rhs
            }

            func fillFromSubtree(_ id: String) {
                guard selected.count < limit else { return }
                selected.insert(id)
                guard selected.count < limit, let kids = childrenByParent[id], !kids.isEmpty else { return }
                for childId in kids.sorted(by: comesBefore) {
                    guard selected.count < limit else { return }
                    fillFromSubtree(childId)
                }
            }

            for rootId in rootIds.sorted(by: comesBefore) {
                guard selected.count < limit else { break }
                fillFromSubtree(rootId)
            }
        }

        return summariesById.filter { selected.contains($0.key) }
    }

    private static func resolveParentLinks(
        summariesById: [String: SpeedAgentSummary],
        sessionKeyToId: [String: String]
    ) -> [String: String] {
        var rawParent: [String: String] = [:]
        for (id, summary) in summariesById {
            guard let pKey = summary.parentSessionKey,
                  let pId = sessionKeyToId[pKey],
                  pId != id else { continue }
            rawParent[id] = pId
        }
        // Break any cycles safely.
        var clean: [String: String] = [:]
        for (id, pId) in rawParent {
            var walker: String? = pId
            var seen: Set<String> = [id]
            var hasCycle = false
            while let cur = walker {
                if seen.contains(cur) {
                    hasCycle = true
                    break
                }
                seen.insert(cur)
                walker = rawParent[cur]
            }
            if !hasCycle {
                clean[id] = pId
            }
        }
        return clean
    }

    private static func orderAgentTree(
        summariesById: [String: SpeedAgentSummary],
        visibleSessionKeyToId: [String: String]
    ) -> [SpeedAgentSummary] {
        let parentOf = resolveParentLinks(summariesById: summariesById, sessionKeyToId: visibleSessionKeyToId)
        var childrenByParent: [String: [String]] = [:]
        var rootIds: [String] = []
        for id in summariesById.keys {
            if let pId = parentOf[id] {
                childrenByParent[pId, default: []].append(id)
            } else {
                rootIds.append(id)
            }
        }

        var priorityCache: [String: (generating: Int, rate: Double, activity: Int64)] = [:]
        func subtreePriority(_ id: String) -> (generating: Int, rate: Double, activity: Int64) {
            if let cached = priorityCache[id] { return cached }
            guard let s = summariesById[id] else { return (0, 0, 0) }
            var best = (s.phase == .generating ? 1 : 0, s.liveOutputRate, s.lastActivityMs)
            for child in childrenByParent[id] ?? [] {
                let cp = subtreePriority(child)
                if cp.generating > best.0 { best.0 = cp.generating }
                if cp.rate > best.1 { best.1 = cp.rate }
                if cp.activity > best.2 { best.2 = cp.activity }
            }
            priorityCache[id] = best
            return best
        }

        func comesBefore(_ lhs: String, _ rhs: String) -> Bool {
            let lp = subtreePriority(lhs)
            let rp = subtreePriority(rhs)
            if lp.generating != rp.generating { return lp.generating > rp.generating }
            if lp.rate != rp.rate { return lp.rate > rp.rate }
            if lp.activity != rp.activity { return lp.activity > rp.activity }
            return lhs < rhs
        }

        var ordered: [SpeedAgentSummary] = []
        func appendTree(_ id: String, depth: Int, isLastChild: Bool, ancestorHasNext: [Bool]) {
            guard var s = summariesById[id] else { return }
            s.depth = min(depth, 3)
            s.isLastChild = isLastChild
            s.ancestorHasNextSibling = ancestorHasNext
            ordered.append(s)

            let kids = (childrenByParent[id] ?? []).sorted(by: comesBefore)
            for (idx, childId) in kids.enumerated() {
                let childIsLast = idx == kids.count - 1
                let nextAncestors = depth == 0 ? [] : (ancestorHasNext + [!isLastChild])
                appendTree(childId, depth: depth + 1, isLastChild: childIsLast, ancestorHasNext: nextAncestors)
            }
        }

        for rootId in rootIds.sorted(by: comesBefore) {
            appendTree(rootId, depth: 0, isLastChild: false, ancestorHasNext: [])
        }
        return ordered
    }

    static func effectiveStart(startMs: Int64?, endMs: Int64) -> Int64? {
        guard let startMs, endMs >= startMs else { return nil }
        let (span, overflow) = endMs.subtractingReportingOverflow(startMs)
        guard !overflow, span <= maxIntervalMs else { return nil }
        let (minimumStart, minimumOverflow) = endMs.subtractingReportingOverflow(minDurationMs)
        return minimumOverflow ? nil : min(startMs, minimumStart)
    }

    @inline(__always)
    static func overlap(_ a0: Int64, _ a1: Int64, _ b0: Int64, _ b1: Int64) -> Int64 {
        max(0, min(a1, b1) - max(a0, b0))
    }

    private static func effectivePhase(for agent: SpeedAgentState, nowMs: Int64) -> SpeedAgentPhase {
        guard agent.phase != .idle, let last = agent.lastLineMs, nowMs - last <= staleMs else {
            return .idle
        }
        return agent.phase
    }

    private struct ReferenceSpeeds {
        private var byAgent: [String: Double] = [:]
        private let measured: [TimedResponse]
        private let nowMs: Int64

        init(measured: [TimedResponse], nowMs: Int64) {
            self.measured = measured
            self.nowMs = nowMs
            var sums: [String: (count: Int, output: Double, durationMs: Int64)] = [:]
            let cutoff = nowMs - SpeedEngine.recentWindowMs
            for item in measured where item.endMs >= cutoff {
                var entry = sums[item.record.agentId] ?? (0, 0, 0)
                guard entry.count < SpeedEngine.recentCount else { continue }
                entry.count += 1
                entry.output += item.output
                entry.durationMs += item.durationMs
                sums[item.record.agentId] = entry
            }
            for (agentId, entry) in sums where entry.durationMs > 0 {
                byAgent[agentId] = entry.output / (Double(entry.durationMs) / 1000.0)
            }
        }

        func estimate(for agent: SpeedAgentState, modelOverride: String?) -> Double? {
            if let own = byAgent[agent.id] { return own }
            let model = modelOverride ?? agent.model
            if let model, let byModel = fallback(where: { $0.record.model == model }) { return byModel }
            return fallback(where: { $0.record.source == agent.source })
        }

        private func fallback(where matches: (TimedResponse) -> Bool) -> Double? {
            let cutoff = nowMs - SpeedEngine.fallbackWindowMs
            var count = 0
            var output = 0.0
            var durationMs: Int64 = 0
            for item in measured where item.endMs >= cutoff && matches(item) {
                count += 1
                output += item.output
                durationMs += item.durationMs
                if count == SpeedEngine.fallbackCount { break }
            }
            guard count > 0, durationMs > 0 else { return nil }
            return output / (Double(durationMs) / 1000.0)
        }
    }
}
