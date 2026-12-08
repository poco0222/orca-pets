import AppKit
import AVFoundation
import MikoPetCore
import SwiftUI
import MikoVideoCore
@testable import MikoVideo

// Standalone native-window probe. Pass a verified video pack directory.
@main @MainActor
struct SettingsWindowProbe {
    static func main() throws {
        NSApplication.shared.setActivationPolicy(.accessory)
        NSApp.finishLaunching()
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let manifest = try VideoPackManifest.load(in: root)
        let pack = ResolvedVideoPack(root: root, source: .bundled, manifest: manifest)
        let items = VideoPreviewCatalog(slots: manifest.slots)
        let item = items.items.first { $0.slot == .idle }!
        func settle(_ seconds: Double = 0.2) {
            let end = Date(timeIntervalSinceNow: seconds)
            while Date() < end {
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.02), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
                NSApp.updateWindows()
            }
        }
        func settings() -> SettingsWindowController {
            let model = SettingsViewModel(snapshot: snapshot(catalog: items)) { _ in }
            return SettingsWindowController(model: model, pack: pack, suspended: false, screen: NSScreen.main, previousFrame: nil)
        }
        let controller = settings()
        guard let window = controller.window, let split = window.contentViewController as? NSSplitViewController else {
            fatalError("Missing settings window")
        }
        var closed = false
        controller.onClose = { _ in closed = true }
        window.level = .floating
        window.orderFrontRegardless()
        window.contentView?.layoutSubtreeIfNeeded()
        settle(0.1)
        precondition(controller.preview.video.slotCount == 0 && !controller.preview.isActive)
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? CGRect(x: 0, y: 0, width: 860, height: 540)
        precondition(window.frame.size == CGSize(width: min(860, visible.width), height: min(540, visible.height)))
        let sidebar = split.splitViewItems[0].viewController.view
        let detail = split.splitViewItems[1].viewController.view
        guard let list = descendant(in: sidebar, matching: { $0 is NSTableView }),
              let scroller = descendant(in: detail, matching: { $0 is NSScroller }) else {
            fatalError("Missing sidebar list or detail scroller")
        }
        let responders: [NSResponder] = [window, list, detail, scroller]
        func key(_ window: NSWindow, close: Bool) {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: close ? .command : [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: close ? "w" : "\u{1b}", charactersIgnoringModifiers: close ? "w" : "\u{1b}", isARepeat: false,
                keyCode: close ? 13 : 53)!
            if !window.performKeyEquivalent(with: event) { window.sendEvent(event) }
        }
        let sidebarHost = split.splitViewItems[0].viewController as! NSHostingController<SettingsSidebar>
        precondition(sidebarHost.rootView.thumbnail != nil)
        for responder in responders {
            precondition(window.makeFirstResponder(responder) && window.firstResponder === responder)
            key(window, close: false)
            precondition(!closed && window.contentViewController === split)
            print("Settings Escape: \(type(of: responder)) preserved")
        }
        guard let toolbar = window.toolbar, toolbar.items.map(\.itemIdentifier) == [.sidebarTrackingSeparator],
              let separator = toolbar.items.first as? NSTrackingSeparatorToolbarItem,
              separator.splitView === split.splitView, separator.dividerIndex == 0,
              let table = list as? NSTableView, table.numberOfRows == SettingsPage.allCases.count + 1,
              let host = split.splitViewItems[1].viewController as? NSHostingController<SettingsDetail> else {
            fatalError("Missing native tracking separator or sidebar rows")
        }
        let header = table.convert(table.rect(ofRow: 0), to: nil)
        for type in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            if let button = window.standardWindowButton(type), !button.isHidden {
                precondition(header.maxY <= button.convert(button.bounds, to: nil).minY)
            }
        }
        let initialFrame = window.frame
        for (index, page) in SettingsPage.allCases.enumerated() {
            let row = index + 1
            table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            for language in [ResolvedLanguage.zhHans, .en] {
                let state = snapshot(catalog: items, language: language)
                controller.update(state)
                settle(0.06)
                precondition(host.rootView.page == page && table.selectedRow == row)
                precondition(window.title == state.strings[page.title] && window.frame == initialFrame)
                print("row=\(row) language=\(language.rawValue) title=\(window.title)")
            }
            if page == .animations {
                let deadline = Date(timeIntervalSinceNow: 5)
                while !controller.preview.video.isPlaybackActive && Date() < deadline { settle(0.04) }
                window.contentView?.layoutSubtreeIfNeeded()
                let usableWidth = detail.bounds.width - detail.safeAreaInsets.left - detail.safeAreaInsets.right
                let videoFrame = controller.preview.video.convert(controller.preview.video.bounds, to: nil)
                let windowBounds = CGRect(origin: .zero, size: window.frame.size)
                precondition(controller.preview.video.isPlaybackActive && controller.preview.video.superview != nil)
                precondition(windowBounds.insetBy(dx: -0.5, dy: -0.5).contains(videoFrame))
                if usableWidth >= 620 {
                    precondition(videoFrame.width >= 200 && abs(videoFrame.width - videoFrame.height) <= 2)
                    precondition(videoFrame.minX >= detail.safeAreaInsets.left + usableWidth / 2 - 10)
                }
                print("Animations page auto-started integrated preview: active=true usableWidth=\(usableWidth) video=\(videoFrame)")
            } else {
                precondition(controller.preview.video.slotCount == 0 && !controller.preview.isActive)
            }
            if page == .companion {
                let symbols = [
                    "sunrise.fill", "sun.max.fill", "sunset.fill", "moon.stars.fill",
                    "leaf.fill", "cup.and.saucer.fill", "heart.fill", "checkmark.seal.fill",
                    "checkmark.circle.fill", "sparkles", "calendar", "flame.fill", "figure.walk"
                ]
                for symbol in symbols {
                    precondition(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil,
                                 "Missing SF Symbol: \(symbol)")
                }
                let companionStates: [(String, SettingsSnapshot)] = [
                    ("quiet-paused", companionSnapshot(catalog: items, language: .zhHans, appearance: .light,
                                                       enabled: false, phase: .daytime, ritual: nil,
                                                       completedRituals: [.morningGreeting],
                                                       activePhases: [.morning], todayCounts: (0, 0, 0),
                                                       totals: (1, 0, 0, 0, 0, 0, 1))),
                    ("morning-uncompleted-lv1", companionSnapshot(catalog: items, language: .zhHans, appearance: .light,
                                                                  enabled: true, phase: .morning, ritual: .morningGreeting,
                                                                  completedRituals: [],
                                                                  activePhases: [.morning], todayCounts: (0, 0, 0),
                                                                  totals: (1, 0, 0, 0, 0, 0, 0))),
                    ("active-tea-lv2", companionSnapshot(catalog: items, language: .en, appearance: .dark,
                                                         enabled: true, phase: .evening, ritual: .afternoonTea,
                                                         completedRituals: [.morningGreeting],
                                                         activePhases: [.morning, .daytime, .evening], todayCounts: (4, 2, 1),
                                                         totals: (5, 14, 6, 1, 2, 3, 2))),
                    ("done-night-max-lv4", companionSnapshot(catalog: items, language: .zhHans, appearance: .system,
                                                             enabled: true, phase: .lateNight, ritual: .nightWatchCheer,
                                                             completedRituals: [.morningGreeting, .afternoonTea, .nightWatchCheer],
                                                             activePhases: Set(TimeOfDayPhase.allCases), todayCounts: (8, 5, 2),
                                                             totals: (12, 26, 20, 4, 7, 6, 5)))
                ]
                for (label, state) in companionStates {
                    controller.update(state)
                    settle(0.08)
                    window.contentView?.layoutSubtreeIfNeeded()
                    if let scrollView = descendant(in: detail, matching: { $0 is NSScrollView }) as? NSScrollView,
                       let document = scrollView.documentView {
                        let docRect = document.bounds
                        let clipRect = scrollView.contentView.bounds
                        precondition(docRect.height > 120 && docRect.width <= clipRect.width + 1.0,
                                     "Companion layout overflow for \(label): doc=\(docRect) clip=\(clipRect)")
                    }
                    precondition(host.rootView.page == .companion && window.frame == initialFrame)
                    print("Companion state \(label): verified appearance=\(state.appearance.rawValue)")
                }
                for width in [580, 450, 860] {
                    var frame = window.frame
                    frame.size.width = CGFloat(width)
                    window.setFrame(frame, display: false)
                    settle(0.1)
                    window.contentView?.layoutSubtreeIfNeeded()
                    if let scrollView = descendant(in: detail, matching: { $0 is NSScrollView }) as? NSScrollView,
                       let document = scrollView.documentView {
                        let docRect = document.bounds
                        let clipRect = scrollView.contentView.bounds
                        precondition(docRect.width <= clipRect.width + 1.0,
                                     "Companion narrow overflow at width \(width): doc=\(docRect) clip=\(clipRect)")
                    }
                }
                print("Companion narrow widths 580/450/860: zero horizontal overflow")
            }
        }

        // Occlusion cover/uncover pause & resume check.
        let cover = NSWindow(contentRect: window.frame.insetBy(dx: -36, dy: -36), styleMask: .borderless, backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        cover.isOpaque = true
        cover.backgroundColor = .windowBackgroundColor
        cover.hasShadow = false
        cover.level = .floating
        cover.order(.above, relativeTo: window.windowNumber)
        settle(0.5)
        precondition(!window.occlusionState.contains(.visible))
        precondition(!controller.preview.video.isPlaybackActive)
        let coveredPlayer = controller.preview.video.layer?.sublayers?.first?.sublayers?.compactMap { ($0 as? AVPlayerLayer)?.player }.first
        let pausedTime = coveredPlayer?.currentTime()
        precondition(coveredPlayer?.rate == 0)
        settle(0.35)
        precondition(!controller.preview.video.isPlaybackActive && coveredPlayer?.rate == 0 && coveredPlayer?.currentTime() == pausedTime)
        print("Occlusion cover paused playback: rate=0 mediaTimeFrozen=true")
        cover.orderOut(nil)
        settle(0.4)
        precondition(window.occlusionState.contains(.visible) && controller.preview.video.isPlaybackActive)
        cover.close()
        print("Occlusion uncover resumed playback: active=true")

        // Narrow & boundary width clipping check in English.
        controller.update(snapshot(catalog: items, language: .en))
        for width in [860, 816, 740, 720, 690, 580, 450, 860] {
            var frame = window.frame
            frame.size.width = CGFloat(width)
            window.setFrame(frame, display: false)
            settle(0.18)
            let windowBounds = CGRect(origin: .zero, size: window.frame.size)
            let videoRect = controller.preview.video.convert(controller.preview.video.bounds, to: nil)
            precondition(windowBounds.insetBy(dx: -0.5, dy: -0.5).contains(videoRect), "Video clipped at width \(width): \(videoRect)")
            guard let control = descendant(in: detail, matching: { $0 is NSSegmentedControl }) as? NSSegmentedControl else {
                fatalError("Missing speed segmented control at width \(width)")
            }
            let controlRect = control.convert(control.bounds, to: nil)
            precondition(windowBounds.insetBy(dx: -0.5, dy: -0.5).contains(controlRect), "Speed control clipped at width \(width): \(controlRect)")
            let usable = detail.bounds.width - detail.safeAreaInsets.left - detail.safeAreaInsets.right
            print("Width \(width) (usable=\(usable)): segments=\(controlRect) video=\(videoRect)")
        }

        for appearance in [AppAppearance.light, .dark, .system] {
            controller.update(snapshot(catalog: items, appearance: appearance))
            settle(0.08)
            switch appearance {
            case .light:
                precondition(window.appearance?.name == .aqua && window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .aqua)
            case .dark:
                precondition(window.appearance?.name == .darkAqua && window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            case .system:
                precondition(window.appearance == nil)
            }
            print("Appearance \(appearance.rawValue): verified")
        }
        table.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        settle(0.08)
        precondition(controller.currentPage == .general && controller.preview.video.slotCount == 0 && !controller.preview.isActive)
        print("Leaving Animations unloaded preview: slots=0")

        for index in 0..<4 {
            let next = settings(), w = next.window!
            w.level = .floating
            w.orderFrontRegardless()
            w.contentView?.layoutSubtreeIfNeeded()
            let split = w.contentViewController as! NSSplitViewController
            let side = split.splitViewItems[0].viewController.view, detail = split.splitViewItems[1].viewController.view
            next.showPreview(item, pack: pack, suspended: false)
            w.contentView?.layoutSubtreeIfNeeded()
            let targets: [NSResponder] = [w, descendant(in: side, matching: { $0 is NSTableView })!,
                                          detail, descendant(in: detail, matching: { $0 is NSScroller })!]
            let video = next.preview.video
            var didClose = false
            next.onClose = { _ in didClose = true }
            precondition(w.makeFirstResponder(targets[index]) && w.firstResponder === targets[index])
            key(w, close: true)
            precondition(didClose && !next.preview.isActive && video.slotCount == 0)
            print("Settings Command-W: \(type(of: targets[index])) closed window, slots=0")
        }
        window.close()
        precondition(closed && controller.preview.video.slotCount == 0)
    }

    private static func descendant(in view: NSView, matching: (NSView) -> Bool) -> NSView? {
        if matching(view) { return view }
        for child in view.subviews {
            if let match = descendant(in: child, matching: matching) { return match }
        }
        return nil
    }

    private static func companionSnapshot(catalog: VideoPreviewCatalog, language: ResolvedLanguage,
                                          appearance: AppAppearance, enabled: Bool,
                                          phase: TimeOfDayPhase, ritual: DailyRitualKind?,
                                          completedRituals: Set<DailyRitualKind>,
                                          activePhases: Set<TimeOfDayPhase>,
                                          todayCounts: (pats: Int, completions: Int, breaks: Int),
                                          totals: (days: Int, pats: Int, completions: Int, comebacks: Int,
                                                   drinks: Int, breaks: Int, rituals: Int)) -> SettingsSnapshot {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        func phaseDate(_ target: TimeOfDayPhase) -> Date {
            let hour = switch target {
            case .morning: 8
            case .daytime: 14
            case .evening: 19
            case .lateNight: 23
            }
            return calendar.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: hour, minute: 0))!
        }
        var journal = CompanionJournalSnapshot(
            isEnabled: true,
            companionDays: max(0, totals.days - (activePhases.isEmpty ? 0 : 1)),
            lastCountedDayKey: totals.days > (activePhases.isEmpty ? 0 : 1) ? "2026-12-07" : nil,
            headPats: max(0, totals.pats - todayCounts.pats),
            completionsWitnessed: max(0, totals.completions - todayCounts.completions),
            comebacksWitnessed: totals.comebacks,
            drinksShared: totals.drinks,
            breaksTaken: max(0, totals.breaks - todayCounts.breaks),
            ritualsCompleted: max(0, totals.rituals - completedRituals.count)
        )
        let recordDate = phaseDate(activePhases.first ?? phase)
        for p in TimeOfDayPhase.allCases where activePhases.contains(p) {
            journal.record(.presence, at: phaseDate(p), calendar: calendar)
        }
        for _ in 0..<todayCounts.pats { journal.record(.headPat, at: recordDate, calendar: calendar) }
        for _ in 0..<todayCounts.completions { journal.record(.completion, at: recordDate, calendar: calendar) }
        for _ in 0..<todayCounts.breaks { journal.record(.confirmedBreak, at: recordDate, calendar: calendar) }
        for r in DailyRitualKind.allCases where completedRituals.contains(r) {
            let rDate = switch r {
            case .morningGreeting: phaseDate(.morning)
            case .afternoonTea: phaseDate(.evening)
            case .nightWatchCheer: phaseDate(.lateNight)
            }
            journal.record(.ritual(r), at: rDate, calendar: calendar)
        }
        journal.isEnabled = enabled
        let ledger = journal.dayLedger
        precondition(ledger.activePhases.isSuperset(of: activePhases))
        precondition(ledger.completedRituals == completedRituals)
        return SettingsSnapshot(strings: AppStrings(language: language), appearance: appearance, language: .system,
                                mode: .dockToOrca, size: .extraLarge, manuallyHidden: false, scope: .allWorkspaces,
                                syncPaused: false, syncStatus: .paused, baseState: .idle, displayedState: .idle,
                                catalog: catalog, preview: nil, packName: "Miko", packPath: nil,
                                packSource: .bundled, packError: nil, canRestore: false, tempo: .lively, bubbles: true,
                                audioHintEnabled: true, hasGreetingHistory: !completedRituals.isEmpty, journal: journal,
                                dayLedger: ledger, progress: CompanionProgress(journal: journal),
                                timePhase: phase, availableRitual: ritual)
    }

    private static func snapshot(catalog: VideoPreviewCatalog, language: ResolvedLanguage = .en,
                                 appearance: AppAppearance = .system) -> SettingsSnapshot {
        SettingsSnapshot(strings: AppStrings(language: language), appearance: appearance, language: .system, mode: .dockToOrca, size: .extraLarge,
                         manuallyHidden: false, scope: .allWorkspaces, syncPaused: false,
                         syncStatus: .paused, baseState: .idle, displayedState: .idle, catalog: catalog, preview: nil, packName: "Miko", packPath: nil,
                         packSource: .bundled, packError: nil, canRestore: false, tempo: .lively, bubbles: true,
                         audioHintEnabled: true,
                         hasGreetingHistory: false, journal: .init(),
                         dayLedger: .init(), progress: .init(journal: .init()), timePhase: .daytime, availableRitual: nil)
    }
}
