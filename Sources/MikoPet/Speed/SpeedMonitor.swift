import Foundation
import MikoSpeedCore

/// Owns all collection work on a single serial queue. The callback runs on that queue.
public final class SpeedMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MikoPet.SpeedMonitor", qos: .utility)
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let onSnapshot: @Sendable (SpeedSnapshot) -> Void
    private let nowMs: @Sendable () -> Int64
    private let monotonicNow: @Sendable () -> TimeInterval

    private var collection = SpeedCollection(config: SpeedMonitorConfig())
    private var watcher: SpeedDirectoryWatcher?
    private var watchedPaths: [String] = []
    private var collectors: [SpeedRemoteSSHCollector] = []
    private var refreshTimer: DispatchSourceTimer?
    private var refreshDeadline: DispatchTime?
    private var fsEventTimer: DispatchSourceTimer?
    private var fsEventScheduled = false
    private var discoveryTimer: DispatchSourceTimer?
    private var lastPublished: SpeedSnapshot?
    private var running = false
    private var generation: UInt64 = 0
    private var startWallMs: Int64 = 0
    private var startUptime: TimeInterval = 0
    private var lastDiscovery: TimeInterval = 0
    private var lastPrune: TimeInterval = 0

    private static let discoveryGap: TimeInterval = 2
    private static let pruneGap: TimeInterval = 60

    public init(
        nowMs: @escaping @Sendable () -> Int64 = { Int64((Date().timeIntervalSince1970 * 1000).rounded()) },
        monotonicNow: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        onSnapshot: @escaping @Sendable (SpeedSnapshot) -> Void
    ) {
        self.nowMs = nowMs
        self.monotonicNow = monotonicNow
        self.onSnapshot = onSnapshot
        queue.setSpecific(key: queueKey, value: 1)
    }

    public func update(context: SpeedMonitorContext, config: SpeedMonitorConfig) {
        queue.async { [self] in
            guard SpeedRunPolicy.shouldRun(for: context) else {
                stopOnQueue()
                return
            }
            guard !running || config != collection.config else { return }
            stopOnQueue(publishEmpty: false)
            startOnQueue(config: config)
        }
    }

    public func reconnectRemotes() {
        queue.async { [self] in
            for collector in collectors { collector.reconnectNowOnQueue() }
        }
    }

    public func currentSnapshot() -> SpeedSnapshot {
        onQueue {
            running ? collection.snapshot(nowMs: snapshotTime()) : .empty
        }
    }

    public func stopSync() {
        onQueue { stopOnQueue() }
    }

    /// An explicit diagnostic scan has separate state and starts no watches, timers, or SSH processes.
    public func scanLocalOnce(config: SpeedMonitorConfig, nowMs: Int64) -> SpeedSnapshot {
        onQueue {
            var scan = SpeedCollection(config: config)
            scan.loadCatalog()
            scan.discoverFiles(nowSec: Double(nowMs) / 1000)
            scan.pollLocalTrackers()
            return scan.snapshot(nowMs: nowMs)
        }
    }

    var hasActiveRefreshTimerForTesting: Bool {
        onQueue { refreshTimer != nil }
    }

    func noteFileEventForTesting() {
        onQueue { scheduleFSEventPoll() }
    }

    private func onQueue<T>(_ work: () -> T) -> T {
        if DispatchQueue.getSpecific(key: queueKey) != nil { return work() }
        return queue.sync(execute: work)
    }

    deinit {
        onQueue { stopOnQueue(publishEmpty: false) }
    }

    private func snapshotTime() -> Int64 {
        startWallMs + Int64((max(0, monotonicNow() - startUptime) * 1000).rounded())
    }

    private func startOnQueue(config: SpeedMonitorConfig) {
        running = true
        let activeGeneration = generation
        collection = SpeedCollection(config: config, lastOpaqueId: collection.lastOpaqueId)
        startWallMs = nowMs()
        startUptime = monotonicNow()
        lastDiscovery = startUptime
        lastPrune = startUptime
        refreshWatcher()
        collection.loadCatalog()
        collection.discoverFiles(nowSec: Double(startWallMs) / 1000)
        collection.pollLocalTrackers()

        var names: Set<String> = ["local"]
        for host in config.remoteHosts where host.enabled {
            let base = host.name.isEmpty ? "SSH" : host.name
            var name = base
            var suffix = 2
            while !names.insert(name).inserted {
                name = "\(base) (\(suffix))"
                suffix += 1
            }
            let hostName = name
            collection.remoteStatuses[hostName] = .connecting
            let collector = SpeedRemoteSSHCollector(
                config: host, hostName: hostName, queue: queue,
                onLines: { [weak self] lines in
                    guard let self, generation == activeGeneration else { return }
                    collection.consumeRemoteLines(host: hostName, lines: lines)
                    publish()
                },
                onOrcaLinks: { [weak self] links in
                    guard let self, generation == activeGeneration else { return }
                    collection.consumeRemoteOrcaLinks(host: hostName, links: links)
                    publish()
                },
                onStatus: { [weak self] status in
                    guard let self, generation == activeGeneration else { return }
                    collection.setRemoteStatus(host: hostName, status: status)
                    publish()
                }
            )
            collectors.append(collector)
        }
        for collector in collectors {
            guard running, generation == activeGeneration else { return }
            collector.startOnQueue()
        }
        guard running, generation == activeGeneration else { return }
        publish()
    }

    private func stopOnQueue(publishEmpty: Bool = true) {
        guard running else { return }
        running = false
        generation &+= 1
        refreshTimer?.cancel()
        refreshTimer = nil
        refreshDeadline = nil
        fsEventTimer?.cancel()
        fsEventTimer = nil
        fsEventScheduled = false
        discoveryTimer?.cancel()
        discoveryTimer = nil
        watcher?.stop()
        watcher = nil
        watchedPaths.removeAll()
        for collector in collectors { collector.stopOnQueue() }
        collectors.removeAll()
        collection = SpeedCollection(config: SpeedMonitorConfig(), lastOpaqueId: collection.lastOpaqueId)
        let previous = lastPublished
        lastPublished = nil
        if publishEmpty, let previous, Self.meaningfullyChanged(previous, .empty) {
            onSnapshot(.empty)
        }
    }

    private func refreshWatcher() {
        let paths = SpeedDirectoryWatcher.existingDirectories(collection.resolvedWatchPaths())
        guard paths != watchedPaths else { return }
        watcher?.stop()
        watchedPaths = paths
        let activeGeneration = generation
        watcher = paths.isEmpty ? nil : SpeedDirectoryWatcher(paths: paths, queue: queue) { [weak self] in
            guard let self, generation == activeGeneration else { return }
            scheduleFSEventPoll()
        }
    }

    private func scheduleFSEventPoll() {
        guard running, !fsEventScheduled else { return }
        fsEventScheduled = true
        fsEventTimer = oneShot(deadline: .now() + .milliseconds(200)) { monitor in
            monitor.fsEventTimer?.cancel()
            monitor.fsEventTimer = nil
            monitor.fsEventScheduled = false
            monitor.serviceLocal(discoveryRequested: true)
        }
    }

    private func serviceLocal(discoveryRequested: Bool) {
        let uptime = monotonicNow()
        let remaining = Self.discoveryGap - (uptime - lastDiscovery)
        if remaining <= 0 {
            discover(uptime: uptime)
        } else if discoveryRequested && discoveryTimer == nil {
            // A creation event inside the throttle window still gets its one discovery pass.
            discoveryTimer = oneShot(deadline: .now() + remaining) { monitor in
                monitor.discoveryTimer?.cancel()
                monitor.discoveryTimer = nil
                monitor.discover(uptime: monitor.monotonicNow())
                monitor.serviceLocal(discoveryRequested: false)
            }
        }

        collection.pollLocalTrackers()
        if uptime - lastPrune >= Self.pruneGap {
            collection.prune(nowMs: snapshotTime(), wallMs: nowMs())
            lastPrune = uptime
        }
        publish()
    }

    private func discover(uptime: TimeInterval) {
        discoveryTimer?.cancel()
        discoveryTimer = nil
        lastDiscovery = uptime
        refreshWatcher()
        collection.discoverFiles(nowSec: Double(nowMs()) / 1000)
    }

    private func publish() {
        let now = snapshotTime()
        let snapshot = collection.snapshot(nowMs: now)
        configureRefresh(delayMs: SpeedRunPolicy.nextRefreshDelayMs(for: snapshot, nowMs: now))
        if let previous = lastPublished, !Self.meaningfullyChanged(previous, snapshot) { return }
        lastPublished = snapshot
        onSnapshot(snapshot)
    }

    private func configureRefresh(delayMs: Int64?) {
        guard let delayMs else {
            refreshTimer?.cancel()
            refreshTimer = nil
            refreshDeadline = nil
            return
        }
        let deadline = DispatchTime.now() + .milliseconds(Int(delayMs))
        if let refreshDeadline, refreshDeadline <= deadline { return }
        refreshTimer?.cancel()
        refreshDeadline = deadline
        refreshTimer = oneShot(deadline: deadline) { monitor in
            monitor.refreshTimer?.cancel()
            monitor.refreshTimer = nil
            monitor.refreshDeadline = nil
            monitor.serviceLocal(discoveryRequested: false)
        }
    }

    private func oneShot(deadline: DispatchTime, run: @escaping (SpeedMonitor) -> Void) -> DispatchSourceTimer {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let activeGeneration = generation
        timer.schedule(deadline: deadline, leeway: .milliseconds(25))
        timer.setEventHandler { [weak self] in
            guard let self, running, generation == activeGeneration else { return }
            run(self)
        }
        timer.resume()
        return timer
    }

    static func meaningfullyChanged(_ lhs: SpeedSnapshot, _ rhs: SpeedSnapshot) -> Bool {
        if lhs.generatingCount != rhs.generatingCount || lhs.isEstimated != rhs.isEstimated { return true }
        if (lhs.holdRemainingMs > 0) != (rhs.holdRemainingMs > 0) { return true }
        if SpeedFormat.speed(lhs.liveOutputRate) != SpeedFormat.speed(rhs.liveOutputRate) { return true }
        if lhs.lastTurn != rhs.lastTurn || lhs.remoteStatuses != rhs.remoteStatuses { return true }
        if lhs.agents.count != rhs.agents.count { return true }
        return zip(lhs.agents, rhs.agents).contains { left, right in
            var a = left
            var b = right
            if SpeedFormat.speed(a.liveOutputRate) != SpeedFormat.speed(b.liveOutputRate)
                || a.lastTurnRate.map(SpeedFormat.speed) != b.lastTurnRate.map(SpeedFormat.speed) { return true }
            a.liveOutputRate = 0
            b.liveOutputRate = 0
            a.lastTurnRate = nil
            b.lastTurnRate = nil
            a.lastActivityMs = 0
            b.lastActivityMs = 0
            return a != b
        }
    }
}

