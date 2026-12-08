import Foundation
import MikoSpeedCore

/// Runs a small Claude Code tailer over an explicitly configured, already trusted SSH host.
final class SpeedRemoteSSHCollector: @unchecked Sendable {
    private static let retryDelays: [TimeInterval] = [5, 10, 20, 30]
    private static let maxProtocolLine = 16 * 1024

    private static let remotePythonScript = #"""
import json, os, re, stat, sys, time

root = os.path.expanduser(sys.argv[1])
WINDOW = 2100.0
EVICT = 2400.0
MAX_INIT = 4 * 1024 * 1024
MAX_LINE = 2 * 1024 * 1024
INIT_PPID = os.getppid()

tracked = {}  # path -> [inode, offset, observed_size, skipping_line, draining]
last_scan = float("-inf")
last_beat = 0.0

def emit(line):
    try:
        sys.stdout.write(line + "\n")
        sys.stdout.flush()
    except (BrokenPipeError, OSError):
        sys.exit(0)

def short_str(val, limit=32):
    return val if isinstance(val, str) and 0 < len(val) <= limit else None

# Walk the JSON syntax as bytes. Only whitelisted leaves become Python values.
TOKEN = re.compile(rb'"[^"\\\x00-\x1f]*(?:\\.[^"\\\x00-\x1f]*)*"|[{}\[\],:]|[^"{}\[\],:\s]+')
STR, BOOL, INT, CONTENT = range(4)

def fields(kind, names):
    return {word.encode("ascii"): kind for word in names.split()}

MESSAGE = {
    **fields(STR, "id model stop_reason effort"),
    b"usage": {b"speed": STR, b"output_tokens": INT},
}
RECORD = {
    **fields(STR, "type timestamp sessionId agentId effort effortLevel speed subtype requestId uuid"),
    **fields(BOOL, "isSidechain fastMode toolEndsTurn isApiErrorMessage"),
    b"thinkingMetadata": {b"level": STR, b"disabled": BOOL},
    b"output_config": {b"effort": STR},
    b"message": MESSAGE,
}

ASSISTANT_RECORD = {**RECORD, b"message": {**MESSAGE, b"content": CONTENT}}

def skip(token, tokens):
    if token not in (b"{", b"["):
        return
    depth = 1
    for part in tokens:
        if part in (b"{", b"["):
            depth += 1
        elif part in (b"}", b"]"):
            depth -= 1
            if not depth:
                return
    raise ValueError()

def object_fields(token, tokens, schema, first_only=False):
    result = {}
    if token != b"{":
        skip(token, tokens)
        return None
    key = next(tokens)
    while key != b"}":
        if not key.startswith(b'"') or next(tokens) != b":":
            raise ValueError()
        # Key spellings in the protocol are ASCII. Compare without decoding unknown keys.
        kind = schema.get(key[1:-1])
        value = next(tokens)
        if isinstance(kind, dict):
            result[key[1:-1].decode("ascii")] = object_fields(value, tokens, kind)
        elif kind == CONTENT and value == b"[":
            tool_use = False
            for block in tokens:
                if block == b"]":
                    break
                item = object_fields(block, tokens, {b"type": STR})
                tool_use = tool_use or (item is not None and item.get("type") == "tool_use")
                sep = next(tokens)
                if sep == b"]":
                    break
                if sep != b",":
                    raise ValueError()
            result["hasToolUse"] = tool_use
        elif ((kind == STR and value.startswith(b'"') and len(value) <= 800)
              or (kind == BOOL and value in (b"true", b"false"))
              or (kind == INT and len(value) <= 16 and value[0:1].isdigit())):
            result[key[1:-1].decode("ascii")] = json.loads(value)
            if first_only:
                return result
        else:
            skip(value, tokens)
        sep = next(tokens)
        if sep == b"}":
            break
        if sep != b",":
            raise ValueError()
        key = next(tokens)
    return result

def decode_record(raw):
    def parse(schema, first_only=False):
        tokens = (m.group() for m in TOKEN.finditer(raw))
        return object_fields(next(tokens), tokens, schema, first_only)

