import AppKit
import Foundation
@testable import MikoPet
import MikoPetCore
import MikoSpeedCore
@testable import MikoVideo
import MikoVideoCore
import Testing

@Suite("Break Reminders", .serialized)
struct BreakReminderTests {
    // MARK: - BreakReminderEngine Core State Machine

    @Test func defaultConfigClampingAndDisabledZeroDeadline() {
        var engine = BreakReminderEngine(now: 100)
        #expect(engine.config.isEnabled)
        #expect(engine.config.intervalMinutes == 60)
        #expect(engine.config.snoozeMinutes == 10)
        #expect(engine.config.soundEnabled)
        #expect(engine.config.hiddenBehavior == .peekMiko)
        #expect(engine.config.useOrcaBreakpoint)
        #expect(engine.config.emptyRoomGuardEnabled)
        #expect(BreakReminderConfig.presetIntervalMinutes == [30, 45, 60, 90])
        #expect(engine.nextDeadline(now: 100) == 3700)
        #expect(engine.remainingSeconds(now: 1000) == 2700)

        let extreme = BreakReminderConfig(intervalMinutes: 5, snoozeMinutes: 99)
        #expect(extreme.clampedIntervalMinutes == 15)
        #expect(extreme.clampedSnoozeMinutes == 30)

        // Adjusting interval preserves elapsed sitting time cleanly.
        #expect(engine.updateConfig(BreakReminderConfig(intervalMinutes: 30), now: 1000) == .none)
        #expect(engine.nextDeadline(now: 1000) == 1900)

        // Disabling guarantees zero deadlines and zero idle queries.
        #expect(engine.updateConfig(BreakReminderConfig(isEnabled: false), now: 1100) == .none)
        #expect(engine.phase == .disabled)
        #expect(engine.nextDeadline(now: 1100) == nil)
        #expect(!engine.shouldQueryIdleTime(now: 5000, orcaEnteredWorking: true))
        #expect(engine.remainingSeconds(now: 1100) == nil)
    }

    @Test func continuousSleepAwayResetsAtFiveMinutesAndShiftsUnderFiveMinutes() {
        var engine = BreakReminderEngine(now: 0)
        #expect(engine.nextDeadline(now: 0) == 3600)

        // Short away (299s < 300s): suspends deadline to nil and shifts dueAt by 299s.
        #expect(engine.setSuspended(true, now: 1000) == .none)
        #expect(engine.nextDeadline(now: 1100) == nil)
        #expect(!engine.shouldQueryIdleTime(now: 4000, orcaEnteredWorking: true))
        #expect(engine.setSuspended(false, now: 1299) == .none)
        #expect(engine.nextDeadline(now: 1299) == 3899)

        // Long away (300s >= 300s): resets full 60m interval from wake.
        #expect(engine.setSuspended(true, now: 2000) == .none)
        #expect(engine.setSuspended(false, now: 2300) == .none)
        #expect(engine.nextDeadline(now: 2300) == 5900)

        // Long away also clears an unanswered quietBadge cleanly.
        _ = engine.advance(now: 5900, context: BreakReminderContext())
        _ = engine.advance(now: 6020, context: BreakReminderContext())
        #expect(engine.isQuietBadgeActive)
        #expect(engine.setSuspended(true, now: 6100) == .none)
        #expect(engine.setSuspended(false, now: 6400) == .dismissed)
        #expect(!engine.isQuietBadgeActive)
        #expect(engine.nextDeadline(now: 6400) == 10000)

        // Short lock (< 5m) during active non-preview .prompting defers instead of resetting 60m.
        guard case let .beckon(livePrompt, _) = engine.advance(now: 10000, context: BreakReminderContext()) else {
            Issue.record("Expected live prompt at 10000")
            return
        }
        #expect(!livePrompt.isPreview)
        #expect(engine.setSuspended(true, now: 10010) == .dismissed)
        #expect(engine.phase == .deferred(maxDeadline: nil))
        #expect(engine.nextDeadline(now: 10010) == nil)
        #expect(engine.setSuspended(false, now: 10200) == .none) // 190s < 300s
        #expect(engine.phase == .deferred(maxDeadline: nil))
        #expect(engine.nextDeadline(now: 10200) == nil)
        guard case let .beckon(resumedPrompt, _) = engine.advance(now: 10200, context: BreakReminderContext()) else {
            Issue.record("Expected deferred live prompt to re-prompt immediately after short lock")
            return
        }
        #expect(!resumedPrompt.isPreview)

        // Long lock (>= 5m) during .prompting still resets a full interval cleanly.
        #expect(engine.setSuspended(true, now: 10210) == .dismissed)
        #expect(engine.setSuspended(false, now: 10510) == .none) // 300s >= 300s
        #expect(engine.phase == .counting(dueAt: 14110))
        #expect(engine.nextDeadline(now: 10510) == 14110)
    }

    @Test func emptyRoomGuardResetsSilentlyWhenIdleAtTrigger() {
        var engine = BreakReminderEngine(now: 0)
        #expect(!engine.shouldQueryIdleTime(now: 3599))
        #expect(engine.shouldQueryIdleTime(now: 3600))

        // Idle >= 300s at due time: counts as organic break and resets without prompting.
        let effect = engine.advance(now: 3600, context: BreakReminderContext(systemIdleSeconds: 300))
        #expect(effect == .none)
        #expect(engine.activePrompt == nil)
        #expect(engine.nextCue == .water)
        #expect(engine.nextDeadline(now: 3600) == 7200)

        // When disabled, empty-room guard ignores high idle seconds and still prompts.
        _ = engine.updateConfig(BreakReminderConfig(emptyRoomGuardEnabled: false), now: 3600)
        let promptEffect = engine.advance(now: 7200, context: BreakReminderContext(systemIdleSeconds: 999))
        guard case let .beckon(prompt, playSound) = promptEffect else {
            Issue.record("Expected beckon when emptyRoomGuardEnabled is false")
            return
        }
        #expect(prompt.cue == .water && playSound)
    }

