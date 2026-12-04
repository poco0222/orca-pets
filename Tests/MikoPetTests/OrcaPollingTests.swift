import Foundation
import MikoPetCore
import Testing

@Suite("Orca CLI and polling")
struct OrcaPollingTests {
    private let foreground = OrcaPollContext(
        displayMode: .dockToOrca, isManuallyPaused: false, isManuallyHidden: false, isPreviewOverrideActive: false,
        isScreenLocked: false, isSystemAsleep: false, isOrcaRunning: true, isOrcaFrontmost: true,
        isOrcaHidden: false, isPanelVisible: true, orcaPID: 41
    )
    private let executable = URL(fileURLWithPath: "/test/orca")
    private let emptyResponse = #"{"ok":true,"result":{"worktrees":[]}}"#

    @Test func intervalsRespectEveryGateAndBoundBackoff() {
        let gates: [(WritableKeyPath<OrcaPollContext, Bool>, Bool)] = [
            (\.isManuallyPaused, true), (\.isManuallyHidden, true), (\.isPreviewOverrideActive, true),
            (\.isScreenLocked, true), (\.isSystemAsleep, true), (\.isOrcaRunning, false), (\.isPanelVisible, false),
        ]
        for mode in DisplayMode.allCases {
            for (key, value) in gates {
                var context = foreground
                context.displayMode = mode
                context[keyPath: key] = value
                #expect(OrcaPollPolicy.nextInterval(for: context, consecutiveFailures: 3) == nil)
            }
        }
        var context = foreground
        let counts = [-1, 0, 1, 2, 3, 4, Int.max]
        #expect(counts.map { OrcaPollPolicy.nextInterval(for: context, consecutiveFailures: $0) } == [2.5, 2.5, 5, 10, 20, 40, 40])
        context.isOrcaFrontmost = false
        #expect(OrcaPollPolicy.nextInterval(for: context, consecutiveFailures: 0) == nil)
        context.isOrcaFrontmost = true
        context.isOrcaHidden = true
        #expect(OrcaPollPolicy.nextInterval(for: context, consecutiveFailures: 0) == nil)
        context.displayMode = .alwaysOnDesktop
        context.isOrcaFrontmost = false
        #expect(counts.map { OrcaPollPolicy.nextInterval(for: context, consecutiveFailures: $0) } == [15, 15, 30, 60, 60, 60, 60])
    }

    @Test func stripsInheritedRoutingAndNodeInjection() {
        let env = ["ORCA_": "", "ORCA_DATA": "bad", "ORCA_ENVIRONMENT": "bad", "NODE_OPTIONS": "bad",
                   "NODE_REPL_EXTERNAL_MODULE": "bad", "ORCAS": "ok", "OTHER": "ok", "PATH": "/fixture/bin"]
        #expect(OrcaCLIRunner.sanitizedEnvironment(from: env) == ["ORCAS": "ok", "OTHER": "ok", "PATH": "/fixture/bin"])
        #expect(OrcaCLIRunner.sanitizedEnvironment(from: [:]) == ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin"])
    }