    try:
        tag = parse({b"type": STR}, first_only=True)
        if not tag or tag.get("type") not in ("assistant", "user", "api-request", "system"):
            return None
        return parse(ASSISTANT_RECORD if tag["type"] == "assistant" else RECORD)
    except (StopIteration, ValueError):
        return None

def slim(obj):
    t = obj.get("type")
    if t not in ("assistant", "user", "api-request", "system"):
        return None
    ts = short_str(obj.get("timestamp"), 64)
    if ts is None:
        return None
    out = {"type": t, "timestamp": ts}
    if obj.get("isSidechain"):
        out["isSidechain"] = True
    for mk, lim in (("sessionId", 128), ("agentId", 128), ("effort", 32), ("effortLevel", 32), ("speed", 32)):
        mv = short_str(obj.get(mk), lim)
        if mv is not None:
            out[mk] = mv
    if isinstance(obj.get("fastMode"), bool):
        out["fastMode"] = obj["fastMode"]
    tm = obj.get("thinkingMetadata")
    if isinstance(tm, dict):
        stm = {}
        lvl = short_str(tm.get("level"), 32)
        if lvl is not None:
            stm["level"] = lvl
        if tm.get("disabled") is True:
            stm["disabled"] = True
        if stm:
            out["thinkingMetadata"] = stm
    oc = obj.get("output_config")
    if isinstance(oc, dict):
        oe = short_str(oc.get("effort"), 32)
        if oe is not None:
            out["output_config"] = {"effort": oe}
    if t == "system":
        st = short_str(obj.get("subtype"), 64)
        has_meta = any(k in out for k in ("effort", "effortLevel", "thinkingMetadata", "output_config", "speed", "fastMode"))
        if st != "api_error" and not has_meta:
            return None
        if st is not None:
            out["subtype"] = st
        return out
    if t == "user":
        if obj.get("toolEndsTurn") is True:
            out["toolEndsTurn"] = True
        return out
    if t == "assistant":
        req_id = short_str(obj.get("requestId"), 128)
        if req_id is not None:
            out["requestId"] = req_id
        uid = short_str(obj.get("uuid"), 128)
        if uid is not None:
            out["uuid"] = uid
        if obj.get("isApiErrorMessage"):
            out["isApiErrorMessage"] = True
        msg = obj.get("message")
        if isinstance(msg, dict):
            sm = {}
            for k, lim in (("id", 128), ("model", 128), ("stop_reason", 64), ("effort", 32)):
                v = short_str(msg.get(k), lim)
                if v is not None:
                    sm[k] = v
            usage = msg.get("usage")
            if isinstance(usage, dict):
                su = {}
                ot = usage.get("output_tokens")
                if isinstance(ot, int) and not isinstance(ot, bool) and 0 <= ot <= 100_000_000:
                    su["output_tokens"] = ot
                spd = short_str(usage.get("speed"), 32)
                if spd is not None:
                    su["speed"] = spd
                if su:
                    sm["usage"] = su
            if msg.get("hasToolUse") is True:
                out["hasToolUse"] = True
            out["message"] = sm
        return out
    return out

def open_log(path, inode):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        info = os.fstat(fd)
        if info.st_ino != inode or not stat.S_ISREG(info.st_mode):
            raise OSError()
        return os.fdopen(fd, "rb")
    except BaseException:
        os.close(fd)
        raise

def scan(now):
    if not os.path.isdir(root):
        return
    cutoff = now - WINDOW
    for dirpath, _, filenames in os.walk(root):
        for fn in filenames:
            if not fn.endswith(".jsonl"):
                continue
            p = os.path.join(dirpath, fn)
            try:
                st = os.stat(p, follow_symlinks=False)
            except OSError:
                continue
            if st.st_mtime < cutoff or not stat.S_ISREG(st.st_mode):
                continue
            if p not in tracked:
                init_off = 0 if st.st_size <= MAX_INIT else (st.st_size - MAX_INIT)
                try:
                    with open_log(p, st.st_ino) as stream:
                        if init_off:
                            stream.seek(init_off - 1)
                        skipping_line = init_off > 0 and stream.read(1) != b"\n"
                except OSError:
                    continue
                tracked[p] = [st.st_ino, init_off, st.st_size, skipping_line, True]

def poll(now):
    dead = []
    for p, state in list(tracked.items()):
        try:
            st = os.stat(p, follow_symlinks=False)
        except OSError:
            dead.append(p)
            continue
        if not stat.S_ISREG(st.st_mode):
            dead.append(p)
            continue
        ino, off, observed_size, skipping_line, draining = state
        if st.st_ino != ino or st.st_size < observed_size:
            ino, off, skipping_line, draining = st.st_ino, 0, False, True
        if now - st.st_mtime > EVICT:
            dead.append(p)
            continue
        if st.st_size == observed_size and not draining:
            continue
        try:
            with open_log(p, st.st_ino) as stream:
                stream.seek(off)
                chunk = stream.read(min(max(0, st.st_size - off), MAX_INIT))
        except OSError:
            continue
        rel = os.path.relpath(p, root)
        start = 0
        while True:
            nl = chunk.find(b"\n", start)
            if nl < 0:
                break
            if not skipping_line and nl - start <= MAX_LINE and not any(c in rel for c in "\t\r\n"):
                obj = decode_record(chunk[start:nl])
                if obj is not None:
                    event = slim(obj)
                    if event is not None:
                        emit("L\t" + rel + "\t" + json.dumps(event, separators=(",", ":")))
            skipping_line = False
            start = nl + 1
        if skipping_line or len(chunk) - start > MAX_LINE:
            start = len(chunk)
            skipping_line = True
        state[:] = [ino, off + start, st.st_size, skipping_line, off + len(chunk) < st.st_size]
    for p in dead:
        tracked.pop(p, None)

emit("READY")
last_beat = time.monotonic()
while True:
    if INIT_PPID != 1 and os.getppid() == 1:
        sys.exit(0)
    uptime = time.monotonic()
    now = time.time()
    if uptime - last_scan >= 4.0:
        scan(now)
        last_scan = uptime
    poll(now)
    if uptime - last_beat >= 10.0:
        emit("H")
        last_beat = uptime
    time.sleep(0.5)
"""#

    static var remotePythonScriptForTesting: String { remotePythonScript }

    private let config: SpeedRemoteHostConfig
    private let queue: DispatchQueue
    private let onLines: ([(relPath: String, jsonData: Data)]) -> Void
    private let onStatus: (SpeedRemoteHostStatus) -> Void

    private var process: Process?
    private var stdout: DispatchSourceRead?
    private var stderr: DispatchSourceRead?
    private var stdoutBuffer = Data()
    private var droppingProtocolLine = false
    private var errorClassifier = DisconnectClassifier()
    private var retry: DispatchSourceTimer?
    private var retryAttempt = 0
    private var stopped = false
    private var connected = false

    init(
        config: SpeedRemoteHostConfig,
        queue: DispatchQueue,
        onLines: @escaping ([(relPath: String, jsonData: Data)]) -> Void,
        onStatus: @escaping (SpeedRemoteHostStatus) -> Void
    ) {
        self.config = config
        self.queue = queue
        self.onLines = onLines
        self.onStatus = onStatus
    }

    // All lifecycle and pipe callbacks execute on the monitor queue.
    func startOnQueue() {
        stopped = false
        retryAttempt = 0
        connect()
    }

    func reconnectNowOnQueue() {
        guard !stopped else { return }
        teardownProcess()
        startOnQueue()
    }

    func stopOnQueue() {
        stopped = true
        cancelRetry()
        teardownProcess()
    }

    static func buildSSHArguments(
        for config: SpeedRemoteHostConfig,
        identityFileExists: (String) -> Bool
    ) -> [String] {
        var arguments = [
            "-T",
            "-o", "BatchMode=yes",
            "-o", "ConnectTimeout=5",
            "-o", "ServerAliveInterval=15",
            "-o", "ServerAliveCountMax=3",
            "-o", "StrictHostKeyChecking=yes",
            "-o", "UpdateHostKeys=no",
            "-o", "ControlMaster=no",
            "-o", "ControlPath=none",
            "-p", String(config.port),
        ]
        if let file = config.identityFile, !file.isEmpty {
            let expanded = SpeedMonitorConfig.expandTilde(file)
            if identityFileExists(expanded) {
                arguments += ["-i", expanded, "-o", "IdentitiesOnly=yes"]
            }
        }
        let program = shellSingleQuote(remotePythonScript)
        let root = shellSingleQuote(config.claudeProjectsPath)
        return arguments + ["--", config.destination, "/usr/bin/python3 -I -u -c \(program) \(root)"]
    }

    private static func shellSingleQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func connect() {
        cancelRetry()
        guard !stopped, process == nil else { return }
        guard SpeedRemoteHostConfig.isValidDestination(config.destination),
              (1...65535).contains(config.port),
              !config.claudeProjectsPath.isEmpty,
              !config.claudeProjectsPath.utf8.contains(0),
              config.identityFile?.utf8.contains(0) != true else {
            disconnect(.invalidConfig)
            return
        }

        connected = false
        stdoutBuffer.removeAll(keepingCapacity: false)
        droppingProtocolLine = false
        errorClassifier = DisconnectClassifier()
        onStatus(.connecting)
        guard !stopped else { return }

        let proc = Process()
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        proc.arguments = Self.buildSSHArguments(for: config) { FileManager.default.fileExists(atPath: $0) }
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        proc.standardInput = FileHandle.nullDevice

        let outHandle = outPipe.fileHandleForReading
        let errHandle = errPipe.fileHandleForReading
        guard Self.setNonBlocking(outHandle), Self.setNonBlocking(errHandle) else {
            disconnect(.launchFailed)
            return
        }
        proc.terminationHandler = { [weak self] terminated in
            guard let self else { return }
            self.queue.async { [self] in
                guard process === terminated else { return }
                // Drain pipe bytes before classifying even when exit wins the dispatch race.
                readAvailable(from: outHandle, isStderr: false)
                readAvailable(from: errHandle, isStderr: true)
                let reason = errorClassifier.result(wasConnected: connected, exitCode: terminated.terminationStatus)
                teardownProcess()
                disconnect(reason)
            }
        }

        do {
            try proc.run()
            process = proc
            stdout = watch(outHandle, process: proc, isStderr: false)
            stderr = watch(errHandle, process: proc, isStderr: true)
        } catch {
            proc.terminationHandler = nil
            disconnect(.launchFailed)
        }
    }

    private static func setNonBlocking(_ handle: FileHandle) -> Bool {
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        return flags >= 0 && fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0
    }

    private func watch(_ handle: FileHandle, process proc: Process, isStderr: Bool) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: handle.fileDescriptor, queue: queue)
        source.setEventHandler { [weak self, weak proc] in
            guard let self, let proc, process === proc else { return }
            readAvailable(from: handle, isStderr: isStderr)
        }
        source.setCancelHandler {
            try? handle.close()
        }
        source.resume()
        return source
    }

    private func readAvailable(from handle: FileHandle, isStderr: Bool) {
        var bytes = [UInt8](repeating: 0, count: 8192)
        for _ in 0..<32 {
            let count = bytes.withUnsafeMutableBytes { Darwin.read(handle.fileDescriptor, $0.baseAddress, $0.count) }
            if count == 0 {
                if isStderr { stderr?.cancel() } else { stdout?.cancel() }
                break
            }
            if count < 0 {
                if errno == EINTR { continue }
                break
            }
            if isStderr {
                errorClassifier.consume(bytes.prefix(count))
            } else {
                consumeStdout(bytes.prefix(count))
            }
        }
    }

    private func consumeStdout(_ bytes: ArraySlice<UInt8>) {
        var batch: [(relPath: String, jsonData: Data)] = []
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            let newline = bytes[cursor...].firstIndex(of: 10)
            let end = newline ?? bytes.endIndex
            if !droppingProtocolLine, stdoutBuffer.count + end - cursor <= Self.maxProtocolLine {
                stdoutBuffer.append(contentsOf: bytes[cursor..<end])
                if newline != nil, let line = handleProtocolLine(stdoutBuffer) {
                    batch.append(line)
                }
            } else {
                droppingProtocolLine = true
                stdoutBuffer.removeAll(keepingCapacity: true)
            }
            guard let newline else { break }
            cursor = newline + 1
            droppingProtocolLine = false
            stdoutBuffer.removeAll(keepingCapacity: true)
        }
        if !batch.isEmpty { onLines(batch) }
    }

    private func handleProtocolLine(_ line: Data) -> (relPath: String, jsonData: Data)? {
        if !connected, line.elementsEqual("READY".utf8) {
            connected = true
            retryAttempt = 0
            onStatus(.connected)
            return nil
        }
        guard connected, line.starts(with: [76, 9]),
              let secondTab = line.dropFirst(2).firstIndex(of: 9), secondTab > 2,
              secondTab + 1 < line.endIndex,
              let relative = String(bytes: line[2..<secondTab], encoding: .utf8) else { return nil }
        return (relative, Data(line[(secondTab + 1)...]))
    }

    private func teardownProcess() {
        // Invalidate state before stopping the process so queued callbacks cannot restart it.
        let previous = process
        process = nil
        previous?.terminationHandler = nil
        stdout?.cancel()
        stderr?.cancel()
        stdout = nil
        stderr = nil
        stdoutBuffer.removeAll(keepingCapacity: false)

        guard let previous, previous.isRunning else { return }
        previous.terminate()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.3
        while previous.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
            usleep(5_000)
        }
        if previous.isRunning { kill(previous.processIdentifier, SIGKILL) }
        previous.waitUntilExit()
    }

    private func disconnect(_ reason: SpeedRemoteDisconnectReason) {
        scheduleRetryIfEligible(for: reason)
        onStatus(.disconnected(reason))
    }

    private func cancelRetry() {
        retry?.cancel()
        retry = nil
    }

    static func nextRetryDelay(for reason: SpeedRemoteDisconnectReason, attempt: Int) -> TimeInterval? {
        switch reason {
        case .invalidConfig, .launchFailed, .authFailed, .hostKeyUntrusted, .missingPython3:
            return nil
        case .connectionRefused, .timedOut, .connectionDropped, .exitCode:
            return retryDelays.indices.contains(attempt) ? retryDelays[attempt] : nil
        }
    }

    private func scheduleRetryIfEligible(for reason: SpeedRemoteDisconnectReason) {
        cancelRetry()
        guard !stopped, let delay = Self.nextRetryDelay(for: reason, attempt: retryAttempt) else { return }
        retryAttempt += 1
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + delay, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            self?.connect()
        }
        retry = timer
        timer.resume()
    }

    static func classifyDisconnect(stderr: Data, wasConnected: Bool, exitCode: Int32) -> SpeedRemoteDisconnectReason {
        var classifier = DisconnectClassifier()
        classifier.consume(stderr)
        return classifier.result(wasConnected: wasConnected, exitCode: exitCode)
    }

    // Only matching progress and recognized phrases survive a pipe read.
    private struct DisconnectClassifier {
        private enum Phrase: String, CaseIterable {
            case hostKeyFailed = "host key verification failed"
            case untrustedKey = "are you sure you want to continue connecting"
            case changedKey = "remote host identification has changed"
            case refused = "connection refused"
            case timeout = "timed out"
            case denied = "permission denied"
            case python = "python3"
            case missingFile = "no such file or directory"
            case missingCommand = "command not found"
            case pythonNotFound = "python3: not found"
        }

        private static let phrases = Phrase.allCases.map { phrase -> (Phrase, [UInt8], [Int]) in
            let bytes = Array(phrase.rawValue.utf8)
            var fallback = [Int](repeating: 0, count: bytes.count)
            for index in 1..<bytes.count {
                var prefix = fallback[index - 1]
                while prefix > 0 && bytes[index] != bytes[prefix] { prefix = fallback[prefix - 1] }
                if bytes[index] == bytes[prefix] { prefix += 1 }
                fallback[index] = prefix
            }
            return (phrase, bytes, fallback)
        }

        private var matches = [Int](repeating: 0, count: phrases.count)
        private var recognized: Set<Phrase> = []

        mutating func consume(_ data: some Sequence<UInt8>) {
            for byte in data {
                let lower = (65...90).contains(byte) ? byte + 32 : byte
                for (index, (phrase, pattern, fallback)) in Self.phrases.enumerated() where !recognized.contains(phrase) {
                    var length = matches[index]
                    while length > 0 && lower != pattern[length] { length = fallback[length - 1] }
                    if lower == pattern[length] { length += 1 }
                    matches[index] = length
                    if length == pattern.count { recognized.insert(phrase) }
                }
            }
        }

        func result(wasConnected: Bool, exitCode: Int32) -> SpeedRemoteDisconnectReason {
            if !recognized.isDisjoint(with: [.hostKeyFailed, .untrustedKey, .changedKey]) { return .hostKeyUntrusted }
            if recognized.contains(.refused) { return .connectionRefused }
            if recognized.contains(.timeout) { return .timedOut }
            if recognized.contains(.denied) { return .authFailed }
            if recognized.contains(.python), !recognized.isDisjoint(with: [.missingFile, .missingCommand, .pythonNotFound]) {
                return .missingPython3
            }
            return wasConnected ? .connectionDropped : .exitCode(exitCode)
        }
    }
}
