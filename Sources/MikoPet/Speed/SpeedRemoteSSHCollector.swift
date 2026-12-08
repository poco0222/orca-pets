import Foundation
import MikoSpeedCore

/// Runs a small Claude Code tailer over an explicitly configured, already trusted SSH host.
final class SpeedRemoteSSHCollector: @unchecked Sendable {
    private static let retryDelays: [TimeInterval] = [5, 10, 20, 30]
    private static let maxProtocolLine = 16 * 1024

    private static let remotePythonScript = #"""
import errno, json, os, re, stat, struct, sys, time, urllib.parse
try:
    import sqlite3
except Exception:
    sqlite3 = None

root = os.path.expanduser(sys.argv[1])
WINDOW = 2100.0
EVICT = 2400.0
MAX_INIT = 4 * 1024 * 1024
MAX_LINE = 2 * 1024 * 1024
MAX_INMEM_WAL_DB = 64 * 1024 * 1024
MAX_ORCA_LINE = 12 * 1024
INIT_PPID = os.getppid()

tracked = {}  # path -> [inode, offset, observed_size, skipping_line, draining]
last_scan = float("-inf")
last_beat = 0.0
last_orca_sig = None
last_orca_snapshot = None
IDENT_RE = re.compile(r"\A[A-Za-z0-9_-]{1,128}\Z")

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

def valid_ident(val):
    return val if isinstance(val, str) and IDENT_RE.match(val) else None

def db_sig(path):
    try:
        st = os.stat(path, follow_symlinks=False)
    except OSError:
        return None
    if not stat.S_ISREG(st.st_mode):
        return None
    has_wal = False
    wal_sig = (0, 0, 0)
    try:
        wst = os.stat(path + "-wal", follow_symlinks=False)
        if stat.S_ISREG(wst.st_mode):
            has_wal = True
            wal_sig = (wst.st_ino, wst.st_size, wst.st_mtime_ns)
    except OSError:
        pass
    has_shm = os.path.exists(path + "-shm")
    return (st.st_ino, st.st_size, st.st_mtime_ns, has_wal, wal_sig, has_shm)

def read_ro_prefix(src_path, count):
    fd = os.open(src_path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            return None
        with os.fdopen(fd, "rb") as src:
            fd = -1
            return src.read(count)
    finally:
        if fd >= 0:
            os.close(fd)

def strip_wal_header(db_bytes):
    if len(db_bytes) >= 20 and (db_bytes[18] == 2 or db_bytes[19] == 2):
        buf = bytearray(db_bytes)
        buf[18] = 1
        buf[19] = 1
        return bytes(buf)
    return db_bytes

def read_ro_bytes(src_path, max_bytes):
    fd = os.open(src_path, os.O_RDONLY | os.O_NOFOLLOW)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode) or st.st_size > max_bytes:
            return None
        chunks = []
        total = 0
        with os.fdopen(fd, "rb") as src:
            fd = -1
            while True:
                buf = src.read(65536)
                if not buf:
                    break
                total += len(buf)
                if total > max_bytes:
                    return None
                chunks.append(buf)
        return b"".join(chunks)
    finally:
        if fd >= 0:
            os.close(fd)

def wal_checksum(data, s0, s1, big_endian):
    fmt = ">II" if big_endian else "<II"
    for off in range(0, len(data), 8):
        w0, w1 = struct.unpack_from(fmt, data, off)
        s0 = (s0 + w0 + s1) & 0xFFFFFFFF
        s1 = (s1 + w1 + s0) & 0xFFFFFFFF
    return s0, s1

def merge_wal_bytes(db_bytes, wal_bytes):
    if len(wal_bytes) < 32 or len(db_bytes) < 100:
        return strip_wal_header(db_bytes)
    magic, fmt_ver, pg_sz, _, salt1, salt2, csum1, csum2 = struct.unpack_from(">8I", wal_bytes, 0)
    if magic not in (0x377F0682, 0x377F0683) or fmt_ver != 3007000:
        return strip_wal_header(db_bytes)
    if pg_sz < 512 or pg_sz > 65536 or (pg_sz & (pg_sz - 1)) != 0:
        return strip_wal_header(db_bytes)
    be = (magic == 0x377F0683)
    h0, h1 = wal_checksum(wal_bytes[:24], 0, 0, be)
    if (h0, h1) != (csum1, csum2):
        return strip_wal_header(db_bytes)
    buf = bytearray(db_bytes)
    frame_sz = 24 + pg_sz
    s0, s1 = h0, h1
    pending = {}
    committed = {}
    commit_db_pages = None
    off = 32
    while off + frame_sz <= len(wal_bytes):
        pgno, db_pages, fs1, fs2, fc1, fc2 = struct.unpack_from(">6I", wal_bytes, off)
        if pgno == 0 or fs1 != salt1 or fs2 != salt2:
            break
        s0, s1 = wal_checksum(wal_bytes[off:off + 8], s0, s1, be)
        page_data = wal_bytes[off + 24:off + frame_sz]
        s0, s1 = wal_checksum(page_data, s0, s1, be)
        if (s0, s1) != (fc1, fc2):
            break
        pending[pgno] = page_data
        if db_pages > 0:
            committed.update(pending)
            pending.clear()
            commit_db_pages = db_pages
        off += frame_sz
    if commit_db_pages is None:
        return strip_wal_header(db_bytes)
    target_len = commit_db_pages * pg_sz
    if target_len > MAX_INMEM_WAL_DB:
        return None
    if len(buf) < target_len:
        buf.extend(b"\x00" * (target_len - len(buf)))
    elif len(buf) > target_len:
        del buf[target_len:]
    for pgno, pdata in committed.items():
        if 1 <= pgno <= commit_db_pages:
            start = (pgno - 1) * pg_sz
            buf[start:start + pg_sz] = pdata
    if len(buf) >= 20:
        buf[18] = 1
        buf[19] = 1
    return bytes(buf)

def open_ro_db(path, sig):
    """Open SQLite with guaranteed zero writes/file creation in Orca's directory AND zero temp files on disk.
    - No WAL: immutable=1 directly.
    - WAL + Python 3.11+ deserialize & <= 64 MiB: seqlock-verified pure-RAM WAL frame overlay into
      :memory: (verifying db/wal stat tuples and header/salt prefixes before and after reading so a
      pre-checkpoint main DB can never mix with a restarted WAL).
    - WAL + macOS (darwin): readonly_shm=1 when -shm exists (Apple SQLite O_RDONLY|O_NOFOLLOW, zero creation), wait if no -shm.
    - Fallback (> 64 MiB or Linux Python < 3.11): immutable=1 (checkpointed state only, zero creation/writes)."""
    db_size, has_wal, wal_size, has_shm = sig[1], sig[3], sig[4][1], sig[5]
    if not has_wal:
        uri = "file:" + urllib.parse.quote(path, safe="/") + "?immutable=1"
        conn = sqlite3.connect(uri, uri=True, timeout=0.05)
        conn.execute("PRAGMA query_only = ON")
        return conn
    if hasattr(sqlite3.Connection, "deserialize") and (db_size + wal_size) <= MAX_INMEM_WAL_DB:
        try:
            sig_before = db_sig(path)
            if not sig_before or (sig_before[1] + sig_before[4][1]) > MAX_INMEM_WAL_DB:
                return None
            wal_path = path + "-wal"
            wal_hdr_before = b""
            if sig_before[3]:
                wal_hdr_before = read_ro_prefix(wal_path, 32)
                if wal_hdr_before is None:
                    return None
            db_bytes = read_ro_bytes(path, MAX_INMEM_WAL_DB)
            if db_bytes is None:
                return None
            if sig_before[3]:
                wal_bytes = read_ro_bytes(wal_path, MAX_INMEM_WAL_DB)
                if wal_bytes is None:
                    return None
            else:
                wal_bytes = b""
            # Seqlock check: abort if db or -wal changed inode/size/mtime or header/WAL salt mid-read.
            sig_after = db_sig(path)
            if sig_after != sig_before:
                return None
            if read_ro_prefix(path, 100) != db_bytes[:100]:
                return None
            if sig_before[3]:
                if wal_bytes[:32] != wal_hdr_before or read_ro_prefix(wal_path, 32) != wal_hdr_before:
                    return None
            merged = merge_wal_bytes(db_bytes, wal_bytes) if wal_bytes else strip_wal_header(db_bytes)
            if merged is None:
                return None
            conn = sqlite3.connect(":memory:")
            conn.deserialize(merged)
            conn.execute("PRAGMA query_only = ON")
            return conn
        except Exception:
            return None
    if sys.platform == "darwin":
        if not has_shm:
            return None
        uri = "file:" + urllib.parse.quote(path, safe="/") + "?mode=ro&readonly_shm=1"
        conn = sqlite3.connect(uri, uri=True, timeout=0.05)
        conn.execute("PRAGMA query_only = ON")
        return conn
    # shortcut: Linux Python < 3.11 or > 64 MiB WAL DB reads checkpointed pages via immutable=1 to guarantee zero disk writes/creation.
    uri = "file:" + urllib.parse.quote(path, safe="/") + "?immutable=1"
    conn = sqlite3.connect(uri, uri=True, timeout=0.05)
    conn.execute("PRAGMA query_only = ON")
    return conn

def close_ro_db(conn):
    if conn is not None:
        try:
            conn.close()
        except Exception:
            pass

def find_orca_dir():
    cands = []
    for env_key, suffix in (("ORCA_DATA_DIR", ""), ("XDG_DATA_HOME", "orca"), ("XDG_CONFIG_HOME", "orca")):
        v = os.environ.get(env_key)
        if v:
            p = os.path.expanduser(v)
            cands.append(os.path.join(p, suffix) if suffix else p)
    cands.extend([
        os.path.expanduser("~/.config/orca"),
        os.path.expanduser("~/.local/share/orca"),
        os.path.expanduser("~/Library/Application Support/orca"),
    ])
    for d in cands:
        if os.path.isfile(os.path.join(d, "orchestration.db")) and os.path.isfile(os.path.join(d, "agent-session-domain.db")):
            return d
    return None

HANDLE_CHAIN_SCHEMA = {
    b"handle": {
        b"provider": STR,
        b"agent": STR,
        b"nativeId": STR,
        b"sessionId": STR,
        b"threadId": STR,
    }
}

def extract_claude_ids(provider, chain_json):
    """Byte-level whitelisted scan of providerHandleChain (never json.loads non-whitelisted keys)."""
    if not chain_json or not isinstance(chain_json, str):
        return []
    raw = chain_json.encode("utf-8", errors="ignore")
    if len(raw) > MAX_LINE:
        return []
    entries = []
    try:
        tokens = (m.group() for m in TOKEN.finditer(raw))
        if next(tokens) != b"[":
            return []
        tok = next(tokens)
        if tok != b"]":
            while True:
                item = object_fields(tok, tokens, HANDLE_CHAIN_SCHEMA)
                if item is not None:
                    entries.append(item)
                sep = next(tokens)
                if sep == b"]":
                    break
                if sep != b",":
                    return []
                tok = next(tokens)
    except (StopIteration, ValueError):
        return []
    out = []
    for entry in reversed(entries):
        h = entry.get("handle")
        if not isinstance(h, dict):
            continue
        prov = h.get("provider") or h.get("agent") or provider
        if not isinstance(prov, str) or prov.strip().lower() not in ("claude", "claude-code", "claudecode"):
            continue
        nid = valid_ident(h.get("nativeId") or h.get("sessionId") or h.get("threadId"))
        if nid and nid not in out:
            out.append(nid)
    return out

def poll_orca():
    global last_orca_sig, last_orca_snapshot
    if sqlite3 is None:
        return
    orca_dir = find_orca_dir()
    if not orca_dir:
        return
    orch_path = os.path.join(orca_dir, "orchestration.db")
    sess_path = os.path.join(orca_dir, "agent-session-domain.db")
    osig = db_sig(orch_path)
    ssig = db_sig(sess_path)
    if not osig or not ssig:
        return
    sig = (orca_dir, osig, ssig)
    if sig == last_orca_sig:
        return
    rows = []
    dock_rows = []
    oconn = None
    try:
        oconn = open_ro_db(orch_path, osig)
        if oconn is None:
            return
        try:
            cur = oconn.execute(
                "SELECT dc.id, dc.task_id, dc.assignee_orca_session_id, "
                "COALESCE(NULLIF(dc.creator_orca_session_id, ''), NULLIF(pdc.assignee_orca_session_id, ''), NULLIF(r.coordinator_orca_session_id, '')), "
                "dc.run_id, pr.home_run_id, pr.conversation_id "
                "FROM dispatch_contexts dc "
                "LEFT JOIN dispatch_contexts pdc ON pdc.id = dc.creator_dispatch_id "
                "LEFT JOIN runs r ON r.id = dc.run_id "
                "LEFT JOIN peer_runs pr ON pr.run_id = dc.run_id "
                "WHERE dc.assignee_orca_session_id IS NOT NULL AND dc.assignee_orca_session_id != '' "
                "ORDER BY dc.created_at DESC, dc.rowid DESC LIMIT 64"
            )
            rows = cur.fetchall()
        except Exception:
            try:
                cur = oconn.execute(
                    "SELECT dc.id, dc.task_id, dc.assignee_orca_session_id, "
                    "COALESCE(NULLIF(dc.creator_orca_session_id, ''), NULLIF(pdc.assignee_orca_session_id, ''), NULLIF(r.coordinator_orca_session_id, '')), "
                    "dc.run_id, NULL, NULL "
                    "FROM dispatch_contexts dc "
                    "LEFT JOIN dispatch_contexts pdc ON pdc.id = dc.creator_dispatch_id "
                    "LEFT JOIN runs r ON r.id = dc.run_id "
                    "WHERE dc.assignee_orca_session_id IS NOT NULL AND dc.assignee_orca_session_id != '' "
                    "ORDER BY dc.created_at DESC, dc.rowid DESC LIMIT 64"
                )
                rows = cur.fetchall()
            except Exception:
                rows = []
        try:
            cur = oconn.execute(
                "SELECT target, source FROM worker_dock_delegations "
                "WHERE target IS NOT NULL AND target != '' AND source IS NOT NULL AND source != '' "
                "ORDER BY last_at DESC LIMIT 64"
            )
            dock_rows = cur.fetchall()
        except Exception:
            dock_rows = []
    except Exception:
        return
    finally:
        close_ro_db(oconn)

