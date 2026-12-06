import Darwin
import Foundation
import Testing

struct TempCIWatchdogTests {
    @Test func armCIWatchdogIfNeeded() {
        guard ProcessInfo.processInfo.environment["CI"] != nil else { return }
        setvbuf(stdout, nil, _IOLBF, 0)
        setvbuf(stderr, nil, _IOLBF, 0)
        Thread.detachNewThread {
            Darwin.sleep(60)
            fputs("\n=== CI WATCHDOG: process hung >60s, sampling pid \(getpid()) ===\n", stderr)
            fflush(stderr)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
            p.arguments = ["\(getpid())", "1", "-mayDie"]
            p.standardOutput = FileHandle.standardError
            p.standardError = FileHandle.standardError
            try? p.run()
            p.waitUntilExit()
            fflush(stdout)
            fflush(stderr)
            _exit(42)
        }
    }
}