private struct SpeedCollection {
    private static let discoveryWindow: TimeInterval = 35 * 60
    private static let evictionWindow: TimeInterval = 40 * 60

    let config: SpeedMonitorConfig
    private var engine: SpeedEngine
    private var deduper = SpeedResponseDeduper()
    private var codexCatalog: CodexEffortCatalog = .empty
    private var orcaReader: SpeedOrcaLineageReader
    private var remoteOrcaLinks: [String: [SpeedOrcaRemoteLink]] = [:]
    private var codex: [String: (tailer: SpeedJSONLTailer, parser: CodexParser)] = [:]
    private var claude: [String: (tailer: SpeedJSONLTailer, parser: ClaudeParser)] = [:]
    private var antigravity: [String: AntigravityTracker] = [:]
    private var remoteClaude: [String: ClaudeParser] = [:]
    private var opaqueIdBySourcePath: [String: String] = [:]
    private(set) var lastOpaqueId: Int
    var remoteStatuses: [String: SpeedRemoteHostStatus] = [:]

    init(config: SpeedMonitorConfig, lastOpaqueId: Int = 0) {
        self.config = config
        self.engine = SpeedEngine(holdMs: config.clampedHoldMs)
        self.orcaReader = SpeedOrcaLineageReader(orcaDataDir: config.resolvedOrcaDataDir())
        self.lastOpaqueId = lastOpaqueId
    }

