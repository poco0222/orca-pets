import Foundation

public struct OrcaPollContext: Equatable, Sendable {
    public var displayMode: DisplayMode
    public var isManuallyPaused: Bool
    public var isManuallyHidden: Bool
    public var isPreviewOverrideActive: Bool
    public var isScreenLocked: Bool
    public var isSystemAsleep: Bool
    public var isOrcaRunning: Bool
    public var isOrcaFrontmost: Bool
    public var isOrcaHidden: Bool
    public var isPanelVisible: Bool
    public var orcaPID: Int32?

    public init(
        displayMode: DisplayMode, isManuallyPaused: Bool, isManuallyHidden: Bool,
        isPreviewOverrideActive: Bool, isScreenLocked: Bool, isSystemAsleep: Bool,
        isOrcaRunning: Bool, isOrcaFrontmost: Bool, isOrcaHidden: Bool, isPanelVisible: Bool, orcaPID: Int32?
    ) {
        self.displayMode = displayMode
        self.isManuallyPaused = isManuallyPaused
        self.isManuallyHidden = isManuallyHidden
        self.isPreviewOverrideActive = isPreviewOverrideActive
        self.isScreenLocked = isScreenLocked
        self.isSystemAsleep = isSystemAsleep
        self.isOrcaRunning = isOrcaRunning
        self.isOrcaFrontmost = isOrcaFrontmost
        self.isOrcaHidden = isOrcaHidden
        self.isPanelVisible = isPanelVisible
        self.orcaPID = orcaPID
    }
}

public enum OrcaPollPolicy {
    public static let activeInterval: TimeInterval = 2.5
    public static let backgroundDesktopInterval: TimeInterval = 15.0
    public static let maxBackoffInterval: TimeInterval = 60.0

    public static func nextInterval(for context: OrcaPollContext, consecutiveFailures: Int) -> TimeInterval? {
        guard !context.isManuallyPaused, !context.isManuallyHidden, !context.isPreviewOverrideActive,
              !context.isScreenLocked, !context.isSystemAsleep, context.isOrcaRunning, context.isPanelVisible,
              context.displayMode != .dockToOrca || (context.isOrcaFrontmost && !context.isOrcaHidden)
        else { return nil }
        let base = context.isOrcaFrontmost ? activeInterval : backgroundDesktopInterval
        guard consecutiveFailures > 0 else { return base }
        return min(maxBackoffInterval, base * pow(2, Double(min(consecutiveFailures, 4))))
    }
}

public enum OrcaCLIError: Error, Equatable, Sendable {
    case executableNotFound
    case launchFailed(String)
    case timedOut
    case cancelled
    case nonZeroExit(Int32)
    case outputTooLarge
    case invalidPayload(OrcaWorktreePSParseError)
}

public protocol OrcaSnapshotFetching: Sendable {
    func fetchSnapshot(executableURL: URL) async throws -> OrcaWorktreePSSnapshot
}

public final class OrcaCLIRunner: OrcaSnapshotFetching, Sendable {
    public static let defaultExecutablePath = "/Applications/Orca.app/Contents/Resources/bin/orca"
    public static let defaultArguments = ["worktree", "ps", "--environment", "local", "--json"]

    private let timeout: TimeInterval
    private let terminationGracePeriod: TimeInterval
    private let maxOutputBytes: Int
    private let environment: [String: String]

    public init(
        timeout: TimeInterval = 3, terminationGracePeriod: TimeInterval = 0.5, maxOutputBytes: Int = 2 * 1024 * 1024,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) {
        self.timeout = timeout
        self.terminationGracePeriod = terminationGracePeriod
        self.maxOutputBytes = max(0, maxOutputBytes)
        self.environment = Self.sanitizedEnvironment(from: environment)
    }

    public static func sanitizedEnvironment(from source: [String: String]) -> [String: String] {
        var environment = source.filter { !$0.key.hasPrefix("ORCA_") && $0.key != "NODE_OPTIONS" && $0.key != "NODE_REPL_EXTERNAL_MODULE" }
        if environment["PATH"] == nil { environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin" }
        return environment
    }

    public static func resolveExecutableURL(
        runningOrcaBundleURL: URL?, fallbackPath: String = defaultExecutablePath, fileManager: FileManager = .default
    ) -> URL? {
        let candidates = [runningOrcaBundleURL?.appendingPathComponent("Contents/Resources/bin/orca"), URL(fileURLWithPath: fallbackPath)]
        return candidates.compactMap { $0 }.first {
            var isDirectory: ObjCBool = false
            return fileManager.fileExists(atPath: $0.path, isDirectory: &isDirectory) &&
                !isDirectory.boolValue && fileManager.isExecutableFile(atPath: $0.path)
        }
    }

    public func fetchSnapshot(executableURL: URL) async throws -> OrcaWorktreePSSnapshot {
        guard !Task.isCancelled else { throw OrcaCLIError.cancelled }
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else { throw OrcaCLIError.executableNotFound }
        let command = SnapshotCommand(gracePeriod: terminationGracePeriod, maxOutputBytes: maxOutputBytes)
        let data = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                command.start(executableURL, environment: environment, timeout: timeout, continuation: continuation)
            }
        } onCancel: {
            command.cancel()
        }
        guard !Task.isCancelled else { throw OrcaCLIError.cancelled }
        do {
            return try OrcaWorktreePSParser.decode(data)
        } catch let error as OrcaWorktreePSParseError {
            throw OrcaCLIError.invalidPayload(error)
        }
    }
}

