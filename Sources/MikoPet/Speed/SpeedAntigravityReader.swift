import Foundation
import MikoSpeedCore
import SQLite3

/// Strictly read-only SQLite VFS wrapping the default macOS unix VFS.
/// Physically forbids file creation, read-write opens, writes, truncates, deletes,
/// and writable WAL `-shm` mappings even inside a writable directory.
final class SpeedReadOnlySQLiteVFS: @unchecked Sendable {
    static let vfsName = "mikopet-speed-ro"
    static let shared = SpeedReadOnlySQLiteVFS()

    private let lock = NSLock()
    private var registered = false
    private let vfsPtr = UnsafeMutablePointer<sqlite3_vfs>.allocate(capacity: 1)
    private var vfsNameCString: UnsafeMutablePointer<CChar>?
    private var parentVFS: UnsafeMutablePointer<sqlite3_vfs>?
    private var origToWrapped: [UnsafePointer<sqlite3_io_methods>: UnsafePointer<sqlite3_io_methods>] = [:]
    private var wrappedToOrig: [UnsafePointer<sqlite3_io_methods>: UnsafePointer<sqlite3_io_methods>] = [:]

    private init() {
        vfsPtr.initialize(to: sqlite3_vfs())
    }

    static func ensureRegistered() {
        shared.registerIfNeeded()
    }

    private func registerIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        guard !registered else { return }
        guard let base = sqlite3_vfs_find(nil) else { return }

        parentVFS = base
        vfsPtr.pointee = base.pointee
        let nameDup = strdup(Self.vfsName)
        vfsNameCString = nameDup
        vfsPtr.pointee.zName = UnsafePointer(nameDup)
        vfsPtr.pointee.pNext = nil
        vfsPtr.pointee.pAppData = UnsafeMutableRawPointer(base)

        vfsPtr.pointee.xOpen = { _, zName, pFile, flags, pOutFlags in
            let vfs = SpeedReadOnlySQLiteVFS.shared
            guard let parent = vfs.parentVFS,
                  let parentOpen = parent.pointee.xOpen else { return SQLITE_ERROR }
            let forbidden = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_EXCLUSIVE
            if (flags & forbidden) != 0 {
                return SQLITE_READONLY
            }
            let rc = parentOpen(parent, zName, pFile, flags, pOutFlags)
            if rc == SQLITE_OK, let file = pFile, let origMethods = file.pointee.pMethods {
                file.pointee.pMethods = vfs.wrapMethods(origMethods)
            }
            return rc
        }

        vfsPtr.pointee.xDelete = { _, _, _ in
            SQLITE_READONLY
        }

        if sqlite3_vfs_register(vfsPtr, 0) == SQLITE_OK {
            registered = true
        }
    }

    private func wrapMethods(_ orig: UnsafePointer<sqlite3_io_methods>) -> UnsafePointer<sqlite3_io_methods> {
        lock.lock()
        defer { lock.unlock() }
        if let existing = origToWrapped[orig] {
            return existing
        }
        let copy = UnsafeMutablePointer<sqlite3_io_methods>.allocate(capacity: 1)
        copy.initialize(to: orig.pointee)
        copy.pointee.xWrite = { _, _, _, _ in SQLITE_READONLY }
        copy.pointee.xTruncate = { _, _ in SQLITE_READONLY }
        if orig.pointee.iVersion >= 2, orig.pointee.xShmUnmap != nil {
            copy.pointee.xShmUnmap = { file, _ in
                guard let wrapped = file?.pointee.pMethods,
                      let unmap = SpeedReadOnlySQLiteVFS.shared.originalMethods(for: wrapped)?.pointee.xShmUnmap else {
                    return SQLITE_READONLY
                }
                return unmap(file, 0)
            }
        }
        if orig.pointee.iVersion >= 2, orig.pointee.xShmMap != nil {
            copy.pointee.xShmMap = { pFile, iPg, pgsz, isWrite, pp in
                if isWrite != 0 { return SQLITE_READONLY }
                guard let file = pFile,
                      let wrapped = file.pointee.pMethods,
                      let origMethods = SpeedReadOnlySQLiteVFS.shared.originalMethods(for: wrapped),
                      let origShmMap = origMethods.pointee.xShmMap else {
                    return SQLITE_READONLY
                }
                let result = origShmMap(pFile, iPg, pgsz, 0, pp)
                // The unix VFS can reuse a writer's in-process mapping. Mark even that
                // mapping read-only so SQLite leaves the WAL index and read marks untouched.
                return result == SQLITE_OK ? SQLITE_READONLY : result
            }
        }
        let constPtr = UnsafePointer(copy)
        origToWrapped[orig] = constPtr
        wrappedToOrig[constPtr] = orig
        return constPtr
    }

    private func originalMethods(for wrapped: UnsafePointer<sqlite3_io_methods>) -> UnsafePointer<sqlite3_io_methods>? {
        lock.lock()
        defer { lock.unlock() }
        return wrappedToOrig[wrapped]
    }
}

