import Foundation
import MikoPetCore
import Testing

@Suite("Settings presentation")
struct SettingsPresentationTests {
    private let screen = CGRect(x: -1280, y: 30, width: 1280, height: 850)
    private let window = CGRect(x: -1200, y: 180, width: 660, height: 500)
    private let size = CGSize(width: 128, height: 128)

    private func anchor(active: Bool = true, key: Bool = true, visible: Bool = true,
                        onSpace: Bool = true) -> SettingsWindowAnchor? {
        SettingsWindowAnchor(window: window, screen: screen, appActive: active, windowKey: key,
                             visible: visible, onActiveSpace: onSpace)
    }

    private func placement(_ anchor: SettingsWindowAnchor?, mode: DisplayMode = .dockToOrca,
                           process: OrcaRuntimeSnapshot = .notRunning, hidden: Bool = false, locked: Bool = false,
                           asleep: Bool = false, assets: Bool = true, hasScreen: Bool = true) -> SettingsPresentation {
        SettingsPresentation.resolve(mode: mode, manuallyHidden: hidden, suspended: locked || asleep,
                                     assetsAvailable: assets, petSize: size, savedDesktopOrigin: nil,
                                     orcaDockOffset: .zero, screens: hasScreen ? [ScreenMetrics(frame: screen, visibleFrame: screen, isPrimary: true)] : [],
                                     orca: process, screensHaveSeparateSpaces: true, settings: anchor)
    }

    @Test func placementPriority() {
        let dockWindow = CGRect(x: -1110, y: 200, width: 850, height: 500)
        let orca = OrcaRuntimeSnapshot(isRunning: true, isFrontmost: true, isHidden: false, frontmostWindowFrame: dockWindow)
        let normal = placement(anchor(), process: orca)
        #expect(normal.source == .normal)
        #expect(normal == placement(nil, process: orca))
        #expect(placement(anchor(), mode: .alwaysOnDesktop) == placement(nil, mode: .alwaysOnDesktop))
        #expect(placement(anchor(), mode: .alwaysOnDesktop).source == .normal)

        let background = OrcaRuntimeSnapshot(isRunning: true, isFrontmost: false, isHidden: false, frontmostWindowFrame: dockWindow)
        let noWindow = OrcaRuntimeSnapshot(isRunning: true, isFrontmost: true, isHidden: false, frontmostWindowFrame: nil)
        for process in [.notRunning, background, noWindow] {
            #expect(placement(anchor(), process: process).source == .temporaryBesideSettings)
            #expect(placement(nil, process: process).source == .hidden)
        }

        for blocked in [placement(anchor(), hidden: true), placement(anchor(), locked: true),
                        placement(anchor(), asleep: true), placement(anchor(), hasScreen: false),
                        placement(anchor(), assets: false), placement(anchor(), process: orca, locked: true),
                        placement(anchor(), mode: .alwaysOnDesktop, hidden: true)] {
            #expect(blocked.source == .hidden && blocked.frame == nil)
        }
        for lost in [anchor(active: false), anchor(key: false), anchor(visible: false), anchor(onSpace: false), nil] {
            #expect(placement(lost).source == .hidden)
        }
    }