    @Test func orcaWorkingLeadWindowTriggersOpportunistically() {
        var engine = BreakReminderEngine(now: 0) // 60m -> lead window is 300s (3300...3600)
        // Too early (3299 < 3300): does not trigger on Orca working transition.
        #expect(engine.advance(now: 3299, context: BreakReminderContext(isOrcaWorking: true)) == .none)
        #expect(engine.activePrompt == nil)

        // Staying working across 3350 without a new transition does not trigger early.
        #expect(engine.advance(now: 3350, context: BreakReminderContext(isOrcaWorking: true)) == .none)
        #expect(engine.activePrompt == nil)

        // Leave working then enter working within lead window -> triggers opportunistically!
        #expect(engine.advance(now: 3360, context: BreakReminderContext(isOrcaWorking: false)) == .none)
        #expect(engine.shouldQueryIdleTime(now: 3370, orcaEnteredWorking: true))
        let effect = engine.advance(now: 3370, context: BreakReminderContext(isOrcaWorking: true, systemIdleSeconds: 10))
        guard case let .beckon(prompt, playSound) = effect else {
            Issue.record("Expected opportunistic beckon on Orca working edge")
            return
        }
        #expect(prompt.cue == .water && playSound)

        // Respects useOrcaBreakpoint == false.
        var disabledBreakpoint = BreakReminderEngine(config: BreakReminderConfig(useOrcaBreakpoint: false), now: 0)
        #expect(!disabledBreakpoint.shouldQueryIdleTime(now: 3400, orcaEnteredWorking: true))
        #expect(disabledBreakpoint.advance(now: 3400, context: BreakReminderContext(isOrcaWorking: true)) == .none)
    }

    @Test func blockingAlertsAndDraggingDeferAndYieldWhilePrompting() {
        var engine = BreakReminderEngine(now: 0)

        // Blocking Orca alert at dueAt defers with zero timer deadline.
        #expect(engine.advance(now: 3600, context: BreakReminderContext(isOrcaBlockingAlert: true)) == .none)
        #expect(engine.phase == .deferred(maxDeadline: nil))
        #expect(engine.nextDeadline(now: 3600) == nil)

        // Dragging also keeps it deferred.
        #expect(engine.advance(now: 3620, context: BreakReminderContext(isDraggingPet: true)) == .none)
        #expect(engine.phase == .deferred(maxDeadline: nil))

        // Clearing blocking alert & drag triggers prompt immediately.
        guard case let .beckon(firstPrompt, _) = engine.advance(now: 3630, context: BreakReminderContext()) else {
            Issue.record("Expected prompt after alert & drag cleared")
            return
        }
        #expect(firstPrompt.cue == .water)

        // Live blocking alert arriving while prompt is open yields immediately.
        #expect(engine.advance(now: 3640, context: BreakReminderContext(isOrcaBlockingAlert: true)) == .dismissed)
        #expect(engine.phase == .deferred(maxDeadline: nil))

        // Re-triggers cleanly once blocking alert resolves.
        guard case .beckon = engine.advance(now: 3660, context: BreakReminderContext()) else {
            Issue.record("Expected prompt to resume after blocking alert")
            return
        }
    }

    @Test func typingBurstDefersWithFiveMinuteCap() {
        var engine = BreakReminderEngine(now: 0)
        #expect(engine.advance(now: 3600, context: BreakReminderContext(isUserTyping: true)) == .none)
        #expect(engine.phase == .deferred(maxDeadline: 3900))
        #expect(engine.nextDeadline(now: 3600) == 3900)

        // Still typing before cap -> remains deferred.
        #expect(engine.advance(now: 3899, context: BreakReminderContext(isUserTyping: true)) == .none)
        #expect(engine.activePrompt == nil)

        // Reaches 5m cap -> fires even if user is still typing.
        guard case let .beckon(prompt, playSound) = engine.advance(now: 3900, context: BreakReminderContext(isUserTyping: true)) else {
            Issue.record("Expected prompt when 5m typing deferral cap hits")
            return
        }
        #expect(prompt.cue == .water && playSound)

        // Pause before cap fires immediately when typing stops.
        var pauseEngine = BreakReminderEngine(now: 0)
        #expect(pauseEngine.advance(now: 3600, context: BreakReminderContext(isUserTyping: true)) == .none)
        guard case .beckon = pauseEngine.advance(now: 3640, context: BreakReminderContext(isUserTyping: false)) else {
            Issue.record("Expected prompt when typing pauses")
            return
        }
    }

    @Test func followUpBeckonSilentAutoMinimizeAndAlternatingCues() {
        var engine = BreakReminderEngine(now: 0)

        // 1st break: .water, sound ON
        guard case let .beckon(first, firstSound) = engine.advance(now: 3600, context: BreakReminderContext()) else {
            Issue.record("Expected initial beckon")
            return
        }
        #expect(first.cue == .water && first.beckonCount == 1 && firstSound)
        #expect(engine.nextDeadline(now: 3600) == 3645)

        // 45s follow-up beckon: NO second sound
        guard case let .beckon(second, secondSound) = engine.advance(now: 3645, context: BreakReminderContext()) else {
            Issue.record("Expected 45s follow-up beckon")
            return
        }
        #expect(second.cue == .water && second.beckonCount == 2 && !secondSound)
        #expect(engine.nextDeadline(now: 3645) == 3720)

        // 120s unanswered: auto-minimizes to quietBadge for another full interval
        #expect(engine.advance(now: 3720, context: BreakReminderContext()) == .minimizedToQuietBadge)
        #expect(engine.isQuietBadgeActive)
        #expect(engine.nextDeadline(now: 3720) == 7320)

        // Next auto-prompt alternates to .stand
        guard case let .beckon(nextBreak, nextSound) = engine.advance(now: 7320, context: BreakReminderContext()) else {
            Issue.record("Expected next interval auto-prompt")
            return
        }
        #expect(nextBreak.cue == .stand && nextSound)

        // Snooze -> triggers after snoozeMinutes -> Skip -> Confirm
        #expect(engine.snooze(now: 7330) == .dismissed)
        #expect(engine.phase == .snoozed(until: 7930))
        guard case let .beckon(afterSnooze, _) = engine.advance(now: 7930, context: BreakReminderContext()) else {
            Issue.record("Expected beckon after snooze")
            return
        }
        #expect(afterSnooze.cue == .water)
        #expect(engine.skip(now: 7940) == .dismissed)
        #expect(engine.phase == .counting(dueAt: 11540))

        guard case .beckon = engine.advance(now: 11540, context: BreakReminderContext()) else {
            Issue.record("Expected beckon after skip interval")
            return
        }
        #expect(engine.confirmBreak(now: 11550) == .celebrateConfirm(recordJournal: true))
        #expect(engine.phase == .counting(dueAt: 15150))
    }