struct SpeedSQLiteFileSignature: Equatable {
    var inode: UInt64
    var size: Int64
    var mtimeNs: Int64
    var walMtimeNs: Int64
    var walSize: Int64
    var hasWAL: Bool
    var hasSHM: Bool
}

enum SpeedReadOnlySQLite {
    static func fileSignature(_ path: String) -> SpeedSQLiteFileSignature? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        let mtime = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
        var walSt = stat()
        var hasWAL = false
        var walMtime: Int64 = 0
        var walSize: Int64 = 0
        if lstat(path + "-wal", &walSt) == 0 {
            hasWAL = true
            walMtime = Int64(walSt.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(walSt.st_mtimespec.tv_nsec)
            walSize = Int64(walSt.st_size)
        }
        var shmSt = stat()
        let hasSHM = lstat(path + "-shm", &shmSt) == 0
        return SpeedSQLiteFileSignature(
            inode: UInt64(st.st_ino),
            size: Int64(st.st_size),
            mtimeNs: mtime,
            walMtimeNs: walMtime,
            walSize: walSize,
            hasWAL: hasWAL,
            hasSHM: hasSHM
        )
    }

    static func openReadOnly(path: String, hasWAL: Bool) -> OpaquePointer? {
        SpeedReadOnlySQLiteVFS.ensureRegistered()
        let escaped = URL(fileURLWithPath: path).path(percentEncoded: true)
        // `readonly_shm=1` forces SQLite's unix VFS to open `-shm` with O_RDONLY|O_NOFOLLOW
        // (never O_RDWR|O_CREAT), eliminating TOCTOU `-shm` creation or writable shm mapping.
        let uri = hasWAL ? "file:\(escaped)?mode=ro&readonly_shm=1" : "file:\(escaped)?immutable=1"
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(uri, &db, flags, SpeedReadOnlySQLiteVFS.vfsName) == SQLITE_OK, let handle = db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        sqlite3_busy_timeout(handle, 50)
        return handle
    }
}

/// Incremental read-only Antigravity conversation database reader + state machine.
/// Never writes or creates WAL/SHM files: uses a read-only VFS, opens `immutable=1` when no `-wal` exists,
/// opens `mode=ro` only when both `-wal` and `-shm` already exist, and waits if `-wal` exists without `-shm`.
public final class AntigravityTracker {
    private static let maxBlobBytes = 1 << 20
    private static let maxSkimBytes = 64 << 20
    private static let maxSkimReads = 8192
    private static let maxSkimKVReads = 32
    private static let maxSkimSteps = 64 << 10
    private static let maxSkimName = 4096
    private static let maxTokens: UInt64 = 10_000_000
    private static let copyToleranceMs: Int64 = 2000

    private static let stepUserInput: Int64 = 14
    private static let stepPlannerResponse: Int64 = 15
    private static let statusDone: Int64 = 3
    private static let openStatuses: Set<Int64> = [1, 2, 8, 9, 11]
    private static let failedStatuses: Set<Int64> = [6, 7, 12]

    private let path: String
    public let agentId: String
    private let conversationId: String?
    public private(set) var state: SpeedAgentState

    private var stepsCursor: Int64 = -1
    private var genCursor: Int64 = -1
    private var execCursor: Int64 = -1
    private var trajectoryChecked = false
    private var hasDirectParent = false
    private var openSteps: Set<Int64> = []
    private var lastSignature: SpeedSQLiteFileSignature?