    func snapshot(nowMs: Int64) -> SpeedSnapshot {
        let lineage = SpeedOrcaLineageMap.build(
            host: orcaReader.currentLineage,
            remoteLinksByHost: remoteOrcaLinks
        )
        return engine.snapshot(
            nowMs: nowMs,
            remoteStatuses: remoteStatuses,
            codexCatalog: codexCatalog,
            orcaLineage: lineage
        )
    }

    mutating func loadCatalog() {
        codexCatalog = config.enabledSources.contains(.codex) ? CodexEffortCatalog.load() : .empty
    }

    func resolvedWatchPaths() -> [String] {
        var paths: [String] = []
        if config.enabledSources.contains(.codex) { paths += config.resolvedCodexRoots() }
        if config.enabledSources.contains(.claudeCode) { paths += config.resolvedClaudeRoots() }
        if config.enabledSources.contains(.antigravity) { paths += config.resolvedAntigravityRoots() }
        return paths
    }

    private mutating func opaqueId(prefix: String, path: String) -> String {
        let key = prefix + ":" + path
        if let existing = opaqueIdBySourcePath[key] { return existing }
        lastOpaqueId += 1
        let id = "\(prefix)-\(lastOpaqueId)"
        opaqueIdBySourcePath[key] = id
        return id
    }