    @Test func previewRestoresCountingAndDisabledStatesWithoutMutatingSchedule() {
        var engine = BreakReminderEngine(now: 0)
        #expect(engine.nextCue == .water)
        guard case let .beckon(previewPrompt, playSound) = engine.triggerPreview(now: 500) else {
            Issue.record("Expected preview beckon")
            return
        }
        #expect(previewPrompt.isPreview && previewPrompt.cue == .water && playSound)
        #expect(engine.nextCue == .water)
        #expect(engine.confirmBreak(now: 505) == .celebrateConfirm(recordJournal: false))
        #expect(engine.phase == .counting(dueAt: 3600))

        // Disabled engine still previews and cleanly restores .disabled
        var disabled = BreakReminderEngine(config: BreakReminderConfig(isEnabled: false), now: 0)
        guard case let .beckon(p2, _) = disabled.triggerPreview(now: 100) else {
            Issue.record("Expected preview while disabled")
            return
        }
        #expect(p2.isPreview)
        #expect(disabled.advance(now: 220, context: BreakReminderContext()) == .dismissed)
        #expect(disabled.phase == .disabled)
        #expect(disabled.nextDeadline(now: 220) == nil)

        // Preview over an active real .prompting reminder restores .prompting (and short lock defers it).
        var liveOver = BreakReminderEngine(now: 0)
        guard case let .beckon(realPrompt, _) = liveOver.advance(now: 3600, context: BreakReminderContext()) else {
            Issue.record("Expected real prompt before preview")
            return
        }
        guard case let .beckon(overlayPreview, _) = liveOver.triggerPreview(now: 3605) else {
            Issue.record("Expected overlay preview")
            return
        }
        #expect(overlayPreview.isPreview)
        #expect(liveOver.confirmBreak(now: 3610) == .celebrateConfirm(recordJournal: false))
        #expect(liveOver.activePrompt == realPrompt)
        if case .prompting = liveOver.phase {} else {
            Issue.record("Expected real .prompting phase restored after preview confirm")
        }

        // Suspending while previewing over live .prompting transitions restored prompt to .deferred(maxDeadline: nil).
        _ = liveOver.triggerPreview(now: 3615)
        #expect(liveOver.setSuspended(true, now: 3620) == .dismissed)
        #expect(liveOver.phase == .deferred(maxDeadline: nil))
    }

    // MARK: - BreakReminderPlacement Geometry