    sids = set()
    seen_children = set()
    parsed_rows = []
    for r in rows:
        disp_id = valid_ident(r[0])
        task_id = valid_ident(r[1])
        child = valid_ident(r[2])
        if not child or child in seen_children:
            continue
        parent = valid_ident(r[3])
        # A row whose creator is its own assignee is bookkeeping, not delegation;
        # skip it completely so real prior dispatches or dock delegations still apply.
        if parent == child:
            continue
        peer_run = valid_ident(r[4])
        home_run = valid_ident(r[5])
        conv = valid_ident(r[6])
        if not (parent or disp_id or task_id or peer_run or home_run or conv):
            continue
        seen_children.add(child)
        sids.add(child)
        if parent:
            sids.add(parent)
        parsed_rows.append((child, parent, disp_id, task_id, peer_run, home_run, conv))

    for target_raw, source_raw in dock_rows:
        child = valid_ident(target_raw)
        parent = valid_ident(source_raw)
        if not child or not parent or child == parent or child in seen_children:
            continue
        seen_children.add(child)
        sids.add(child)
        sids.add(parent)
        parsed_rows.append((child, parent, None, None, None, None, None))

    native_by_sid = {}
    if sids:
        sconn = None
        try:
            sconn = open_ro_db(sess_path, ssig)
            if sconn is None:
                return
            sid_list = sorted(sids)
            for i in range(0, len(sid_list), 100):
                batch = sid_list[i:i + 100]
                ph = ",".join("?" for _ in batch)
                cur = sconn.execute(
                    f"SELECT session_id, json_extract(record_json, '$.provider'), json_extract(record_json, '$.providerHandleChain') "
                    f"FROM agent_session_records WHERE session_id IN ({ph})",
                    batch
                )
                for sid, prov, chain_json in cur.fetchall():
                    ids = extract_claude_ids(prov, chain_json)
                    if ids:
                        native_by_sid[sid] = ids
        except Exception:
            return
        finally:
            close_ro_db(sconn)