    private var createdMs: Int64?
    private var latestStep: (idx: Int64, stepType: Int64, status: Int64, createdMs: Int64?, completedMs: Int64?)?
    private var latestCompletedStepIdx: Int64 = -1
    private var modelByStep: [UInt64: (genIdx: Int64, model: String?, effort: String?)] = [:]
    private var latestGenInfo: (genIdx: Int64, model: String?, effort: String?)?
    private var executors: [Int64: (terminationReason: Int64, lastStepIdx: Int64, model: String?, effort: String?)] = [:]
    private var emitted: [String: (idx: Int64, record: SpeedResponseRecord)] = [:]

    public init(agentId: String, path: String) {
        self.path = path
        self.agentId = agentId
        let base = (path as NSString).lastPathComponent
        let stem = base.hasSuffix(".db") ? String(base.dropLast(3)) : base
        self.conversationId = UUID(uuidString: stem) == nil ? nil : stem
        var initialState = SpeedAgentState(id: agentId, source: .antigravity, host: "local")
        if let conversationId {
            initialState.sessionKey = "antigravity:local:\(conversationId)"
        }
        self.state = initialState
    }

    /// Reads new rows if the database or its WAL changed since the last read.
    /// Returns true if any state or responses changed.
    public func poll(deduper: inout SpeedResponseDeduper, emit: (SpeedResponseRecord) -> Void) -> Bool {
        guard let sig = SpeedReadOnlySQLite.fileSignature(path) else { return false }
        if let prev = lastSignature, prev == sig { return false }

        // If an active WAL exists without a `-shm` index, wait rather than risking `-shm` creation
        // or reading stale data via `immutable=1`.
        if sig.hasWAL && !sig.hasSHM {
            return false
        }

        guard let db = SpeedReadOnlySQLite.openReadOnly(path: path, hasWAL: sig.hasWAL) else { return false }
        defer { sqlite3_close(db) }

        if let prev = lastSignature, prev.inode != sig.inode {
            resetCursors()
        }
        lastSignature = sig

        let oldModel = state.model
        let oldEffort = state.effort
        let oldParent = state.parentSessionKey
        var changed = false

        if !trajectoryChecked || !hasDirectParent {
            if let blob = Self.querySingleBlob(db, sql: "SELECT CASE WHEN length(data) <= \(Self.maxBlobBytes) THEN data END FROM trajectory_metadata_blob ORDER BY rowid LIMIT 1") {
                trajectoryChecked = true
                let traj = Self.decodeTrajectoryMetadata(blob)
                if let ts = traj.createdMs, createdMs != ts {
                    createdMs = ts
                    state.noteLine(at: ts)
                    changed = true
                }
                if let directParent = traj.parentCascadeId, !directParent.isEmpty, directParent != conversationId {
                    state.parentSessionKey = "antigravity:local:\(directParent)"
                    hasDirectParent = true
                } else if !hasDirectParent,
                          let rootParent = traj.rootCascadeId,
                          !rootParent.isEmpty,
                          rootParent != conversationId {
                    state.parentSessionKey = "antigravity:local:\(rootParent)"
                }
            }
        }

        // 1. Read new gen_metadata rows (direct decode <= 1 MiB, incremental sqlite3_blob skim > 1 MiB)
        let newGens = Self.queryGenerationRows(db, after: genCursor)
        var stepModelMappingChanged = false
        for row in newGens {
            if row.idx > genCursor { genCursor = row.idx }
            let parsed: (steps: [UInt64], model: String?, effort: String?, rootCascadeId: String?)?
            if let data = row.data {
                parsed = Self.decodeGeneration(data)
            } else if row.blobLength > Self.maxBlobBytes && row.blobLength <= Self.maxSkimBytes {
                parsed = Self.skimGenerationBlob(db: db, rowid: row.rowid, length: row.blobLength)
            } else {
                parsed = nil
            }
            guard let parsed else { continue }
            if !hasDirectParent,
               state.parentSessionKey == nil,
               let rootCid = parsed.rootCascadeId,
               !rootCid.isEmpty,
               rootCid != conversationId {
                state.parentSessionKey = "antigravity:local:\(rootCid)"
            }
            if parsed.model != nil || parsed.effort != nil {
                if let prev = latestGenInfo {
                    if row.idx > prev.genIdx {
                        latestGenInfo = (row.idx, parsed.model, parsed.effort)
                    } else if row.idx == prev.genIdx {
                        latestGenInfo = (row.idx, parsed.model ?? prev.model, parsed.effort ?? prev.effort)
                    }
                } else {
                    latestGenInfo = (row.idx, parsed.model, parsed.effort)
                }
                for stepIdx in parsed.steps {
                    if let existing = modelByStep[stepIdx], existing.genIdx <= row.idx { continue }
                    modelByStep[stepIdx] = (row.idx, parsed.model, parsed.effort)
                    stepModelMappingChanged = true
                }
            }
        }

        // 2. Read new executor_metadata rows (for termination_reason & fallback model/effort)
        let newExecs = Self.queryIndexedBlobs(
            db,
            sql: "SELECT idx, CASE WHEN length(data) <= \(Self.maxBlobBytes) THEN data END FROM executor_metadata WHERE idx > ?1 ORDER BY idx, rowid",
            after: execCursor
        )
        for (idx, data) in newExecs {
            if idx > execCursor { execCursor = idx }
            guard let data, let exec = Self.decodeExecutor(data) else { continue }
            executors[idx] = exec
            if exec.model != nil || exec.effort != nil {
                stepModelMappingChanged = true
            }
            changed = true
        }

        // 3. Read new steps + previously open steps
        let steps = Self.querySteps(db, after: stepsCursor, openSteps: openSteps)
        for row in steps {
            if row.idx > stepsCursor { stepsCursor = row.idx }
            if Self.openStatuses.contains(row.status) {
                openSteps.insert(row.idx)
            } else {
                openSteps.remove(row.idx)
            }
            guard let data = row.metadata, let meta = Self.decodeStepMetadata(data) else { continue }
            if processStep(row: row, meta: meta, deduper: &deduper, emit: emit) {
                changed = true
            }
        }

        if stepModelMappingChanged {
            for (key, entry) in emitted {
                let resolved = resolveModel(forStep: entry.idx)
                if resolved != entry.record.model {
                    var updated = entry.record
                    updated.model = resolved
                    emitted[key] = (entry.idx, updated)
                    emit(updated)
                    changed = true
                }
            }
        }

        updateAgentModel()
        if updatePhase() { changed = true }
        return changed || state.model != oldModel || state.effort != oldEffort || state.parentSessionKey != oldParent
    }