    @Test func placementOnHostDisplay() throws {
        func beside(_ rect: CGRect, on bounds: CGRect) throws -> CGRect {
            let anchor = try #require(SettingsWindowAnchor(window: rect, screen: bounds, appActive: true,
                                                          windowKey: true, visible: true, onActiveSpace: true))
            let frame = anchor.petFrame(size: size)
            #expect(bounds.contains(frame))
            return frame
        }
        let right = try beside(window, on: screen)
        #expect(right.minX > window.maxX)
        let fartherRight = window.offsetBy(dx: 500, dy: 0)
        let left = try beside(fartherRight, on: screen)
        #expect(left.maxX < fartherRight.minX)

        let narrow = CGRect(x: -700, y: 30, width: 700, height: 700)
        let atTop = CGRect(x: -680, y: 190, width: 660, height: 500)
        let bottom = try beside(atTop, on: narrow)
        #expect(bottom.minY == narrow.minY && !bottom.intersects(atTop))
        let atBottom = CGRect(x: -680, y: 30, width: 660, height: 500)
        let top = try beside(atBottom, on: narrow)
        #expect(top.maxY == narrow.maxY && !top.intersects(atBottom))
        let tiny = CGRect(x: 300, y: -200, width: 90, height: 60)
        #expect(try beside(tiny, on: tiny) == tiny)
    }

    @Test func temporaryVisibilityDoesNotEnableSamplingOrIdleActivities() {
        let source = placement(anchor()).source
        #expect(source == .temporaryBesideSettings && !source.allowsRuntimeActivity)
        #expect(PetPlacementSource.normal.allowsRuntimeActivity)
        let polling = OrcaPollContext(displayMode: .dockToOrca, isManuallyPaused: false, isManuallyHidden: false,
                                      isPreviewOverrideActive: false, isScreenLocked: false, isSystemAsleep: false,
                                      isOrcaRunning: true, isOrcaFrontmost: false, isOrcaHidden: false,
                                      isPanelVisible: source.allowsRuntimeActivity, orcaPID: 42)
        #expect(OrcaPollPolicy.nextInterval(for: polling, consecutiveFailures: 0) == nil)
    }

    @Test(arguments: [25.0, 181.0])
    func temporaryInteractionsDoNotAgeTheNextDesktopIdlePeriod(away: TimeInterval) {
        var engine = IdleCompanionEngine(activityGapRange: 24...24, seed: 3)
        engine.notePanelActivity(now: 0, placement: .normal)
        #expect(engine.nextDeadline(now: 0) == 24)
        engine.reset()

        engine.notePanelActivity(now: 10, placement: .temporaryBesideSettings)
        #expect(engine.nextDeadline(now: 10) == nil)
        let returned = 10 + away
        #expect(engine.advance(now: returned, displayMode: .alwaysOnDesktop) == nil)
        #expect(engine.nextDeadline(now: returned) == returned + 24)
        #expect(engine.advance(now: returned + 24, displayMode: .alwaysOnDesktop) == .peeking)
    }

    @Test(arguments: [(1, 9), (2, 18), (3, 18), (4, 23), (4, 31)])
    func previewOnlyOffersDeclaredStates(version: Int, count: Int) throws {
        let declared = Array(PetStateName.allCases.prefix(count))
        var states: [String: AnimationState] = [:]
        for (row, name) in declared.enumerated() {
            states[name.rawValue] = AnimationState(row: row, frames: 1, frameDurationsMs: [100], loop: false)
        }
        states["future-animation"] = AnimationState(row: declared.count, frames: 1, frameDurationsMs: [100], loop: false)
        let manifest = AnimationManifest(version: version, spritesheet: "sprites.png", frameWidth: 32, frameHeight: 32,
                                         columns: 1, rows: states.count, states: states)
        try manifest.validate()
        let listed = PreviewGroup.allCases.flatMap { $0.states(in: manifest) }
        #expect(listed.count == declared.count && Set(listed) == Set(declared))
        if count == 31 {
            #expect(PreviewGroup.work.states(in: manifest) ==
                [.idle, .notice, .running, .workIntense, .waiting, .review, .failed, .rainShelter, .cheerJump])
            #expect(PreviewGroup.interaction.states(in: manifest) ==
                [.waving, .jumping, .dragged, .landing, .petted, .startled, .drowsySit, .pouting])
            #expect(PreviewGroup.companion.states(in: manifest) ==
                [.runningLeft, .runningRight, .tiptoeLeft, .tiptoeRight, .stretching, .sleeping, .drinking,
                 .listening, .peeking, .sitting, .tailGrooming, .sneakSnack, .edgePeekLeft, .edgePeekRight])
        }
        if version == 1 {
            #expect(manifest.state(for: .sleeping) != nil && !listed.contains(.sleeping))
        }
    }

    @Test func bilingualSettingsLabelsAndHelp() {
        let zh = AppStrings(language: .zhHans), en = AppStrings(language: .en)
        for label in SettingsText.allCases {
            #expect(!zh[label].isEmpty && !en[label].isEmpty && zh[label] != en[label])
        }
        #expect(zh[.openSettings] == "设置…" && en[.endPreview] == "End Preview")
    }
}
