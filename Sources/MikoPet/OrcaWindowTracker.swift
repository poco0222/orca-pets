import AppKit
import CoreGraphics
import Foundation
import MikoPetCore

struct OrcaProcessStatus: Equatable {
    let isRunning: Bool
    let isFrontmost: Bool
    let isHidden: Bool
    let pid: Int32?
    let bundleURL: URL?

    static let notRunning = OrcaProcessStatus(
        isRunning: false,
        isFrontmost: false,
        isHidden: false,
        pid: nil,
        bundleURL: nil
    )
}

struct OrcaWindowResolution: Equatable {
    let snapshot: OrcaRuntimeSnapshot
    let selectedWindow: SelectedOrcaWindow?

    static let notRunning = OrcaWindowResolution(snapshot: .notRunning, selectedWindow: nil)
}

enum OrcaTrackerChangeReason: Equatable {
    case environmentChanged
    case spaceChanged
    case geometryTick
}

/// L0 zero-permission tracker for Orca process/foreground state, screen lock/sleep latches,
/// and on-screen window frame (window list is only queried when docking to frontmost Orca).
/// Never launches Orca and never calls Accessibility, Input Monitoring, or Screen Recording APIs.
@MainActor
class OrcaWindowTracker {
    static let orcaBundleIdentifier = "com.stablyai.orca"
    private static let followPollInterval: TimeInterval = 0.25
    private static let screenLockedNotification = Notification.Name("com.apple.screenIsLocked")
    private static let screenUnlockedNotification = Notification.Name("com.apple.screenIsUnlocked")

    var onChange: ((OrcaTrackerChangeReason) -> Void)?

    private(set) var isScreenLocked = false
    private(set) var isSystemAsleep = false
    private(set) var isDisplayAsleep = false

    private var workspaceObservers: [NSObjectProtocol] = []
    private var appObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var followTimer: Timer?
    private var isTracking = false

    func stopObserving() {
        followTimer?.invalidate()
        followTimer = nil

        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()

        let defaultCenter = NotificationCenter.default
        for token in appObservers {
            defaultCenter.removeObserver(token)
        }
        appObservers.removeAll()

        let distCenter = DistributedNotificationCenter.default()
        for token in distributedObservers {
            distCenter.removeObserver(token)
        }
        distributedObservers.removeAll()

        isScreenLocked = false
        isSystemAsleep = false
        isDisplayAsleep = false
        isTracking = false
    }

    func setScreenLocked(_ locked: Bool) {
        isScreenLocked = locked
        onChange?(.environmentChanged)
    }

    func setSystemAsleep(_ asleep: Bool) {
        isSystemAsleep = asleep
        onChange?(.environmentChanged)
    }

    func setDisplayAsleep(_ asleep: Bool) {
        isDisplayAsleep = asleep
        onChange?(.environmentChanged)
    }