    private func resetCursors() {
        stepsCursor = -1
        genCursor = -1
        execCursor = -1
        trajectoryChecked = false
        hasDirectParent = false
        createdMs = nil
        openSteps.removeAll()
        latestStep = nil
        latestCompletedStepIdx = -1
        latestGenInfo = nil
    }

    private func processStep(
        row: StepRow,
        meta: StepMetadata,
        deduper: inout SpeedResponseDeduper,
        emit: (SpeedResponseRecord) -> Void
    ) -> Bool {
        if let createdMs, let stepCreated = meta.createdMs, stepCreated < createdMs - Self.copyToleranceMs {
            return false
        }
        let times = meta.timestamps
        for t in times { state.noteLine(at: t) }

        if latestStep == nil || row.idx >= latestStep!.idx {
            latestStep = (row.idx, row.stepType, row.status, meta.createdMs, meta.completedMs)
        }

        guard row.stepType == Self.stepPlannerResponse,
              !Self.openStatuses.contains(row.status),
              let usage = meta.usage,
              usage.outputTokens > 0 else { return true }

        let key = usage.key ?? "antigravity:\(conversationId ?? agentId):\(row.idx)"
        guard !deduper.isOwnedByOther(key, owner: agentId) else { return false }

        var startMs = meta.createdMs
        let endMs: Int64
        if let end = meta.finishedGeneratingMs ?? meta.lastCompletedChunkMs ?? meta.completedMs {
            endMs = end
        } else if let maxTime = times.max() {
            endMs = maxTime
            startMs = nil
        } else {
            return false
        }
        if Self.failedStatuses.contains(row.status) { startMs = nil }

        _ = deduper.claim(key, owner: agentId)
        let record = SpeedResponseRecord(
            key: key,
            source: .antigravity,
            host: "local",
            agentId: agentId,
            model: resolveModel(forStep: row.idx),
            startMs: startMs,
            endMs: endMs,
            outputTokens: usage.outputTokens,
            isFinal: true
        )
        let prev = emitted[key]?.record
        emitted[key] = (row.idx, record)
        if row.idx > latestCompletedStepIdx { latestCompletedStepIdx = row.idx }
        if prev != record {
            emit(record)
            return true
        }
        return false
    }

