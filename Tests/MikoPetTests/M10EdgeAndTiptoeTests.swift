import AppKit
@testable import MikoPet
import MikoPetCore
import Testing

@MainActor
final class M10Panel: PetPanel {
    var cursor = CGPoint(x: -1, y: -1)
    override var mouseLocationOutsideOfEventStream: NSPoint { cursor }
    override func orderFrontRegardless() {}
}

@MainActor
final class M10Desktop {
    final class Clock { var now = 0.0 }
    let clock = Clock()
    let app: AppDelegate
    let prefs: PetPreferences
    let panel = M10Panel(contentRect: CGRect(x: 0, y: 0, width: 128, height: 128))
    let sheet: SpriteSheet
    let view: PetContentView
    let screens: [ScreenMetrics]
    let defaults: UserDefaults
    let suite = UUID().uuidString

    init(engine: IdleCompanionEngine = IdleCompanionEngine(seed: 0)) throws {
        _ = NSApplication.shared
        defaults = try #require(UserDefaults(suiteName: suite))
        prefs = PetPreferences(defaults: defaults)
        prefs.isOrcaSyncPaused = true
        prefs.recordVisiblePresence(at: Date())
        let clock = self.clock
        app = AppDelegate(preferences: prefs, idleEngine: engine, monotonicNow: { clock.now })
        let frame = CGRect(x: 200, y: 180, width: 800, height: 520)
        screens = [.init(frame: frame, visibleFrame: frame, isPrimary: true)]
        sheet = try SpriteSheet(assets: AssetResolver.loadAssets(in: m10Assets))
        app.setupPetPanel(sheet: sheet, panel: panel)
        view = try #require(panel.contentView as? PetContentView)
        refresh()
    }

    func refresh() { app.refreshPlacementAndVisibility(precomputedDockResolution: (.notRunning, screens, .notRunning)) }
    func drag(to point: CGPoint) {
        view.onDragBegan?(5, CGPoint(x: 0.5, y: 0.5), panel.frame.midX)
        app.handleDragEnded(finalOrigin: point, precomputedDockResolution: (.notRunning, screens, .notRunning))
    }
    func close() {
        app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        defaults.removePersistentDomain(forName: suite)
    }
}

