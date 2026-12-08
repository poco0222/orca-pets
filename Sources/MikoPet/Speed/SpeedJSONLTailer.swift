import Foundation

/// Incremental byte-offset reader for append-only JSONL files.
/// Keeps the offset at the first incomplete line and skips rereading until the file grows.
/// When opening a large file (> 4 MiB) for the first time, preserves line 1 (`session_meta`)
/// and scans backward all the way to offset 0 for the latest preceding `turn_context` line
/// (including lines spanning chunk boundaries) before tailing the last 4 MiB.
public struct SpeedJSONLTailer: Sendable {
    public enum PreambleMode: Sendable {
        case none
        case codex
    }

    private static let initialTailMaxBytes: UInt64 = 4 * 1024 * 1024
    private static let maxLineBytes: UInt64 = 2 * 1024 * 1024
    private static let turnContextNeedle = Data("\"turn_context\"".utf8)
    private static let threadSettingsNeedle = Data("\"thread_settings_applied\"".utf8)

    public let path: String
    public let preambleMode: PreambleMode
    private var inode: UInt64?
    private var offset: UInt64 = 0
    private var observedSize: UInt64 = 0
    private var lastReadSize: UInt64?
    private var skippingLine = false
    private(set) var needsDrain = false
    private(set) var revision: UInt64 = 0

    public init(path: String, preambleMode: PreambleMode = .codex) {
        self.path = path
        self.preambleMode = preambleMode
    }