    func startObserving() {
        guard !isTracking else { return }
        isTracking = true

        let wsCenter = NSWorkspace.shared.notificationCenter
        let wsNames: [NSNotification.Name] = [
            NSWorkspace.didActivateApplicationNotification,
            NSWorkspace.didDeactivateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.activeSpaceDidChangeNotification,
        ]
        for name in wsNames {
            let reason: OrcaTrackerChangeReason = (name == NSWorkspace.activeSpaceDidChangeNotification)
                ? .spaceChanged
                : .environmentChanged
            let token = wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onChange?(reason)
                }
            }
            workspaceObservers.append(token)
        }

        let willSleepToken = wsCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setSystemAsleep(true)
            }
        }
        workspaceObservers.append(willSleepToken)

        let didWakeToken = wsCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setSystemAsleep(false)
            }
        }
        workspaceObservers.append(didWakeToken)

        let screensSleepToken = wsCenter.addObserver(
            forName: NSWorkspace.screensDidSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setDisplayAsleep(true)
            }
        }
        workspaceObservers.append(screensSleepToken)

        let screensWakeToken = wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setDisplayAsleep(false)
            }
        }
        workspaceObservers.append(screensWakeToken)

        let screenToken = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.onChange?(.environmentChanged)
            }
        }
        appObservers.append(screenToken)

        let distCenter = DistributedNotificationCenter.default()
        let lockToken = distCenter.addObserver(
            forName: Self.screenLockedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setScreenLocked(true)
            }
        }
        distributedObservers.append(lockToken)

        let unlockToken = distCenter.addObserver(
            forName: Self.screenUnlockedNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.setScreenLocked(false)
            }
        }
        distributedObservers.append(unlockToken)
    }

    func setFollowPollingEnabled(_ enabled: Bool) {
        if enabled {
            guard followTimer == nil else { return }
            let timer = Timer(timeInterval: Self.followPollInterval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.onChange?(.geometryTick)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            followTimer = timer
        } else {
            followTimer?.invalidate()
            followTimer = nil
        }
    }

    var screensHaveSeparateSpaces: Bool {
        NSScreen.screensHaveSeparateSpaces
    }

    func mouseLocation() -> CGPoint? {
        NSEvent.mouseLocation
    }

    func currentScreens() -> [ScreenMetrics] {
        let screens = NSScreen.screens
        let hasZeroOrigin = screens.contains { $0.frame.origin == .zero }
        return screens.enumerated().map { index, screen in
            let isPrimary = hasZeroOrigin ? (screen.frame.origin == .zero) : (index == 0)
            return ScreenMetrics(
                frame: screen.frame,
                visibleFrame: screen.visibleFrame,
                isPrimary: isPrimary
            )
        }
    }

    /// Lightweight process-only Orca status (uses NSWorkspace / NSRunningApplication only; never enumerates windows).
    func currentOrcaProcessStatus() -> OrcaProcessStatus {
        let frontmost = NSWorkspace.shared.frontmostApplication
        let regularOrcaApps = NSRunningApplication
            .runningApplications(withBundleIdentifier: Self.orcaBundleIdentifier)
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }

        let targetApp: NSRunningApplication?
        let isFrontmost: Bool
        if let frontmost,
           frontmost.bundleIdentifier == Self.orcaBundleIdentifier,
           frontmost.activationPolicy == .regular,
           !frontmost.isTerminated
        {
            targetApp = frontmost
            isFrontmost = true
        } else if let running = regularOrcaApps.first {
            targetApp = running
            isFrontmost = running.isActive
        } else {
            return .notRunning
        }

        guard let orcaApp = targetApp else {
            return .notRunning
        }

        return OrcaProcessStatus(
            isRunning: true,
            isFrontmost: isFrontmost,
            isHidden: orcaApp.isHidden,
            pid: orcaApp.processIdentifier,
            bundleURL: orcaApp.bundleURL
        )
    }

    func currentFrontmostApplicationPID() -> Int32? {
        guard let frontmost = NSWorkspace.shared.frontmostApplication, !frontmost.isTerminated else {
            return nil
        }
        return frontmost.processIdentifier
    }

    func currentOrcaResolution(
        for process: OrcaProcessStatus,
        screens: [ScreenMetrics],
        preferredAXCGFrame: CGRect? = nil,
        preferredWindowID: UInt32? = nil
    ) -> OrcaWindowResolution {
        guard process.isRunning, let pid = process.pid else {
            return .notRunning
        }

        if !process.isFrontmost || process.isHidden {
            return OrcaWindowResolution(
                snapshot: OrcaRuntimeSnapshot(
                    isRunning: true,
                    isFrontmost: process.isFrontmost,
                    isHidden: process.isHidden,
                    frontmostWindowFrame: nil
                ),
                selectedWindow: nil
            )
        }

        let candidates = fetchOnScreenWindowCandidates()
        let selected = WindowPlacement.selectOrcaWindow(
            from: candidates,
            orcaPID: pid,
            screens: screens,
            preferredAXCGFrame: preferredAXCGFrame,
            preferredWindowID: preferredWindowID
        )
        return OrcaWindowResolution(
            snapshot: OrcaRuntimeSnapshot(
                isRunning: true,
                isFrontmost: true,
                isHidden: false,
                frontmostWindowFrame: selected?.appKitFrame
            ),
            selectedWindow: selected
        )
    }

    func currentOrcaSnapshot(screens: [ScreenMetrics]) -> OrcaRuntimeSnapshot {
        currentOrcaResolution(for: currentOrcaProcessStatus(), screens: screens).snapshot
    }

    func currentOrcaSnapshot(for process: OrcaProcessStatus, screens: [ScreenMetrics]) -> OrcaRuntimeSnapshot {
        currentOrcaResolution(for: process, screens: screens).snapshot
    }

    private func fetchOnScreenWindowCandidates() -> [CGWindowCandidate] {
        guard let rawList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }

        var candidates: [CGWindowCandidate] = []
        candidates.reserveCapacity(rawList.count)

        for info in rawList {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let windowID = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let cgBounds = CGRect(dictionaryRepresentation: boundsDict)
            else {
                continue
            }
            let isOnScreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? true
            candidates.append(
                CGWindowCandidate(
                    windowID: windowID,
                    ownerPID: ownerPID,
                    layer: layer,
                    alpha: alpha,
                    isOnScreen: isOnScreen,
                    cgBounds: cgBounds
                )
            )
        }
        return candidates
    }
}
