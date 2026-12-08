import Foundation
import MikoSpeedCore
import os
import SQLite3
import Testing
@testable import MikoPet

@Suite("Miko speed monitoring", .serialized)
struct SpeedMonitorTests {
    // MARK: - Protobuf helpers

    private func encodeVarint(_ value: UInt64) -> Data {
        var v = value
        var out = Data()
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    private func pbVarint(field: UInt64, value: UInt64) -> Data {
        encodeVarint((field << 3) | 0) + encodeVarint(value)
    }

    private func pbBytes(field: UInt64, data: Data) -> Data {
        encodeVarint((field << 3) | 2) + encodeVarint(UInt64(data.count)) + data
    }

    private func pbString(field: UInt64, value: String) -> Data {
        pbBytes(field: field, data: Data(value.utf8))
    }

    private func pbTimestamp(seconds: UInt64) -> Data {
        pbVarint(field: 1, value: seconds)
    }

    private func insertBlob(db: OpaquePointer, sql: String, blob: Data) {
        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, "sqlite3_prepare_v2 failed")
        defer { sqlite3_finalize(stmt) }
        blob.withUnsafeBytes { raw in
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            #expect(sqlite3_bind_blob(stmt, 1, raw.baseAddress, Int32(raw.count), transient) == SQLITE_OK, "bind_blob failed")
        }
        #expect(sqlite3_step(stmt) == SQLITE_DONE, "sqlite3_step failed")
    }

    // MARK: - Unit & Regression Checks

    @Test("TimestampParser + leap-year calendar validation") func timestamps() throws {
        #expect(TimestampParser.parseMs("1970-01-01T00:00:00Z") == 0, "epoch")
        #expect(TimestampParser.parseMs("2026-12-07T07:29:33.275Z") == 1_796_628_573_275, "utc millis")
        #expect(TimestampParser.parseMs("2026-12-07T15:29:33.275+08:00") == 1_796_628_573_275, "offset +08:00")
        #expect(TimestampParser.parseMs("2026-12-07T07:29:33.123456789Z") == 1_796_628_573_123, "nanos truncation")
        #expect(TimestampParser.parseMs("2024-02-29T00:00:00Z") != nil, "leap day 2024 valid")
        #expect(TimestampParser.parseMs("2025-02-29T00:00:00Z") == nil, "non-leap 2025-02-29 invalid")
        #expect(TimestampParser.parseMs("2026-04-31T00:00:00Z") == nil, "April 31 invalid")
        #expect(TimestampParser.parseMs("not-a-timestamp") == nil, "invalid string")
        #expect(TimestampParser.parseMs("2026-13-07T07:29:33Z") == nil, "invalid month")
    }

    @Test("CodexParser modern + legacy + payload.model priority") func codexUsage() throws {
        var deduper = SpeedResponseDeduper()
        var parser = CodexParser(agentId: "codex-1")
        var emitted: [SpeedResponseRecord] = []

        let lines = [
            #"{"timestamp":"2026-12-07T07:00:00.000Z","type":"session_meta","payload":{"id":"t1"}}"#,
            #"{"timestamp":"2026-12-07T07:00:01.000Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}"#,
            #"{"timestamp":"2026-12-07T07:00:02.000Z","type":"event_msg","payload":{"type":"user_message"}}"#,
            #"{"timestamp":"2026-12-07T07:00:06.000Z","type":"token_usage_record","payload":{"response_id":"resp-1","model":"gpt-6.2-astra","usage":{"output_tokens":400}}}"#,
            #"{"timestamp":"2026-12-07T07:00:06.100Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":400,"total_tokens":1000}}}}"#,
            #"{"timestamp":"2026-12-07T07:00:07.000Z","type":"event_msg","payload":{"type":"task_complete"}}"#,
        ]
        for line in lines {
            parser.consumeLine(Data(line.utf8), deduper: &deduper) { emitted.append($0) }
        }
        #expect(emitted.count == 1, "expected 1 modern record, got \(emitted.count)")
        #expect(emitted.first?.model == "gpt-6.2-astra", "payload.model takes priority")
        #expect(emitted.first?.outputTokens == 400, "outputTokens")
        #expect((emitted.first?.endMs ?? 0) - (emitted.first?.startMs ?? 0) == 4_000, "duration 4s")
        #expect(parser.state.phase == .idle, "idle after task_complete")

        var legacy = CodexParser(agentId: "codex-legacy")
        var legacyOut: [SpeedResponseRecord] = []
        let legacyLines = [
            #"{"timestamp":"2026-12-07T07:00:00.000Z","type":"event_msg","payload":{"type":"task_started"}}"#,
            #"{"timestamp":"2026-12-07T07:00:02.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":150,"total_tokens":500},"last_token_usage":{"output_tokens":150,"total_tokens":500}}}}"#,
            #"{"timestamp":"2026-12-07T07:00:05.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"output_tokens":450,"total_tokens":1200},"last_token_usage":{"output_tokens":300,"total_tokens":700}}}}"#,
        ]
        for line in legacyLines {
            legacy.consumeLine(Data(line.utf8), deduper: &deduper) { legacyOut.append($0) }
        }
        #expect(legacyOut.map(\.outputTokens) == [150, 300], "legacy deltas")
    }

    @Test("ClaudeParser streaming merge + replay/fork phase safety + disconnect clear") func claudeReplay() throws {
        var deduper = SpeedResponseDeduper()
        var engine = SpeedEngine(holdMs: 15_000)
        var parser = ClaudeParser(agentId: "rc-a", host: "claude-vm")

        let userLine = #"{"timestamp":"2026-12-07T08:00:00.000Z","type":"user","message":{"content":"hi"}}"#
        let partialLine = #"{"timestamp":"2026-12-07T08:00:01.000Z","type":"assistant","message":{"id":"msg-1","model":"claude-opus-5-5","usage":{"output_tokens":4}}}"#
        let finalLine = #"{"timestamp":"2026-12-07T08:00:05.000Z","type":"assistant","message":{"id":"msg-1","model":"claude-opus-5-5","stop_reason":"end_turn","usage":{"output_tokens":300}}}"#

        for line in [userLine, partialLine, finalLine] {
            parser.consumeLine(Data(line.utf8), deduper: &deduper) { engine.upsertResponse($0) }
        }
        engine.setAgent(parser.state)

        let endMs = TimestampParser.parseMs("2026-12-07T08:00:05.000Z")!
        let checkAt = endMs + 4_000
        let snap1 = engine.snapshot(nowMs: checkAt)
        #expect(snap1.generatingCount == 0, "initial read idle")
        #expect(snap1.holdRemainingMs == 11_000, "initial hold 11000ms")

        // Reconnect replay of user + final on same parser must NOT stick in `.generating`
        parser.resetSessionState()
        for line in [userLine, finalLine] {
            parser.consumeLine(Data(line.utf8), deduper: &deduper) { engine.upsertResponse($0) }
        }
        engine.setAgent(parser.state)
        let snapReplay = engine.snapshot(nowMs: checkAt)
        #expect(parser.state.phase == .idle, "replay settled to idle")
        #expect(snapReplay.generatingCount == 0, "replay generatingCount == 0")
        #expect(abs(snapReplay.liveOutputRate) < 0.01, "replay liveOutputRate == 0")
        #expect(snapReplay.holdRemainingMs == 11_000, "replay preserves hold 11000ms")

        // Forked file copying user + final with same message id must stay deduplicated AND settle to idle
        var fork = ClaudeParser(agentId: "rc-b", host: "claude-vm")
        var forkEmitted = 0
        for line in [userLine, finalLine] {
            fork.consumeLine(Data(line.utf8), deduper: &deduper) {
                forkEmitted += 1
                engine.upsertResponse($0)
            }
        }
        engine.setAgent(fork.state)
        let snapFork = engine.snapshot(nowMs: checkAt)
        #expect(forkEmitted == 0, "forked usage deduplicated")
        #expect(fork.state.phase == .idle, "forked parser settled to idle")
        #expect(snapFork.generatingCount == 0, "fork generatingCount == 0")
        #expect(snapFork.holdRemainingMs == 11_000, "fork preserves hold 11000ms")

        // Stale replay of an earlier turn's end_turn arriving AFTER a newer turn started must NOT cancel the new turn!
        let turn2User = #"{"timestamp":"2026-12-07T08:00:10.000Z","type":"user","message":{"content":"turn 2"}}"#
        parser.consumeLine(Data(turn2User.utf8), deduper: &deduper) { engine.upsertResponse($0) }
        engine.setAgent(parser.state)
        let turn2CheckAt = TimestampParser.parseMs("2026-12-07T08:00:12.000Z")!
        #expect(engine.snapshot(nowMs: turn2CheckAt).generatingCount == 1, "turn 2 generating before stale replay")

        // Replay Turn 1's final (timestamp 08:00:05 < turn 2 start 08:00:10) on same parser
        parser.consumeLine(Data(finalLine.utf8), deduper: &deduper) { engine.upsertResponse($0) }
        engine.setAgent(parser.state)
        let snapAfterStaleSame = engine.snapshot(nowMs: turn2CheckAt)
        #expect(parser.state.phase == .generating, "stale same-owner replay does not cancel turn 2")
        #expect(snapAfterStaleSame.generatingCount == 1, "turn 2 stays generating after stale replay")
        #expect(snapAfterStaleSame.liveOutputRate > 0, "turn 2 keeps in-flight rate")

        // Also test stale other-owner copied final (timestamp 08:00:05 < turn 2 start 08:00:10)
        var fork2 = ClaudeParser(agentId: "rc-c", host: "claude-vm")
        fork2.consumeLine(Data(turn2User.utf8), deduper: &deduper) { _ in }
        fork2.consumeLine(Data(finalLine.utf8), deduper: &deduper) { _ in }
        #expect(fork2.state.phase == .generating, "stale other-owner replay does not cancel active turn")

        // Disconnect clears in-flight estimation for host
        engine.clearInFlight(host: "claude-vm")
        let snapAfterDisconnect = engine.snapshot(nowMs: turn2CheckAt)
        #expect(snapAfterDisconnect.generatingCount == 0, "in-flight cleared on disconnect")
        #expect(abs(snapAfterDisconnect.liveOutputRate) < 0.01, "no phantom rate after disconnect")
    }