    private func resolveModel(forStep idx: Int64) -> String? {
        if idx >= 0, let entry = modelByStep[UInt64(idx)], let model = entry.model { return model }
        return resolveExecutor(forStep: idx)?.model
    }

    private func resolveExecutor(forStep idx: Int64) -> (model: String?, effort: String?)? {
        var best: (last: Int64, idx: Int64, model: String?, effort: String?)?
        for (execIdx, exec) in executors where exec.lastStepIdx >= idx {
            guard exec.model != nil || exec.effort != nil else { continue }
            if let current = best, (current.last, current.idx) <= (exec.lastStepIdx, execIdx) { continue }
            best = (exec.lastStepIdx, execIdx, exec.model, exec.effort)
        }
        return best.map { ($0.model, $0.effort) }
    }

    private func resolveStepPair(forStep idx: Int64) -> (genIdx: Int64, model: String?, effort: String?)? {
        let genEntry = idx >= 0 ? modelByStep[UInt64(idx)] : nil
        let exec = resolveExecutor(forStep: idx)
        let model = genEntry?.model ?? exec?.model
        let effort: String?
        if let genEntry {
            if let ge = genEntry.effort {
                effort = ge
            } else if exec?.model == nil || genEntry.model == nil || exec?.model == genEntry.model {
                effort = exec?.effort
            } else {
                effort = nil
            }
        } else {
            effort = exec?.effort
        }
        guard model != nil || effort != nil else { return nil }
        return (genEntry?.genIdx ?? -1, model, effort)
    }

    private func updateAgentModel() {
        let targetStepIdx: Int64? = latestStep?.idx ?? (latestCompletedStepIdx >= 0 ? latestCompletedStepIdx : nil)
        let stepPair = targetStepIdx.flatMap { resolveStepPair(forStep: $0) }
        let latestExec = executors.max(by: { $0.key < $1.key })?.value

        if let gen = latestGenInfo,
           stepPair == nil || gen.genIdx > (stepPair?.genIdx ?? -1) {
            let fallbackExec = targetStepIdx.flatMap { resolveExecutor(forStep: $0) } ?? latestExec.map { ($0.model, $0.effort) }
            let model = gen.model ?? fallbackExec?.0
            let effort: String?
            if let ge = gen.effort {
                effort = ge
            } else if fallbackExec?.0 == nil || gen.model == nil || fallbackExec?.0 == gen.model {
                effort = fallbackExec?.1
            } else {
                effort = nil
            }
            if let model { state.model = model }
            state.effort = effort
            return
        }

        if let pair = stepPair {
            if let model = pair.model { state.model = model }
            state.effort = pair.effort
            return
        }

        if let exec = latestExec {
            if let model = exec.model { state.model = model }
            state.effort = exec.effort
        }
    }

