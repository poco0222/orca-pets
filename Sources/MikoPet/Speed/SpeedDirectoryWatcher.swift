import CoreServices
import Foundation

/// Thin FSEvents wrapper that wakes the monitor on local directory changes with near-zero idle overhead.
final class SpeedDirectoryWatcher: @unchecked Sendable {
    private var stream: FSEventStreamRef?
    private let onEvent: () -> Void

    init(paths: [String], queue: DispatchQueue, latency: CFTimeInterval = 0.15, onEvent: @escaping () -> Void) {
        self.onEvent = onEvent
        let existing = Self.existingDirectories(paths)
        guard !existing.isEmpty else { return }

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, eventFlags, _ in
            guard let info else { return }
            if SpeedDirectoryWatcher.hasRelevantEvent(numEvents: numEvents, eventPaths: eventPaths, eventFlags: eventFlags) {
                let watcher = Unmanaged<SpeedDirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
                watcher.onEvent()
            }
        }

        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot
        )
        if let created = FSEventStreamCreate(
            nil,
            callback,
            &context,
            existing as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            latency,
            flags
        ) {
            FSEventStreamSetDispatchQueue(created, queue)
            if FSEventStreamStart(created) {
                stream = created
            } else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
            }
        }
    }

    static func existingDirectories(_ paths: [String]) -> [String] {
        Array(Set(paths)).sorted().filter {
            var isDirectory = ObjCBool(false)
            return FileManager.default.fileExists(atPath: $0, isDirectory: &isDirectory) && isDirectory.boolValue
        }
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    static func hasRelevantEvent(
        numEvents: Int,
        eventPaths: UnsafeMutableRawPointer,
        eventFlags: UnsafePointer<FSEventStreamEventFlags>
    ) -> Bool {
        guard numEvents > 0 else { return false }
        let rescanFlags = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs
                | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped
                | kFSEventStreamEventFlagRootChanged
        )
        let paths = eventPaths.assumingMemoryBound(to: UnsafePointer<CChar>.self)
        for i in 0..<numEvents {
            if (eventFlags[i] & rescanFlags) != 0 { return true }
            if isRelevantCPath(paths[i]) { return true }
        }
        return false
    }

    static func isRelevantPath(_ path: String) -> Bool {
        path.withCString(isRelevantCPath)
    }

    private static func isRelevantCPath(_ cPath: UnsafePointer<CChar>) -> Bool {
        let len = strlen(cPath)
        func endsWith(_ suffix: StaticString, before end: Int) -> Bool {
            let sLen = suffix.utf8CodeUnitCount
            guard end >= sLen else { return false }
            return memcmp(cPath.advanced(by: end - sLen), suffix.utf8Start, sLen) == 0
        }

        if endsWith(".jsonl", before: len) { return true }

        let dbEnd: Int
        if endsWith(".db", before: len) {
            dbEnd = len
        } else if endsWith(".db-wal", before: len) || endsWith(".db-shm", before: len) {
            dbEnd = len - 4
        } else {
            return false
        }

        let ignored: StaticString = "conversation_summaries.db"
        let iLen = ignored.utf8CodeUnitCount
        if dbEnd >= iLen,
           memcmp(cPath.advanced(by: dbEnd - iLen), ignored.utf8Start, iLen) == 0,
           (dbEnd == iLen || cPath[dbEnd - iLen - 1] == 47) {
            return false
        }
        return true
    }

    deinit {
        stop()
    }
}