    @Test("AntigravityTracker read-only WAL/SHM guard + >1MiB gen_metadata skimming") func antigravityReadOnly() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Part A: Oversized (>1 MiB) gen_metadata blob skimming wins over executor fallback
        let dbPath = tmpDir.appendingPathComponent("conv-big.db").path
        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK, "sqlite3_open")

        let ddl = """
        CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, metadata BLOB);
        CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);
        CREATE TABLE executor_metadata (idx INTEGER PRIMARY KEY, data BLOB);
        CREATE TABLE trajectory_metadata_blob (id TEXT PRIMARY KEY, data BLOB);
        """
        #expect(sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK, "ddl")

        let startTs = pbTimestamp(seconds: 1_700_000_000)
        let endTs = pbTimestamp(seconds: 1_700_000_005)
        let usage = pbVarint(field: 3, value: 500) + pbString(field: 11, value: "ag-resp-big")
        let stepMeta = pbBytes(field: 1, data: startTs) + pbBytes(field: 7, data: endTs) + pbBytes(field: 9, data: usage)

        // Build > 1.2 MiB gen_metadata blob: field 99 = huge payload, field 1 -> 19 = "gemini-4-neon", field 2 = step 2
        let hugePrompt = pbBytes(field: 99, data: Data(repeating: 0x41, count: 1_200_000))
        let chatModel = pbString(field: 19, value: "gemini-4-neon")
        let bigGenBlob = hugePrompt + pbBytes(field: 1, data: chatModel) + pbVarint(field: 2, value: 2)

        // Fallback executor model that should NOT be used when gen_metadata skim succeeds
        let execPlanner = pbString(field: 28, value: "gemini-4-neon-xhigh")
        let execBlob = pbVarint(field: 3, value: 2) + pbBytes(field: 10, data: pbBytes(field: 1, data: execPlanner))

        insertBlob(db: db!, sql: "INSERT INTO steps (idx, step_type, status, metadata) VALUES (2, 15, 3, ?)", blob: stepMeta)
        insertBlob(db: db!, sql: "INSERT INTO gen_metadata (idx, data, size) VALUES (0, ?, \(bigGenBlob.count))", blob: bigGenBlob)
        insertBlob(db: db!, sql: "INSERT INTO executor_metadata (idx, data) VALUES (0, ?)", blob: execBlob)
        sqlite3_close(db)

        let tracker = AntigravityTracker(agentId: "ag-dbPath", path: dbPath)
        var deduper = SpeedResponseDeduper()
        var emitted: [SpeedResponseRecord] = []
        let changed = tracker.poll(deduper: &deduper) { emitted.append($0) }
        #expect(changed, "poll detected rows")
        #expect(emitted.count == 1, "1 planner response")
        #expect(emitted.first?.model == "gemini-4-neon", "oversized gen_metadata skim recovered gemini-4-neon (got \(emitted.first?.model ?? "nil"))")
        #expect(emitted.first?.outputTokens == 500, "output tokens")

        // Part B: Active WAL with missing `-shm` in writable directory must NOT create `-shm`
        let walDir = tmpDir.appendingPathComponent("wal-test")
        try FileManager.default.createDirectory(at: walDir, withIntermediateDirectories: true)
        let walDbPath = walDir.appendingPathComponent("active.db").path
        var wdb: OpaquePointer?
        #expect(sqlite3_open(walDbPath, &wdb) == SQLITE_OK, "open wal db")
        #expect(sqlite3_exec(wdb, "PRAGMA journal_mode=WAL; " + ddl, nil, nil, nil) == SQLITE_OK, "enable wal")
        insertBlob(db: wdb!, sql: "INSERT INTO steps (idx, step_type, status, metadata) VALUES (2, 15, 3, ?)", blob: stepMeta)

        // Copy .db + .db-wal WITHOUT .db-shm into a separate writable directory
        let noShmDir = tmpDir.appendingPathComponent("no-shm")
        try FileManager.default.createDirectory(at: noShmDir, withIntermediateDirectories: true)
        let noShmDb = noShmDir.appendingPathComponent("active.db").path
        try FileManager.default.copyItem(atPath: walDbPath, toPath: noShmDb)
        try FileManager.default.copyItem(atPath: walDbPath + "-wal", toPath: noShmDb + "-wal")

        let noShmTracker = AntigravityTracker(agentId: "ag-noShmDb", path: noShmDb)
        var noShmEmitted: [SpeedResponseRecord] = []
        let noShmChanged = noShmTracker.poll(deduper: &deduper) { noShmEmitted.append($0) }
        #expect(!noShmChanged && noShmEmitted.isEmpty, "waits when -wal exists without -shm")
        #expect(!FileManager.default.fileExists(atPath: noShmDb + "-shm"), "never creates -shm in writable directory")

        // Active WAL with an existing SHM is readable through the non-default VFS.
        let walFiles = [walDbPath, walDbPath + "-wal", walDbPath + "-shm"].map { URL(fileURLWithPath: $0) }
        let before = try walFiles.map { try Data(contentsOf: $0) }
        let activeTracker = AntigravityTracker(agentId: "ag-walDbPath", path: walDbPath)
        var activeDeduper = SpeedResponseDeduper()
        var activeEmitted: [SpeedResponseRecord] = []
        let activeChanged = activeTracker.poll(deduper: &activeDeduper) { activeEmitted.append($0) }
        #expect(activeChanged && activeEmitted.count == 1, "active WAL reads through mikopet-speed-ro")
        #expect(try walFiles.map { try Data(contentsOf: $0) } == before)

        // Even direct sqlite3_open_v2 with mode=ro&readonly_shm=1 on WAL-without-SHM must NEVER create -shm
        var directRoDb: OpaquePointer?
        let escapedNoShm = noShmDb.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? noShmDb
        let rcDirect = sqlite3_open_v2(
            "file:\(escapedNoShm)?mode=ro&readonly_shm=1", &directRoDb, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, "mikopet-speed-ro"
        )
        if rcDirect == SQLITE_OK, let h = directRoDb {
            var stmt: OpaquePointer?
            _ = sqlite3_prepare_v2(h, "SELECT count(*) FROM steps", -1, &stmt, nil)
            if let stmt { sqlite3_finalize(stmt) }
            sqlite3_close(h)
        } else if let h = directRoDb {
            sqlite3_close(h)
        }
        #expect(!FileManager.default.fileExists(atPath: noShmDb + "-shm"), "readonly_shm=1 never creates -shm even without pre-check")
        sqlite3_close(wdb)
    }

    @Test("SpeedJSONLTailer >12MiB preamble preserves session_meta, >8MiB distant & chunk-spanning turn_context, and ordinal filter") func codexDistantPreamble() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }

        var content = Data()
        content.append(Data(#"{"timestamp":"2026-12-07T07:00:00.000Z","ordinal":0,"type":"session_meta","payload":{"id":"sub-1","subagent_history_start_ordinal":10}}"#.utf8))
        content.append(UInt8(ascii: "\n"))
        // Place turn_context early and make it span a 256 KiB boundary by adding ~262000 bytes before it
        let prePad = Data((#"{"timestamp":"2026-12-07T07:00:00.500Z","ordinal":10,"type":"other","p":""# + String(repeating: "a", count: 4000) + "\"}\n").utf8)
        for _ in 0..<65 { content.append(prePad) }
        // Chunk-boundary-spanning turn_context with extra padding so it crosses 256 KiB cleanly
        let bigTurnCtx = #"{"timestamp":"2026-12-07T07:00:01.000Z","ordinal":10,"type":"turn_context","payload":{"model":"gpt-6.2-sol","extra":""# + String(repeating: "m", count: 8000) + "\"}}"
        content.append(Data(bigTurnCtx.utf8))
        content.append(UInt8(ascii: "\n"))
        // Decoy mentioning "turn_context" inside tool output must be skipped
        content.append(Data(#"{"timestamp":"2026-12-07T07:00:01.500Z","ordinal":11,"type":"response_item","payload":{"type":"custom_tool_call_output","output":"saw \"turn_context\" in grep"}}"#.utf8))
        content.append(UInt8(ascii: "\n"))

        // Pad > 13 MiB after turn_context so distance from tailStart is > 9 MiB (past the old 8 MiB limit!)
        let padLine = Data((#"{"timestamp":"2026-12-07T07:00:02.000Z","ordinal":12,"type":"other","pad":""# + String(repeating: "x", count: 4000) + "\"}\n").utf8)
        for _ in 0..<3300 { content.append(padLine) }

        // Copied history line in tail (ordinal 5 < 10) must be filtered out
        content.append(Data(#"{"timestamp":"2026-12-07T07:00:05.000Z","ordinal":5,"type":"token_usage_record","payload":{"response_id":"copied-1","usage":{"output_tokens":999}}}"#.utf8))
        content.append(UInt8(ascii: "\n"))
        // Genuine subagent turn in tail without explicit payload.model uses distant turn_context model
        content.append(Data(#"{"timestamp":"2026-12-07T07:00:10.000Z","ordinal":20,"type":"event_msg","payload":{"type":"user_message"}}"#.utf8))
        content.append(UInt8(ascii: "\n"))
        content.append(Data(#"{"timestamp":"2026-12-07T07:00:12.000Z","ordinal":21,"type":"token_usage_record","payload":{"response_id":"real-1","usage":{"output_tokens":200}}}"#.utf8))
        content.append(UInt8(ascii: "\n"))

        try content.write(to: tmp)
        var tailer = SpeedJSONLTailer(path: tmp.path)
        let lines = tailer.readNewLines()

        var deduper = SpeedResponseDeduper()
        var parser = CodexParser(agentId: tmp.path)
        var emitted: [SpeedResponseRecord] = []
        for line in lines {
            parser.consumeLine(line, deduper: &deduper) { emitted.append($0) }
        }
        #expect(emitted.count == 1, "copied ordinal < 10 filtered out, got \(emitted.count)")
        #expect(emitted.first?.key == "real-1", "real response kept")
        #expect(emitted.first?.model == "gpt-6.2-sol", "turn_context model preserved across >13MiB / >9MiB gap & chunk boundary (got \(emitted.first?.model ?? "nil"))")
    }

    @Test("SpeedJSONLTailer edge cases: chunk-crossing decoy (no underflow) + turn_context straddling tailStart") func codexPreambleBoundaries() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Case A: Non-turn_context decoy containing `"turn_context"` crosses a 256 KiB chunk boundary in backward scan.
        // Must not underflow `cursor - start`, and must keep scanning backward to find the earlier real turn_context.
        let fileA = tmpDir.appendingPathComponent("decoy-cross.jsonl")
        var dataA = Data()
        dataA.append(Data(#"{"timestamp":"2026-12-07T07:00:00.000Z","type":"session_meta","payload":{"id":"a"}}"#.utf8))
        dataA.append(UInt8(ascii: "\n"))
        dataA.append(Data(#"{"timestamp":"2026-12-07T07:00:01.000Z","type":"turn_context","payload":{"model":"gpt-6.2-real"}}"#.utf8))
        dataA.append(UInt8(ascii: "\n"))
        // Pad ~100 KiB before the chunk-crossing decoy, then put a 300 KiB decoy whose `"turn_context"` sits near its end
        let filler = Data((#"{"timestamp":"2026-12-07T07:00:02.000Z","type":"other","p":""# + String(repeating: "z", count: 4000) + "\"}\n").utf8)
        for _ in 0..<25 { dataA.append(filler) }
        let decoyLine = #"{"timestamp":"2026-12-07T07:00:03.000Z","type":"response_item","payload":{"type":"custom_tool_call_output","pad":""#
            + String(repeating: "d", count: 280_000)
            + #"","note":"turn_context"}}"# + "\n"
        dataA.append(Data(decoyLine.utf8))
        // Add slightly over 4 MiB after the decoy so `beforeOffset` sits right past the decoy,
        // causing the first 256 KiB backward chunk to start INSIDE `decoyLine` (lineStart < start)!
        for _ in 0..<1060 { dataA.append(filler) }
        dataA.append(Data(#"{"timestamp":"2026-12-07T07:00:10.000Z","type":"event_msg","payload":{"type":"user_message"}}"#.utf8))
        dataA.append(UInt8(ascii: "\n"))
        dataA.append(Data(#"{"timestamp":"2026-12-07T07:00:12.000Z","type":"token_usage_record","payload":{"response_id":"a-1","usage":{"output_tokens":120}}}"#.utf8))
        dataA.append(UInt8(ascii: "\n"))
        try dataA.write(to: fileA)

        var tailA = SpeedJSONLTailer(path: fileA.path)
        var deduperA = SpeedResponseDeduper()
        var parserA = CodexParser(agentId: fileA.path)
        var outA: [SpeedResponseRecord] = []
        for line in tailA.readNewLines() {
            parserA.consumeLine(line, deduper: &deduperA) { outA.append($0) }
        }
        #expect(outA.count == 1 && outA.first?.model == "gpt-6.2-real", "chunk-crossing decoy did not underflow and found gpt-6.2-real (got \(outA.first?.model ?? "nil"))")

        // Case B: Real `turn_context` straddles `tailStart` with `"type":"turn_context"` placed > 200 bytes AFTER `tailStart`
        let fileB = tmpDir.appendingPathComponent("straddle-ctx.jsonl")
        var dataB = Data()
        dataB.append(Data(#"{"timestamp":"2026-12-07T07:00:00.000Z","type":"session_meta","payload":{"id":"b"}}"#.utf8))
        dataB.append(UInt8(ascii: "\n"))
        // Put a real turn_context line whose front has 500 bytes of leading key padding before `"type":"turn_context"`
        let straddleCtx = #"{"timestamp":"2026-12-07T07:00:01.000Z","lead":""# + String(repeating: "L", count: 500)
            + #"","type":"turn_context","payload":{"model":"known-model"}}"# + "\n"
        let tailBody = #"{"timestamp":"2026-12-07T07:00:10.000Z","type":"event_msg","payload":{"type":"user_message"}}"# + "\n"
            + #"{"timestamp":"2026-12-07T07:00:12.000Z","type":"token_usage_record","payload":{"response_id":"b-1","usage":{"output_tokens":180}}}"# + "\n"
        // Make bytes AFTER `straddleCtx` equal to (4 MiB - 200 bytes) so `tailStart` lands inside `lead` ~200 bytes BEFORE `"type":"turn_context"`!
        let targetAfterStraddle = 4 * 1024 * 1024 - 200
        let padNeeded = targetAfterStraddle - tailBody.utf8.count
        let singlePad = #"{"timestamp":"2026-12-07T07:00:05.000Z","type":"other","p":""# + String(repeating: "p", count: 4000) + "\"}\n"
        let countPad = padNeeded / singlePad.utf8.count
        let remPad = padNeeded - countPad * singlePad.utf8.count
        // Pad header slightly so fileSize > 4 MiB cleanly
        dataB.append(Data(singlePad.utf8))
        dataB.append(Data(straddleCtx.utf8))
        for _ in 0..<countPad { dataB.append(Data(singlePad.utf8)) }
        if remPad > 80 {
            let extra = #"{"timestamp":"2026-12-07T07:00:06.000Z","type":"other","p":""# + String(repeating: "q", count: remPad - 64) + "\"}\n"
            dataB.append(Data(extra.utf8))
        }
        dataB.append(Data(tailBody.utf8))
        try dataB.write(to: fileB)

        var tailB = SpeedJSONLTailer(path: fileB.path)
        var deduperB = SpeedResponseDeduper()
        var parserB = CodexParser(agentId: fileB.path)
        var outB: [SpeedResponseRecord] = []
        for line in tailB.readNewLines() {
            parserB.consumeLine(line, deduper: &deduperB) { outB.append($0) }
        }
        #expect(outB.count == 1 && outB.first?.model == "known-model", "turn_context straddling tailStart recovered known-model (got \(outB.first?.model ?? "nil"))")
    }

    @Test("Config safety (no overwrite on malformed JSON) + holdSeconds clamping + SSH dest validation") func legacyConfiguration() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let broken = "{ invalid json !!"
        try Data(broken.utf8).write(to: tmp)
        #expect(throws: SpeedMonitorConfig.LegacyConfigImportError.invalidFormat) {
            try SpeedMonitorConfig.importLegacyTokSpeedJSON(from: tmp)
        }
        let diskAfter = try String(contentsOf: tmp, encoding: .utf8)
        #expect(diskAfter == broken, "never overwrites existing malformed config file")

        // Extreme holdSeconds values never crash
        let huge = SpeedMonitorConfig(holdSeconds: 1e20)
        #expect(huge.clampedHoldMs == 3_600_000, "1e20 clamped to 1h")
        #expect(SpeedMonitorConfig(holdSeconds: -10).clampedHoldMs == 0, "negative clamped to 0")
        #expect(SpeedMonitorConfig(holdSeconds: .nan).clampedHoldMs == 0, "NaN clamped to 0")
        #expect(SpeedMonitorConfig(holdSeconds: .infinity).clampedHoldMs == 0, "Inf clamped to 0")

        #expect(!SpeedRemoteHostConfig.isValidDestination("-oProxyCommand=id"), "rejects leading dash")
        #expect(!SpeedRemoteHostConfig.isValidDestination("user@host extra"), "rejects whitespace")
        #expect(SpeedRemoteHostConfig.isValidDestination("agentspeed@127.0.0.1"), "accepts valid user@host")
        #expect(SpeedMonitorConfig().remoteHosts.isEmpty, "default public config has no personal remote hosts")
    }

    @Test("SpeedMonitor reload removes stale remote host statuses cleanly") func remoteConfigurationReload() throws {
        let cfgWithRemote = SpeedMonitorConfig(
            enabledSources: [],
            holdSeconds: 15,
            remoteHosts: [SpeedRemoteHostConfig(name: "fake-vm", destination: "-invalid", port: 22, enabled: true)]
        )
        let monitor = SpeedMonitor { _ in }
        let context = SpeedMonitorContext(isEnabled: true, isScreenLocked: false, isSystemAsleep: false)
        monitor.update(context: context, config: cfgWithRemote)
        #expect(monitor.currentSnapshot().remoteStatuses["fake-vm"] == .disconnected(.invalidConfig))

        monitor.update(context: context, config: SpeedMonitorConfig(enabledSources: []))
        #expect(monitor.currentSnapshot().remoteStatuses.isEmpty)
        monitor.stopSync()
    }

    @Test("SpeedMonitor meaningfullyChanged catches per-agent lastTurn updates") func agentSnapshotChanges() throws {
        var engine = SpeedEngine()
        var agent = SpeedAgentState(id: "a1", source: .codex)
        agent.setPhase(.idle, at: 1_000)
        engine.setAgent(agent)
        let baseAgent = try #require(engine.snapshot(nowMs: 1_000).agents.first)
        var updatedAgent = baseAgent
        updatedAgent.lastTurnRate = 75
        updatedAgent.lastTurnTokens = 150
        let snap1 = SpeedSnapshot(
            timestampMs: 1_000, liveOutputRate: 0, isEstimated: false, generatingCount: 0,
            lastTurn: nil, holdRemainingMs: 0, agents: [baseAgent], remoteStatuses: [:]
        )
        let snap2 = SpeedSnapshot(
            timestampMs: 2_000, liveOutputRate: 0, isEstimated: false, generatingCount: 0,
            lastTurn: nil, holdRemainingMs: 0, agents: [updatedAgent], remoteStatuses: [:]
        )
        #expect(!SpeedMonitor.meaningfullyChanged(snap1, snap1), "identical snapshots unchanged")
        #expect(SpeedMonitor.meaningfullyChanged(snap1, snap2), "per-agent lastTurn change triggers update")
    }

    @Test("SpeedEngine live window + in-flight + 15s hold") func liveAndEstimatedSpeed() throws {
        var engine = SpeedEngine(holdMs: 15_000)
        let t0: Int64 = 1_700_000_000_000

        engine.upsertResponse(SpeedResponseRecord(
            key: "r1", source: .codex, agentId: "a1", model: "gpt-6.2",
            startMs: t0, endMs: t0 + 3_000, outputTokens: 300, isFinal: true
        ))
        var agent = SpeedAgentState(id: "a1", source: .codex)
        agent.model = "gpt-6.2"
        agent.setPhase(.idle, at: t0 + 3_000)
        engine.setAgent(agent)

        let snapJustFinished = engine.snapshot(nowMs: t0 + 3_000)
        #expect(snapJustFinished.generatingCount == 0, "idle count")
        #expect(abs(snapJustFinished.liveOutputRate - 100.0) < 0.01, "live 100 t/s")
        #expect(abs((snapJustFinished.lastTurn?.outputRate ?? 0) - 100.0) < 0.01, "lastTurn 100 t/s")
        #expect(snapJustFinished.holdRemainingMs == 15_000, "hold 15s")

        let snapHolding = engine.snapshot(nowMs: t0 + 13_000)
        #expect(abs(snapHolding.liveOutputRate) < 0.01, "window drained")
        #expect(snapHolding.holdRemainingMs == 5_000, "hold 5s remaining")
        #expect(abs((snapHolding.lastTurn?.outputRate ?? 0) - 100.0) < 0.01, "still holding 100 t/s")

        let snapExpired = engine.snapshot(nowMs: t0 + 19_000)
        #expect(snapExpired.holdRemainingMs == 0, "hold expired")

        agent.setPhase(.generating, at: t0 + 20_000, inFlightStartMs: t0 + 20_000)
        engine.setAgent(agent)
        let snapInFlight = engine.snapshot(nowMs: t0 + 23_000)
        #expect(snapInFlight.generatingCount == 1, "generating 1")
        #expect(snapInFlight.isEstimated, "estimated in-flight")
        #expect(abs(snapInFlight.liveOutputRate - 100.0) < 0.01, "estimated 100 t/s")
        #expect(snapInFlight.holdRemainingMs == 0, "no hold while generating")
        #expect(engine.snapshot(nowMs: t0 + 20_000 + SpeedEngine.staleMs + 1).generatingCount == 0)
    }

    @Test("SpeedJSONLTailer partial lines + truncation reset") func incrementalTail() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }

        try Data("{\"a\":1}\n{\"b\":".utf8).write(to: tmp)
        var tailer = SpeedJSONLTailer(path: tmp.path)
        #expect(tailer.readNewLines().map { String(decoding: $0, as: UTF8.self) } == ["{\"a\":1}"], "batch 1")

        let fh = try FileHandle(forWritingTo: tmp)
        fh.seekToEndOfFile()
        fh.write(Data("2}\n".utf8))
        try fh.close()
        #expect(tailer.readNewLines().map { String(decoding: $0, as: UTF8.self) } == ["{\"b\":2}"], "batch 2")

        try Data("{\"c\":3}\n".utf8).write(to: tmp)
        #expect(tailer.readNewLines().map { String(decoding: $0, as: UTF8.self) } == ["{\"c\":3}"], "batch 3 reset")
    }

    @Test("Effort parsing + parent-child lineage (Codex, Antigravity, Claude) + SpeedEngine tree ordering") func effortAndLineage() throws {
        let ag1 = EffortParser.splitModelAndEffort(model: "gemini-4-neon", displayLabel: "Gemini 4 Neon (XHigh)")
        #expect(ag1.model == "gemini-4-neon" && ag1.effort == "xhigh", "antigravity display label effort")
        let ag2 = EffortParser.splitModelAndEffort(model: "claude-opus-5-5-medium", displayLabel: "Claude Opus 5.5 (Medium)")
        #expect(ag2.model == "claude-opus-5-5" && ag2.effort == "medium", "dedupes slug suffix effort")
        let ag3 = EffortParser.splitModelAndEffort(model: "gpt-6.2-sol", displayLabel: nil)
        #expect(ag3.model == "gpt-6.2-sol" && ag3.effort == nil, "keeps non-effort suffix intact")

        var deduper = SpeedResponseDeduper()
        var codexParent = CodexParser(agentId: "codex-parent")
        codexParent.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:00.000Z","type":"session_meta","payload":{"id":"t-root"}}"#.utf8), deduper: &deduper) { _ in }
        codexParent.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:01.000Z","type":"turn_context","payload":{"model":"gpt-6.2-sol","effort":"xhigh"}}"#.utf8), deduper: &deduper) { _ in }
        #expect(codexParent.state.effort == "xhigh", "codex effort extracted")
        #expect(codexParent.state.sessionKey == "codex:local:t-root", "codex root sessionKey")
        #expect(codexParent.state.parentSessionKey == nil, "codex root has no parent")

        var codexChild = CodexParser(agentId: "codex-child")
        codexChild.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:02.000Z","type":"session_meta","payload":{"id":"t-child","parent_thread_id":"t-root","agent_path":"/root/browser","agent_nickname":"Hooke"}}"#.utf8), deduper: &deduper) { _ in }
        codexChild.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:03.000Z","type":"turn_context","payload":{"model":"gpt-6.2-astra","effort":"high"}}"#.utf8), deduper: &deduper) { _ in }
        codexChild.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:04.000Z","type":"event_msg","payload":{"type":"user_message"}}"#.utf8), deduper: &deduper) { _ in }
        #expect(codexChild.state.parentSessionKey == "codex:local:t-root", "codex child links parent")
        #expect(codexChild.state.subagentName == "Hooke", "codex child nickname")
        #expect(codexChild.state.effort == "high", "codex child effort")

        // Antigravity parent/child via trajectory_metadata_blob f5 + f21 effort
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let agChildPath = tmpDir.appendingPathComponent("ag-child-id.db").path
        var db: OpaquePointer?
        #expect(sqlite3_open(agChildPath, &db) == SQLITE_OK, "open ag child db")
        let ddl = """
        CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, metadata BLOB);
        CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);
        CREATE TABLE executor_metadata (idx INTEGER PRIMARY KEY, data BLOB);
        CREATE TABLE trajectory_metadata_blob (id TEXT PRIMARY KEY, data BLOB);
        """
        #expect(sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK, "ag child ddl")
        let trajBlob = pbBytes(field: 2, data: pbTimestamp(seconds: 1_700_000_000))
            + pbString(field: 5, value: "ag-parent-id")
            + pbString(field: 6, value: "ag-parent-id")
        let chatBlob = pbString(field: 19, value: "gemini-4-neon") + pbString(field: 21, value: "Gemini 4 Neon (XHigh)")
        let genBlob = pbBytes(field: 1, data: chatBlob) + pbVarint(field: 2, value: 1)
        insertBlob(db: db!, sql: "INSERT INTO trajectory_metadata_blob (id, data) VALUES ('t', ?)", blob: trajBlob)
        insertBlob(db: db!, sql: "INSERT INTO gen_metadata (idx, data, size) VALUES (0, ?, \(genBlob.count))", blob: genBlob)
        sqlite3_close(db)
        let agTracker = AntigravityTracker(agentId: "ag-agChildPath", path: agChildPath)
        _ = agTracker.poll(deduper: &deduper) { _ in }
        #expect(agTracker.state.parentSessionKey == "antigravity:local:ag-parent-id", "antigravity parentSessionKey from f5")
        #expect(agTracker.state.model == "gemini-4-neon", "antigravity model from f19")
        #expect(agTracker.state.effort == "xhigh", "antigravity effort from f21")

        // Claude subagent path + thinkingMetadata effort
        var claudeSub = ClaudeParser(
            agentId: "rc-1",
            lineageHint: "private-project/00000000-0000-0000-0000-000000000001/subagents/agent-abc123.jsonl",
            host: "claude-vm"
        )
        claudeSub.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:05.000Z","type":"user","isSidechain":true,"sessionId":"sess-1","agentId":"abc123","thinkingMetadata":{"level":"high"},"message":{"content":"hi"}}"#.utf8), deduper: &deduper) { _ in }
        #expect(claudeSub.state.parentSessionKey == "claude:claude-vm:00000000-0000-0000-0000-000000000001", "claude subagent parentSessionKey")
        #expect(claudeSub.state.subagentName == "abc123", "claude subagent name")
        #expect(claudeSub.state.effort == "high", "claude thinkingMetadata effort")

        // SpeedEngine groups child under idle parent and lifts the whole subtree above other idle roots
        var engine = SpeedEngine(holdMs: 15_000)
        let t0 = TimestampParser.parseMs("2026-12-07T07:00:00.000Z")!
        var unrelated = SpeedAgentState(id: "unrelated", source: .antigravity)
        unrelated.sessionKey = "antigravity:local:other"
        unrelated.setPhase(.idle, at: t0 + 9_000)
        engine.setAgent(unrelated)
        engine.setAgent(codexParent.state)
        engine.setAgent(codexChild.state)
        var orphan = SpeedAgentState(id: "orphan", source: .claudeCode, host: "claude-vm")
        orphan.sessionKey = "claude:claude-vm:missing/agent-x"
        orphan.parentSessionKey = "claude:claude-vm:missing"
        orphan.subagentName = "x"
        orphan.setPhase(.idle, at: t0 + 8_000)
        engine.setAgent(orphan)

        let snap = engine.snapshot(nowMs: t0 + 10_000)
        #expect(snap.agents.map(\.id) == ["codex-parent", "codex-child", "unrelated", "orphan"], "parent+generating child lifted together, got \(snap.agents.map(\.id))")
        #expect(snap.agents[0].depth == 0 && !snap.agents[0].isSubagent, "root depth 0")
        #expect(snap.agents[1].depth == 1 && snap.agents[1].isSubagent && snap.agents[1].isLastChild, "child depth 1 lastChild")
        #expect(snap.agents[3].depth == 0 && snap.agents[3].isSubagent, "orphan stays depth 0 with isSubagent=true")
    }

    @Test("Effort ceilings (agy/claude/codex + models_cache) + speed tiers + >4MiB single-pass preamble") func effortCeilingsAndSpeedTiers() throws {
        let customCache = CodexEffortCatalog(levelsBySlug: [
            "gpt-6.2-sol": ["low", "medium", "high", "xhigh", "max", "ultra"],
            "gpt-custom-3": ["low", "medium", "high"],
        ])
        #expect(EffortParser.meter(effort: "xhigh", source: .antigravity, model: "gemini-4-neon") == (4, 4), "agy neon xhigh is 4/4")
        #expect(EffortParser.meter(effort: "high", source: .antigravity, model: "gemini-4-carbon") == (3, 3), "agy carbon high is 3/3")
        #expect(EffortParser.meter(effort: "max", source: .claudeCode, model: "claude-opus-5-5") == (5, 5), "claude opus-5-5 max is 5/5")
        #expect(EffortParser.meter(effort: "max", source: .claudeCode, model: "claude-opus-4-6") == (4, 4), "claude opus-4-6 max is 4/4")
        #expect(EffortParser.meter(effort: "xhigh", source: .codex, model: "gpt-5.4") == (4, 4), "codex gpt-5.4 xhigh is 4/4")
        #expect(EffortParser.meter(effort: "xhigh", source: .codex, model: "gpt-5.4-2026-03-05") == (4, 4), "codex dated gpt-5.4 xhigh is 4/4")
        #expect(EffortParser.meter(effort: "medium", source: .codex, model: "gpt-5.4-pro", codexCatalog: .empty) == (1, 3), "codex gpt-5.4-pro medium is 1/3")
        #expect(EffortParser.meter(effort: "high", source: .codex, model: "gpt-5-4-pro", codexCatalog: .empty) == (2, 3), "codex gpt-5-4-pro high is 2/3")
        #expect(EffortParser.meter(effort: "xhigh", source: .codex, model: "gpt-5.4-pro-2026-03-05", codexCatalog: .empty) == (3, 3), "codex dated gpt-5.4-pro xhigh is 3/3")
        #expect(EffortParser.meter(effort: "xhigh", source: .codex, model: "gpt-unknown-future") == (0, 0), "unknown codex model renders text-only pill")
        #expect(EffortParser.meter(effort: "high", source: .codex, model: "custom-solver") == (0, 0), "custom-solver does not match sol substring")
        #expect(EffortParser.meter(effort: "high", source: .codex, model: "gpt-5.40-custom") == (0, 0), "gpt-5.40-custom does not match gpt-5.4 prefix")
        #expect(EffortParser.meter(effort: "xhigh", source: .codex, model: "gpt-6.2-sol", codexCatalog: customCache) == (4, 6), "codex sol xhigh is 4/6")
        #expect(EffortParser.meter(effort: "ultra", source: .codex, model: "gpt-6.2-sol", codexCatalog: customCache) == (6, 6), "codex sol ultra is 6/6")
        #expect(EffortParser.meter(effort: "high", source: .codex, model: "gpt-custom-3", codexCatalog: customCache) == (3, 3), "codex cache exact slug overrides fallback")
        #expect(EffortParser.meter(effort: "max", source: .codex, model: "gpt-6-luna") == (5, 5), "codex luna max is 5/5")

        var deduper = SpeedResponseDeduper()
        var codex = CodexParser(agentId: "codex-speed")
        codex.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:00.000Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6.2-sol","service_tier":"ultrafast","reasoning_effort":"ultra"}}}"#.utf8), deduper: &deduper) { _ in }
        #expect(codex.state.effort == "ultra", "codex ultra effort from thread_settings_applied")
        #expect(codex.state.speedTier == "ultrafast", "codex ultrafast speed tier")

        codex.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:01.000Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"priority"}}}"#.utf8), deduper: &deduper) { _ in }
        #expect(codex.state.speedTier == "fast", "codex priority maps to fast")

        codex.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:02.000Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"default"}}}"#.utf8), deduper: &deduper) { _ in }
        #expect(codex.state.speedTier == nil, "codex default clears speed tier")

        // Claude: service_tier=priority must NOT trigger fast; chunk-1 fast survives final chunk without speed; new non-fast turn clears fast
        var claude = ClaudeParser(agentId: "claude-speed")
        claude.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:00.000Z","type":"assistant","message":{"id":"m0","model":"claude-opus-5-5","stop_reason":"end_turn","usage":{"output_tokens":100,"service_tier":"priority"}}}"#.utf8), deduper: &deduper) { _ in }
        #expect(claude.state.speedTier == nil, "claude service_tier=priority does not trigger fast")
        claude.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:01.000Z","type":"assistant","message":{"id":"m1","model":"claude-opus-5-5","usage":{"output_tokens":10,"speed":"fast"}}}"#.utf8), deduper: &deduper) { _ in }
        #expect(claude.state.speedTier == "fast", "claude chunk 1 usage.speed=fast")
        claude.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:03.000Z","type":"assistant","message":{"id":"m1","model":"claude-opus-5-5","stop_reason":"end_turn","usage":{"output_tokens":120}}}"#.utf8), deduper: &deduper) { _ in }
        #expect(claude.state.speedTier == "fast", "claude final chunk without speed retains same-message fast")
        claude.consumeLine(Data(#"{"timestamp":"2026-12-07T07:00:06.000Z","type":"assistant","message":{"id":"m2","model":"claude-opus-5-5","stop_reason":"end_turn","usage":{"output_tokens":100}}}"#.utf8), deduper: &deduper) { _ in }
        #expect(claude.state.speedTier == nil, "claude new finalized response without fast clears stale fast")

        // Claude reconnect replay: old system fastMode=true replayed after terminal standard must NOT re-enable fast
        var claudeReplay = ClaudeParser(agentId: "claude-replay", host: "remote")
        let sysFastLine = Data(#"{"timestamp":"2026-12-07T07:01:00.000Z","type":"system","fastMode":true}"#.utf8)
        let stdFinalLine = Data(#"{"timestamp":"2026-12-07T07:01:02.000Z","type":"assistant","message":{"id":"r1","model":"claude-opus-5-5","stop_reason":"end_turn","usage":{"output_tokens":80,"speed":"standard"}}}"#.utf8)
        claudeReplay.consumeLine(sysFastLine, deduper: &deduper) { _ in }
        #expect(claudeReplay.state.speedTier == "fast", "system fastMode=true sets fast initially")
        claudeReplay.consumeLine(stdFinalLine, deduper: &deduper) { _ in }
        #expect(claudeReplay.state.speedTier == nil, "terminal standard clears fast")
        claudeReplay.resetSessionState()
        claudeReplay.consumeLine(sysFastLine, deduper: &deduper) { _ in }
        claudeReplay.consumeLine(stdFinalLine, deduper: &deduper) { _ in }
        #expect(claudeReplay.state.speedTier == nil, "replayed old system fastMode=true after reconnect must not re-enable fast")

        // Claude late unseen older terminal response must NOT clear a newer request's fast
        claudeReplay.consumeLine(Data(#"{"timestamp":"2026-12-07T07:01:10.000Z","type":"assistant","message":{"id":"r2","model":"claude-opus-5-5","usage":{"output_tokens":15,"speed":"fast"}}}"#.utf8), deduper: &deduper) { _ in }
        #expect(claudeReplay.state.speedTier == "fast", "newer streaming response sets fast")
        claudeReplay.consumeLine(Data(#"{"timestamp":"2026-12-07T07:01:08.000Z","type":"assistant","message":{"id":"r-old-unseen","model":"claude-opus-5-5","stop_reason":"end_turn","usage":{"output_tokens":50}}}"#.utf8), deduper: &deduper) { _ in }
        #expect(claudeReplay.state.speedTier == "fast", "late older unseen terminal response does not clear newer fast")

        // Large >4 MiB Codex rollout preserves both turn_context and thread_settings_applied in file order (single pass)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var big = Data()
        big.append(Data((#"{"timestamp":"2026-12-07T07:00:00.000Z","type":"session_meta","payload":{"id":"big-speed"}}"# + "\n").utf8))
        big.append(Data((#"{"timestamp":"2026-12-07T07:00:01.000Z","type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"model":"gpt-6.2-sol","service_tier":"ultrafast","reasoning_effort":"ultra"}}}"# + "\n").utf8))
        big.append(Data((#"{"timestamp":"2026-12-07T07:00:01.500Z","type":"turn_context","payload":{"model":"gpt-6.2-sol","effort":"max"}}"# + "\n").utf8))
        let pad = Data((#"{"timestamp":"2026-12-07T07:00:02.000Z","type":"other","p":""# + String(repeating: "x", count: 4000) + "\"}\n").utf8)
        for _ in 0..<1100 { big.append(pad) }
        big.append(Data((#"{"timestamp":"2026-12-07T07:00:10.000Z","type":"event_msg","payload":{"type":"user_message"}}"# + "\n").utf8))
        try big.write(to: tmp)
        var tailer = SpeedJSONLTailer(path: tmp.path, preambleMode: .codex)
        var bigParser = CodexParser(agentId: tmp.path)
        for line in tailer.readNewLines() {
            bigParser.consumeLine(line, deduper: &deduper) { _ in }
        }
        #expect(bigParser.state.speedTier == "ultrafast", "large file preamble preserves ultrafast")
        #expect(bigParser.state.effort == "max", "later turn_context effort overrides earlier thread_settings_applied in file order")

        // Claude preambleMode=.none skips backward scan cleanly
        var claudeTail = SpeedJSONLTailer(path: tmp.path, preambleMode: .none)
        let claudeLines = claudeTail.readNewLines()
        #expect(!claudeLines.contains(where: { String(decoding: $0, as: UTF8.self).contains("session_meta") }), "preambleMode=.none skips Codex preamble")
    }

    @Test("Antigravity incremental effort/late parent/2050-f20 skim + SpeedEngine top-12 quota & duplicate sessionKey determinism") func antigravityIncrementalAndAgentLimit() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 1. Incremental gen_metadata effort change + late trajectory direct parent overrides fallback
        let dbPath = tmpDir.appendingPathComponent("ag-inc.db").path
        var db: OpaquePointer?
        #expect(sqlite3_open(dbPath, &db) == SQLITE_OK, "open inc db")
        let ddl = """
        CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, metadata BLOB);
        CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);
        CREATE TABLE executor_metadata (idx INTEGER PRIMARY KEY, data BLOB);
        CREATE TABLE trajectory_metadata_blob (id TEXT PRIMARY KEY, data BLOB);
        """
        #expect(sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK, "inc ddl")
        let g0 = pbBytes(field: 1, data: pbString(field: 19, value: "gemini-4-neon") + pbString(field: 21, value: "Gemini 4 Neon (High)")) + pbVarint(field: 2, value: 1)
        let step1 = pbBytes(field: 1, data: pbTimestamp(seconds: 1_700_000_000)) + pbBytes(field: 7, data: pbTimestamp(seconds: 1_700_000_002)) + pbBytes(field: 9, data: pbVarint(field: 3, value: 100) + pbString(field: 11, value: "s1"))
        insertBlob(db: db!, sql: "INSERT INTO steps VALUES (1, 15, 3, ?)", blob: step1)
        insertBlob(db: db!, sql: "INSERT INTO gen_metadata VALUES (0, ?, \(g0.count))", blob: g0)

        let tracker = AntigravityTracker(agentId: "ag-dbPath", path: dbPath)
        var deduper = SpeedResponseDeduper()
        #expect(tracker.poll(deduper: &deduper) { _ in }, "poll 1")
        #expect(tracker.state.effort == "high", "poll 1 effort=high")
        #expect(tracker.state.parentSessionKey == nil, "poll 1 no parent yet")

        // Commit gen_metadata with effort changed to low + late trajectory_metadata_blob with only f6 (root) first
        let g1 = pbBytes(field: 1, data: pbString(field: 19, value: "gemini-4-neon") + pbString(field: 21, value: "Gemini 4 Neon (Low)")) + pbVarint(field: 2, value: 2)
        let trajRootOnly = pbBytes(field: 2, data: pbTimestamp(seconds: 1_700_000_000)) + pbString(field: 6, value: "family-root")
        insertBlob(db: db!, sql: "INSERT INTO gen_metadata VALUES (1, ?, \(g1.count))", blob: g1)
        insertBlob(db: db!, sql: "INSERT INTO trajectory_metadata_blob VALUES ('t', ?)", blob: trajRootOnly)
        #expect(tracker.poll(deduper: &deduper) { _ in }, "poll 2 reports change for effort/fallback root")
        #expect(tracker.state.effort == "low", "poll 2 updated effort to low (got \(tracker.state.effort ?? "nil"))")
        #expect(tracker.state.parentSessionKey == "antigravity:local:family-root", "poll 2 picked up fallback root parent")

        // Update the SAME trajectory_metadata_blob row in-place to add direct parent f5
        let trajWithDirect = pbBytes(field: 2, data: pbTimestamp(seconds: 1_700_000_000)) + pbString(field: 5, value: "direct-parent") + pbString(field: 6, value: "family-root")
        insertBlob(db: db!, sql: "UPDATE trajectory_metadata_blob SET data = ? WHERE id = 't'", blob: trajWithDirect)
        #expect(tracker.poll(deduper: &deduper) { _ in }, "poll 3 reports change when direct f5 added in-place to existing trajectory row")
        #expect(tracker.state.parentSessionKey == "antigravity:local:direct-parent", "poll 3 upgraded parent from family-root to direct-parent")
        sqlite3_close(db)

        // 2. Oversized >1MiB gen_metadata with 2,050 f20 entries still recovers model & effort
        let kvDbPath = tmpDir.appendingPathComponent("ag-kv.db").path
        var kvDb: OpaquePointer?
        #expect(sqlite3_open(kvDbPath, &kvDb) == SQLITE_OK, "open kv db")
        #expect(sqlite3_exec(kvDb, ddl, nil, nil, nil) == SQLITE_OK, "kv ddl")
        var chatBytes = pbString(field: 19, value: "gemini-4-neon") + pbString(field: 21, value: "Gemini 4 Neon (XHigh)")
        let kvEntry = pbBytes(field: 20, data: pbString(field: 1, value: "k") + pbString(field: 2, value: "v"))
        for _ in 0..<2050 { chatBytes.append(kvEntry) }
        let hugeBlob = pbBytes(field: 99, data: Data(repeating: 0x41, count: 1_100_000)) + pbBytes(field: 1, data: chatBytes) + pbVarint(field: 2, value: 1)
        insertBlob(db: kvDb!, sql: "INSERT INTO gen_metadata VALUES (0, ?, \(hugeBlob.count))", blob: hugeBlob)
        sqlite3_close(kvDb)
        let kvTracker = AntigravityTracker(agentId: "ag-kvDbPath", path: kvDbPath)
        #expect(kvTracker.poll(deduper: &deduper) { _ in }, "kv poll detected")
        #expect(kvTracker.state.model == "gemini-4-neon" && kvTracker.state.effort == "xhigh", "2050 f20 blob kept model & effort")

        // 3. SpeedEngine top-12 quota: root A + 11 idle children must NOT evict generating root B, and last visible child has isLastChild=true
        var engine = SpeedEngine(holdMs: 15_000)
        let t0: Int64 = 1_700_000_000_000
        var rootA = SpeedAgentState(id: "root-A", source: .codex)
        rootA.sessionKey = "codex:local:A"
        rootA.setPhase(.generating, at: t0 + 9_000, inFlightStartMs: t0 + 8_000)
        engine.setAgent(rootA)
        for i in 1...11 {
            var c = SpeedAgentState(id: String(format: "child-%02d", i), source: .codex)
            c.sessionKey = "codex:local:A-\(i)"
            c.parentSessionKey = "codex:local:A"
            c.setPhase(.idle, at: t0 + Int64(7_000 + i * 10))
            engine.setAgent(c)
        }
        var rootB = SpeedAgentState(id: "root-B", source: .antigravity)
        rootB.sessionKey = "antigravity:local:B"
        rootB.setPhase(.generating, at: t0 + 8_500, inFlightStartMs: t0 + 8_500)
        engine.setAgent(rootB)

        let snap = engine.snapshot(nowMs: t0 + 10_000, maxVisibleAgents: 12)
        #expect(snap.generatingCount == 2, "summary counts both generating roots")
        #expect(snap.agents.count == 12, "capped at 12 visible rows")
        #expect(snap.agents.contains(where: { $0.id == "root-B" }), "generating root B not crowded out by A's 11 idle children")
        let visibleAChildren = snap.agents.filter { $0.parentSessionKey == "codex:local:A" }
        #expect(visibleAChildren.count == 10, "A keeps 10 idle children to leave room for B")
        #expect(visibleAChildren.last?.isLastChild == true, "last visible child under A has isLastChild=true (no dangling ├)")

        // 4. Duplicate sessionKey with equal activity attaches deterministically across 50 snapshots
        var dupEngine = SpeedEngine(holdMs: 15_000)
        var p1 = SpeedAgentState(id: "parent-a", source: .codex)
        p1.sessionKey = "codex:local:dup"
        p1.setPhase(.idle, at: t0 + 5_000)
        var p2 = SpeedAgentState(id: "parent-b", source: .codex)
        p2.sessionKey = "codex:local:dup"
        p2.setPhase(.idle, at: t0 + 5_000)
        var child = SpeedAgentState(id: "child-dup", source: .codex)
        child.sessionKey = "codex:local:child"
        child.parentSessionKey = "codex:local:dup"
        child.setPhase(.idle, at: t0 + 6_000)
        dupEngine.setAgent(p1)
        dupEngine.setAgent(p2)
        dupEngine.setAgent(child)
        var observedOrders: Set<[String]> = []
        for _ in 0..<50 {
            observedOrders.insert(dupEngine.snapshot(nowMs: t0 + 10_000).agents.map(\.id))
        }
        #expect(observedOrders.count == 1 && observedOrders.first == ["parent-a", "child-dup", "parent-b"], "duplicate sessionKey parent selection is deterministic")
    }

    @Test("Orca agy-sessions Antigravity discovery + FSEvents path filter") func orcaAntigravityDiscovery() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let sessionDir = tmpDir.appendingPathComponent("session-hash-01")
        let convDir = sessionDir.appendingPathComponent("conversations")
        let brainDir = sessionDir.appendingPathComponent("brain/conv-1")
        try FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: brainDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let ddl = """
        CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, metadata BLOB);
        CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);
        CREATE TABLE executor_metadata (idx INTEGER PRIMARY KEY, data BLOB);
        CREATE TABLE trajectory_metadata_blob (id TEXT PRIMARY KEY, data BLOB);
        """
        let nowSec = UInt64(Date().timeIntervalSince1970)
        let step1 = pbBytes(field: 1, data: pbTimestamp(seconds: nowSec - 4))
            + pbBytes(field: 7, data: pbTimestamp(seconds: nowSec - 2))
            + pbBytes(field: 9, data: pbVarint(field: 3, value: 120) + pbString(field: 11, value: "orca-s1"))
        let gen0 = pbBytes(field: 1, data: pbString(field: 19, value: "gemini-4-neon") + pbString(field: 21, value: "Gemini 4 Neon (XHigh)"))
            + pbVarint(field: 2, value: 1)

        let convDbPath = convDir.appendingPathComponent("00000000-0000-0000-0000-000000000001.db").path
        var db: OpaquePointer?
        #expect(sqlite3_open(convDbPath, &db) == SQLITE_OK, "open orca conv db")
        #expect(sqlite3_exec(db, ddl, nil, nil, nil) == SQLITE_OK, "orca conv ddl")
        insertBlob(db: db!, sql: "INSERT INTO steps VALUES (1, 15, 3, ?)", blob: step1)
        insertBlob(db: db!, sql: "INSERT INTO gen_metadata VALUES (0, ?, \(gen0.count))", blob: gen0)
        sqlite3_close(db)

        // Non-conversation sibling summary DB and nested brain decoy DB must both be ignored
        let summaryDbPath = sessionDir.appendingPathComponent("conversation_summaries.db").path
        var sumDb: OpaquePointer?
        #expect(sqlite3_open(summaryDbPath, &sumDb) == SQLITE_OK, "open summary db")
        #expect(sqlite3_exec(sumDb, ddl, nil, nil, nil) == SQLITE_OK, "summary ddl")
        insertBlob(db: sumDb!, sql: "INSERT INTO steps VALUES (1, 15, 3, ?)", blob: step1)
        sqlite3_close(sumDb)

        let brainDbPath = brainDir.appendingPathComponent("decoy.db").path
        var brainDb: OpaquePointer?
        #expect(sqlite3_open(brainDbPath, &brainDb) == SQLITE_OK, "open brain decoy db")
        #expect(sqlite3_exec(brainDb, ddl, nil, nil, nil) == SQLITE_OK, "brain ddl")
        insertBlob(db: brainDb!, sql: "INSERT INTO steps VALUES (1, 15, 3, ?)", blob: step1)
        sqlite3_close(brainDb)

        let cfg = SpeedMonitorConfig(enabledSources: [.antigravity], antigravityRoots: [tmpDir.path])
        let monitor = SpeedMonitor { _ in }
        let snap = monitor.scanLocalOnce(config: cfg, nowMs: Int64(Date().timeIntervalSince1970 * 1000))
        #expect(snap.agents.count == 1, "only Orca conversations/*.db discovered (got \(snap.agents.count))")
        #expect(snap.agents.first?.id == "ag-1", "uses an opaque process-local ID")
        #expect(snap.agents.first?.model == "gemini-4-neon" && snap.agents.first?.effort == "xhigh", "parsed Orca Antigravity model & effort")
        #expect(snap.agents.first?.effortFilled == 4 && snap.agents.first?.effortTotal == 4, "parsed Orca Antigravity 4/4 effort meter")

        #expect(SpeedDirectoryWatcher.isRelevantPath("/Users/demo/Library/Application Support/orca/agy-sessions/abc/conversations/u.db"), "conv .db relevant")
        #expect(SpeedDirectoryWatcher.isRelevantPath("/Users/demo/Library/Application Support/orca/agy-sessions/abc/conversations/u.db-wal"), "conv .db-wal relevant")
        #expect(SpeedDirectoryWatcher.isRelevantPath("/Users/demo/Library/Application Support/orca/agy-sessions/abc/conversations/u.db-shm"), "conv .db-shm relevant")
        #expect(SpeedDirectoryWatcher.isRelevantPath("/Users/demo/.codex/sessions/2026/12/08/rollout.jsonl"), "codex .jsonl relevant")
        #expect(!SpeedDirectoryWatcher.isRelevantPath("/Users/demo/Library/Application Support/orca/agy-sessions/abc/conversation_summaries.db"), "summary db ignored")
        #expect(!SpeedDirectoryWatcher.isRelevantPath("/Users/demo/Library/Application Support/orca/agy-sessions/abc/conversation_summaries.db-wal"), "summary db-wal ignored")
        #expect(!SpeedDirectoryWatcher.isRelevantPath("/Users/demo/Library/Application Support/orca/agy-sessions/abc/brain/u/scratch/tmp.txt"), "brain scratch ignored")
        #expect(!SpeedDirectoryWatcher.isRelevantPath("/Users/demo/Library/Application Support/orca/agy-sessions/abc/log/acp.log"), "acp log ignored")
    }

    @Test("Transcript and effort-cache metadata excludes private fields and path components")
    func speedPrivacySentinels() throws {
        let sentinel = "synthetic-private-sentinel"
        let pathSentinel = "secret-project-sentinel"
        let contextPath = "/tmp/\(pathSentinel)/session-1.jsonl"
        let session = "00000000-0000-0000-0000-000000000001"
        let unknown: [String: Any] = [
            "prompt": sentinel, "toolInput": [sentinel], "lastAssistantMessage": ["text": sentinel],
            "conversationName": sentinel, "preview": [sentinel], "comment": sentinel, "path": contextPath,
            "text": sentinel, "arguments": sentinel, "output": sentinel,
        ]
        func line(_ fields: [String: Any], offset: Int = 0) throws -> Data {
            var obj = unknown.merging(fields) { _, value in value }
            obj["timestamp"] = "2026-12-07T07:00:0\(offset).000Z"
            return try JSONSerialization.data(withJSONObject: obj)
        }

        var deduper = SpeedResponseDeduper()
        var engine = SpeedEngine()
        var codex = CodexParser(agentId: "cx-1")
        let fork: [String: Any] = ["thread_spawn": ["parent_thread_id": "t-parent", "agent_nickname": "Hooke"]]
        let codexMeta = unknown.merging([
            "id": "t-child", "source": ["subagent": fork], "agent_path": contextPath,
        ]) { _, value in value }
        codex.consumeLine(try line(["type": "session_meta", "payload": codexMeta]), deduper: &deduper) { engine.upsertResponse($0) }
        codex.consumeLine(try line([
            "type": "response_item",
            "payload": unknown.merging(["type": "message", "role": "user", "content": [sentinel], "message": unknown]) { _, new in new },
        ], offset: 1), deduper: &deduper) { engine.upsertResponse($0) }
        codex.consumeLine(try line(["type": "token_usage_record", "payload": [
            "response_id": "response-1", "model": "gpt-6.2-sol", "usage": ["output_tokens": 120, "prompt": sentinel],
        ]], offset: 3), deduper: &deduper) { engine.upsertResponse($0) }
        #expect(codex.state.parentSessionKey == "codex:local:t-parent")
        engine.setAgent(codex.state)

        var claude = ClaudeParser(agentId: "cc-2", lineageHint: contextPath)
        claude.consumeLine(try line([
            "type": "user", "sessionId": session,
            "message": ["content": "[Request interrupted by user] \(sentinel)"],
        ], offset: 1), deduper: &deduper) { engine.upsertResponse($0) }
        #expect(claude.state.phase == .generating)
        #expect(claude.state.sessionKey == "claude:local:\(session)")
        claude.consumeLine(try line(["type": "assistant", "message": [
            "id": "message-1", "model": "claude-sonnet-5", "usage": ["output_tokens": 100],
            "content": [
                ["type": "text", "text": sentinel],
                ["type": "tool_use", "input": ["private": sentinel]],
            ],
        ]], offset: 3), deduper: &deduper) { engine.upsertResponse($0) }
        #expect(claude.state.phase == .tools)
        engine.setAgent(claude.state)
        claude.consumeLine(try line(["type": "user", "toolEndsTurn": true], offset: 4), deduper: &deduper) { _ in }
        #expect(claude.state.phase == .idle)

        let shallow = ClaudeParser.parseLineage(fromPath: "/tmp/\(pathSentinel)/subagents/agent-1.jsonl", host: "local")
        #expect(shallow.sessionKey == nil && shallow.parentSessionKey == nil)
        let subagent = ClaudeParser.parseLineage(
            fromPath: "\(pathSentinel)/\(session)/subagents/agent-abc123.jsonl", host: "remote")
        #expect(subagent.sessionKey == "claude:remote:\(session)/agent-abc123")
        #expect(subagent.parentSessionKey == "claude:remote:\(session)")
        #expect(subagent.subagentName == "abc123")

        let cache = CodexEffortCatalog.decode(from: try JSONSerialization.data(withJSONObject: [
            "models": [
                ["slug": "gpt-custom", "prompt": sentinel, "supported_reasoning_levels": [
                    "low", ["effort": "high", "description": sentinel], true, "default", "high",
                ]],
                ["id": "old-model", "supported_reasoning_levels": ["medium"], "description": sentinel],
            ],
            "preview": unknown,
        ]))
        #expect(cache.levelsBySlug == ["gpt-custom": ["low", "high"], "old-model": ["medium"]])
        let snapshot = engine.snapshot(nowMs: try #require(TimestampParser.parseMs("2026-12-07T07:00:04Z")))
        #expect(snapshot.agents.count == 2)
        let values: [Any] = [codex, claude, codex.state, claude.state, shallow, subagent,
                             cache, snapshot, try #require(snapshot.agents.first)]
        for value in values {
            #expect(!String(describing: value).contains(sentinel))
            #expect(!String(reflecting: value).contains(sentinel))
            #expect(!String(reflecting: value).contains(pathSentinel))
        }
    }

    @Test("Legacy config imports as a read-only copy with safe errors")
    func legacyImportDoesNotWrite() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("tokspeed.json")
        #expect(throws: SpeedMonitorConfig.LegacyConfigImportError.fileNotFound) {
            try SpeedMonitorConfig.importLegacyTokSpeedJSON(from: file)
        }
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let legacy = Data(#"{"enabledSources":["claudeCode"],"holdSeconds":12,"remoteHosts":[{"name":"vm","destination":"reader@example.invalid"}]}"#.utf8)
        try legacy.write(to: file)
        let imported = try SpeedMonitorConfig.importLegacyTokSpeedJSON(from: file)
        #expect(imported.enabledSources == [.claudeCode])
        #expect(imported.clampedHoldMs == 12_000)
        let host = try #require(imported.remoteHosts.first)
        #expect(!host.id.isEmpty && host.port == 22 && host.enabled)
        #expect(try JSONDecoder().decode(SpeedMonitorConfig.self, from: JSONEncoder().encode(imported)) == imported)
        #expect(try Data(contentsOf: file) == legacy)

        let sentinel = "synthetic-private-sentinel"
        let invalid = Data(#"{"holdSeconds":"\#(sentinel)"}"#.utf8)
        try invalid.write(to: file)
        do {
            _ = try SpeedMonitorConfig.importLegacyTokSpeedJSON(from: file)
            Issue.record("Expected the invalid config to fail")
        } catch {
            #expect(error == .invalidFormat)
            #expect(!String(describing: error).contains(sentinel))
            #expect(!String(reflecting: error).contains(sentinel))
        }
        #expect(try Data(contentsOf: file) == invalid)
    }

    @Test("The tailer rereads partial lines and skips oversized lines across reads")
    func tailerRetainsOffsetsOnly() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("session.jsonl")
        let sentinel = "synthetic-private-sentinel"
        let incomplete = "{\"text\":\"\(sentinel)"
        try Data(incomplete.utf8).write(to: file)
        var tailer = SpeedJSONLTailer(path: file.path, preambleMode: .none)
        #expect(tailer.readNewLines().isEmpty)
        #expect(!String(reflecting: tailer).contains(sentinel))
        try append("\"}\n", to: file)
        #expect(tailer.readNewLines() == [Data((incomplete + "\"}").utf8)])

        try append(sentinel + String(repeating: "x", count: 2 * 1024 * 1024), to: file)
        #expect(tailer.readNewLines().isEmpty)
        #expect(!String(reflecting: tailer).contains(sentinel))
        try append("trailing-bytes\n{\"valid\":true}\r\n", to: file)
        #expect(tailer.readNewLines() == [Data(#"{"valid":true}"#.utf8)])
        #expect(tailer.readNewLines().isEmpty)

        // More than one read budget arrives before a single watcher event.
        let longLine = String(repeating: "q", count: 1024 * 1024) + "\n"
        try append(String(repeating: longLine, count: 5) + "last\n", to: file)
        #expect(tailer.readNewLines().count == 3)
        #expect(tailer.needsDrain)
        let rest = tailer.readNewLines()
        #expect(rest.count == 3 && rest.last == Data("last".utf8))
        #expect(!tailer.needsDrain)
    }

    private func append(_ text: String, to url: URL) throws {
        let writer = try FileHandle(forWritingTo: url)
        defer { try? writer.close() }
        try writer.seekToEnd()
        try writer.write(contentsOf: Data(text.utf8))
    }

    @Test("Legacy import requires at least one recognized configuration key")
    func legacyImportRequiresKnownKey() throws {
        for input in ["{}", #"{"unknownKey": 1}"#] {
            #expect(throws: SpeedMonitorConfig.LegacyConfigImportError.invalidFormat) {
                try SpeedMonitorConfig.decodeLegacyTokSpeedJSON(Data(input.utf8))
            }
        }
        let partial = try SpeedMonitorConfig.decodeLegacyTokSpeedJSON(Data(#"{"holdSeconds": 12, "unknownKey": 1}"#.utf8))
        #expect(partial.holdSeconds == 12)
        #expect(try JSONDecoder().decode(SpeedMonitorConfig.self, from: Data("{}".utf8)) == SpeedMonitorConfig())
    }

    @Test("SSH requires existing host trust and emits only structured failure reasons")
    func sshPrivacyContract() {
        let config = SpeedRemoteHostConfig(name: "vm", destination: "reader@vm.example", port: 2200,
                                          identityFile: "/tmp/test-key", claudeProjectsPath: "/tmp/project's data")
        let args = SpeedRemoteSSHCollector.buildSSHArguments(for: config) { $0 == "/tmp/test-key" }
        #expect(args.contains("StrictHostKeyChecking=yes"))
        #expect(args.contains("UpdateHostKeys=no"))
        #expect(args.contains("BatchMode=yes") && args.contains("IdentitiesOnly=yes"))
        #expect(!args.contains { $0.contains("accept-new") })
        #expect(args.last?.hasSuffix(" '/tmp/project'\\''s data'") == true)
        #expect(SpeedRemoteSSHCollector.buildSSHArguments(for: config) { _ in false }.contains("-i") == false)

        let sentinel = "synthetic-private-sentinel"
        let cases: [(String, Bool, SpeedRemoteDisconnectReason)] = [
            ("Host key verification failed.", false, .hostKeyUntrusted),
            ("Are you sure you want to continue connecting", false, .hostKeyUntrusted),
            ("REMOTE HOST IDENTIFICATION HAS CHANGED", false, .hostKeyUntrusted),
            ("ssh: connect to host: Connection refused", false, .connectionRefused),
            ("Operation timed out", false, .timedOut),
            ("Permission denied (publickey).", false, .authFailed),
            ("bash: /usr/bin/python3: No such file or directory", false, .missingPython3),
            ("sh: python3: not found", false, .missingPython3),
            ("session finished", true, .connectionDropped),
            ("unrecognized error", false, .exitCode(255)),
        ]
        for (message, connected, expected) in cases {
            let reason = SpeedRemoteSSHCollector.classifyDisconnect(
                stderr: Data("\(sentinel): \(message)".utf8), wasConnected: connected, exitCode: 255)
            #expect(reason == expected)
            #expect(!String(reflecting: reason).contains(sentinel))
        }
        let script = SpeedRemoteSSHCollector.remotePythonScriptForTesting
        #expect(!script.contains("INTERRUPT_PREFIX"))
        #expect(!script.contains("partial_bytes") && !script.contains("buf + chunk"))
        #expect(!script.contains("json.loads(raw)"))
        #expect(script.contains(#"off + start"#))
        #expect(script.contains(#"MAX_LINE = 2 * 1024 * 1024"#))
    }

    @Test("Refresh policy is idle only after generation, measured output and hold all clear")
    func speedRunPolicy() {
        func context(enabled: Bool = true, locked: Bool = false, asleep: Bool = false) -> SpeedMonitorContext {
            SpeedMonitorContext(isEnabled: enabled, isScreenLocked: locked, isSystemAsleep: asleep)
        }
        #expect(SpeedRunPolicy.shouldRun(for: context()))
        #expect(!SpeedRunPolicy.shouldRun(for: context(enabled: false)))
        #expect(!SpeedRunPolicy.shouldRun(for: context(locked: true)))
        #expect(!SpeedRunPolicy.shouldRun(for: context(asleep: true)))

        var snapshot = SpeedSnapshot.empty
        #expect(SpeedRunPolicy.nextRefreshDelayMs(for: snapshot, nowMs: 0) == nil)
        snapshot.generatingCount = 1
        #expect(SpeedRunPolicy.nextRefreshDelayMs(for: snapshot, nowMs: 0) == 500)
        snapshot.generatingCount = 0
        snapshot.liveOutputRate = 12
        #expect(SpeedRunPolicy.nextRefreshDelayMs(for: snapshot, nowMs: 0) == 500)
        snapshot.liveOutputRate = 0
        snapshot.holdRemainingMs = 250
        #expect(SpeedRunPolicy.nextRefreshDelayMs(for: snapshot, nowMs: 0) == 250)
        #expect(SpeedRunPolicy.nextRefreshDelayMs(for: snapshot, nowMs: 240) == 50)
        #expect(SpeedRunPolicy.nextRefreshDelayMs(for: snapshot, nowMs: 250) == nil)
    }

    @Test("SSH retry stops on terminal errors and after four transient retries")
    func sshRetryDelays() {
        let terminal: [SpeedRemoteDisconnectReason] = [
            .hostKeyUntrusted, .authFailed, .missingPython3, .launchFailed, .invalidConfig,
        ]
        for reason in terminal {
            #expect(SpeedRemoteSSHCollector.nextRetryDelay(for: reason, attempt: 0) == nil)
        }

        let transient: [SpeedRemoteDisconnectReason] = [.connectionRefused, .timedOut, .connectionDropped, .exitCode(255)]
        let delays: [TimeInterval?] = [5, 10, 20, 30, nil, nil]
        for reason in transient {
            for (attempt, delay) in delays.enumerated() {
                #expect(SpeedRemoteSSHCollector.nextRetryDelay(for: reason, attempt: attempt) == delay)
            }
        }
    }

    @Test("An interrupted Claude turn expires and stops requesting refreshes")
    func interruptedClaudeTurnExpires() throws {
        let stamp = "2026-12-07T07:00:00Z"
        let start = try #require(TimestampParser.parseMs(stamp))
        var parser = ClaudeParser(agentId: "cc-1")
        var deduper = SpeedResponseDeduper()
        var engine = SpeedEngine()
        engine.upsertResponse(SpeedResponseRecord(
            key: "previous-turn", source: .claudeCode, agentId: "cc-1",
            startMs: start - 5_000, endMs: start - 3_000, outputTokens: 200))
        let interruption = #"{"type":"user","timestamp":"\#(stamp)","message":{"content":"[Request interrupted by user]"}}"#
        parser.consumeLine(Data(interruption.utf8), deduper: &deduper) { engine.upsertResponse($0) }
        engine.setAgent(parser.state)

        let boundary = start + SpeedEngine.staleMs
        let active = engine.snapshot(nowMs: boundary)
        #expect(active.agents.first?.phase == .generating)
        #expect(active.generatingCount == 1 && active.liveOutputRate > 0 && active.isEstimated)
        #expect(SpeedRunPolicy.nextRefreshDelayMs(for: active, nowMs: boundary) == 500)

        let expired = engine.snapshot(nowMs: boundary + 1)
        #expect(expired.agents.first?.phase == .idle)
        #expect(expired.generatingCount == 0 && expired.liveOutputRate == 0)
        #expect(SpeedRunPolicy.nextRefreshDelayMs(for: expired, nowMs: boundary + 1) == nil)
    }

    @Test("Stopping and restarting separates watcher generations and rebuilds a baseline without idle refreshes")
    func monitorLifecycle() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("secret-project-sentinel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = directory.appendingPathComponent("session.jsonl")
        let timestamp = Date()
        let stamp = ISO8601DateFormatter().string(from: timestamp)
        let eventPrefix = #"{"timestamp":"\#(stamp)","type":"event_msg","payload":{"type":"#
        func event(_ type: String) -> String { eventPrefix + "\"" + type + "\"}}\n" }
        try Data(event("task_started").utf8).write(to: log)
        let config = SpeedMonitorConfig(enabledSources: [.codex], codexRoots: [directory.path])
        var context = SpeedMonitorContext(isEnabled: false, isScreenLocked: false, isSystemAsleep: false)
        let publications = OSAllocatedUnfairLock(initialState: [SpeedSnapshot]())
        let monitor = SpeedMonitor(nowMs: { Int64(timestamp.timeIntervalSince1970 * 1000) }) { snap in
            publications.withLock { $0.append(snap) }
        }
        defer { monitor.stopSync() }

        monitor.update(context: context, config: config)
        #expect(monitor.currentSnapshot() == .empty)
        #expect(!monitor.hasActiveRefreshTimerForTesting)
        #expect(publications.withLock { $0.isEmpty })

        context.isEnabled = true
        monitor.update(context: context, config: config)
        let active = monitor.currentSnapshot()
        #expect(active.generatingCount == 1 && active.agents.first?.id == "cx-1")
        #expect(!String(reflecting: active).contains("secret-project-sentinel"))
        #expect(monitor.hasActiveRefreshTimerForTesting)

        monitor.noteFileEventForTesting()
        context.isScreenLocked = true
        monitor.update(context: context, config: config)
        #expect(monitor.currentSnapshot() == .empty)
        #expect(!monitor.hasActiveRefreshTimerForTesting)
        #expect(publications.withLock { $0.last } == .empty)

        try append(event("task_complete"), to: log)
        context.isScreenLocked = false
        monitor.update(context: context, config: config)
        #expect(monitor.currentSnapshot().agents.first?.phase == .idle)
        #expect(monitor.currentSnapshot().agents.first?.id == "cx-2")
        #expect(!monitor.hasActiveRefreshTimerForTesting)

        try append(event("task_started"), to: log)
        monitor.noteFileEventForTesting()
        try await waitForSpeedState { monitor.currentSnapshot().generatingCount == 1 }
        #expect(monitor.hasActiveRefreshTimerForTesting)

        context.isSystemAsleep = true
        monitor.update(context: context, config: config)
        #expect(monitor.currentSnapshot() == .empty)
        #expect(!monitor.hasActiveRefreshTimerForTesting)

        try append(event("task_complete"), to: log)
        context.isSystemAsleep = false
        monitor.update(context: context, config: config)
        #expect(monitor.currentSnapshot().generatingCount == 0)
        #expect(!monitor.hasActiveRefreshTimerForTesting)
    }

    @Test("FSEvents discover a first transcript written during startup discovery throttling")
    func discoversNewTranscriptWithoutIdlePolling() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = SpeedMonitorConfig(enabledSources: [.claudeCode], claudeRoots: [directory.path])
        let monitor = SpeedMonitor { _ in }
        defer { monitor.stopSync() }
        monitor.update(context: SpeedMonitorContext(isEnabled: true, isScreenLocked: false, isSystemAsleep: false), config: config)
        #expect(monitor.currentSnapshot().agents.isEmpty)
        #expect(!monitor.hasActiveRefreshTimerForTesting)

        let timestamp = ISO8601DateFormatter().string(from: Date())
        let file = directory.appendingPathComponent("00000000-0000-0000-0000-000000000001.jsonl")
        try Data(("{\"timestamp\":\"\(timestamp)\",\"type\":\"api-request\"}\n").utf8).write(to: file)
        try await waitForSpeedState { monitor.currentSnapshot().generatingCount == 1 }
        #expect(monitor.currentSnapshot().agents.first?.id == "cc-1")
    }

    private func waitForSpeedState(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !predicate() {
            if ContinuousClock.now >= deadline {
                Issue.record("Timed out waiting for the speed monitor to consume the filesystem event")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test("Disconnect drops provisional output from the sliding window while keeping measured turns")
    func disconnectClearsPartialOutput() throws {
        var engine = SpeedEngine()
        engine.upsertResponse(SpeedResponseRecord(
            key: "finished", source: .claudeCode, host: "remote", agentId: "rc-1",
            startMs: 1_000, endMs: 3_000, outputTokens: 200))
        engine.upsertResponse(SpeedResponseRecord(
            key: "partial", source: .claudeCode, host: "remote", agentId: "rc-1",
            startMs: 8_000, endMs: 10_000, outputTokens: 10, isFinal: false))
        let before = engine.snapshot(nowMs: 10_000)
        #expect(before.isEstimated && before.liveOutputRate > 0)
        engine.clearInFlight(host: "remote")
        let after = engine.snapshot(nowMs: 10_000)
        #expect(!after.isEstimated && after.liveOutputRate == 0)
        #expect(after.lastTurn == before.lastTurn)
    }

    @Test("A Codex session header that crosses the initial tail boundary is recovered")
    func codexHeaderAtTailBoundary() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jsonl")
        defer { try? FileManager.default.removeItem(at: file) }
        let header = #"{"timestamp":"2026-12-07T07:00:00Z","type":"session_meta","payload":{"id":"header-session"}}"#
        let body = header + "\n" + String(repeating: "\n", count: 4 * 1024 * 1024 + 1 - header.utf8.count - 1)
        try Data(body.utf8).write(to: file)
        var tailer = SpeedJSONLTailer(path: file.path)
        #expect(tailer.readNewLines() == [Data(header.utf8)])
    }

    @Test("The on-disk effort catalog enforces its four MiB read limit")
    func effortCatalogFileLimit() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        let input = #"{"models":[{"slug":"demo","supported_reasoning_levels":["low","high"]}]}"#
        try Data(input.utf8).write(to: file)
        #expect(CodexEffortCatalog.load(from: file).levelsBySlug["demo"] == ["low", "high"])
        try append(String(repeating: " ", count: 4 * 1024 * 1024), to: file)
        #expect(CodexEffortCatalog.load(from: file) == .empty)
    }

    @Test("Orca lineage composes local cross-tool workers, remote workers, and native subagents with native precedence")
    func orcaLineageEngineComposition() {
        let t0: Int64 = 1_700_000_000_000
        var engine = SpeedEngine(holdMs: 15_000)

        // Idle parent (12 min old, past 10m list cutoff but within 30m retention) with rotated native ID in chain.
        var agCoordinator = SpeedAgentState(id: "ag-root", source: .antigravity)
        agCoordinator.model = "gemini-4-neon"
        agCoordinator.sessionKey = "antigravity:local:ag-native-active"
        agCoordinator.setPhase(.idle, at: t0 - 12 * 60_000)

        // Local Codex worker dispatched by Antigravity coordinator.
        var codexWorker = SpeedAgentState(id: "cx-worker", source: .codex)
        codexWorker.model = "gpt-6.2-sol"
        codexWorker.sessionKey = "codex:local:cx-thread-1"
        codexWorker.setPhase(.generating, at: t0 - 1_000, inFlightStartMs: t0 - 2_000)

        // Native Codex subagent spawned by the Codex worker (native parent MUST take precedence over Orca map).
        var codexNativeSub = SpeedAgentState(id: "cx-sub", source: .codex)
        codexNativeSub.model = "gpt-6.2-astra"
        codexNativeSub.sessionKey = "codex:local:cx-sub-1"
        codexNativeSub.parentSessionKey = "codex:local:cx-thread-1"
        codexNativeSub.setPhase(.tools, at: t0 - 2_000)

        // Remote Claude worker on a custom SSH display name ("my-vm") dispatched by host coordinator via peer_run_id/homeRunId.
        var remoteClaude = SpeedAgentState(id: "rc-worker", source: .claudeCode, host: "my-vm")
        remoteClaude.model = "claude-opus-5-5"
        remoteClaude.sessionKey = "claude:my-vm:cc-remote-1"
        remoteClaude.setPhase(.generating, at: t0 - 500, inFlightStartMs: t0 - 1_500)

        // Native Claude subagent inside remote Claude worker.
        var remoteClaudeSub = SpeedAgentState(id: "rc-sub", source: .claudeCode, host: "my-vm")
        remoteClaudeSub.model = "claude-sonnet-5"
        remoteClaudeSub.sessionKey = "claude:my-vm:cc-remote-1/agent-sub1"
        remoteClaudeSub.parentSessionKey = "claude:my-vm:cc-remote-1"
        remoteClaudeSub.setPhase(.idle, at: t0 - 3_000)

        for agent in [agCoordinator, codexWorker, codexNativeSub, remoteClaude, remoteClaudeSub] {
            engine.setAgent(agent)
        }

        let hostLineage = SpeedOrcaHostLineage(
            parentSessionCandidatesByChildSessionKey: [
                // Latest native ID is stale/unseen; second candidate matches active coordinator.
                "codex:local:cx-thread-1": ["antigravity:local:ag-native-newer-unseen", "antigravity:local:ag-native-active"],
                // Conflicting Orca entry for native subagent must NOT override native parentSessionKey.
                "codex:local:cx-sub-1": ["antigravity:local:ag-native-active"],
            ],
            parentSessionCandidatesByHomeRunId: [
                "run_host_1": ["antigravity:local:ag-native-active"],
            ],
            parentSessionCandidatesByPeerRunId: [
                "run_peer_1": ["antigravity:local:ag-native-active"],
            ],
            parentSessionCandidatesByConversationId: [
                "peerconv_1": ["antigravity:local:ag-native-active"],
            ]
        )
        let remoteLinks: [String: [SpeedOrcaRemoteLink]] = [
            "my-vm": [
                SpeedOrcaRemoteLink(
                    host: "my-vm",
                    childNativeId: "cc-remote-1",
                    homeRunId: "run_host_1",
                    peerRunId: "run_peer_1",
                    conversationId: "peerconv_1"
                ),
            ],
        ]
        let lineageMap = SpeedOrcaLineageMap.build(host: hostLineage, remoteLinksByHost: remoteLinks)
        let snap = engine.snapshot(nowMs: t0, orcaLineage: lineageMap)

        let byId = Dictionary(uniqueKeysWithValues: snap.agents.map { ($0.id, $0) })
        #expect(snap.agents.count == 5, "retained idle coordinator pulled into visible tree")
        #expect(snap.agents.first?.id == "ag-root")
        #expect(byId["ag-root"]?.depth == 0 && byId["ag-root"]?.isSubagent == false)
        #expect(byId["cx-worker"]?.depth == 1 && byId["cx-worker"]?.parentSessionKey == "antigravity:local:ag-native-active")
        #expect(byId["cx-sub"]?.depth == 2 && byId["cx-sub"]?.parentSessionKey == "codex:local:cx-thread-1")
        #expect(byId["rc-worker"]?.depth == 1 && byId["rc-worker"]?.parentSessionKey == "antigravity:local:ag-native-active")
        #expect(byId["rc-sub"]?.depth == 2 && byId["rc-sub"]?.parentSessionKey == "claude:my-vm:cc-remote-1")
    }

    @Test("SpeedOrcaLineageReader reads local Orca DBs strictly read-only, excludes secrets, and attaches real scanLocalOnce tree")
    func localOrcaLineageReaderAndPrivacy() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MikoOrcaLineage-\(UUID().uuidString)", isDirectory: true)
        let orcaDir = tmpDir.appendingPathComponent("orca", isDirectory: true)
        let codexDir = tmpDir.appendingPathComponent("codex", isDirectory: true)
        let agDir = tmpDir.appendingPathComponent("agy/hash01/conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: orcaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: codexDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: agDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let secret = "ORCA-SECRET-SENTINEL-999"
        let agNative = "11111111-1111-1111-1111-111111111111"
        let cxNative = "22222222-2222-2222-2222-222222222222"
        let dockChildNative = "33333333-3333-3333-3333-333333333333"

        // Create orchestration.db
        let orchPath = orcaDir.appendingPathComponent("orchestration.db").path
        var orchDB: OpaquePointer?
        #expect(sqlite3_open(orchPath, &orchDB) == SQLITE_OK)
        let orchDDL = """
        CREATE TABLE runs (id TEXT PRIMARY KEY, objective TEXT NOT NULL, coordinator_orca_session_id TEXT);
        CREATE TABLE dispatch_contexts (
            id TEXT PRIMARY KEY, run_id TEXT NOT NULL, assignee_orca_session_id TEXT,
            creator_orca_session_id TEXT, creator_dispatch_id TEXT, created_at TEXT NOT NULL
        );
        CREATE TABLE worker_dock_delegations (source TEXT NOT NULL, target TEXT NOT NULL, last_at INTEGER NOT NULL);
        CREATE TABLE remote_dispatches (
            dispatch_id TEXT PRIMARY KEY, task_id TEXT NOT NULL, conversation_id TEXT NOT NULL, run_id TEXT NOT NULL,
            creator_orca_session_id TEXT, created_at TEXT NOT NULL
        );
        CREATE TABLE remote_run_links (
            conversation_id TEXT PRIMARY KEY, run_id TEXT NOT NULL, peer_run_id TEXT, created_at TEXT NOT NULL
        );
        INSERT INTO runs VALUES ('run_1', '\(secret)', 'orca-parent');
        -- Self-bookkeeping row must be ignored
        INSERT INTO dispatch_contexts VALUES ('ctx_self', 'run_1', 'orca-parent', 'orca-parent', NULL, '2026-12-08 04:00:00');
        INSERT INTO dispatch_contexts VALUES ('ctx_1', 'run_1', 'orca-child-cx', 'orca-parent', NULL, '2026-12-08 04:01:00');
        INSERT INTO worker_dock_delegations VALUES ('orca-parent', 'orca-child-dock', 1796700000000);
        INSERT INTO remote_dispatches VALUES ('ctx_rem', 'task_rem', 'peerconv_99', 'run_1', 'orca-parent', '2026-12-08 04:02:00');
        INSERT INTO remote_run_links VALUES ('peerconv_99', 'run_1', 'peer_run_99', '2026-12-08 04:02:00');
        """
        #expect(sqlite3_exec(orchDB, orchDDL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(orchDB)

        // Create agent-session-domain.db with secret values in non-whitelisted JSON keys
        let sessPath = orcaDir.appendingPathComponent("agent-session-domain.db").path
        var sessDB: OpaquePointer?
        #expect(sqlite3_open(sessPath, &sessDB) == SQLITE_OK)
        let sessDDL = """
        CREATE TABLE agent_session_records (session_id TEXT PRIMARY KEY, record_json TEXT NOT NULL);
        INSERT INTO agent_session_records VALUES (
            'orca-parent',
            '{"provider":"antigravity","conversationName":"\(secret)","launchDirectory":"/\(secret)","providerHandleChain":[{"handle":{"agent":"antigravity","nativeId":"\(agNative)"}}]}'
        );
        INSERT INTO agent_session_records VALUES (
            'orca-child-cx',
            '{"provider":"codex","conversationName":"\(secret)","providerHandleChain":[{"handle":{"provider":"codex","threadId":"\(cxNative)"}}]}'
        );
        INSERT INTO agent_session_records VALUES (
            'orca-child-dock',
            '{"provider":"codex","conversationName":"\(secret)","providerHandleChain":[{"handle":{"provider":"codex","threadId":"\(dockChildNative)"}}]}'
        );
        """
        #expect(sqlite3_exec(sessDB, sessDDL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(sessDB)

        // Create real Antigravity conversation DB + Codex JSONL for end-to-end scanLocalOnce
        let nowSec = UInt64(Date().timeIntervalSince1970)
        let agDbPath = agDir.appendingPathComponent("\(agNative).db").path
        var agDB: OpaquePointer?
        #expect(sqlite3_open(agDbPath, &agDB) == SQLITE_OK)
        let agDDL = """
        CREATE TABLE steps (idx INTEGER PRIMARY KEY, step_type INTEGER, status INTEGER, metadata BLOB);
        CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB, size INTEGER);
        CREATE TABLE executor_metadata (idx INTEGER PRIMARY KEY, data BLOB);
        CREATE TABLE trajectory_metadata_blob (id TEXT PRIMARY KEY, data BLOB);
        """
        #expect(sqlite3_exec(agDB, agDDL, nil, nil, nil) == SQLITE_OK)
        let step1 = pbBytes(field: 1, data: pbTimestamp(seconds: nowSec - 8))
            + pbBytes(field: 7, data: pbTimestamp(seconds: nowSec - 6))
            + pbBytes(field: 9, data: pbVarint(field: 3, value: 120) + pbString(field: 11, value: "ag-turn-1"))
        let gen0 = pbBytes(field: 1, data: pbString(field: 19, value: "gemini-4-neon") + pbString(field: 21, value: "Gemini 4 Neon (XHigh)"))
            + pbVarint(field: 2, value: 1)
        insertBlob(db: agDB!, sql: "INSERT INTO steps VALUES (1, 15, 3, ?)", blob: step1)
        insertBlob(db: agDB!, sql: "INSERT INTO gen_metadata VALUES (0, ?, \(gen0.count))", blob: gen0)
        sqlite3_close(agDB)

        let iso = ISO8601DateFormatter()
        let tStart = iso.string(from: Date(timeIntervalSince1970: Double(nowSec - 3)))
        let tEnd = iso.string(from: Date(timeIntervalSince1970: Double(nowSec - 1)))
        let codexLines = [
            #"{"timestamp":"\#(tStart)","type":"session_meta","payload":{"id":"\#(cxNative)"}}"#,
            #"{"timestamp":"\#(tStart)","type":"turn_context","payload":{"model":"gpt-6.2-sol","effort":"xhigh"}}"#,
            #"{"timestamp":"\#(tStart)","type":"event_msg","payload":{"type":"user_message"}}"#,
            #"{"timestamp":"\#(tEnd)","type":"token_usage_record","payload":{"response_id":"r1","model":"gpt-6.2-sol","usage":{"output_tokens":90}}}"#,
        ].joined(separator: "\n") + "\n"
        try Data(codexLines.utf8).write(to: codexDir.appendingPathComponent("rollout.jsonl"))

        let cfg = SpeedMonitorConfig(
            enabledSources: [.antigravity, .codex],
            codexRoots: [codexDir.path],
            antigravityRoots: [tmpDir.appendingPathComponent("agy").path],
            orcaDataDir: orcaDir.path
        )
        let monitor = SpeedMonitor { _ in }
        let snap = monitor.scanLocalOnce(config: cfg, nowMs: Int64(nowSec) * 1000)

        #expect(snap.agents.count == 2)
        #expect(snap.agents[0].model == "gemini-4-neon" && snap.agents[0].depth == 0)
        #expect(snap.agents[1].model == "gpt-6.2-sol" && snap.agents[1].depth == 1 && snap.agents[1].isSubagent)
        #expect(snap.agents[1].parentSessionKey == "antigravity:local:\(agNative)")

        // Verify strictly read-only: no WAL/SHM created on either Orca DB.
        #expect(!FileManager.default.fileExists(atPath: orchPath + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: orchPath + "-shm"))
        #expect(!FileManager.default.fileExists(atPath: sessPath + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: sessPath + "-shm"))

        // Verify reader output directly for dock delegation, remote mappings, and zero secret leakage.
        let reader = SpeedOrcaLineageReader(orcaDataDir: orcaDir.path)
        #expect(reader.refreshIfNeeded())
        #expect(!reader.refreshIfNeeded(), "second call with unchanged signature is a no-op")
        let lineage = reader.currentLineage
        #expect(lineage.parentSessionCandidatesByChildSessionKey["codex:local:\(dockChildNative)"] == ["antigravity:local:\(agNative)"])
        #expect(lineage.parentSessionCandidatesByHomeRunId["run_1"] == ["antigravity:local:\(agNative)"])
        #expect(lineage.parentSessionCandidatesByPeerRunId["peer_run_99"] == ["antigravity:local:\(agNative)"])
        #expect(lineage.parentSessionCandidatesByConversationId["peerconv_99"] == ["antigravity:local:\(agNative)"])
        #expect(!String(reflecting: lineage).contains(secret))
        #expect(!String(reflecting: snap).contains(secret))

        // Verify WAL-without-SHM guard waits without creating SHM.
        try Data("fake-wal".utf8).write(to: URL(fileURLWithPath: orchPath + "-wal"))
        let guardedReader = SpeedOrcaLineageReader(orcaDataDir: orcaDir.path)
        #expect(!guardedReader.refreshIfNeeded())
        #expect(guardedReader.currentLineage == .empty)
        #expect(!FileManager.default.fileExists(atPath: orchPath + "-shm"))
    }

    private func readPipeUntil(_ handle: FileHandle, contains marker: String, timeout: TimeInterval) -> String {
        let fd = handle.fileDescriptor
        var collected = Data()
        var buffer = [UInt8](repeating: 0, count: 8192)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let remainingMs = max(1, Int32(min(500, deadline.timeIntervalSinceNow * 1000)))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ready = poll(&pfd, 1, remainingMs)
            if ready < 0 {
                if errno == EINTR { continue }
                break
            }
            if ready == 0 { continue }
            let n = read(fd, &buffer, buffer.count)
            if n <= 0 {
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                break
            }
            collected.append(contentsOf: buffer[0..<n])
            let text = String(decoding: collected, as: UTF8.self)
            if text.contains(marker) {
                return text
            }
        }
        return String(decoding: collected, as: UTF8.self)
    }

    @Test("Remote SSH python tailer emits whitelisted Orca lineage links without leaking sensitive fields")
    func remotePythonScriptEmitsOrcaLineage() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MikoRemoteOrca-\(UUID().uuidString)", isDirectory: true)
        let projectsDir = tmpDir.appendingPathComponent("projects/demo", isDirectory: true)
        let remoteOrcaDir = tmpDir.appendingPathComponent("remote-orca", isDirectory: true)
        try FileManager.default.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteOrcaDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let secret = "REMOTE-ORCA-SECRET-777"
        let claudeSessionUUID = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee"

        // Synthetic remote orchestration.db + agent-session-domain.db
        var orchDB: OpaquePointer?
        #expect(sqlite3_open(remoteOrcaDir.appendingPathComponent("orchestration.db").path, &orchDB) == SQLITE_OK)
        let orchDDL = """
        CREATE TABLE runs (id TEXT PRIMARY KEY, objective TEXT NOT NULL, coordinator_orca_session_id TEXT);
        CREATE TABLE peer_runs (run_id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, home_run_id TEXT NOT NULL, home_label TEXT NOT NULL);
        CREATE TABLE dispatch_contexts (
            id TEXT PRIMARY KEY, task_id TEXT, run_id TEXT NOT NULL, assignee_orca_session_id TEXT,
            creator_orca_session_id TEXT, creator_dispatch_id TEXT, created_at TEXT NOT NULL
        );
        INSERT INTO runs VALUES ('peer_run_42', '\(secret)', NULL);
        INSERT INTO peer_runs VALUES ('peer_run_42', 'peerconv_42', 'home_run_42', '\(secret)');
        INSERT INTO dispatch_contexts VALUES ('ctx_r1', 'task_r1', 'peer_run_42', 'remote-orca-sess-1', NULL, NULL, '2026-12-08 04:05:00');
        """
        #expect(sqlite3_exec(orchDB, orchDDL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(orchDB)

        var sessDB: OpaquePointer?
        #expect(sqlite3_open(remoteOrcaDir.appendingPathComponent("agent-session-domain.db").path, &sessDB) == SQLITE_OK)
        let sessDDL = """
        CREATE TABLE agent_session_records (session_id TEXT PRIMARY KEY, record_json TEXT NOT NULL);
        INSERT INTO agent_session_records VALUES (
            'remote-orca-sess-1',
            '{"provider":"claude","conversationName":"\(secret)","providerHandleChain":[{"handle":{"provider":"claude","sessionId":"\(claudeSessionUUID)"}}]}'
        );
        """
        #expect(sqlite3_exec(sessDB, sessDDL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(sessDB)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-u", "-c", SpeedRemoteSSHCollector.remotePythonScriptForTesting, projectsDir.path]
        var env = ProcessInfo.processInfo.environment
        env["ORCA_DATA_DIR"] = remoteOrcaDir.path
        proc.environment = env
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        let output = readPipeUntil(outPipe.fileHandleForReading, contains: "O_COMMIT", timeout: 15.0)
        proc.terminate()
        proc.waitUntilExit()

        #expect(!output.contains(secret))
        let orcaLine = try #require(output.split(separator: "\n").first { $0.hasPrefix("O\t") })
        let payload = Data(orcaLine.dropFirst(2).utf8)
        let decoded = try #require(SpeedOrcaRemoteLink.decode(from: payload, host: "claude-vm"))
        #expect(decoded.childNativeId == claudeSessionUUID)
        #expect(decoded.dispatchId == "ctx_r1")
        #expect(decoded.taskId == "task_r1")
        #expect(decoded.homeRunId == "home_run_42")
        #expect(decoded.peerRunId == "peer_run_42")
        #expect(decoded.conversationId == "peerconv_42")
        #expect(decoded.parentNativeIds.isEmpty)
        #expect(!decoded.hasUnseenInternalParent)
    }

    @Test("Multi-creator shared remote run/conversation uses exact per-dispatch parent and refuses ambiguous fallback")
    func multiCreatorRemoteDispatchIsolation() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MikoMultiCreator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var orchDB: OpaquePointer?
        #expect(sqlite3_open(tmpDir.appendingPathComponent("orchestration.db").path, &orchDB) == SQLITE_OK)
        let orchDDL = """
        CREATE TABLE runs (id TEXT PRIMARY KEY, objective TEXT NOT NULL, coordinator_orca_session_id TEXT);
        CREATE TABLE dispatch_contexts (
            id TEXT PRIMARY KEY, run_id TEXT NOT NULL, assignee_orca_session_id TEXT,
            creator_orca_session_id TEXT, creator_dispatch_id TEXT, created_at TEXT NOT NULL
        );
        CREATE TABLE remote_dispatches (
            dispatch_id TEXT PRIMARY KEY, task_id TEXT NOT NULL, conversation_id TEXT NOT NULL, run_id TEXT NOT NULL,
            creator_orca_session_id TEXT, created_at TEXT NOT NULL
        );
        CREATE TABLE remote_run_links (
            conversation_id TEXT PRIMARY KEY, run_id TEXT NOT NULL, peer_run_id TEXT, created_at TEXT NOT NULL
        );
        INSERT INTO runs VALUES ('run_shared', 'o', 'orca-A');
        INSERT INTO remote_dispatches VALUES ('ctx_early', 'task_early', 'peerconv_shared', 'run_shared', 'orca-A', '2026-12-08 01:00:00');
        INSERT INTO remote_dispatches VALUES ('ctx_late', 'task_late', 'peerconv_shared', 'run_shared', 'orca-B', '2026-12-08 04:05:00');
        INSERT INTO remote_run_links VALUES ('peerconv_shared', 'run_shared', 'peer_run_shared', '2026-12-08 01:00:00');
        """
        #expect(sqlite3_exec(orchDB, orchDDL, nil, nil, nil) == SQLITE_OK)
        // Push ctx_early beyond LIMIT 100 with 105 unrelated newer dispatches; full-table aggregation MUST still detect ambiguity.
        for i in 0..<105 {
            let filler = String(
                format: "INSERT INTO remote_dispatches VALUES ('ctx_fill_%03d', 'task_fill_%03d', 'peerconv_other', 'run_other', 'orca-B', '2026-12-08 03:%02d:%02d');",
                i, i, i / 60, i % 60
            )
            #expect(sqlite3_exec(orchDB, filler, nil, nil, nil) == SQLITE_OK)
        }
        sqlite3_close(orchDB)

        var sessDB: OpaquePointer?
        #expect(sqlite3_open(tmpDir.appendingPathComponent("agent-session-domain.db").path, &sessDB) == SQLITE_OK)
        let sessDDL = """
        CREATE TABLE agent_session_records (session_id TEXT PRIMARY KEY, record_json TEXT NOT NULL);
        INSERT INTO agent_session_records VALUES ('orca-A', '{"provider":"antigravity","providerHandleChain":[{"handle":{"agent":"antigravity","nativeId":"ag-A"}}]}');
        INSERT INTO agent_session_records VALUES ('orca-B', '{"provider":"codex","providerHandleChain":[{"handle":{"provider":"codex","threadId":"cx-B"}}]}');
        """
        #expect(sqlite3_exec(sessDB, sessDDL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(sessDB)

        let reader = SpeedOrcaLineageReader(orcaDataDir: tmpDir.path)
        #expect(reader.refreshIfNeeded())
        let host = reader.currentLineage
        #expect(host.parentSessionCandidatesByRemoteDispatchId["ctx_late"] == ["codex:local:cx-B"])
        // Even though ctx_early was pushed past LIMIT 100, task_early still uniquely belongs to orca-A
        // and shared run/conversation/peer_run MUST stay omitted (never misattaching early worker to orca-B).
        #expect(host.parentSessionCandidatesByRemoteTaskId["task_early"] == ["antigravity:local:ag-A"])
        #expect(host.parentSessionCandidatesByHomeRunId["run_shared"] == nil)
        #expect(host.parentSessionCandidatesByConversationId["peerconv_shared"] == nil)
        #expect(host.parentSessionCandidatesByPeerRunId["peer_run_shared"] == nil)

        let map = SpeedOrcaLineageMap.build(host: host, remoteLinksByHost: [
            "claude-vm": [
                SpeedOrcaRemoteLink(host: "claude-vm", childNativeId: "cc-early", dispatchId: "ctx_early", taskId: "task_early", homeRunId: "run_shared", peerRunId: "peer_run_shared", conversationId: "peerconv_shared"),
                SpeedOrcaRemoteLink(host: "claude-vm", childNativeId: "cc-late", dispatchId: "ctx_late", taskId: "task_late", homeRunId: "run_shared", peerRunId: "peer_run_shared", conversationId: "peerconv_shared"),
                SpeedOrcaRemoteLink(host: "claude-vm", childNativeId: "cc-ambig", dispatchId: "ctx_early", homeRunId: "run_shared", peerRunId: "peer_run_shared", conversationId: "peerconv_shared"),
            ],
        ])
        let available: Set<String> = ["antigravity:local:ag-A", "codex:local:cx-B"]
        #expect(map.resolveParent(forChildSessionKey: "claude:claude-vm:cc-early", availableSessionKeys: available) == "antigravity:local:ag-A")
        #expect(map.resolveParent(forChildSessionKey: "claude:claude-vm:cc-late", availableSessionKeys: available) == "codex:local:cx-B")
        #expect(map.resolveParent(forChildSessionKey: "claude:claude-vm:cc-ambig", availableSessionKeys: available) == nil)
    }

    @Test("Remote Python handles read-only WAL DBs with zero disk writes, 17+ parent chains, self-dispatch+dock precedence, unseen parents, and newline-ID rejection")
    func remotePythonEdgeCasesAndZeroWriteWAL() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MikoRemoteEdge-\(UUID().uuidString)", isDirectory: true)
        let projectsDir = tmpDir.appendingPathComponent("projects", isDirectory: true)
        let remoteOrcaDir = tmpDir.appendingPathComponent("remote-orca", isDirectory: true)
        let isolatedTmpDir = tmpDir.appendingPathComponent("isolated-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: projectsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: remoteOrcaDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: isolatedTmpDir, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: remoteOrcaDir.path)
            try? FileManager.default.removeItem(at: tmpDir)
        }

        let orchPath = remoteOrcaDir.appendingPathComponent("orchestration.db").path
        let sessPath = remoteOrcaDir.appendingPathComponent("agent-session-domain.db").path

        var orchDB: OpaquePointer?
        #expect(sqlite3_open(orchPath, &orchDB) == SQLITE_OK)
        defer { if let orchDB { sqlite3_close(orchDB) } }
        let orchDDL = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE runs (id TEXT PRIMARY KEY, objective TEXT NOT NULL, coordinator_orca_session_id TEXT);
        CREATE TABLE peer_runs (run_id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, home_run_id TEXT NOT NULL);
        CREATE TABLE dispatch_contexts (
            id TEXT PRIMARY KEY, task_id TEXT, run_id TEXT NOT NULL, assignee_orca_session_id TEXT,
            creator_orca_session_id TEXT, creator_dispatch_id TEXT, created_at TEXT NOT NULL
        );
        CREATE TABLE worker_dock_delegations (source TEXT NOT NULL, target TEXT NOT NULL, last_at INTEGER NOT NULL);
        INSERT INTO runs VALUES ('peer_run_1', 'obj', NULL);
        INSERT INTO peer_runs VALUES ('peer_run_1', 'peerconv_1', 'home_run_1');
        -- Child 1: internal Claude parent with 17 rotated native IDs [p0..p16]
        INSERT INTO dispatch_contexts VALUES ('ctx_c1', 'task_c1', 'peer_run_1', 'sess-c1', 'sess-p', NULL, '2026-12-08 04:01:00');
        -- Child 2: known non-Claude internal parent inside a peer_run -> must stay unseenParent (NOT attach to host home_run_1)
        INSERT INTO dispatch_contexts VALUES ('ctx_c2', 'task_c2', 'peer_run_1', 'sess-c2', 'sess-nonclaude-parent', NULL, '2026-12-08 04:02:00');
        -- Child 3: self-bookkeeping row in dispatch_contexts PLUS a real worker_dock_delegations parent -> dock parent MUST win!
        INSERT INTO dispatch_contexts VALUES ('ctx_c3_self', 'task_c3', 'peer_run_1', 'sess-c3', 'sess-c3', NULL, '2026-12-08 04:04:00');
        INSERT INTO worker_dock_delegations VALUES ('sess-p', 'sess-c3', 1796700000000);
        -- Child 4: ID with trailing newline must be rejected
        INSERT INTO dispatch_contexts VALUES ('ctx_c4', 'task_c4', 'peer_run_1', 'sess-c4', 'sess-p', NULL, '2026-12-08 04:03:00');
        """
        #expect(sqlite3_exec(orchDB, orchDDL, nil, nil, nil) == SQLITE_OK)

        // Build a 17-entry parent handle chain (p0..p16) with launchDirectory on p0.
        let parentChainEntries = (0...16).map { i -> String in
            let extra = i == 0 ? ",\"launchDirectory\":\"/TOP-SECRET-DIR\"" : ""
            let sid = i == 0 ? "p0-visible" : "p\(i)-newer"
            return "{\"handle\":{\"provider\":\"claude\",\"sessionId\":\"\(sid)\"\(extra)}}"
        }.joined(separator: ",")

        var sessDB: OpaquePointer?
        #expect(sqlite3_open(sessPath, &sessDB) == SQLITE_OK)
        defer { if let sessDB { sqlite3_close(sessDB) } }
        let sessDDL = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE agent_session_records (session_id TEXT PRIMARY KEY, record_json TEXT NOT NULL);
        INSERT INTO agent_session_records VALUES ('sess-p', '{"provider":"claude","providerHandleChain":[\(parentChainEntries)]}');
        INSERT INTO agent_session_records VALUES ('sess-c1', '{"provider":"claude","providerHandleChain":[{"handle":{"provider":"claude","sessionId":"c1-child"}}]}');
        INSERT INTO agent_session_records VALUES ('sess-c2', '{"provider":"claude","providerHandleChain":[{"handle":{"provider":"claude","sessionId":"c2-unseen-parent"}}]}');
        INSERT INTO agent_session_records VALUES ('sess-nonclaude-parent', '{"provider":"codex","providerHandleChain":[{"handle":{"provider":"codex","threadId":"cx-internal"}}]}');
        INSERT INTO agent_session_records VALUES ('sess-c3', '{"provider":"claude","providerHandleChain":[{"handle":{"provider":"claude","sessionId":"c3-dock-child"}}]}');
        INSERT INTO agent_session_records VALUES ('sess-c4', '{"provider":"claude","providerHandleChain":[{"handle":{"provider":"claude","sessionId":"c4-bad\\n"}}]}');
        """
        #expect(sqlite3_exec(sessDB, sessDDL, nil, nil, nil) == SQLITE_OK)

        // 1. WAL + SHM in read-only dir: reads uncheckpointed WAL rows with ZERO temp files written to TMPDIR!
        let filesBefore = try FileManager.default.contentsOfDirectory(atPath: remoteOrcaDir.path).sorted()
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: remoteOrcaDir.path)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-u", "-c", SpeedRemoteSSHCollector.remotePythonScriptForTesting, projectsDir.path]
        var env = ProcessInfo.processInfo.environment
        env["ORCA_DATA_DIR"] = remoteOrcaDir.path
        env["TMPDIR"] = isolatedTmpDir.path
        proc.environment = env
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = FileHandle.nullDevice
        try proc.run()

        let output = readPipeUntil(outPipe.fileHandleForReading, contains: "O_COMMIT", timeout: 15.0)
        proc.terminate()
        proc.waitUntilExit()

        #expect(try FileManager.default.contentsOfDirectory(atPath: remoteOrcaDir.path).sorted() == filesBefore, "zero files created in Orca dir")
        #expect(try FileManager.default.contentsOfDirectory(atPath: isolatedTmpDir.path).isEmpty, "zero temp DB/WAL files written to disk")

        #expect(!output.contains("TOP-SECRET-DIR"))
        #expect(!output.contains("c4-bad"), "trailing-newline ID rejected before emission")

        let links = output.split(separator: "\n")
            .filter { $0.hasPrefix("O\t") }
            .compactMap { SpeedOrcaRemoteLink.decode(from: Data($0.dropFirst(2).utf8), host: "vm") }
        let byChild = Dictionary(uniqueKeysWithValues: links.map { ($0.childNativeId, $0) })

        // Child 1 gets ALL 17 parent IDs (p16..p0) so the 17th entry p0-visible still attaches!
        #expect(byChild["c1-child"]?.parentNativeIds.count == 17)
        #expect(byChild["c1-child"]?.parentNativeIds.last == "p0-visible")
        // Child 2 preserves unseenParent and drops host home_run_1 so it never misattaches to host grandparent!
        #expect(byChild["c2-unseen-parent"]?.hasUnseenInternalParent == true)
        #expect(byChild["c2-unseen-parent"]?.homeRunId == nil)
        // Child 3 ignores self-dispatch bookkeeping row and resolves real worker_dock_delegations parent!
        #expect(byChild["c3-dock-child"]?.parentNativeIds.last == "p0-visible")
        #expect(byChild["c3-dock-child"]?.homeRunId == nil)
        #expect(byChild["c4-bad"] == nil)

        // 2. WAL without SHM in a WRITABLE dir: must NOT create -shm or any temp files.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: remoteOrcaDir.path)
        try? FileManager.default.removeItem(atPath: orchPath + "-shm")
        try? FileManager.default.removeItem(atPath: sessPath + "-shm")
        let noShmBefore = try FileManager.default.contentsOfDirectory(atPath: remoteOrcaDir.path).sorted()
        let proc2 = Process()
        proc2.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc2.arguments = ["-u", "-c", SpeedRemoteSSHCollector.remotePythonScriptForTesting, projectsDir.path]
        proc2.environment = env
        let outPipe2 = Pipe()
        proc2.standardOutput = outPipe2
        proc2.standardError = FileHandle.nullDevice
        try proc2.run()
        _ = readPipeUntil(outPipe2.fileHandleForReading, contains: "READY", timeout: 15.0)
        usleep(200_000)
        proc2.terminate()
        proc2.waitUntilExit()
        #expect(try FileManager.default.contentsOfDirectory(atPath: remoteOrcaDir.path).sorted() == noShmBefore, "never creates -shm in writable dir")
        #expect(try FileManager.default.contentsOfDirectory(atPath: isolatedTmpDir.path).isEmpty, "never writes temp files to disk")

        // Verify SpeedEngine attaches c1 & c3 under visible p0 (17th entry!) while keeping c2 an orphan subagent!
        let hostLineage = SpeedOrcaHostLineage(
            parentSessionCandidatesByHomeRunId: ["home_run_1": ["antigravity:local:host-grandparent"]]
        )
        let lineageMap = SpeedOrcaLineageMap.build(host: hostLineage, remoteLinksByHost: ["vm": links])
        let nowMs: Int64 = 1_700_000_000_000
        var engine = SpeedEngine()
        var hostGrand = SpeedAgentState(id: "host-g", source: .antigravity)
        hostGrand.sessionKey = "antigravity:local:host-grandparent"
        hostGrand.setPhase(.idle, at: nowMs - 1_000)
        var p0 = SpeedAgentState(id: "p0", source: .claudeCode, host: "vm")
        p0.sessionKey = "claude:vm:p0-visible"
        p0.setPhase(.idle, at: nowMs - 1_000)
        var c1 = SpeedAgentState(id: "c1", source: .claudeCode, host: "vm")
        c1.sessionKey = "claude:vm:c1-child"
        c1.setPhase(.generating, at: nowMs - 500, inFlightStartMs: nowMs - 1_000)
        var c2 = SpeedAgentState(id: "c2", source: .claudeCode, host: "vm")
        c2.sessionKey = "claude:vm:c2-unseen-parent"
        c2.setPhase(.idle, at: nowMs - 500)
        var c3 = SpeedAgentState(id: "c3", source: .claudeCode, host: "vm")
        c3.sessionKey = "claude:vm:c3-dock-child"
        c3.setPhase(.idle, at: nowMs - 500)
        for a in [hostGrand, p0, c1, c2, c3] { engine.setAgent(a) }

        let snap = engine.snapshot(nowMs: nowMs, orcaLineage: lineageMap)
        let agentsById = Dictionary(uniqueKeysWithValues: snap.agents.map { ($0.id, $0) })
        #expect(agentsById["c1"]?.depth == 1 && agentsById["c1"]?.parentSessionKey == "claude:vm:p0-visible")
        #expect(agentsById["c3"]?.depth == 1 && agentsById["c3"]?.parentSessionKey == "claude:vm:p0-visible")
        #expect(agentsById["c2"]?.depth == 0 && agentsById["c2"]?.isSubagent == true)
        #expect(agentsById["c2"]?.parentSessionKey != "antigravity:local:host-grandparent")

        // Verify ownership update on same host overwrites stale prior parent cleanly.
        let updatedLinks = [
            SpeedOrcaRemoteLink(host: "vm", childNativeId: "c1-child", parentNativeIds: ["p-new"]),
        ]
        let updatedMap = SpeedOrcaLineageMap.build(host: hostLineage, remoteLinksByHost: ["vm": updatedLinks])
        #expect(updatedMap.resolveParent(
            forChildSessionKey: "claude:vm:c1-child",
            availableSessionKeys: ["claude:vm:p0-visible", "claude:vm:p-new"]
        ) == "claude:vm:p-new")
    }

    @Test("Pane-created remote dispatch without creator_orca_session_id never misattaches to run coordinator")
    func paneCreatedRemoteDispatchStaysUnattached() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("MikoPaneCreator-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        var orchDB: OpaquePointer?
        #expect(sqlite3_open(tmpDir.appendingPathComponent("orchestration.db").path, &orchDB) == SQLITE_OK)
        let orchDDL = """
        CREATE TABLE runs (
            id TEXT PRIMARY KEY, objective TEXT NOT NULL,
            coordinator_orca_session_id TEXT, coordinator_pane_key TEXT, coordinator_handle TEXT
        );
        CREATE TABLE dispatch_contexts (
            id TEXT PRIMARY KEY, run_id TEXT NOT NULL, assignee_orca_session_id TEXT,
            creator_orca_session_id TEXT, creator_dispatch_id TEXT, creator_pane_key TEXT, creator_handle TEXT, created_at TEXT NOT NULL
        );
        CREATE TABLE remote_dispatches (
            dispatch_id TEXT PRIMARY KEY, task_id TEXT NOT NULL, conversation_id TEXT NOT NULL, run_id TEXT NOT NULL,
            creator_orca_session_id TEXT, creator_pane_key TEXT, creator_handle TEXT, created_at TEXT NOT NULL
        );
        CREATE TABLE remote_run_links (
            conversation_id TEXT PRIMARY KEY, run_id TEXT NOT NULL, peer_run_id TEXT, created_at TEXT NOT NULL
        );
        INSERT INTO runs VALUES ('run_pane', 'o', 'orca-A', 'pane-coord', NULL);
        -- Known coordinator A dispatch
        INSERT INTO remote_dispatches VALUES ('ctx_coord', 'task_coord', 'peerconv_pane', 'run_pane', 'orca-A', NULL, NULL, '2026-12-08 04:00:00');
        -- Non-structured pane dispatch: creator_orca_session_id is NULL while creator_pane_key belongs to another pane!
        INSERT INTO remote_dispatches VALUES ('ctx_other_pane', 'task_other_pane', 'peerconv_pane', 'run_pane', NULL, 'pane-other', NULL, '2026-12-08 04:01:00');
        INSERT INTO remote_run_links VALUES ('peerconv_pane', 'run_pane', 'peer_run_pane', '2026-12-08 04:00:00');
        """
        #expect(sqlite3_exec(orchDB, orchDDL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(orchDB)

        var sessDB: OpaquePointer?
        #expect(sqlite3_open(tmpDir.appendingPathComponent("agent-session-domain.db").path, &sessDB) == SQLITE_OK)
        let sessDDL = """
        CREATE TABLE agent_session_records (session_id TEXT PRIMARY KEY, record_json TEXT NOT NULL);
        INSERT INTO agent_session_records VALUES ('orca-A', '{"provider":"antigravity","providerHandleChain":[{"handle":{"agent":"antigravity","nativeId":"ag-A"}}]}');
        """
        #expect(sqlite3_exec(sessDB, sessDDL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(sessDB)

        let reader = SpeedOrcaLineageReader(orcaDataDir: tmpDir.path)
        #expect(reader.refreshIfNeeded())
        let host = reader.currentLineage
        // Coordinator's own dispatch still resolves to orca-A.
        #expect(host.parentSessionCandidatesByRemoteDispatchId["ctx_coord"] == ["antigravity:local:ag-A"])
        // Other pane's dispatch MUST NOT fall back to orca-A directly, AND shared run/conversation/peer_run MUST be ambiguous!
        #expect(host.parentSessionCandidatesByRemoteDispatchId["ctx_other_pane"] == nil)
        #expect(host.parentSessionCandidatesByRemoteTaskId["task_other_pane"] == nil)
        #expect(host.parentSessionCandidatesByHomeRunId["run_pane"] == nil)
        #expect(host.parentSessionCandidatesByConversationId["peerconv_pane"] == nil)
        #expect(host.parentSessionCandidatesByPeerRunId["peer_run_pane"] == nil)

        let map = SpeedOrcaLineageMap.build(host: host, remoteLinksByHost: [
            "claude-vm": [
                SpeedOrcaRemoteLink(host: "claude-vm", childNativeId: "cc-coord", dispatchId: "ctx_coord", taskId: "task_coord", homeRunId: "run_pane", peerRunId: "peer_run_pane", conversationId: "peerconv_pane"),
                SpeedOrcaRemoteLink(host: "claude-vm", childNativeId: "cc-other", dispatchId: "ctx_other_pane", taskId: "task_other_pane", homeRunId: "run_pane", peerRunId: "peer_run_pane", conversationId: "peerconv_pane"),
            ],
        ])
        let available: Set<String> = ["antigravity:local:ag-A"]
        #expect(map.resolveParent(forChildSessionKey: "claude:claude-vm:cc-coord", availableSessionKeys: available) == "antigravity:local:ag-A")
        #expect(map.resolveParent(forChildSessionKey: "claude:claude-vm:cc-other", availableSessionKeys: available) == nil)
    }

    @Test("Remote Python WAL in-memory merger strips WAL header on empty/header-only WAL and seqlock rejects mid-read WAL restart")
    func remotePythonWalHeaderStripAndSeqlock() throws {
        // Extract helper definitions before `emit("READY")` from remotePythonScriptForTesting and exercise them directly.
        let fullScript = SpeedRemoteSSHCollector.remotePythonScriptForTesting
        let marker = "\nemit(\"READY\")"
        let prefixRange = try #require(fullScript.range(of: marker))
        let defsOnly = String(fullScript[..<prefixRange.lowerBound])

        let harness = defsOnly + #"""
import tempfile, shutil
d = tempfile.mkdtemp()
try:
    dbp = os.path.join(d, "t.db")
    c = sqlite3.connect(dbp)
    c.execute("PRAGMA journal_mode=WAL")
    c.execute("CREATE TABLE t (k TEXT PRIMARY KEY, v TEXT)")
    c.execute("INSERT INTO t VALUES ('x', 'A')")
    c.commit()
    c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
    # Now main db has WAL header (2,2) and checkpointed row ('x','A'), while -wal is 0 bytes!
    db_bytes = read_ro_bytes(dbp, MAX_INMEM_WAL_DB)
    assert db_bytes[18] == 2 and db_bytes[19] == 2, "expected WAL header"

    # 1a. 0-byte WAL must strip WAL header bytes to (1,1)
    m_empty = merge_wal_bytes(db_bytes, b"")
    assert m_empty[18] == 1 and m_empty[19] == 1

    # 1b. Header-only WAL (32 bytes, 0 committed frames) must also strip WAL header bytes to (1,1)
    c.execute("INSERT INTO t VALUES ('y', 'uncommitted-check')")
    c.commit()
    wal_full = read_ro_bytes(dbp + "-wal", MAX_INMEM_WAL_DB)
    assert len(wal_full) > 32
    m_hdr_only = merge_wal_bytes(db_bytes, wal_full[:32])
    assert m_hdr_only[18] == 1 and m_hdr_only[19] == 1

    # 1c. Full WAL merge overlays committed frames and sets header (1,1)
    m_full = merge_wal_bytes(db_bytes, wal_full)
    assert m_full[18] == 1 and m_full[19] == 1

    # 2. Simulate deserialize + seqlock rejecting a mid-read checkpoint/WAL-restart race (A/X -> B/X -> B/Y)
    orig_read_ro_bytes = read_ro_bytes
    calls = {"n": 0}
    def racing_read_ro_bytes(p, limit):
        data = orig_read_ro_bytes(p, limit)
        calls["n"] += 1
        if calls["n"] == 1:
            # Right after reading pre-checkpoint main db, writer checkpoints B/X and starts new WAL with B/Y!
            c.execute("UPDATE t SET v = 'B' WHERE k = 'x'")
            c.commit()
            c.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            c.execute("INSERT INTO t VALUES ('z', 'Y')")
            c.commit()
        return data
    read_ro_bytes = racing_read_ro_bytes

    class FakeDeserConn:
        def deserialize(self, data): pass
        def execute(self, sql): pass
    orig_conn_cls = sqlite3.Connection
    # Inject a fake deserialize attribute check via subclass wrapper on sqlite3
    class FakeSQLite:
        Connection = FakeDeserConn
        connect = staticmethod(lambda *a, **kw: FakeDeserConn())
    orig_sqlite = sqlite3
    sqlite3 = FakeSQLite
    try:
        res = open_ro_db(dbp, db_sig(dbp))
        assert res is None, f"seqlock must reject mid-read checkpoint/WAL restart, got {res}"
    finally:
        sqlite3 = orig_sqlite
        read_ro_bytes = orig_read_ro_bytes
    c.close()
    print("WAL_SEQLOCK_OK")
finally:
    shutil.rmtree(d, ignore_errors=True)
"""#

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("MikoWalTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-u", "-c", harness, tmpRoot.path]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let stdoutText = String(decoding: outPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderrText = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        #expect(proc.terminationStatus == 0, "harness failed: \(stderrText)")
        #expect(stdoutText.contains("WAL_SEQLOCK_OK"))
    }

    @Test("SSH collector exiting after pipe EOF never crashes on closed FileHandle")
    func sshExitAfterPipeEOFDoesNotCrash() async throws {
        // Connect to a closed local port so /usr/bin/ssh emits stderr, hits EOF on stdout/stderr, and exits.
        let host = SpeedRemoteHostConfig(
            name: "closed-local",
            destination: "127.0.0.1",
            port: 1,
            enabled: true
        )
        let queue = DispatchQueue(label: "MikoPet.SSHExitTest")
        let disconnected = OSAllocatedUnfairLock<SpeedRemoteHostStatus?>(initialState: nil)
        let collector = SpeedRemoteSSHCollector(
            config: host,
            hostName: host.name,
            queue: queue,
            onLines: { _ in },
            onStatus: { status in
                if case .disconnected = status {
                    disconnected.withLock { $0 = status }
                }
            }
        )
        queue.sync { collector.startOnQueue() }
        defer { queue.sync { collector.stopOnQueue() } }

        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            if disconnected.withLock({ $0 != nil }) { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        let status = disconnected.withLock { $0 }
        #expect(status != nil, "collector must report structured disconnect without crashing")
    }
}