struct M10EdgeAndTiptoeTests {
    @Test func physicalEdgesDockSeamsAndTopologyChanges() {
        let frame = CGRect(x: 100, y: 20, width: 900, height: 650)
        let size = CGSize(width: 128, height: 128)
        let host = ScreenMetrics(frame: frame, visibleFrame: frame, isPrimary: true)
        for side in [ScreenEdgeSide.left, .right] {
            let left = side == .left
            let x = left ? frame.minX : frame.maxX - size.width
            let flush = CGPoint(x: x, y: 250)
            func origin(_ gap: CGFloat) -> CGPoint { .init(x: x + (left ? gap : -gap), y: flush.y) }
            func evaluate(_ gap: CGFloat, _ screens: [ScreenMetrics]) -> EdgePeekDecision {
                WindowPlacement.evaluateEdgePeek(clampedOrigin: origin(gap), size: size, screens: screens)
            }
            for gap in [0, 1, 7.99, 8] {
                #expect(evaluate(gap, [host]) == .peek(side: side, flushOrigin: flush, restoreOrigin: origin(gap)))
            }
            #expect(evaluate(8.01, [host]) == .none && evaluate(0, []) == .none)
            var dock = frame
            dock.size.width -= 50
            if left { dock.origin.x += 50 }
            let docked = ScreenMetrics(frame: frame, visibleFrame: dock, isPrimary: true)
            #expect(evaluate(55, [docked]) == .degradedSitting)
            #expect(!WindowPlacement.canMaintainEdgePeek(side: side, flushOrigin: flush, size: size, screens: [docked]))
            for (y, allowed) in [(flush.y + size.height + 4, false), (flush.y + size.height + 4.1, true)] {
                let neighbor = CGRect(x: left ? frame.minX - 500 : frame.maxX, y: y, width: 500, height: 180)
                let pair = [host, ScreenMetrics(frame: neighbor, visibleFrame: neighbor, isPrimary: false)]
                #expect(evaluate(5, pair) == (allowed ? .peek(side: side, flushOrigin: flush, restoreOrigin: origin(5)) : .degradedSitting))
                #expect(WindowPlacement.canMaintainEdgePeek(side: side, flushOrigin: flush, size: size, screens: pair) == allowed)
            }
            #expect(WindowPlacement.canMaintainEdgePeek(side: side, flushOrigin: flush, size: size, screens: [host]))
            #expect(!WindowPlacement.canMaintainEdgePeek(side: side, flushOrigin: flush, size: size, screens: []))
        }
        let exact = CGSize(width: frame.width, height: 128)
        #expect(WindowPlacement.evaluateEdgePeek(clampedOrigin: frame.origin, size: exact, screens: [host])
                == .peek(side: .left, flushOrigin: frame.origin, restoreOrigin: frame.origin))
    }

    @MainActor @Test func releaseRestoresOnlyAfterLastReverseFrameOrInterruption() throws {
        let scene = try M10Desktop()
        defer { scene.close() }
        let point = CGPoint(x: 206, y: 300), flush = CGPoint(x: 200, y: 300)
        scene.drag(to: point)
        for _ in 0..<14 { try #require(scene.app.frameTimer).fire() }
        scene.clock.now += 10
        scene.app.syncIdleCompanion(advanceNow: true)
        for _ in (1...8).reversed() {
            scene.refresh()
            #expect(scene.view.displayedState == .edgePeekLeft && scene.panel.frame.origin == flush)
            #expect(scene.prefs.desktopOrigin == point)
            try #require(scene.app.frameTimer).fire()
        }
        #expect(scene.view.displayedState == .idle && scene.panel.frame.origin == point)
        scene.drag(to: point)
        scene.view.onSingleClick?()
        #expect(scene.view.displayedState == .waving && scene.panel.frame.origin == point)
        scene.drag(to: point)
        scene.view.onDragBegan?(5, .zero, flush.x)
        #expect(scene.view.displayedState == .dragged && scene.panel.frame.origin == flush && scene.prefs.desktopOrigin == point)
        scene.app.handleDragEnded(finalOrigin: point, precomputedDockResolution: (.notRunning, scene.screens, .notRunning))
        scene.app.handlePollEvent(.snapshot(try OrcaWorktreePSParser.decode(Data(
            #"{"ok":true,"result":{"worktrees":[{"worktreeId":"w","sidebarStatus":"permission"}]}}"#.utf8))))
        #expect(scene.view.displayedState == .waiting && scene.panel.frame.origin == point)
        scene.app.handlePollEvent(.baselineResetRequired)
        scene.drag(to: point)
        let smaller = CGRect(x: 240, y: 180, width: 500, height: 480)
        scene.app.refreshPlacementAndVisibility(precomputedDockResolution: (.notRunning, [
            ScreenMetrics(frame: smaller, visibleFrame: smaller, isPrimary: true)], .notRunning))
        #expect(scene.panel.frame.minX == 240 && !scene.view.displayedState.isEdgePeek && scene.prefs.desktopOrigin == point)
    }

    @Test func gaitSelectionCollisionsAndAttention() throws {
        for context in [IdleScheduleContext(localHourOfDay: 2), .init(localHourOfDay: 14, isLowPower: true), .defaultDaytime] {
            var turns = 0, rests = 0
            for seed in UInt64(0)..<4000 {
                var engine = IdleCompanionEngine(activityGapRange: 1...1, seed: seed)
                engine.advance(now: 0, displayMode: .alwaysOnDesktop, context: context)
                guard let activity = engine.advance(now: 2, displayMode: .alwaysOnDesktop, context: context),
                      let direction = activity.strollDirection else { continue }
                let quiet = context.isLowPower || context.phase == .lateNight
                #expect(activity.animation.isTiptoe == quiet)
                #expect(engine.nextDeadline(now: 2, context: context) == (quiet ? 6.2 : 5.2))
                var foreground = engine, dock = engine
                #expect(foreground.advance(now: 2.1, displayMode: .alwaysOnDesktop, context: .init(localHourOfDay: 2, isOrcaFrontmost: true)) == nil)
                #expect(dock.advance(now: 2.1, displayMode: .dockToOrca, context: context) == nil)
                let next: PetIdleActivity.StrollDirection = direction == .left ? .right : .left
                let result = engine.handleHorizontalEdgeReached(nextDirection: next, now: 2.3, displayMode: .alwaysOnDesktop)
                if result == .sitting {
                    rests += 1
                    #expect(engine.nextDeadline(now: 2.3, context: context) == 10.8)
                } else {
                    turns += 1
                    #expect(result?.strollDirection == next && result?.animation.isTiptoe == quiet)
                }
            }
            let fraction = Double(turns) / Double(turns + rests)
            #expect((0.55...0.75).contains(fraction))
        }
        let engine = IdleCompanionEngine()
        #expect(engine.tiptoeSpeedPointsPerSecond == 16 && engine.strollSpeedPointsPerSecond == 26)
        for (hour, grooming, snack) in [(8.0, 2.0, 2.0), (14, 3, 3), (19, 4, 3), (2, 3, 1)] {
            for low in [true, false] {
                let context = IdleScheduleContext(localHourOfDay: hour, isLowPower: low)
                let weights = engine.candidateWeights(for: .alwaysOnDesktop, context: context)
                #expect(weights[.tailGrooming] == grooming * (low ? 1.1 : 1) && weights[.sneakSnack] == snack * (low ? 0.5 : 1))
                let baseWalk = engine.candidateWeights(for: .alwaysOnDesktop, context: .init(localHourOfDay: hour))[.strolling]
                #expect(weights[.strolling] == baseWalk.map { $0 * (low ? 0.4 : 1) })
                if hour == 2 { #expect(baseWalk == 1) }
                #expect(engine.candidateWeights(for: .dockToOrca, context: context)[.strolling] == nil)
            }
        }
    }
}

extension M10EdgeAndTiptoeTests {
    @MainActor @Test func caughtSnackAndTiptoeUseTheLivePanelCallbacks() throws {
        func prepared(_ match: (PetIdleActivity) -> Bool, context: IdleScheduleContext) throws -> IdleCompanionEngine {
            for seed in UInt64(0)..<2000 {
                var e = IdleCompanionEngine(activityGapRange: 1...1, seed: seed)
                e.advance(now: -2, displayMode: .alwaysOnDesktop, context: context)
                if let activity = e.advance(now: 0, displayMode: .alwaysOnDesktop, context: context), match(activity) { return e }
            }
            throw CocoaError(.coderValueNotFound)
        }
        let snack = try M10Desktop(engine: prepared({ $0 == .sneakSnack }, context: .defaultDaytime))
        defer { snack.close() }
        snack.app.syncIdleCompanion(advanceNow: true)
        for _ in 0..<20 { try #require(snack.app.frameTimer).fire() }
        #expect(snack.view.displayedState == .sneakSnack)
        let event = try #require(NSEvent.mouseEvent(with: .mouseMoved, location: CGPoint(x: 1, y: 1), modifierFlags: [],
             timestamp: 0, windowNumber: snack.panel.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        snack.view.mouseMoved(with: event)
        for _ in 0..<8 {
            #expect(snack.view.displayedState == .sneakSnack)
            try #require(snack.app.frameTimer).fire()
        }
        #expect(snack.view.displayedState == .idle)
        let engine = try prepared({ $0.animation == .tiptoeLeft }, context: .init(localHourOfDay: 2))
        for action in ["focus", "dock", "pickup"] {
            let scene = try M10Desktop(engine: engine)
            defer { scene.close() }
            scene.app.syncIdleCompanion(advanceNow: true)
            for _ in 0..<8 { try #require(scene.app.frameTimer).fire() }
            #expect(scene.view.displayedState == .tiptoeLeft && scene.app.frameTimer == nil)
            let origin = scene.panel.frame.origin
            switch action {
            case "focus":
                let focused = OrcaProcessStatus(isRunning: true, isFrontmost: true, isHidden: false, pid: 77, bundleURL: nil)
                scene.app.refreshPlacementAndVisibility(precomputedDockResolution: (focused, scene.screens, .notRunning))
                #expect(!scene.view.displayedState.isTiptoe && scene.prefs.desktopOrigin == origin)
            case "dock":
                #expect(NSApp.sendAction(NSSelectorFromString("selectDockToOrca"), to: scene.app, from: nil))
                #expect(!scene.view.displayedState.isTiptoe && scene.prefs.desktopOrigin == origin)
            default:
                let layer = try #require(scene.view.layer?.sublayers?.first)
                let painted = layer.contents as AnyObject?
                let frames = try scene.sheet.loadFrames(for: .tiptoeLeft)
                let index = try #require(frames.firstIndex { $0 === painted })
                let maps = try #require(scene.sheet.manifest.state(for: .dragged)?.dragPickupOffsets?["tiptoe-left"])
                let size = scene.panel.frame.size, paintX = layer.frame.minX
                let grip = CGPoint(x: 0.5, y: 0.5)
                let source = CGPoint(x: grip.x - paintX / size.width, y: grip.y)
                let delta = AnimationState.gripCompensation(in: maps[index], at: source, size: size)
                scene.view.onDragBegan?(5, grip, origin.x)
                #expect(scene.view.displayedState == .dragged)
                #expect(abs(scene.panel.frame.minX - origin.x - paintX - delta.x) <= 1)
                #expect(abs(scene.panel.frame.minY - origin.y - delta.y) <= 1)
            }
        }
    }

    @Test(arguments: [(14.0, 180.0), (2.0, 90.0)])
    func autonomousEdgeRestKeepsSleepDeadline(hour: Double, deadline: Double) throws {
        let context = IdleScheduleContext(localHourOfDay: hour)
        let start = deadline - 6
        // Seed 35 draws a rightward walk (tiptoe at night), then a seated rest at the edge.
        var engine = IdleCompanionEngine(activityGapRange: start...start, seed: 35)
        engine.noteUserOrAgentActivity(now: 0, context: context)
        let walk = engine.advance(now: start, displayMode: .alwaysOnDesktop, context: context)
        try #require(walk == (hour == 14 ? .strolling(direction: .right) : .tiptoeing(direction: .right)))
        let contact = start + 1
        let rest = engine.handleHorizontalEdgeReached(nextDirection: .left, now: contact, displayMode: .alwaysOnDesktop)
        try #require(rest == .sitting)
        #expect(engine.nextDeadline(now: contact, context: context) == deadline)
        let before = engine.advance(now: deadline - 0.01, displayMode: .alwaysOnDesktop, context: context)
        #expect(before == .sitting)
        let atDeadline = engine.advance(now: deadline, displayMode: .alwaysOnDesktop, context: context)
        #expect(atDeadline == .sleeping)
    }

    @Test func seededDaytimeWindows() throws {
        let m = try AnimationManifest.load(fromAssetDirectory: m10Assets)
        var distribution: [String: Int] = [:], blinks: [Int: Int] = [:], allGaps: [Double] = []
        var previousMatches = 0, secondMatches = 0, previousPairs = 0, secondPairs = 0
        for seed in UInt64(0)..<64 {
            var engine = IdleCompanionEngine(seed: seed)
            engine.advance(now: 0, displayMode: .alwaysOnDesktop)
            var player = SpriteAnimator(manifest: m, blinkSeed: seed)
            var now = 0.0, frameAt = Double(try #require(player.currentFrameDurationMs)) / 1000
            var history: [IdleActivityKind] = [], previousEnd = 0.0
            var trace: [String] = []
            while now < 180 {
                let activityAt = engine.nextDeadline(now: now) ?? .infinity
                now = min(frameAt, activityAt)
                if now > 180 { break }
                if activityAt <= frameAt {
                    let before = engine.currentActivity
                    let next = engine.advance(now: now, displayMode: .alwaysOnDesktop)
                    if let next, next != .sleeping {
                        let kind = try #require(engine.recentActivityKinds.last)
                        if history.last == kind { previousMatches += 1 }
                        if !history.isEmpty { previousPairs += 1 }
                        if history.count >= 2 {
                            secondPairs += 1
                            if history[history.count-2] == kind { secondMatches += 1 }
                        }
                        history.append(kind)
                        let gap = now - previousEnd
                        allGaps.append(gap)
                        distribution[next.animation.rawValue, default: 0] += 1
                        trace.append(String(format: "%.2f:%@(gap %.2f)", now, next.animation.rawValue, gap))
                    } else if next == nil && before != nil { previousEnd = now }
                    player.setState(next?.animation ?? .idle, allowStandingNotice: true)
                } else {
                    let before = player.displayedFrameIndex
                    if player.advanceFrame() == .finished && engine.currentActivity?.isOneShot == true {
                        engine.noteOneShotActivityFinished(now: now)
                        player.setState(engine.currentActivity?.animation ?? .idle)
                        previousEnd = now
                    } else if player.displayedState == .idle && before == 26 {
                        let blink = player.displayedFrameIndex
                        if [27, 30, 37].contains(blink) { blinks[blink, default: 0] += 1 }
                    }
                }
                frameAt = player.currentFrameDurationMs.map { now + Double($0)/1000 } ?? .infinity
            }
            print("DAY180 seed=\(seed) \(trace.joined(separator: " "))")
        }
        let mean = allGaps.reduce(0,+) / Double(allGaps.count)
        let variance = allGaps.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(allGaps.count)
        print("DAY180 n=\(allGaps.count) mean=\(mean) variance=\(variance) min=\(allGaps.min()!) max=\(allGaps.max()!)")
        print("DAY180 actions=\(distribution.sorted { $0.key < $1.key }) blinks=\(blinks.sorted { $0.key < $1.key }) previous=\(previousMatches)/\(previousPairs) second=\(secondMatches)/\(secondPairs)")
        #expect(allGaps.allSatisfy { (16...40).contains($0) } && variance > 0 && distribution.count == 9)
        #expect(Set(blinks.keys) == [27, 30, 37])
    }
}

extension M10EdgeAndTiptoeTests {
    @MainActor @Test(arguments: ["double click", "head", "preview", "hide", "resize", "reset", "dock"])
    func userActionsExitFlushPlacement(_ action: String) throws {
        let scene = try M10Desktop()
        defer { scene.close() }
        let restore = CGPoint(x: 206, y: 300)
        scene.drag(to: restore)
        #expect(scene.panel.frame.minX == 200 && scene.view.displayedState == .edgePeekLeft)
        let item = NSMenuItem()
        let selector: String
        switch action {
        case "double click": scene.view.onDoubleClick?(); selector = ""
        case "head": scene.view.onHoverEnter?(); selector = ""
        case "preview": item.representedObject = "rain-shelter"; selector = "selectPreviewState:"
        case "hide": selector = "toggleManualVisibility"
        case "resize": item.tag = PetSizePreset.small.rawValue; selector = "selectSizePreset:"
        case "reset": selector = "resetPosition"
        default: selector = "selectDockToOrca"
        }
        if !selector.isEmpty { #expect(NSApp.sendAction(NSSelectorFromString(selector), to: scene.app, from: item)) }
        #expect(!scene.view.displayedState.isEdgePeek)
        if action == "resize" {
            #expect(scene.prefs.desktopOrigin?.x == restore.x + 32 && scene.panel.frame.minX == restore.x + 32)
        } else if action == "reset" {
            #expect(scene.prefs.desktopOrigin == nil)
        } else {
            #expect(scene.prefs.desktopOrigin == restore)
            if action != "dock" { #expect(scene.panel.frame.origin == restore) }
        }
    }
}