    last_orca_sig = sig
    payloads = []
    seen_child_native = set()
    for child_sid, parent_sid, disp_id, task_id, peer_run, home_run, conv in parsed_rows:
        child_ids = native_by_sid.get(child_sid)
        if not child_ids:
            continue
        parent_ids = native_by_sid.get(parent_sid) if parent_sid else None
        for cid in child_ids:
            if cid in seen_child_native:
                continue
            payload = {"child": cid}
            if parent_sid is not None:
                filtered_parents = [p for p in (parent_ids or []) if p != cid]
                if filtered_parents:
                    packed = []
                    budget = MAX_ORCA_LINE - len(cid) - 64
                    used = 0
                    for p in filtered_parents:
                        cost = len(p) + 3
                        if packed and used + cost > budget:
                            break
                        packed.append(p)
                        used += cost
                    payload["parents"] = packed
                else:
                    payload["unseenParent"] = True
            else:
                if disp_id:
                    payload["dispatchId"] = disp_id
                if task_id:
                    payload["taskId"] = task_id
                if home_run:
                    payload["homeRunId"] = home_run
                if peer_run:
                    payload["peerRunId"] = peer_run
                if conv:
                    payload["conversationId"] = conv
            if len(payload) <= 1:
                continue
            seen_child_native.add(cid)
            payloads.append(json.dumps(payload, separators=(",", ":")))