    @Test func cardPlacementClampsFlipsSidesAndFollowsMouseScreen() {
        let primary = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 1280, height: 800),
            visibleFrame: CGRect(x: 0, y: 25, width: 1280, height: 750),
            isPrimary: true
        )
        let secondary = ScreenMetrics(
            frame: CGRect(x: 1280, y: 0, width: 1440, height: 900),
            visibleFrame: CGRect(x: 1280, y: 0, width: 1440, height: 875),
            isPrimary: false
        )
        let cardSize = CGSize(width: 296, height: 136)

        // Pet at bottom-right -> card goes to left of pet without overlap.
        let rightPet = CGRect(x: 1000, y: 40, width: 256, height: 256)
        let besideLeft = BreakReminderPlacement.cardOrigin(
            besidePetFrame: rightPet,
            cardSize: cardSize,
            screens: [primary],
            mouseLocation: nil
        )
        let leftRect = CGRect(origin: besideLeft, size: cardSize)
        #expect(leftRect.maxX <= rightPet.minX)
        #expect(primary.visibleFrame.contains(leftRect))

        // Pet at bottom-left -> card flips to right of pet without overlap.
        let leftPet = CGRect(x: 20, y: 40, width: 256, height: 256)
        let besideRight = BreakReminderPlacement.cardOrigin(
            besidePetFrame: leftPet,
            cardSize: cardSize,
            screens: [primary],
            mouseLocation: nil
        )
        let rightRect = CGRect(origin: besideRight, size: cardSize)
        #expect(rightRect.minX >= leftPet.maxX)
        #expect(primary.visibleFrame.contains(rightRect))

        // Narrow screen where neither side fits -> flips above pet.
        let narrow = ScreenMetrics(
            frame: CGRect(x: 0, y: 0, width: 460, height: 600),
            visibleFrame: CGRect(x: 0, y: 0, width: 460, height: 575),
            isPrimary: true
        )
        let centeredPet = CGRect(x: 102, y: 16, width: 256, height: 256)
        let above = BreakReminderPlacement.cardOrigin(
            besidePetFrame: centeredPet,
            cardSize: cardSize,
            screens: [narrow],
            mouseLocation: nil
        )
        let aboveRect = CGRect(origin: above, size: cardSize)
        #expect(aboveRect.minY >= centeredPet.maxY)
        #expect(narrow.visibleFrame.contains(aboveRect))

        // Standalone card picks screen containing mouse cursor and falls back to primary.
        let onSecondary = BreakReminderPlacement.cardOrigin(
            besidePetFrame: nil,
            cardSize: cardSize,
            screens: [primary, secondary],
            mouseLocation: CGPoint(x: 1500, y: 300)
        )
        #expect(secondary.visibleFrame.contains(CGRect(origin: onSecondary, size: cardSize)))
        #expect(onSecondary.x > 1280)

        let fallbackPrimary = BreakReminderPlacement.cardOrigin(
            besidePetFrame: nil,
            cardSize: cardSize,
            screens: [primary, secondary],
            mouseLocation: nil
        )
        #expect(primary.visibleFrame.contains(CGRect(origin: fallbackPrimary, size: cardSize)))
    }

    // MARK: - VideoPack Slots, Fallbacks, Ingestion & Persistence

    @MainActor @Test func videoDirectorFallbackAndDedicatedReminderClips() throws {
        // Built-in 26-clip pack ships with dedicated remindWater / remindStand clips.
        let builtInManifest = try VideoPackManifest.load(in: VideoTestDesktop.packRoot)
        #expect(builtInManifest.slots.oneShots["remindWater"] == ["clips/remind-water.mov"])
        #expect(builtInManifest.slots.oneShots["remindStand"] == ["clips/remind-stand.mov"])
        try builtInManifest.validate()

        // Stripped legacy 24-clip manifest without reminder slots falls back cleanly.
        var manifest24 = builtInManifest
        manifest24.slots.oneShots.removeValue(forKey: "remindWater")
        manifest24.slots.oneShots.removeValue(forKey: "remindStand")
        try manifest24.validate()

        for (tempo, expectedRate): (VideoPlaybackTempo, Double) in [(.original, 1.0), (.lively, 1.0), (.brisk, 1.15)] {
            var dir = VideoDirectorEngine(manifest: manifest24, seed: 7, tempo: tempo)
            let waterReq = dir.request(.remindWater, interrupt: true)
            let water = try #require(waterReq)
            #expect(water.clipPath == "clips/drinking-tea.mov")
            #expect(water.reason == .remindWater && !water.shouldLoop && water.playbackRate == expectedRate)

            let standReq = dir.request(.remindStand, interrupt: true)
            let stand = try #require(standReq)
            #expect(stand.clipPath == "clips/click-wave.mov")
            #expect(stand.reason == .remindStand && !stand.shouldLoop && stand.playbackRate == expectedRate)
        }

        // Pack WITH dedicated remindWater / remindStand uses them directly.
        var dir26 = VideoDirectorEngine(manifest: builtInManifest, seed: 7, tempo: .lively)
        #expect(dir26.request(.remindWater, interrupt: true)?.clipPath == "clips/remind-water.mov")
        #expect(dir26.request(.remindStand, interrupt: true)?.clipPath == "clips/remind-stand.mov")

        // Preview catalog omits missing reminder slots on 24-clip pack and includes them on built-in 26-clip pack.
        let catalog24 = VideoPreviewCatalog(slots: manifest24.slots).items
        #expect(!catalog24.contains { $0.slot == .remindWater || $0.slot == .remindStand })
        let catalog26 = VideoPreviewCatalog(slots: builtInManifest.slots).items
        let waterItem = try #require(catalog26.first { $0.slot == .remindWater })
        let standItem = try #require(catalog26.first { $0.slot == .remindStand })
        #expect(waterItem.group == .daily && waterItem.name(chinese: true) == "提醒喝水" && waterItem.name(chinese: false) == "Water reminder")
        #expect(standItem.group == .daily && standItem.name(chinese: true) == "提醒站起" && standItem.name(chinese: false) == "Stand reminder")
    }

    @Test func continuousClockAndIdleReaderL0Safety() {
        let t1 = ContinuousClockSource.now()
        let t2 = ContinuousClockSource.now()
        #expect(t1 > 0 && t2 >= t1)
        if let idle = SystemIdleReader.idleSeconds() {
            #expect(idle >= 0)
        }
    }

    @Test func clipNameMappingAndBatchImportRouteReminderClips() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let input = dir.appendingPathComponent("raw")
        let pack = dir.appendingPathComponent("pack")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)

        try await MikoVideoFixture.write(input.appendingPathComponent("idle-breathe.mp4"), key: .magenta, side: 128, frames: 6)
        try await MikoVideoFixture.write(input.appendingPathComponent("remind-water.mp4"), key: .magenta, side: 128, frames: 6)
        try await MikoVideoFixture.write(input.appendingPathComponent("remind-stand.mp4"), key: .magenta, side: 128, frames: 6)

        var options = VideoIngestOptions()
        options.width = 128
        options.height = 128
        _ = try await VideoPackLibrary.batch(input, to: pack, options: options)

        let manifest = try VideoPackManifest.load(in: pack)
        #expect(manifest.slots.oneShots["remindWater"] == ["clips/remind-water.mov"])
        #expect(manifest.slots.oneShots["remindStand"] == ["clips/remind-stand.mov"])
    }

    @Test func companionJournalAndConfigBackwardCompatibleDecodingAndPersistence() throws {
        // Old journal JSON without `breaksTaken` decodes cleanly with `breaksTaken == 0`.
        let legacyJournalJSON = Data(#"{"isEnabled":true,"companionDays":3,"headPats":5,"completionsWitnessed":2,"comebacksWitnessed":1,"drinksShared":4}"#.utf8)
        let decodedJournal = try JSONDecoder().decode(CompanionJournalSnapshot.self, from: legacyJournalJSON)
        #expect(decodedJournal.companionDays == 3 && decodedJournal.drinksShared == 4 && decodedJournal.breaksTaken == 0)

        // Empty/partial config JSON decodes cleanly with defaults.
        let decodedConfig = try JSONDecoder().decode(BreakReminderConfig.self, from: Data("{}".utf8))
        #expect(decodedConfig == BreakReminderConfig())

        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = PetPreferences(defaults: defaults)
        #expect(prefs.breakReminderConfig == BreakReminderConfig())

        let customConfig = BreakReminderConfig(
            isEnabled: false,
            intervalMinutes: 45,
            snoozeMinutes: 15,
            soundEnabled: false,
            hiddenBehavior: .cardOnly,
            useOrcaBreakpoint: false,
            emptyRoomGuardEnabled: false
        )
        prefs.breakReminderConfig = customConfig
        #expect(prefs.breakReminderConfig == customConfig)

        prefs.recordJournal { $0.recordBreakTaken() }
        #expect(prefs.companionJournal.breaksTaken == 1)
        prefs.clearCompanionJournal()
        #expect(prefs.companionJournal.breaksTaken == 0)
    }

    // MARK: - AppDelegate Integration

    @MainActor
    private final class TestBreakReminderPanel: BreakReminderPanel {
        var didOrderFront = false
        override func orderFrontRegardless() {
            didOrderFront = true
        }
    }

    @MainActor
    private struct BreakTestScene {
        final class Clock { var now = 1000.0 }
        final class IdleSpy {
            var value: TimeInterval? = 0
            var calls = 0
        }
        final class SoundSpy {
            var plays = 0
        }
        final class TestTracker: OrcaWindowTracker {
            var mockOrca: OrcaProcessStatus = .notRunning
            var mockResolution: OrcaWindowResolution = .notRunning
            var mockMouse: CGPoint? = CGPoint(x: 600, y: 400)
            override func currentOrcaProcessStatus() -> OrcaProcessStatus { mockOrca }
            override func currentScreens() -> [ScreenMetrics] {
                let frame = CGRect(x: 200, y: 180, width: 800, height: 520)
                return [.init(frame: frame, visibleFrame: frame, isPrimary: true)]
            }
            override func mouseLocation() -> CGPoint? { mockMouse }
        }

        let suite = UUID().uuidString
        let defaults: UserDefaults
        let prefs: PetPreferences
        let tracker = TestTracker()
        let clock = Clock()
        let idleSpy = IdleSpy()
        let soundSpy = SoundSpy()
        let panel = VideoTestPanel(contentRect: CGRect(x: 0, y: 0, width: 128, height: 128))
        let app: AppDelegate
        let screens: [ScreenMetrics]

        init(mode: DisplayMode = .alwaysOnDesktop, config: BreakReminderConfig = BreakReminderConfig(),
             packRoot: URL = VideoTestDesktop.packRoot) throws {
            _ = NSApplication.shared
            defaults = try #require(UserDefaults(suiteName: suite))
            prefs = PetPreferences(defaults: defaults)
            prefs.isOrcaSyncPaused = true
            prefs.displayMode = mode
            prefs.breakReminderConfig = config
            prefs.recordVisiblePresence(at: Date())

            let clock = self.clock
            let idleSpy = self.idleSpy
            let soundSpy = self.soundSpy
            app = AppDelegate(
                preferences: prefs,
                orcaTracker: tracker,
                idleEngine: IdleCompanionEngine(seed: 1),
                monotonicNow: { clock.now },
                continuousNow: { clock.now },
                readSystemIdleSeconds: {
                    idleSpy.calls += 1
                    return idleSpy.value
                },
                playBreakSound: { soundSpy.plays += 1 },
                breakPanelFactory: { prompt, strings, snooze, appearance, confirm, snoozeAction, skip in
                    TestBreakReminderPanel(
                        prompt: prompt,
                        strings: strings,
                        snoozeMinutes: snooze,
                        appearance: appearance,
                        onConfirm: confirm,
                        onSnooze: snoozeAction,
                        onSkip: skip
                    )
                }
            )
            screens = tracker.currentScreens()
            app.setupStatusBar()
            app.setupPetPanel(panel: panel)
            app.installVideo(packRoot, manifest: try VideoPackManifest.load(in: packRoot), persist: false, source: .devAssets)
            refresh()
        }

        func refresh() {
            app.refreshPlacementAndVisibility(precomputedDockResolution: (tracker.mockOrca, screens, tracker.mockResolution))
        }

        func close() {
            app.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
            defaults.removePersistentDomain(forName: suite)
        }
    }

    @MainActor @Test func disabledAndSuspendedStatesMaintainZeroTimerAndZeroIdleReads() throws {
        let scene = try BreakTestScene(config: BreakReminderConfig(isEnabled: false))
        defer { scene.close() }
        #expect(scene.app.breakReminderTimer == nil)
        #expect(!scene.app.isBreakCardShown)
        #expect(scene.idleSpy.calls == 0)

        // Enable -> schedules single one-shot timer; still zero idle reads until due.
        scene.app.performSettingsCommand(.breakEnabled(true))
        #expect(scene.app.breakReminderTimer != nil)
        #expect(scene.idleSpy.calls == 0)

        // Screen lock, system sleep, and display sleep all suspend timer to nil (zero wakeups).
        for toggle in [scene.tracker.setScreenLocked, scene.tracker.setSystemAsleep, scene.tracker.setDisplayAsleep] {
            toggle(true)
            scene.refresh()
            #expect(scene.app.breakReminderTimer == nil)
            toggle(false)
            scene.refresh()
            #expect(scene.app.breakReminderTimer != nil)
        }
        #expect(scene.idleSpy.calls == 0)

        // Turning off cleans up any active timer.
        scene.app.performSettingsCommand(.breakEnabled(false))
        #expect(scene.app.breakReminderTimer == nil)
    }

    @MainActor @Test func displaySleepNotificationUpdatesOrcaTracker() {
        let tracker = OrcaWindowTracker()
        tracker.startObserving()
        defer { tracker.stopObserving() }
        #expect(!tracker.isDisplayAsleep)

        let wsCenter = NSWorkspace.shared.notificationCenter
        wsCenter.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        #expect(tracker.isDisplayAsleep)
        wsCenter.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(!tracker.isDisplayAsleep)
    }

    @MainActor @Test func previewAndRealBreakConfirmSoundMenuAndJournalFlow() async throws {
        let packDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: packDir) }
        try await MikoVideoFixture.writeShortPack(at: packDir, frames: 3)

        let scene = try BreakTestScene(packRoot: packDir)
        defer { scene.close() }
        let view = try #require((scene.panel.contentView as? PetContentView)?.video)

        // Preview via Settings command -> non-activating panel, plays beckon + 1 sound, does NOT touch journal on confirm.
        scene.app.performSettingsCommand(.breakPreview)
        #expect(scene.app.isBreakCardShown)
        let card = try #require(scene.app.breakReminderPanel)
        #expect(!card.canBecomeKey && !card.canBecomeMain)
        #expect(card.styleMask.contains(.nonactivatingPanel))
        #expect(card.level == .floating)
        #expect(scene.soundSpy.plays == 1)
        #expect(scene.app.currentAnimation == .remindWater)

        card.cardModel.onConfirm()
        #expect(!scene.app.isBreakCardShown)
        #expect(scene.app.currentAnimation == .cheerJump)
        #expect(scene.prefs.companionJournal.breaksTaken == 0)
        try await waitForVideo { scene.app.currentAnimation == .idle && view.activeCommand?.reason == .idle }

        // Real break due: fire timer -> beckon + 2nd sound -> 45s follow-up (NO extra sound) -> 120s quietBadge -> menu bar confirm.
        scene.clock.now += 3600
        try #require(scene.app.breakReminderTimer).fire()
        #expect(scene.app.isBreakCardShown)
        #expect(scene.soundSpy.plays == 2)
        #expect(scene.idleSpy.calls == 1)
        #expect(scene.app.currentAnimation == .remindWater)

        // P1 user interaction immediately interrupts beckon while keeping the card open.
        (scene.panel.contentView as? PetContentView)?.onVideoClick?(.head)
        #expect(scene.app.currentAnimation == .waving && scene.app.isBreakCardShown)
        try await waitForVideo { scene.app.currentAnimation == .idle }

        // 45s follow-up beckon plays visual cue without second sound.
        scene.clock.now += 45
        try #require(scene.app.breakReminderTimer).fire()
        #expect(scene.soundSpy.plays == 2)
        #expect(scene.app.currentAnimation == .remindWater)
        #expect(scene.app.isBreakCardShown)

        // 120s auto-minimize moves to quietBadge, hides card cleanly, and lights up menu-bar indicator.
        let statusButton = try #require(scene.app.statusItem?.button)
        #expect(!hasTealBreakIndicator(on: statusButton))
        scene.clock.now += 75
        try #require(scene.app.breakReminderTimer).fire()
        #expect(!scene.app.isBreakCardShown)

        let strings = AppStrings(language: scene.prefs.language.resolved())
        #expect(hasTealBreakIndicator(on: statusButton))
        #expect(statusButton.toolTip == strings.breakMenuBarTooltip)

        let menu = NSMenu()
        scene.app.menuNeedsUpdate(menu)
        #expect(menu.items.allSatisfy { $0.submenu == nil })
        #expect(menu.item(withTitle: strings.breakMenuHeaderPending) != nil)
        let confirmItem = try #require(menu.item(withTitle: strings.breakConfirmButton))
        #expect(confirmItem.target === scene.app)
        _ = scene.app.perform(confirmItem.action)
        #expect(!hasTealBreakIndicator(on: statusButton))
        #expect(statusButton.toolTip != strings.breakMenuBarTooltip)
        #expect(scene.prefs.companionJournal.breaksTaken == 1)
        #expect(scene.app.currentAnimation == .cheerJump)
    }

    @MainActor @Test func dockAutoHidePeeksAndRetreatsWhileManualHideAndMenuBarOnlyRespectVisibility() async throws {
        let packDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: packDir) }
        try await MikoVideoFixture.writeShortPack(at: packDir, frames: 3)

        // 1. Dock-to-Orca auto-hide with .peekMiko -> peeks Miko, plays cheer on confirm, then retreats to slotCount == 0.
        let peekScene = try BreakTestScene(mode: .dockToOrca, packRoot: packDir)
        defer { peekScene.close() }
        let savedOrigin = CGPoint(x: 333, y: 222)
        let savedDockOffset = CGPoint(x: -12, y: 18)
        peekScene.prefs.desktopOrigin = savedOrigin
        peekScene.prefs.orcaDockOffset = savedDockOffset
        let view = try #require((peekScene.panel.contentView as? PetContentView)?.video)
        #expect(view.slotCount == 0 && !view.isPlaybackActive)

        peekScene.clock.now += 3600
        try #require(peekScene.app.breakReminderTimer).fire()
        #expect(peekScene.app.isBreakCardShown)
        #expect(peekScene.app.currentAnimation == .remindWater)
        try await waitForVideo { view.isPlaybackActive }
        #expect(peekScene.prefs.desktopOrigin == savedOrigin && peekScene.prefs.orcaDockOffset == savedDockOffset)

        // Confirm -> hides card, plays cheer, then retreats peek back to hidden (slotCount == 0).
        peekScene.app.confirmBreakReminder()
        #expect(!peekScene.app.isBreakCardShown)
        #expect(peekScene.app.currentAnimation == .cheerJump)
        #expect(peekScene.prefs.companionJournal.breaksTaken == 1)
        try await waitForVideo { view.slotCount == 0 && !view.isPlaybackActive }
        #expect(peekScene.app.videoDebounceTimer == nil)

        // Snooze while peeking retreats immediately.
        peekScene.clock.now += 3600
        try #require(peekScene.app.breakReminderTimer).fire()
        try await waitForVideo { view.isPlaybackActive }
        peekScene.app.snoozeBreakReminder()
        #expect(!peekScene.app.isBreakCardShown && view.slotCount == 0 && !view.isPlaybackActive)

        // 2. Manual hide respects user choice: shows standalone card only, never peeks Miko; auto-minimize lights quietBadge indicator.
        let statusButton = try #require(peekScene.app.statusItem?.button)
        let strings = AppStrings(language: peekScene.prefs.language.resolved())
        peekScene.app.performSettingsCommand(.showMiko(false))
        peekScene.clock.now += 600
        try #require(peekScene.app.breakReminderTimer).fire()
        #expect(peekScene.app.isBreakCardShown)
        #expect(!hasTealBreakIndicator(on: statusButton))
        #expect(view.slotCount == 0 && !view.isPlaybackActive)

        // +120s auto-minimize hides card and lights teal quietBadge indicator, cleared by confirm.
        peekScene.clock.now += 120
        try #require(peekScene.app.breakReminderTimer).fire()
        #expect(!peekScene.app.isBreakCardShown)
        #expect(hasTealBreakIndicator(on: statusButton))
        #expect(statusButton.toolTip == strings.breakMenuBarTooltip)
        peekScene.app.confirmBreakReminder()
        #expect(!hasTealBreakIndicator(on: statusButton))
        #expect(statusButton.toolTip != strings.breakMenuBarTooltip)
        #expect(peekScene.prefs.companionJournal.breaksTaken == 2)
        #expect(view.slotCount == 0)

        // 3. .menuBarOnly while hidden: plays onset sound once, lights teal indicator (Speed OFF & ON), clears on all resolutions.
        peekScene.app.performSettingsCommand(.breakHiddenBehavior(.menuBarOnly))
        let soundsBefore = peekScene.soundSpy.plays
        peekScene.clock.now += 3600
        try #require(peekScene.app.breakReminderTimer).fire()
        #expect(!peekScene.app.isBreakCardShown)
        #expect(view.slotCount == 0 && !view.isPlaybackActive)
        #expect(peekScene.soundSpy.plays == soundsBefore + 1)
        #expect(statusButton.image != nil && statusButton.imagePosition == .imageLeading)
        #expect(statusButton.attributedTitle.string == " •")
        #expect(hasTealBreakIndicator(on: statusButton))
        #expect(statusButton.toolTip == strings.breakMenuBarTooltip)

        // Token Speed ON appends teal dot after live speed readout; turning OFF restores icon+dot cleanly.
        peekScene.prefs.speedMonitorConfig = SpeedMonitorConfig(enabledSources: [], holdSeconds: 15, remoteHosts: [])
        peekScene.app.performSettingsCommand(.speedEnabled(true))
        peekScene.app.handleSpeedSnapshot(SpeedSnapshot(
            timestampMs: 1_700_000_000_000,
            liveOutputRate: 42.3,
            isEstimated: false,
            generatingCount: 1,
            lastTurn: nil,
            holdRemainingMs: 0,
            agents: [],
            remoteStatuses: [:]
        ))
        #expect(statusButton.attributedTitle.string.count > 2)
        #expect(hasTealBreakIndicator(on: statusButton))
        #expect(statusButton.toolTip == strings.breakMenuBarTooltip)
        peekScene.app.performSettingsCommand(.speedEnabled(false))
        #expect(statusButton.imagePosition == .imageLeading)
        #expect(statusButton.attributedTitle.string == " •")
        #expect(hasTealBreakIndicator(on: statusButton))

        // Follow-up at +45s plays no second sound; Snooze / Skip / Disable / Suspend all clear the menu-bar indicator immediately.
        peekScene.clock.now += 45
        try #require(peekScene.app.breakReminderTimer).fire()
        #expect(peekScene.soundSpy.plays == soundsBefore + 1)

        let statusMenu = NSMenu()
        peekScene.app.menuNeedsUpdate(statusMenu)
        #expect(statusMenu.item(withTitle: strings.breakConfirmButton) != nil)

        peekScene.app.snoozeBreakReminder()
        #expect(!hasTealBreakIndicator(on: statusButton) && statusButton.toolTip != strings.breakMenuBarTooltip)

        peekScene.clock.now += 600
        try #require(peekScene.app.breakReminderTimer).fire()
        #expect(hasTealBreakIndicator(on: statusButton))
        peekScene.app.skipBreakReminder()
        #expect(!hasTealBreakIndicator(on: statusButton) && statusButton.toolTip != strings.breakMenuBarTooltip)

        peekScene.clock.now += 3600
        try #require(peekScene.app.breakReminderTimer).fire()
        #expect(hasTealBreakIndicator(on: statusButton))
        peekScene.tracker.setScreenLocked(true)
        peekScene.refresh()
        #expect(!hasTealBreakIndicator(on: statusButton) && statusButton.toolTip != strings.breakMenuBarTooltip)

        // Unlock < 5m re-prompts deferred prompt in .menuBarOnly cleanly, then Disable clears it.
        peekScene.clock.now += 60
        peekScene.tracker.setScreenLocked(false)
        peekScene.refresh()
        #expect(hasTealBreakIndicator(on: statusButton))
        peekScene.app.performSettingsCommand(.breakEnabled(false))
        #expect(!hasTealBreakIndicator(on: statusButton) && statusButton.toolTip != strings.breakMenuBarTooltip)

        // With soundEnabled == false, .menuBarOnly lights indicator silently (zero extra sound).
        peekScene.app.performSettingsCommand(.breakSoundEnabled(false))
        peekScene.app.performSettingsCommand(.breakEnabled(true))
        let mutedSoundsBefore = peekScene.soundSpy.plays
        peekScene.clock.now += 3600
        try #require(peekScene.app.breakReminderTimer).fire()
        #expect(peekScene.soundSpy.plays == mutedSoundsBefore)
        #expect(hasTealBreakIndicator(on: statusButton))
        peekScene.app.confirmBreakReminder()
        #expect(!hasTealBreakIndicator(on: statusButton))
    }

    @MainActor @Test func orcaBlockingAlertDefersAndReturnsToIdlePrompt() throws {
        let scene = try BreakTestScene()
        defer { scene.close() }

        func send(_ rows: [[String: Any]]) throws {
            let data = try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["truncated": false, "worktrees": rows]])
            scene.app.handlePollEvent(.snapshot(try OrcaWorktreePSParser.decode(data)))
        }

        try send([["worktreeId": "w1", "sidebarStatus": "permission"]])
        #expect(scene.app.currentAnimation == .waiting)

        scene.clock.now += 3600
        try #require(scene.app.breakReminderTimer).fire()
        #expect(!scene.app.isBreakCardShown)
        #expect(scene.app.breakReminderTimer == nil)
        #expect(scene.app.currentAnimation == .waiting)

        try send([])
        #expect(scene.app.isBreakCardShown)
        #expect(scene.app.currentAnimation == .remindWater)
    }

    @MainActor @Test func speechBubbleSettingsPageDisplaySleepAwayAndOrcaLeadWindowIntegration() async throws {
        // 1. Speech bubble rotation for new reminder slots.
        for slot: VideoSlot in [.remindWater, .remindStand] {
            var bubble = VideoSpeechBubble(seed: 19)
            let outputs = (0..<24).map { _ in bubble.next(for: slot) }
            #expect(Set(outputs).count >= 3 && zip(outputs, outputs.dropFirst()).allSatisfy { $0 != $1 })
        }

        // 2. SettingsWindow .reminders page + live appearance & snooze updates + zero timer on off.
        let scene = try BreakTestScene()
        defer { scene.close() }
        let settings = try #require(scene.app.settingsController(on: nil))
        settings.selectPage(.reminders)
        #expect(settings.currentPage == .reminders)
        #expect(settings.model.snapshot.breakConfig.isEnabled)

        settings.model.send(.breakSnoozeMinutes(15))
        settings.model.send(.appearance(.dark))
        settings.model.send(.breakPreview)
        let card = try #require(scene.app.breakReminderPanel)
        #expect(card.appearance?.name == .darkAqua)
        #expect(card.cardModel.snoozeMinutes == 15)
        #expect(settings.model.snapshot.breakStatus == .prompting)
        card.cardModel.onSkip()
        #expect(!scene.app.isBreakCardShown && scene.prefs.companionJournal.breaksTaken == 0)

        // 3. Display sleep < 5m shifts deadline; >= 5m resets deadline (zero wakeups while asleep).
        scene.clock.now = 1500 // 500s elapsed since 1000 -> 3100s remaining
        scene.app.performSettingsCommand(.breakIntervalMinutes(60))
        scene.tracker.setDisplayAsleep(true)
        scene.refresh()
        #expect(scene.app.breakReminderTimer == nil)
        scene.clock.now = 1700 // 200s < 300s -> preserves ~3100s remaining
        scene.tracker.setDisplayAsleep(false)
        scene.refresh()
        let shiftedRemaining = try #require(scene.app.breakReminderTimer?.fireDate.timeIntervalSinceNow)
        #expect(shiftedRemaining > 3000 && shiftedRemaining < 3200)

        scene.tracker.setDisplayAsleep(true)
        scene.refresh()
        scene.clock.now = 2100 // 400s >= 300s -> resets full 60m (3600s)
        scene.tracker.setDisplayAsleep(false)
        scene.refresh()
        let resetRemaining = try #require(scene.app.breakReminderTimer?.fireDate.timeIntervalSinceNow)
        #expect(resetRemaining > 3500)

        // 4. Near-due lead window + Orca working transition triggers opportunistically!
        func send(_ rows: [[String: Any]]) throws {
            let data = try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["truncated": false, "worktrees": rows]])
            scene.app.handlePollEvent(.snapshot(try OrcaWorktreePSParser.decode(data)))
        }
        try send([])
        scene.clock.now = 2100 + 3400 // 200s before dueAt (inside 300s lead window)
        try send([["worktreeId": "w1", "sidebarStatus": "working"]])
        #expect(scene.app.isBreakCardShown)
        #expect(scene.app.currentAnimation == .remindWater)
        #expect(scene.idleSpy.calls >= 1)
    }

    @MainActor @Test func peekStopsAndUnloadsVideoWhenHiddenTransitionCoincidesWithAutoMinimize() async throws {
        let packDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: packDir) }
        try await MikoVideoFixture.writeShortPack(at: packDir, frames: 3)

        let scene = try BreakTestScene(mode: .dockToOrca, packRoot: packDir)
        defer { scene.close() }
        let view = try #require((scene.panel.contentView as? PetContentView)?.video)

        // Start visible attached to Orca and trigger a due break prompt.
        let orcaFrame = CGRect(x: 240, y: 200, width: 700, height: 460)
        scene.tracker.mockOrca = OrcaProcessStatus(isRunning: true, isFrontmost: true, isHidden: false, pid: 42, bundleURL: nil)
        scene.tracker.mockResolution = OrcaWindowResolution(
            snapshot: OrcaRuntimeSnapshot(isRunning: true, isFrontmost: true, isHidden: false, frontmostWindowFrame: orcaFrame),
            selectedWindow: nil
        )
        scene.refresh()
        scene.clock.now += 3600
        try #require(scene.app.breakReminderTimer).fire()
        #expect(scene.app.isBreakCardShown && view.slotCount > 0)

        // Advance past +120s auto-minimize while Orca simultaneously vanishes -> hidden transition must unload video.
        scene.clock.now += 120
        scene.tracker.mockOrca = .notRunning
        scene.tracker.mockResolution = .notRunning
        scene.refresh()
        #expect(!scene.panel.isVisible)
        #expect(!scene.app.isBreakCardShown)
        #expect(view.slotCount == 0 && !view.isPlaybackActive)
        let button = try #require(scene.app.statusItem?.button)
        #expect(hasTealBreakIndicator(on: button))
    }

    @MainActor @Test func previewOverActiveRealReminderRestoresRealCardAcrossConfirmSnoozeSkipAndTimeout() throws {
        let scene = try BreakTestScene()
        defer { scene.close() }

        // Trigger real .water break reminder.
        scene.clock.now += 3600
        try #require(scene.app.breakReminderTimer).fire()
        let card = try #require(scene.app.breakReminderPanel)
        #expect(scene.app.isBreakCardShown)
        #expect(!card.cardModel.prompt.isPreview && card.cardModel.prompt.cue == .water)

        // Preview over real prompt -> confirming, snoozing, or skipping preview restores real card instead of closing.
        for resolvePreview in [card.cardModel.onConfirm, card.cardModel.onSnooze, card.cardModel.onSkip] {
            scene.app.performSettingsCommand(.breakPreview)
            #expect(card.cardModel.prompt.isPreview)
            resolvePreview()
            #expect(scene.app.isBreakCardShown)
            #expect(!card.cardModel.prompt.isPreview && card.cardModel.prompt.cue == .water)
            #expect(scene.prefs.companionJournal.breaksTaken == 0)
        }

        // +120s auto-minimize past real card's timeout cleanly hands off to quietBadge + menu-bar indicator.
        scene.app.performSettingsCommand(.breakPreview)
        #expect(card.cardModel.prompt.isPreview)
        scene.clock.now += 120
        try #require(scene.app.breakReminderTimer).fire()
        #expect(!scene.app.isBreakCardShown)
        let button = try #require(scene.app.statusItem?.button)
        #expect(hasTealBreakIndicator(on: button))

        // Confirming from menu bar clears the quietBadge and records journal break.
        scene.app.confirmBreakReminder()
        #expect(!hasTealBreakIndicator(on: button))
        #expect(scene.prefs.companionJournal.breaksTaken == 1)
    }

    @MainActor @Test func draggingPetRepositionsBreakCardViaSetFrameOriginWithoutSwiftUIModelRebuild() throws {
        let scene = try BreakTestScene()
        defer { scene.close() }

        scene.clock.now += 3600
        try #require(scene.app.breakReminderTimer).fire()
        let card = try #require(scene.app.breakReminderPanel)
        let view = try #require(scene.panel.contentView as? PetContentView)
        #expect(scene.app.isBreakCardShown)

        let initialOrigin = card.frame.origin
        let updatesBefore = card.modelUpdateCountForTesting
        let startOrigin = scene.panel.frame.origin

        view.onDragBegan?(12, CGPoint(x: 0.5, y: 0.5), Double(startOrigin.x + 64))
        view.onDragMoved?(CGPoint(x: 240, y: 220), Double(240 + 64))
        let movedOriginLeft = card.frame.origin
        view.onDragMoved?(CGPoint(x: 780, y: 220), Double(780 + 64))
        let movedOriginRight = card.frame.origin

        #expect(scene.app.isBreakCardShown)
        #expect(movedOriginLeft != initialOrigin || movedOriginRight != initialOrigin)
        #expect(movedOriginLeft != movedOriginRight)
        #expect(card.modelUpdateCountForTesting == updatesBefore)

        scene.app.handleDragEnded(
            finalOrigin: scene.panel.frame.origin,
            precomputedDockResolution: (.notRunning, scene.screens, .notRunning)
        )
        #expect(scene.app.isBreakCardShown)
        #expect(card.modelUpdateCountForTesting == updatesBefore)
    }

    @MainActor @Test func confirmCelebrateSurvivesOrcaPollAndSyncUntilClipCompletes() async throws {
        let packDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: packDir) }
        try await MikoVideoFixture.writeShortPack(at: packDir, frames: 16)

        let scene = try BreakTestScene(packRoot: packDir)
        defer { scene.close() }
        let view = try #require((scene.panel.contentView as? PetContentView)?.video)

        func sendOrca(_ rows: [[String: Any]]) throws {
            let data = try JSONSerialization.data(withJSONObject: ["ok": true, "result": ["truncated": false, "worktrees": rows]])
            scene.app.handlePollEvent(.snapshot(try OrcaWorktreePSParser.decode(data)))
        }

        // Trigger a due break while Miko is visible, then confirm to start .celebrate / cheer.mov.
        scene.clock.now += 3600
        try #require(scene.app.breakReminderTimer).fire()
        #expect(scene.app.isBreakCardShown)
        scene.app.confirmBreakReminder()
        #expect(!scene.app.isBreakCardShown)
        #expect(scene.app.currentAnimation == .cheerJump)
        try await waitForVideo { view.activeCommand?.reason == .cheer }

        // Incoming Orca snapshot polls and syncBreakReminder reconcile must NOT cut off cheer.mov mid-clip.
        try sendOrca([])
        scene.app.syncBreakReminder()
        scene.refresh()
        #expect(scene.app.currentAnimation == .cheerJump)
        #expect(view.activeCommand?.reason == .cheer)

        try sendOrca([["worktreeId": "w1", "sidebarStatus": "working"]])
        scene.app.syncBreakReminder()
        #expect(scene.app.currentAnimation == .cheerJump)
        #expect(view.activeCommand?.reason == .cheer)

        // Let the cheer.mov one-shot finish naturally -> transitions cleanly to working.
        try await waitForVideo { scene.app.currentAnimation == .running && view.activeCommand?.reason == .working }

        // Disabling break reminders or display sleep still clears .celebrate immediately.
        try sendOrca([])
        scene.app.performSettingsCommand(.breakPreview)
        try #require(scene.app.breakReminderPanel).cardModel.onConfirm()
        #expect(scene.app.currentAnimation == .cheerJump)
        scene.app.performSettingsCommand(.breakEnabled(false))
        #expect(scene.app.currentAnimation == .idle)

        scene.app.performSettingsCommand(.breakPreview)
        try #require(scene.app.breakReminderPanel).cardModel.onConfirm()
        #expect(scene.app.currentAnimation == .cheerJump)
        scene.tracker.setDisplayAsleep(true)
        scene.refresh()
        #expect(scene.app.currentAnimation == .idle)
    }

    @MainActor
    private func hasTealBreakIndicator(on button: NSStatusBarButton) -> Bool {
        let text = button.attributedTitle.string
        guard text.hasSuffix(" •"), let dotRange = text.range(of: " •", options: .backwards) else {
            return false
        }
        let nsRange = NSRange(dotRange, in: text)
        let attrs = button.attributedTitle.attributes(at: nsRange.location, effectiveRange: nil)
        return (attrs[.foregroundColor] as? NSColor) == NSColor.systemTeal
    }
}