    mutating func discoverFiles(nowSec: TimeInterval) {
        let cutoff = nowSec - Self.discoveryWindow
        if config.enabledSources.contains(.codex) {
            for root in config.resolvedCodexRoots() {
                for path in Self.findRecentFiles(under: root, cutoffSec: cutoff).sorted() where codex[path] == nil {
                    let id = opaqueId(prefix: "cx", path: path)
                    codex[path] = (SpeedJSONLTailer(path: path), CodexParser(agentId: id))
                }
            }
        }
        if config.enabledSources.contains(.claudeCode) {
            for root in config.resolvedClaudeRoots() {
                for path in Self.findRecentFiles(under: root, cutoffSec: cutoff).sorted() where claude[path] == nil {
                    let id = opaqueId(prefix: "cc", path: path)
                    claude[path] = (SpeedJSONLTailer(path: path, preambleMode: .none), ClaudeParser(agentId: id, lineageHint: path))
                }
            }
        }
        if config.enabledSources.contains(.antigravity) {
            for root in config.resolvedAntigravityRoots() {
                for path in Self.findAntigravityDBs(under: root, cutoffSec: cutoff).sorted() where antigravity[path] == nil {
                    let id = opaqueId(prefix: "ag", path: path)
                    antigravity[path] = AntigravityTracker(agentId: id, path: path)
                }
            }
        }
    }

    mutating func pollLocalTrackers() {
        orcaReader.refreshIfNeeded()
        for path in codex.keys.sorted() {
            guard var entry = codex[path] else { continue }
            repeat {
                let revision = entry.tailer.revision
                let lines = entry.tailer.readNewLines()
                if entry.tailer.revision != revision {
                    engine.removeAgent(id: entry.parser.agentId)
                    entry.parser = CodexParser(agentId: entry.parser.agentId)
                }
                if !lines.isEmpty {
                    for line in lines {
                        entry.parser.consumeLine(line, deduper: &deduper) { engine.upsertResponse($0) }
                    }
                    engine.setAgent(entry.parser.state)
                }
            } while entry.tailer.needsDrain
            codex[path] = entry
        }

        for path in claude.keys.sorted() {
            guard var entry = claude[path] else { continue }
            repeat {
                let revision = entry.tailer.revision
                let lines = entry.tailer.readNewLines()
                if entry.tailer.revision != revision {
                    engine.removeAgent(id: entry.parser.agentId)
                    entry.parser = ClaudeParser(agentId: entry.parser.agentId, lineageHint: path)
                }
                if !lines.isEmpty {
                    for line in lines {
                        entry.parser.consumeLine(line, deduper: &deduper) { engine.upsertResponse($0) }
                    }
                    engine.setAgent(entry.parser.state)
                }
            } while entry.tailer.needsDrain
            claude[path] = entry
        }

        for tracker in antigravity.values.sorted(by: { $0.agentId < $1.agentId }) {
            if tracker.poll(deduper: &deduper, emit: { engine.upsertResponse($0) }) {
                engine.setAgent(tracker.state)
            }
        }
    }

    mutating func consumeRemoteLines(host: String, lines: [(relPath: String, jsonData: Data)]) {
        orcaReader.refreshIfNeeded()
        for item in lines {
            let remotePath = "\(host.utf8.count):\(host):\(item.relPath)"
            let id = opaqueId(prefix: "rc", path: remotePath)
            var parser = remoteClaude[id] ?? ClaudeParser(agentId: id, lineageHint: item.relPath, host: host)
            parser.consumeLine(item.jsonData, deduper: &deduper) { engine.upsertResponse($0) }
            remoteClaude[id] = parser
            engine.setAgent(parser.state)
        }
    }

    mutating func consumeRemoteOrcaLinks(host: String, links: [SpeedOrcaRemoteLink]) {
        orcaReader.refreshIfNeeded()
        // Replace the host's lineage snapshot atomically so updated ownership overrides stale edges.
        if links.isEmpty {
            remoteOrcaLinks.removeValue(forKey: host)
        } else {
            remoteOrcaLinks[host] = Array(links.prefix(256))
        }
    }