// A single queue owns the process, pipe reader, timeout and continuation, including cancellation before launch.
private final class SnapshotCommand: @unchecked Sendable {
    private let queue = DispatchQueue(label: "MikoPet.OrcaCLI")
    private let process = Process()
    private let gracePeriod: TimeInterval
    private let maxOutputBytes: Int
    private var continuation: CheckedContinuation<Data, any Error>?
    private var reader: DispatchSourceRead?
    private var output = Data()
    private var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    private var error: OrcaCLIError?
    private var exitStatus: Int32?
    private var signalTarget: pid_t?
    private var waitingForKill = false

    init(gracePeriod: TimeInterval, maxOutputBytes: Int) {
        self.gracePeriod = gracePeriod
        self.maxOutputBytes = maxOutputBytes
    }

    func start(_ url: URL, environment: [String: String], timeout: TimeInterval, continuation: CheckedContinuation<Data, any Error>) {
        queue.async { [self] in
            if let error { continuation.resume(throwing: error); return }
            self.continuation = continuation
            let pipe = Pipe()
            process.executableURL = url
            process.arguments = OrcaCLIRunner.defaultArguments
            process.environment = environment
            process.currentDirectoryURL = URL(fileURLWithPath: "/")
            process.standardInput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.standardOutput = pipe
            process.terminationHandler = { [weak self] child in
                self?.recordExit(child.terminationStatus)
            }
            do {
                try process.run()
            } catch {
                self.continuation = nil
                continuation.resume(throwing: OrcaCLIError.launchFailed("Could not launch Orca CLI"))
                return
            }
            let pid = process.processIdentifier
            // The CLI's group can outlive its leader if a helper inherits stdout.
            signalTarget = kill(-pid, 0) == 0 ? -pid : pid
            let handle = pipe.fileHandleForReading
            let descriptor = handle.fileDescriptor
            let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
            source.setEventHandler { [weak self] in self?.readOutput(from: descriptor) }
            source.setCancelHandler { try? handle.close() }
            reader = source
            source.resume()
            queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.abort(.timedOut) }
        }
    }

    func cancel() {
        queue.async { self.abort(.cancelled) }
    }

    private func readOutput(from descriptor: Int32) {
        guard reader != nil else { return }
        let count = read(descriptor, &buffer, buffer.count)
        if count > 0 {
            guard count <= maxOutputBytes - output.count else { abort(.outputTooLarge); return }
            output.append(contentsOf: buffer.prefix(count))
        } else if count == 0 {
            closeReader()
            finishIfReady()
        } else if errno != EINTR && errno != EAGAIN {
            abort(.invalidPayload(.invalidPayload))
        }
    }

    private func recordExit(_ status: Int32) {
        queue.async {
            self.exitStatus = status
            self.finishIfReady()
        }
    }

    private func abort(_ reason: OrcaCLIError) {
        guard error == nil else { return }
        error = reason
        closeReader()
        guard continuation != nil, let target = signalTarget,
              (target < 0 || process.isRunning), kill(target, SIGTERM) == 0
        else { finishIfReady(); return }
        waitingForKill = true
        queue.asyncAfter(deadline: .now() + gracePeriod) { [weak self] in
            guard let self, waitingForKill else { return }
            if target < 0 || process.isRunning { kill(target, SIGKILL) }
            waitingForKill = false
            finishIfReady()
        }
    }

    private func closeReader() {
        reader?.cancel()
        reader = nil
    }

    private func finishIfReady() {
        guard let continuation, let exitStatus, reader == nil else { return }
        // The leader may exit on TERM while a descendant still holds the inherited pipe.
        if waitingForKill, let target = signalTarget, target < 0, kill(target, 0) == 0 { return }
        waitingForKill = false
        self.continuation = nil
        if let error {
            continuation.resume(throwing: error)
        } else if exitStatus != 0 {
            continuation.resume(throwing: OrcaCLIError.nonZeroExit(exitStatus))
        } else {
            continuation.resume(returning: output)
        }
    }
}