    private func updatePhase() -> Bool {
        let oldPhase = state.phase
        let oldStart = state.inFlightStartMs
        let at = state.lastLineMs ?? 0
        guard let latest = latestStep else {
            state.setPhase(.idle, at: at)
            return oldPhase != state.phase
        }
        if executors.values.contains(where: { $0.terminationReason != 0 && $0.lastStepIdx >= latest.idx }) {
            state.setPhase(.idle, at: at)
            return oldPhase != state.phase || oldStart != state.inFlightStartMs
        }
        let open = Self.openStatuses.contains(latest.status)
        switch latest.stepType {
        case Self.stepPlannerResponse:
            if open {
                state.setPhase(.generating, at: at, inFlightStartMs: latest.createdMs)
            } else {
                state.setPhase(.idle, at: at)
            }
        case Self.stepUserInput:
            if Self.failedStatuses.contains(latest.status) {
                state.setPhase(.idle, at: at)
            } else {
                state.setPhase(.generating, at: at, inFlightStartMs: latest.createdMs)
            }
        default:
            if open {
                state.setPhase(.tools, at: at)
            } else if latest.status == Self.statusDone {
                state.setPhase(.generating, at: at, inFlightStartMs: latest.completedMs ?? latest.createdMs)
            } else {
                state.setPhase(.idle, at: at)
            }
        }
        return oldPhase != state.phase || oldStart != state.inFlightStartMs
    }

    // MARK: - Protobuf Decoding & Large Blob Skimming

    struct StepUsage {
        var outputTokens: Int
        var key: String?
    }

    struct StepMetadata {
        var createdMs: Int64?
        var viewableMs: Int64?
        var finishedGeneratingMs: Int64?
        var completedMs: Int64?
        var lastCompletedChunkMs: Int64?
        var startedMs: Int64?
        var usage: StepUsage?

        var timestamps: [Int64] {
            [createdMs, viewableMs, finishedGeneratingMs, completedMs, lastCompletedChunkMs, startedMs].compactMap { $0 }
        }
    }

    static func decodeStepMetadata(_ data: Data) -> StepMetadata? {
        data.withUnsafeBytes { raw in
            guard let msg = try? ProtobufMessage(raw) else { return nil }
            var meta = StepMetadata()
            meta.createdMs = try? msg.timestampMs(1)
            meta.viewableMs = try? msg.timestampMs(6)
            meta.finishedGeneratingMs = try? msg.timestampMs(7)
            meta.completedMs = try? msg.timestampMs(8)
            meta.lastCompletedChunkMs = try? msg.timestampMs(22)
            meta.startedMs = try? msg.timestampMs(32)
            if let usageMsg = try? msg.message(9) {
                let output = usageMsg.uint(3)
                let thinking = usageMsg.uint(9)
                let response = usageMsg.uint(10)
                guard output <= maxTokens, thinking <= maxTokens, response <= maxTokens else { return nil }
                let resolvedOut = output > 0 ? output : (thinking + response)
                let k1 = usageMsg.string(11)
                let k2 = usageMsg.string(7)
                let key = !k1.isEmpty ? k1 : (!k2.isEmpty ? k2 : nil)
                meta.usage = StepUsage(outputTokens: Int(resolvedOut), key: key)
            }
            return meta
        }
    }

    static func decodeGeneration(_ data: Data) -> (steps: [UInt64], model: String?, effort: String?, rootCascadeId: String?)? {
        data.withUnsafeBytes { raw in
            guard let msg = try? ProtobufMessage(raw),
                  let steps = try? msg.repeatedUInt(2) else { return nil }
            var model: String?
            var effort: String?
            var rootCascadeId: String?
            if let chat = try? msg.message(1) {
                let r = chat.string(19)
                let l = chat.string(21)
                let split = EffortParser.splitModelAndEffort(
                    model: r.isEmpty ? nil : r,
                    displayLabel: l.isEmpty ? nil : l
                )
                model = split.model
                effort = split.effort
                for field in chat.fields where field.number == 20 && field.wire == .lengthDelimited {
                    if let kv = try? ProtobufMessage(field.payload), kv.string(1) == "root_cascade_id" {
                        let val = kv.string(2)
                        if !val.isEmpty { rootCascadeId = val }
                    }
                }
            }
            return (steps, model, effort, rootCascadeId)
        }
    }