    private func withCLI(
        _ script: String, isolation: isolated (any Actor)? = #isolation, run: (URL) async throws -> Void
    ) async throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        let cli = directory.appendingPathComponent("orca-fixture")
        try ("#!/bin/sh\n" + script + "\n").write(to: cli, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cli.path)
        try await run(cli)
    }

    @Test func resolvesExecutableBundleBeforeFallback() async throws {
        try await withCLI("exit 0") { fallback in
            let fm = FileManager.default
            let bundle = fallback.deletingLastPathComponent().appendingPathComponent("Fixture.app")
            let bundled = bundle.appendingPathComponent("Contents/Resources/bin/orca")
            try fm.createDirectory(at: bundled.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.copyItem(at: fallback, to: bundled)
            #expect(OrcaCLIRunner.resolveExecutableURL(runningOrcaBundleURL: bundle, fallbackPath: fallback.path) == bundled)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: bundled.path)
            #expect(OrcaCLIRunner.resolveExecutableURL(runningOrcaBundleURL: bundle, fallbackPath: fallback.path) == fallback)
            #expect(OrcaCLIRunner.resolveExecutableURL(runningOrcaBundleURL: nil, fallbackPath: bundle.path) == nil)
        }
    }

    @Test func subprocessReceivesFixedArgumentsRootDirectoryAndCleanEnvironment() async throws {
        let script = """
        [ "$#" -eq 5 ] && [ "$1" = worktree ] && [ "$2" = ps ] && [ "$3" = --environment ] &&
            [ "$4" = local ] && [ "$5" = --json ] && [ "$PWD" = / ] && [ "$KEEP" = kept ] &&
            [ "$PATH" = /usr/bin:/bin:/usr/sbin:/sbin ] && [ -z "$ORCA_ENVIRONMENT$NODE_OPTIONS$NODE_REPL_EXTERNAL_MODULE" ] || exit 19
        if read -r input; then exit 20; fi
        printf '%s' '\(emptyResponse)'
        """
        let env = ["ORCA_ENVIRONMENT": "fixture", "NODE_OPTIONS": "fixture", "NODE_REPL_EXTERNAL_MODULE": "fixture", "KEEP": "kept"]
        try await withCLI(script) { url in
            let snapshot = try await OrcaCLIRunner(environment: env).fetchSnapshot(executableURL: url)
            #expect(snapshot.worktrees.isEmpty)
        }
    }

    @Test func largeStdoutAndStderrDrainWithoutBlocking() async throws {
        let script = #"""
        /bin/dd if=/dev/zero bs=1024 count=160 >&2
        printf '{"ok":true,"result":{"worktrees":[]},"ignored":"'
        /bin/dd if=/dev/zero bs=1024 count=160 2>/dev/null | /usr/bin/tr '\000' x
        printf '"}'
        """#
        try await withCLI(script) { url in
            let snapshot = try await OrcaCLIRunner().fetchSnapshot(executableURL: url)
            #expect(snapshot.worktrees.isEmpty)
            await #expect(throws: OrcaCLIError.outputTooLarge) {
                try await OrcaCLIRunner(maxOutputBytes: 8192).fetchSnapshot(executableURL: url)
            }
        }
    }

    @Test func waitsForBothExitAndEOF() async throws {
        try await withCLI("printf '%s' '\(emptyResponse)'; exec 1>&-; /bin/sleep 0.06; exit 23") { url in
            await #expect(throws: OrcaCLIError.nonZeroExit(23)) { try await OrcaCLIRunner().fetchSnapshot(executableURL: url) }
        }
        try await withCLI("( /bin/sleep 0.06; printf '%s' '\(emptyResponse)' ) &\nexit 0") { url in
            let snapshot = try await OrcaCLIRunner().fetchSnapshot(executableURL: url)
            #expect(snapshot.worktrees.isEmpty)
        }
        try await withCLI("printf 'synthetic-invalid-input'") { url in
            await #expect(throws: OrcaCLIError.invalidPayload(.invalidPayload)) { try await OrcaCLIRunner().fetchSnapshot(executableURL: url) }
        }
    }

    private func assertReaped(_ url: URL) throws {
        let marker = url.appendingPathExtension("pid")
        let text = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try #require(Int32(text))
        let result = kill(pid, 0)
        let code = errno
        #expect(result == -1 && code == ESRCH)
    }

    @Test func killsAndReapsCLIThatIgnoresTERM() async throws {
        try await withCLI("trap '' TERM\necho $$ > \"$0.pid\"\nexec /bin/sleep 30") { url in
            let runner = OrcaCLIRunner(timeout: 0.6, terminationGracePeriod: 0.05)
            await #expect(throws: OrcaCLIError.timedOut) { try await runner.fetchSnapshot(executableURL: url) }
            try assertReaped(url)
        }
    }

    @Test func timeoutAlsoStopsHelperHoldingStdoutAfterCLIExit() async throws {
        let script = "(trap '' TERM; exec /bin/sleep 15) &\necho $! > \"$0.pid\"\nexit 0"
        try await withCLI(script) { url in
            let runner = OrcaCLIRunner(timeout: 0.6, terminationGracePeriod: 0.05)
            await #expect(throws: OrcaCLIError.timedOut) { try await runner.fetchSnapshot(executableURL: url) }
            // The helper was reparented when the leader exited; macOS performs its final reap.
            let text = try String(contentsOf: url.appendingPathExtension("pid"), encoding: .utf8)
            let pid = try #require(Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)))
            let deadline = ContinuousClock.now + .seconds(1)
            while kill(pid, 0) == 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            try assertReaped(url)
        }
    }

    @Test(arguments: [true, false]) func cancellationRacesTimeout(cancelFirst: Bool) async throws {
        let script = #"""
        trap 'echo term > "$0.term"' TERM
        echo $$ > "$0.pid"
        while :; do /bin/sleep 0.02; done
        """#
        try await withCLI(script) { url in
            let runner = OrcaCLIRunner(timeout: 0.6, terminationGracePeriod: 0.9)
            let task = Task { try await runner.fetchSnapshot(executableURL: url) }
            let marker = url.appendingPathExtension(cancelFirst ? "pid" : "term")
            let deadline = ContinuousClock.now + .seconds(4)
            while !FileManager.default.fileExists(atPath: marker.path) && ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(5))
            }
            #expect(FileManager.default.fileExists(atPath: marker.path))
            task.cancel()
            let expected: OrcaCLIError = cancelFirst ? .cancelled : .timedOut
            await #expect(throws: expected) { try await task.value }
            try assertReaped(url)
        }
    }

    @MainActor private final class GatedFetcher: OrcaSnapshotFetching {
        var requests = 0
        var peak = 0
        private var waiters: [CheckedContinuation<OrcaWorktreePSSnapshot, any Error>] = []

        func fetchSnapshot(executableURL: URL) async throws -> OrcaWorktreePSSnapshot {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(continuation)
                requests += 1
                peak = max(peak, waiters.count)
            }
        }

        func finish(_ result: Result<OrcaWorktreePSSnapshot, any Error>) {
            waiters.removeFirst().resume(with: result)
        }
    }

    @MainActor private final class TimerClock {
        var intervals: [TimeInterval] = []
        private var tick: AsyncStream<Void>.Continuation?

        func sleep(_ interval: TimeInterval) async throws {
            try Task.checkCancellation()
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            tick = continuation
            intervals.append(interval)
            var iterator = stream.makeAsyncIterator()
            _ = await iterator.next()
            try Task.checkCancellation()
        }

        func fire() {
            tick?.yield()
            tick?.finish()
        }
    }

    @MainActor private func waitFor(_ condition: () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !condition() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(condition(), sourceLocation: sourceLocation)
    }

    @Test @MainActor func geometryUpdatesPreserveTimerAndBackoff() async throws {
        let fetcher = GatedFetcher()
        let clock = TimerClock()
        let poller = OrcaStatePoller(fetcher: fetcher, sleep: { try await clock.sleep($0) }, now: { 0 })
        defer { poller.stop() }
        var events: [OrcaStatePoller.PollEvent] = []
        poller.onEvent = { events.append($0) }
        var context = foreground
        poller.update(context: context, executableURL: executable)
        try await waitFor { fetcher.requests == 1 }
        for _ in 0..<100 { poller.update(context: context, executableURL: executable) }
        let full = try OrcaWorktreePSParser.decode(Data(emptyResponse.utf8))
        fetcher.finish(.success(full))
        try await waitFor { clock.intervals == [2.5] }
        #expect(events == [.baselineResetRequired, .statusChanged(.reconnecting), .statusChanged(.live), .snapshot(full)])
        // Space repeated geometry callbacks across scheduler turns while the fake clock stays still.
        for _ in 0..<100 {
            poller.update(context: context, executableURL: executable)
            await Task.yield()
        }
        #expect(clock.intervals == [2.5] && fetcher.requests == 1)
        clock.fire()
        try await waitFor { fetcher.requests == 2 }
        fetcher.finish(.failure(OrcaCLIError.timedOut))
        try await waitFor { clock.intervals == [2.5, 5] }
        #expect(events.last == .statusChanged(.reconnecting))
        context.displayMode = .alwaysOnDesktop
        context.isOrcaFrontmost = false
        poller.update(context: context, executableURL: executable)
        try await waitFor { clock.intervals == [2.5, 5, 30] }
        clock.fire()
        try await waitFor { fetcher.requests == 3 }
        let partial = try OrcaWorktreePSParser.decode(Data(#"{"ok":true,"result":{"worktrees":[],"truncated":true}}"#.utf8))
        fetcher.finish(.success(partial))
        try await waitFor { clock.intervals == [2.5, 5, 30, 15] }
        #expect(events.suffix(2) == [.statusChanged(.livePartial), .snapshot(partial)])
        #expect(fetcher.peak == 1)
    }

    @Test(arguments: [true, false]) @MainActor func pidChangeWaitsForReapingAndDropsStaleResults(staleSuccess: Bool) async throws {
        let fetcher = GatedFetcher()
        let clock = TimerClock()
        let poller = OrcaStatePoller(fetcher: fetcher, sleep: { try await clock.sleep($0) }, now: { 0 })
        defer { poller.stop() }
        var events: [OrcaStatePoller.PollEvent] = []
        poller.onEvent = { events.append($0) }
        var context = foreground
        poller.update(context: context, executableURL: executable)
        try await waitFor { fetcher.requests == 1 }
        poller.triggerImmediatePoll()
        context.orcaPID = 42
        poller.update(context: context, executableURL: executable)
        for _ in 0..<20 { poller.triggerImmediatePoll(); await Task.yield() }
        #expect(fetcher.requests == 1)
        let frame = try OrcaWorktreePSParser.decode(Data(emptyResponse.utf8))
        fetcher.finish(staleSuccess ? .success(frame) : .failure(OrcaCLIError.executableNotFound))
        try await waitFor { fetcher.requests == 2 }
        #expect(events == [.baselineResetRequired, .statusChanged(.reconnecting), .baselineResetRequired])
        #expect(clock.intervals.isEmpty)
        fetcher.finish(.failure(OrcaCLIError.timedOut))
        try await waitFor { clock.intervals == [5] }
        context.isManuallyPaused = true
        poller.update(context: context, executableURL: executable)
        clock.fire()
        context.isManuallyPaused = false
        poller.update(context: context, executableURL: executable)
        try await waitFor { fetcher.requests == 3 }
        fetcher.finish(.failure(OrcaCLIError.executableNotFound))
        try await waitFor { clock.intervals == [5, 5] }
        #expect(events.suffix(4) == [.statusChanged(.paused), .baselineResetRequired, .statusChanged(.reconnecting), .statusChanged(.cliUnavailable)])
        #expect(fetcher.peak == 1)
    }

    @Test @MainActor func pendingImmediateRequestsCoalesceAndClearOnDisable() async throws {
        let fetcher = GatedFetcher()
        let clock = TimerClock()
        let poller = OrcaStatePoller(fetcher: fetcher, sleep: { try await clock.sleep($0) }, now: { 0 })
        var events: [OrcaStatePoller.PollEvent] = []
        poller.onEvent = { events.append($0) }
        var context = foreground
        poller.update(context: context, executableURL: nil)
        #expect(events == [.statusChanged(.cliUnavailable)])
        poller.update(context: context, executableURL: executable)
        try await waitFor { fetcher.requests == 1 }
        for _ in 0..<8 { poller.update(context: context, executableURL: executable, triggerImmediateIfEligible: true) }
        let full = try OrcaWorktreePSParser.decode(Data(emptyResponse.utf8))
        fetcher.finish(.success(full))
        try await waitFor { fetcher.requests == 2 }
        #expect(clock.intervals.isEmpty)
        poller.triggerImmediatePoll()
        context.isManuallyHidden = true
        poller.update(context: context, executableURL: executable, triggerImmediateIfEligible: true)
        poller.triggerImmediatePoll()
        fetcher.finish(.success(full))
        for _ in 0..<20 { await Task.yield() }
        #expect(events.last == .statusChanged(.paused) && fetcher.requests == 2 && clock.intervals.isEmpty)
        context.isOrcaRunning = false
        context.orcaPID = nil
        poller.update(context: context, executableURL: nil)
        #expect(events.last == .statusChanged(.orcaOffline))
        context = foreground
        poller.update(context: context, executableURL: executable)
        try await waitFor { fetcher.requests == 3 }
        poller.triggerImmediatePoll()
        poller.stop()
        fetcher.finish(.failure(OrcaCLIError.executableNotFound))
        for _ in 0..<20 { await Task.yield() }
        #expect(events.last == .statusChanged(.paused) && fetcher.requests == 3 && clock.intervals.isEmpty)
        #expect(fetcher.peak == 1)
    }

    @Test @MainActor func newPIDLaunchesOnlyAfterRealOldCLIIsReaped() async throws {
        let script = """
        if [ ! -f "$0.pid" ]; then
            trap '' TERM
            echo $$ > "$0.pid"
            exec /bin/sleep 30
        fi
        read -r previous < "$0.pid"
        if kill -0 "$previous" 2>/dev/null; then exit 77; fi
        echo $$ >> "$0.calls"
        printf '%s' '\(emptyResponse)'
        """
        try await withCLI(script) { url in
            let clock = TimerClock()
            let runner = OrcaCLIRunner(timeout: 5, terminationGracePeriod: 0.1)
            let poller = OrcaStatePoller(fetcher: runner, sleep: { try await clock.sleep($0) }, now: { 0 })
            defer { poller.stop() }
            var events: [OrcaStatePoller.PollEvent] = []
            poller.onEvent = { events.append($0) }
            var context = foreground
            poller.update(context: context, executableURL: url)
            try await waitFor { FileManager.default.fileExists(atPath: url.appendingPathExtension("pid").path) }
            poller.triggerImmediatePoll()
            context.isManuallyPaused = true
            poller.update(context: context, executableURL: url)
            context.isManuallyPaused = false
            context.orcaPID = 42
            poller.update(context: context, executableURL: url)
            for _ in 0..<100 { poller.update(context: context, executableURL: url) }
            try await waitFor { !clock.intervals.isEmpty }
            let frame = try OrcaWorktreePSParser.decode(Data(emptyResponse.utf8))
            #expect(clock.intervals == [2.5])
            #expect(events == [.baselineResetRequired, .statusChanged(.reconnecting), .statusChanged(.paused),
                               .baselineResetRequired, .statusChanged(.reconnecting), .statusChanged(.live), .snapshot(frame)])
            let calls = try String(contentsOf: url.appendingPathExtension("calls"), encoding: .utf8)
            #expect(calls.split(separator: "\n").count == 1)
            try assertReaped(url)
        }
    }
}