    snapshot = tuple(payloads)
    if snapshot != last_orca_snapshot:
        last_orca_snapshot = snapshot
        emit("O_RESET")
        for line in payloads:
            emit("O\t" + line)
        emit("O_COMMIT")

emit("READY")
last_beat = time.monotonic()
while True:
    if INIT_PPID != 1 and os.getppid() == 1:
        sys.exit(0)
    uptime = time.monotonic()
    now = time.time()
    if uptime - last_scan >= 4.0:
        scan(now)
        poll_orca()
        last_scan = uptime
    poll(now)
    if uptime - last_beat >= 10.0:
        emit("H")
        last_beat = uptime
    time.sleep(0.5)
"""#

    static var remotePythonScriptForTesting: String { remotePythonScript }

    private let config: SpeedRemoteHostConfig
    private let hostName: String
    private let queue: DispatchQueue
    private let onLines: ([(relPath: String, jsonData: Data)]) -> Void
    private let onOrcaLinks: ([SpeedOrcaRemoteLink]) -> Void
    private let onStatus: (SpeedRemoteHostStatus) -> Void

    private var process: Process?
    private var stdout: DispatchSourceRead?
    private var stderr: DispatchSourceRead?
    private var stdoutBuffer = Data()
    private var droppingProtocolLine = false
    private var pendingOrcaSnapshot: [SpeedOrcaRemoteLink]?
    private var errorClassifier = DisconnectClassifier()
    private var retry: DispatchSourceTimer?
    private var retryAttempt = 0
    private var stopped = false
    private var connected = false

    init(
        config: SpeedRemoteHostConfig,
        hostName: String? = nil,
        queue: DispatchQueue,
        onLines: @escaping ([(relPath: String, jsonData: Data)]) -> Void,
        onOrcaLinks: @escaping ([SpeedOrcaRemoteLink]) -> Void = { _ in },
        onStatus: @escaping (SpeedRemoteHostStatus) -> Void
    ) {
        self.config = config
        self.hostName = hostName ?? (config.name.isEmpty ? "SSH" : config.name)
        self.queue = queue
        self.onLines = onLines
        self.onOrcaLinks = onOrcaLinks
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
        pendingOrcaSnapshot = nil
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
                // Drain pipe bytes only while the corresponding DispatchSource is still open;
                // once cancelled on EOF, its cancel handler closes `FileHandle` and reading
                // `.fileDescriptor` on a closed `FileHandle` raises an ObjC exception.
                if stdout != nil { readAvailable(from: outHandle, isStderr: false) }
                if stderr != nil { readAvailable(from: errHandle, isStderr: true) }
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
            guard (isStderr ? stderr : stdout) != nil else { return }
            readAvailable(from: handle, isStderr: isStderr)
        }
        source.setCancelHandler {
            try? handle.close()
        }
        source.resume()
        return source
    }

    private func readAvailable(from handle: FileHandle, isStderr: Bool) {
        guard (isStderr ? stderr : stdout) != nil else { return }
        let fd = handle.fileDescriptor
        var bytes = [UInt8](repeating: 0, count: 8192)
        for _ in 0..<32 {
            let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            if count == 0 {
                if isStderr {
                    stderr?.cancel()
                    stderr = nil
                } else {
                    stdout?.cancel()
                    stdout = nil
                }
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

    private enum ProtocolMessage {
        case logLine(relPath: String, jsonData: Data)
        case orcaReset
        case orcaLink(SpeedOrcaRemoteLink)
        case orcaCommit
    }

    private func consumeStdout(_ bytes: ArraySlice<UInt8>) {
        var lineBatch: [(relPath: String, jsonData: Data)] = []
        var completedOrcaSnapshot: [SpeedOrcaRemoteLink]?
        var cursor = bytes.startIndex
        while cursor < bytes.endIndex {
            let newline = bytes[cursor...].firstIndex(of: 10)
            let end = newline ?? bytes.endIndex
            if !droppingProtocolLine, stdoutBuffer.count + end - cursor <= Self.maxProtocolLine {
                stdoutBuffer.append(contentsOf: bytes[cursor..<end])
                if newline != nil, let msg = handleProtocolLine(stdoutBuffer) {
                    switch msg {
                    case let .logLine(relPath, jsonData):
                        lineBatch.append((relPath, jsonData))
                    case .orcaReset:
                        pendingOrcaSnapshot = []
                    case let .orcaLink(link):
                        if pendingOrcaSnapshot != nil {
                            pendingOrcaSnapshot?.append(link)
                        } else {
                            completedOrcaSnapshot = (completedOrcaSnapshot ?? []) + [link]
                        }
                    case .orcaCommit:
                        completedOrcaSnapshot = pendingOrcaSnapshot ?? []
                        pendingOrcaSnapshot = nil
                    }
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
        if let snapshot = completedOrcaSnapshot { onOrcaLinks(snapshot) }
        if !lineBatch.isEmpty { onLines(lineBatch) }
    }

    private func handleProtocolLine(_ line: Data) -> ProtocolMessage? {
        if !connected, line.elementsEqual("READY".utf8) {
            connected = true
            retryAttempt = 0
            onStatus(.connected)
            return nil
        }
        guard connected else { return nil }
        if line.elementsEqual("O_RESET".utf8) { return .orcaReset }
        if line.elementsEqual("O_COMMIT".utf8) { return .orcaCommit }
        if line.starts(with: [79, 9]), line.count > 2 {
            let payload = Data(line.dropFirst(2))
            if let link = SpeedOrcaRemoteLink.decode(from: payload, host: hostName) {
                return .orcaLink(link)
            }
            return nil
        }
        guard line.starts(with: [76, 9]),
              let secondTab = line.dropFirst(2).firstIndex(of: 9), secondTab > 2,
              secondTab + 1 < line.endIndex,
              let relative = String(bytes: line[2..<secondTab], encoding: .utf8) else { return nil }
        return .logLine(relPath: relative, jsonData: Data(line[(secondTab + 1)...]))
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
        pendingOrcaSnapshot = nil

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