    /// Walks an oversized `gen_metadata.data` blob via `sqlite3_blob_read`, reading only field headers,
    /// `step_indices` (field 2), and `chat_model.{response_model,model_display_name}` (field 1 -> 19/21).
    private static func skimGenerationBlob(db: OpaquePointer, rowid: Int64, length: Int) -> (steps: [UInt64], model: String?, effort: String?, rootCascadeId: String?)? {
        var blob: OpaquePointer?
        guard sqlite3_blob_open(db, "main", "gen_metadata", "data", rowid, 0, &blob) == SQLITE_OK,
              let handle = blob else { return nil }
        defer { sqlite3_blob_close(handle) }

        let actualLength = Int(sqlite3_blob_bytes(handle))
        guard actualLength == length, actualLength > 0, actualLength <= maxSkimBytes else { return nil }

        var reads = 0
        func take(_ offset: Int, _ size: Int) -> [UInt8]? {
            guard size >= 0, offset >= 0, offset + size <= actualLength else { return nil }
            if size == 0 { return [] }
            reads += 1
            guard reads <= maxSkimReads else { return nil }
            var buf = [UInt8](repeating: 0, count: size)
            let rc = buf.withUnsafeMutableBytes { raw in
                sqlite3_blob_read(handle, raw.baseAddress, Int32(size), Int32(offset))
            }
            return rc == SQLITE_OK ? buf : nil
        }

        func readVarint(_ bytes: [UInt8], _ i: inout Int) -> UInt64? {
            var value: UInt64 = 0
            for shift in stride(from: UInt64(0), through: 63, by: 7) {
                guard i < bytes.count else { return nil }
                let b = bytes[i]
                i += 1
                value |= UInt64(b & 0x7F) << shift
                if b & 0x80 == 0 { return value }
            }
            return nil
        }

        func readField(at pos: Int, end: Int) -> (num: UInt64, wire: UInt8, varint: UInt64, start: Int, end: Int)? {
            guard let head = take(pos, min(20, end - pos)) else { return nil }
            var i = 0
            guard let key = readVarint(head, &i), (key >> 3) != 0 else { return nil }
            let num = key >> 3
            let wire = UInt8(key & 7)
            switch wire {
            case 0:
                guard let v = readVarint(head, &i) else { return nil }
                return (num, wire, v, pos + i, pos + i)
            case 1, 5:
                let sz = wire == 1 ? 8 : 4
                guard sz <= end - pos - i else { return nil }
                return (num, wire, 0, pos + i, pos + i + sz)
            case 2:
                guard let sz = readVarint(head, &i), sz <= UInt64(end - pos - i) else { return nil }
                return (num, wire, 0, pos + i, pos + i + Int(sz))
            default:
                return nil
            }
        }

        var steps: [UInt64] = []
        var responseModel = ""
        var label = ""
        var rootCascadeId: String?
        var kvReads = 0
        var pos = 0
        while pos < actualLength {
            guard let field = readField(at: pos, end: actualLength) else { break }
            pos = field.end
            if field.num == 2 && field.wire == 0 {
                steps.append(field.varint)
            } else if field.num == 2 && field.wire == 2 {
                let sz = field.end - field.start
                guard sz <= maxSkimSteps, let packed = take(field.start, sz) else { break }
                var i = 0
                while i < packed.count {
                    guard let v = readVarint(packed, &i) else { break }
                    steps.append(v)
                }
            } else if field.num == 1 && field.wire == 2 {
                responseModel = ""
                label = ""
                var sub = field.start
                while sub < field.end {
                    guard let inner = readField(at: sub, end: field.end) else { break }
                    sub = inner.end
                    guard inner.wire == 2 else { continue }
                    let sz = inner.end - inner.start
                    if inner.num == 19 || inner.num == 21 {
                        if sz > 0 && sz <= maxSkimName, let bytes = take(inner.start, sz) {
                            let text = String(decoding: bytes, as: UTF8.self)
                            if inner.num == 19 { responseModel = text } else { label = text }
                        }
                    } else if inner.num == 20,
                              rootCascadeId == nil,
                              kvReads < maxSkimKVReads,
                              sz > 0 && sz <= 256,
                              let bytes = take(inner.start, sz) {
                        kvReads += 1
                        let data = Data(bytes)
                        data.withUnsafeBytes { raw in
                            if let kv = try? ProtobufMessage(raw), kv.string(1) == "root_cascade_id" {
                                let val = kv.string(2)
                                if !val.isEmpty { rootCascadeId = val }
                            }
                        }
                    }
                }
            }
        }
        let split = EffortParser.splitModelAndEffort(
            model: responseModel.isEmpty ? nil : responseModel,
            displayLabel: label.isEmpty ? nil : label
        )
        guard !steps.isEmpty || split.model != nil || split.effort != nil || rootCascadeId != nil else {
            return nil
        }
        return (steps, split.model, split.effort, rootCascadeId)
    }