    mutating func setRemoteStatus(host: String, status: SpeedRemoteHostStatus) {
        remoteStatuses[host] = status
        if status != .connected {
            remoteOrcaLinks.removeValue(forKey: host)
        }
        for id in remoteClaude.keys where remoteClaude[id]?.state.host == host {
            remoteClaude[id]?.resetSessionState()
        }
        engine.clearInFlight(host: host)
    }

    mutating func prune(nowMs: Int64, wallMs: Int64) {
        engine.prune(nowMs: nowMs)
        let cutoff = Double(wallMs) / 1000 - Self.evictionWindow
        codex = codex.filter { Self.fileMtime($0.key, includeWAL: false) >= cutoff }
        claude = claude.filter { Self.fileMtime($0.key, includeWAL: false) >= cutoff }
        antigravity = antigravity.filter { Self.fileMtime($0.key, includeWAL: true) >= cutoff }
        remoteClaude = remoteClaude.filter { Double($0.value.state.lastLineMs ?? 0) / 1000 >= cutoff }
        let active = Set(codex.values.map(\.parser.agentId) + claude.values.map(\.parser.agentId)
            + antigravity.values.map(\.agentId) + Array(remoteClaude.keys))
        opaqueIdBySourcePath = opaqueIdBySourcePath.filter { active.contains($0.value) }
    }

    private static func findAntigravityDBs(under root: String, cutoffSec: TimeInterval) -> [String] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(atPath: root) else { return [] }
        var results: [String] = []

        func appendIfRecent(_ full: String, name: String, statBuf: stat) {
            guard name.hasSuffix(".db"), name != "conversation_summaries.db" else { return }
            var mtime = Double(statBuf.st_mtimespec.tv_sec)
            var walSt = stat()
            if lstat(full + "-wal", &walSt) == 0 {
                mtime = max(mtime, Double(walSt.st_mtimespec.tv_sec))
            }
            if mtime >= cutoffSec {
                results.append(full)
            }
        }

        func scanFlatDBs(in dir: String) {
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
            for name in names where name.hasSuffix(".db") && name != "conversation_summaries.db" {
                let full = dir + "/" + name
                var st = stat()
                guard lstat(full, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { continue }
                appendIfRecent(full, name: name, statBuf: st)
            }
        }

        for name in items {
            let full = root + "/" + name
            var st = stat()
            guard lstat(full, &st) == 0 else { continue }
            let mode = st.st_mode & S_IFMT
            if mode == S_IFREG {
                appendIfRecent(full, name: name, statBuf: st)
            } else if mode == S_IFDIR {
                // Orca stores sessions at `<root>/<hash>/conversations/*.db`; probe `conversations/`
                // directly so we never walk `brain/`, `builtin/`, or `log/`.
                let nested = full + "/conversations"
                var nestedSt = stat()
                if lstat(nested, &nestedSt) == 0, (nestedSt.st_mode & S_IFMT) == S_IFDIR {
                    scanFlatDBs(in: nested)
                } else {
                    scanFlatDBs(in: full)
                }
            }
        }
        return results
    }

    private static func findRecentFiles(
        under root: String,
        cutoffSec: TimeInterval,
        maxDepth: Int = 5
    ) -> [String] {
        var results: [String] = []
        var stack: [(String, Int)] = [(root, 0)]
        let fm = FileManager.default

        while let (dir, depth) = stack.popLast() {
            guard let items = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in items {
                let full = dir + "/" + name
                var st = stat()
                guard lstat(full, &st) == 0 else { continue }
                let mode = st.st_mode & S_IFMT
                if mode == S_IFDIR {
                    if depth < maxDepth { stack.append((full, depth + 1)) }
                } else if mode == S_IFREG, name.hasSuffix(".jsonl") {
                    if Double(st.st_mtimespec.tv_sec) >= cutoffSec {
                        results.append(full)
                    }
                }
            }
        }
        return results
    }

    private static func fileMtime(_ path: String, includeWAL: Bool) -> TimeInterval {
        var st = stat()
        guard lstat(path, &st) == 0 else { return 0 }
        var mtime = Double(st.st_mtimespec.tv_sec)
        if includeWAL {
            var walSt = stat()
            if lstat(path + "-wal", &walSt) == 0 {
                mtime = max(mtime, Double(walSt.st_mtimespec.tv_sec))
            }
        }
        return mtime
    }

}