@MainActor
public final class OrcaStatePoller {
    public enum PollEvent: Equatable, Sendable {
        case baselineResetRequired
        case snapshot(OrcaWorktreePSSnapshot)
        case statusChanged(OrcaSyncStatus)
    }

    public var onEvent: ((PollEvent) -> Void)?

    private let fetcher: any OrcaSnapshotFetching
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let now: @Sendable () -> TimeInterval
    private var context: OrcaPollContext?
    private var executableURL: URL?
    private var generation: UInt64 = 0
    private var failures = 0
    private var status: OrcaSyncStatus?
    private var pendingImmediatePoll = false
    private var timer: Task<Void, Never>?
    private var flight: Task<Void, Never>?

    public init(
        fetcher: any OrcaSnapshotFetching = OrcaCLIRunner(),
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.fetcher = fetcher
        self.sleep = sleep
        self.now = now
    }

    public func update(context newContext: OrcaPollContext, executableURL newURL: URL?, triggerImmediateIfEligible: Bool = false) {
        let oldInterval = nextInterval
        let pidChanged = context != nil && context?.orcaPID != newContext.orcaPID
        let urlChanged = executableURL != newURL
        context = newContext
        executableURL = newURL
        let newInterval = nextInterval
        let eligibilityChanged = (oldInterval == nil) != (newInterval == nil)
        let replaced = pidChanged || eligibilityChanged || (urlChanged && newInterval != nil)
        if replaced { invalidate() }
        let revision = generation
        if pidChanged || (replaced && newInterval != nil) {
            onEvent?(.baselineResetRequired)
        }
        guard generation == revision else { return }
        if newInterval == nil {
            if !newContext.isOrcaRunning {
                publish(.orcaOffline)
            } else if OrcaPollPolicy.nextInterval(for: newContext, consecutiveFailures: 0) == nil {
                publish(.paused)
            } else {
                publish(.cliUnavailable)
            }
        } else if replaced || triggerImmediateIfEligible {
            if replaced { publish(.reconnecting) }
            if generation == revision { triggerImmediatePoll() }
        } else if newInterval != oldInterval && flight == nil {
            schedule()
        }
    }

    public func triggerImmediatePoll() {
        guard nextInterval != nil, let executableURL, let context else { return }
        timer?.cancel()
        timer = nil
        guard flight == nil else { pendingImmediatePoll = true; return }
        let revision = generation
        let pid = context.orcaPID
        pendingImmediatePoll = false
        flight = Task { [weak self, fetcher] in
            let result: Result<OrcaWorktreePSSnapshot, any Error>
            do {
                try Task.checkCancellation()
                result = .success(try await fetcher.fetchSnapshot(executableURL: executableURL))
            } catch {
                result = .failure(error)
            }
            self?.finished(result, generation: revision, pid: pid)
        }
    }

    public func stop() {
        invalidate()
        context = nil
        executableURL = nil
        publish(.paused)
    }

    private var nextInterval: TimeInterval? {
        guard executableURL != nil, let context else { return nil }
        return OrcaPollPolicy.nextInterval(for: context, consecutiveFailures: failures)
    }

    private func invalidate() {
        generation += 1
        failures = 0
        pendingImmediatePoll = false
        timer?.cancel()
        timer = nil
        // Keep the slot occupied until the cancelled fetch actually returns.
        flight?.cancel()
    }

    private func finished(_ result: Result<OrcaWorktreePSSnapshot, any Error>, generation revision: UInt64, pid: Int32?) {
        flight = nil
        if generation == revision, context?.orcaPID == pid, nextInterval != nil {
            switch result {
            case let .success(snapshot):
                failures = 0
                publish(snapshot.truncated ? .livePartial : .live)
                if generation == revision { onEvent?(.snapshot(snapshot)) }
            case let .failure(error):
                failures = min(failures + 1, 4)
                switch error as? OrcaCLIError {
                case .executableNotFound, .launchFailed: publish(.cliUnavailable)
                default: publish(.reconnecting)
                }
            }
        }
        guard flight == nil, nextInterval != nil else { return }
        if pendingImmediatePoll { triggerImmediatePoll() } else { schedule() }
    }

    private func schedule() {
        timer?.cancel()
        guard let interval = nextInterval else { return }
        let deadline = now() + interval
        timer = Task { [weak self, sleep, now] in
            do { try await sleep(max(0, deadline - now())) } catch { return }
            if !Task.isCancelled { self?.triggerImmediatePoll() }
        }
    }

    private func publish(_ newStatus: OrcaSyncStatus) {
        guard status != newStatus else { return }
        status = newStatus
        onEvent?(.statusChanged(newStatus))
    }
}