    static func decodeExecutor(_ data: Data) -> (terminationReason: Int64, lastStepIdx: Int64, model: String?, effort: String?)? {
        data.withUnsafeBytes { raw in
            guard let msg = try? ProtobufMessage(raw) else { return nil }
            let planner = try? msg.message(10)?.message(1)
            let rawModel = planner?.string(28) ?? ""
            let split = EffortParser.splitModelAndEffort(
                model: rawModel.isEmpty ? nil : rawModel,
                displayLabel: nil
            )
            return (msg.int(1), msg.int(3), split.model, split.effort)
        }
    }

    static func decodeTrajectoryMetadata(_ data: Data) -> (createdMs: Int64?, parentCascadeId: String?, rootCascadeId: String?) {
        data.withUnsafeBytes { raw in
            guard let msg = try? ProtobufMessage(raw) else { return (nil, nil, nil) }
            let created = try? msg.timestampMs(2)
            let parent = msg.string(5)
            let root = msg.string(6)
            return (created, parent.isEmpty ? nil : parent, root.isEmpty ? nil : root)
        }
    }

    // MARK: - Read-only SQLite3 helpers

    private struct StepRow {
        var idx: Int64
        var stepType: Int64
        var status: Int64
        var metadata: Data?
    }

    private struct GenRow {
        var idx: Int64
        var rowid: Int64
        var data: Data?
        var blobLength: Int
    }

    private static func querySingleBlob(_ db: OpaquePointer, sql: String) -> Data? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readBlob(stmt, col: 0)
    }

    private static func queryGenerationRows(_ db: OpaquePointer, after cursor: Int64) -> [GenRow] {
        let sql = """
        SELECT idx, rowid,
               CASE WHEN typeof(size) = 'integer' AND size <= \(maxBlobBytes) AND length(data) <= \(maxBlobBytes) THEN data END,
               CASE WHEN typeof(data) = 'blob' THEN length(data) ELSE 0 END
        FROM gen_metadata WHERE idx > ?1 ORDER BY idx, rowid
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, cursor)
        var rows: [GenRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(GenRow(
                idx: sqlite3_column_int64(stmt, 0),
                rowid: sqlite3_column_int64(stmt, 1),
                data: readBlob(stmt, col: 2),
                blobLength: Int(sqlite3_column_int64(stmt, 3))
            ))
        }
        return rows
    }

    private static func queryIndexedBlobs(_ db: OpaquePointer, sql: String, after cursor: Int64) -> [(Int64, Data?)] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, cursor)
        var results: [(Int64, Data?)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            results.append((sqlite3_column_int64(stmt, 0), readBlob(stmt, col: 1)))
        }
        return results
    }

    private static func querySteps(_ db: OpaquePointer, after cursor: Int64, openSteps: Set<Int64>) -> [StepRow] {
        var sql = "SELECT idx, step_type, status, CASE WHEN length(metadata) <= \(maxBlobBytes) THEN metadata END FROM steps WHERE idx > ?1"
        if !openSteps.isEmpty {
            let list = openSteps.sorted().map(String.init).joined(separator: ",")
            sql += " OR idx IN (\(list))"
        }
        sql += " ORDER BY idx, rowid"

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, cursor)

        var rows: [StepRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(StepRow(
                idx: sqlite3_column_int64(stmt, 0),
                stepType: sqlite3_column_int64(stmt, 1),
                status: sqlite3_column_int64(stmt, 2),
                metadata: readBlob(stmt, col: 3)
            ))
        }
        return rows
    }

    private static func readBlob(_ stmt: OpaquePointer, col: Int32) -> Data? {
        guard sqlite3_column_type(stmt, col) == SQLITE_BLOB else { return nil }
        guard let ptr = sqlite3_column_blob(stmt, col) else { return Data() }
        let len = Int(sqlite3_column_bytes(stmt, col))
        return len > 0 ? Data(bytes: ptr, count: len) : Data()
    }
}