    /// Reads up to four MiB per call. Incomplete lines are reread at their original offset.
    public mutating func readNewLines() -> [Data] {
        needsDrain = false
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
              inode != UInt64(st.st_ino) || lastReadSize != UInt64(max(0, st.st_size)) else {
            return []
        }

        let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return [] }
        defer { close(fd) }
        guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return [] }
        let fileInode = UInt64(st.st_ino)
        let size = UInt64(max(0, st.st_size))
        var lines: [Data] = []

        if inode != fileInode || size < observedSize {
            if inode != nil { revision &+= 1 }
            inode = fileInode
            offset = 0
            skippingLine = false
            if size > Self.initialTailMaxBytes {
                offset = size - Self.initialTailMaxBytes
                skippingLine = Self.readExact(fd: fd, offset: offset - 1, length: 1).first != 10
                if preambleMode == .codex {
                    lines = Self.readCodexPreamble(fd: fd, beforeOffset: offset, fileSize: size)
                }
            }
        }

        observedSize = size
        guard size > offset else {
            lastReadSize = size
            return lines
        }
        let buffer = Self.readExact(fd: fd, offset: offset, length: Int(min(size - offset, Self.initialTailMaxBytes)))
        guard !buffer.isEmpty else { return lines }
        let startOffset = offset
        let bytesReadThrough = offset + UInt64(buffer.count)

        var start = buffer.startIndex
        while let newline = buffer[start...].firstIndex(of: 10) {
            if !skippingLine, newline - start <= Self.maxLineBytes {
                let end = newline > start && buffer[newline - 1] == 13 ? newline - 1 : newline
                if end > start { lines.append(Data(buffer[start..<end])) }
            }
            skippingLine = false
            start = newline + 1
        }
        if skippingLine || buffer.endIndex - start > Self.maxLineBytes {
            // Remember only that the oversized line must be skipped, even across appends.
            start = buffer.endIndex
            skippingLine = true
        }
        offset += UInt64(start - buffer.startIndex)
        needsDrain = bytesReadThrough < size && offset > startOffset
        lastReadSize = needsDrain || bytesReadThrough < size ? nil : size
        return lines
    }

    private struct Preamble: Decodable {
        let type: String
        let payload: Payload?
        enum CodingKeys: String, CodingKey { case type, payload }

        struct Payload: Decodable {
            let type: String?
            enum CodingKeys: String, CodingKey { case type }
        }
    }

    /// Reads line 1 (`session_meta`) and performs a single backward scan from `beforeOffset` to offset 0
    /// for the latest preceding `turn_context` and `thread_settings_applied` lines, returning them in ascending file order.
    private static func readCodexPreamble(fd: Int32, beforeOffset: UInt64, fileSize: UInt64) -> [Data] {

        var result: [Data] = []

        if let (_, header) = extractCompleteLine(fd: fd, around: 0, fileSize: fileSize),
           (try? JSONDecoder().decode(Preamble.self, from: header).type) == "session_meta" {
            result.append(header)
        }

        var foundTurnContext: (offset: UInt64, line: Data)?
        var foundThreadSettings: (offset: UInt64, line: Data)?

        func inspect(_ lineStart: UInt64, _ line: Data) {
            guard lineStart < beforeOffset,
                  let envelope = try? JSONDecoder().decode(Preamble.self, from: line) else { return }
            if foundTurnContext == nil && envelope.type == "turn_context" {
                foundTurnContext = (lineStart, line)
            } else if foundThreadSettings == nil && envelope.type == "event_msg",
                      envelope.payload?.type == "thread_settings_applied" {
                foundThreadSettings = (lineStart, line)
            }
        }

        var cursor = beforeOffset
        var lastCheckedLineStart: UInt64 = .max
        if let (straddleStart, straddleLine) = extractCompleteLine(fd: fd, around: beforeOffset, fileSize: fileSize) {
            lastCheckedLineStart = straddleStart
            inspect(straddleStart, straddleLine)
            cursor = straddleStart
        }

        let chunkSize: UInt64 = 256 * 1024
        let needleOverlap = UInt64(max(turnContextNeedle.count, threadSettingsNeedle.count))

        outer: while cursor > 0 && (foundTurnContext == nil || foundThreadSettings == nil) {
            let start = cursor > chunkSize ? cursor - chunkSize : 0
            let len = Int(cursor - start)
            let chunk = readExact(fd: fd, offset: start, length: len)
            var searchEnd = chunk.endIndex

            while foundTurnContext == nil || foundThreadSettings == nil {
                var bestRange: Range<Data.Index>?
                if foundTurnContext == nil,
                   let r = chunk[chunk.startIndex..<searchEnd].range(of: turnContextNeedle, options: .backwards) {
                    bestRange = r
                }
                if foundThreadSettings == nil,
                   let r = chunk[chunk.startIndex..<searchEnd].range(of: threadSettingsNeedle, options: .backwards) {
                    if let cur = bestRange {
                        if r.lowerBound > cur.lowerBound { bestRange = r }
                    } else {
                        bestRange = r
                    }
                }
                guard let range = bestRange else { break }

                let matchOffset = start + UInt64(range.lowerBound - chunk.startIndex)
                if let (lineStart, line) = extractCompleteLine(fd: fd, around: matchOffset, fileSize: fileSize) {
                    if lineStart < lastCheckedLineStart {
                        lastCheckedLineStart = lineStart
                        inspect(lineStart, line)
                    }
                    if lineStart <= start {
                        cursor = lineStart
                        continue outer
                    }
                    let nextLocal = Int(lineStart - start)
                    searchEnd = chunk.index(chunk.startIndex, offsetBy: nextLocal)
                } else {
                    if range.lowerBound == chunk.startIndex { break }
                    searchEnd = range.lowerBound
                }
            }

            if start == 0 { break }
            let nextCursor = start + min(needleOverlap, cursor - start)
            if nextCursor >= cursor { break }
            cursor = nextCursor
        }

        var found: [(offset: UInt64, line: Data)] = []
        if let tc = foundTurnContext { found.append(tc) }
        if let ts = foundThreadSettings { found.append(ts) }
        found.sort { $0.offset < $1.offset }
        for item in found {
            if !result.contains(item.line) {
                result.append(item.line)
            }
        }
        return result
    }

    /// Extracts the complete newline-delimited line containing `fileOffset`, even if it spans multiple chunks.
    private static func extractCompleteLine(fd: Int32, around fileOffset: UInt64, fileSize: UInt64) -> (lineStart: UInt64, data: Data)? {
        let step: UInt64 = 64 * 1024

        // Find start of line (byte right after previous `\n`, or 0)
        var lineStart: UInt64 = 0
        var backCursor = fileOffset
        let backMin = fileOffset > maxLineBytes ? fileOffset - maxLineBytes : 0
        var foundStart = false
        while backCursor > backMin {
            let chunkStart = backCursor > step ? max(backMin, backCursor - step) : backMin
            let chunk = readExact(fd: fd, offset: chunkStart, length: Int(backCursor - chunkStart))
            if let nl = chunk.lastIndex(of: UInt8(ascii: "\n")) {
                lineStart = chunkStart + UInt64(nl - chunk.startIndex) + 1
                foundStart = true
                break
            }
            if chunkStart == 0 {
                lineStart = 0
                foundStart = true
                break
            }
            backCursor = chunkStart
        }
        if !foundStart && backMin == 0 { lineStart = 0; foundStart = true }
        guard foundStart else { return nil }

        // A final newline is required, including when recovering a straddling preamble.
        var lineEnd: UInt64 = 0
        var fwdCursor = fileOffset
        let fwdMax = min(fileSize, lineStart + maxLineBytes + 1)
        var foundEnd = false
        while fwdCursor < fwdMax {
            let readLen = Int(min(step, fwdMax - fwdCursor))
            let chunk = readExact(fd: fd, offset: fwdCursor, length: readLen)
            guard !chunk.isEmpty else { break }
            if let nl = chunk.firstIndex(of: UInt8(ascii: "\n")) {
                lineEnd = fwdCursor + UInt64(nl - chunk.startIndex)
                foundEnd = true
                break
            }
            fwdCursor += UInt64(chunk.count)
        }
        guard foundEnd, lineEnd > lineStart, lineEnd - lineStart <= maxLineBytes else { return nil }

        var line = readExact(fd: fd, offset: lineStart, length: Int(lineEnd - lineStart))
        if line.last == UInt8(ascii: "\r") { line.removeLast() }
        return line.isEmpty ? nil : (lineStart, line)
    }

    private static func readExact(fd: Int32, offset: UInt64, length: Int) -> Data {
        guard length > 0, lseek(fd, off_t(offset), SEEK_SET) >= 0 else { return Data() }
        var buf = Data(count: length)
        var got = 0
        while got < length {
            let n: Int = buf.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return Darwin.read(fd, base.advanced(by: got), length - got)
            }
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            got += n
        }
        if got < length { buf.removeSubrange(got..<length) }
        return buf
    }
}
