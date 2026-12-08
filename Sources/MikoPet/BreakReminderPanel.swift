import AppKit
import Darwin
import Foundation
import IOKit
import MikoPetCore
import SwiftUI

public enum ContinuousClockSource {
    private static let secondsPerTick: Double = {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let numer = Double(info.numer)
        let denom = Double(max(1, info.denom))
        return (numer / denom) / 1_000_000_000.0
    }()

    /// Monotonic clock backed by `mach_continuous_time()` that keeps advancing during system sleep.
    public static func now() -> TimeInterval {
        Double(mach_continuous_time()) * secondsPerTick
    }
}

enum SystemIdleReader {
    /// On-demand L0 read of aggregate macOS HID idle seconds (zero polling, zero privacy permissions).
    static func idleSeconds() -> TimeInterval? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard let property = IORegistryEntryCreateCFProperty(
            service,
            "HIDIdleTime" as CFString,
            kCFAllocatorDefault,
            0
        )?.takeRetainedValue() else {
            return nil
        }

        let nanoseconds: UInt64?
        if let number = property as? NSNumber {
            nanoseconds = number.uint64Value
        } else if let data = property as? Data, data.count == MemoryLayout<UInt64>.size {
            nanoseconds = data.withUnsafeBytes { $0.load(as: UInt64.self) }
        } else {
            nanoseconds = nil
        }
        guard let nanoseconds else { return nil }
        return TimeInterval(nanoseconds) / 1_000_000_000.0
    }
}

@MainActor
enum BreakReminderAudio {
    static func playSoftChime() {
        for name in ["Glass", "Tink"] {
            if let sound = NSSound(named: NSSound.Name(name))?.copy() as? NSSound {
                sound.volume = 0.35
                sound.play()
                return
            }
        }
    }
}

@MainActor
final class BreakReminderCardModel: ObservableObject {
    @Published var prompt: BreakPromptState
    @Published var strings: AppStrings
    @Published var snoozeMinutes: Int
    var onConfirm: () -> Void
    var onSnooze: () -> Void
    var onSkip: () -> Void

    init(
        prompt: BreakPromptState,
        strings: AppStrings,
        snoozeMinutes: Int,
        onConfirm: @escaping () -> Void,
        onSnooze: @escaping () -> Void,
        onSkip: @escaping () -> Void
    ) {
        self.prompt = prompt
        self.strings = strings
        self.snoozeMinutes = snoozeMinutes
        self.onConfirm = onConfirm
        self.onSnooze = onSnooze
        self.onSkip = onSkip
    }
}

private struct BreakReminderCardView: View {
    @ObservedObject var model: BreakReminderCardModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Image(systemName: model.prompt.cue == .water ? "cup.and.saucer.fill" : "figure.stand")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.teal)
                Text(model.strings.breakCardTitle(model.prompt.cue))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if model.prompt.isPreview {
                    Text(model.strings.breakPreviewBadge)
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.quaternary, in: Capsule())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Button {
                    model.onSkip()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.strings.breakSkipButton)
                .help(model.strings.breakSkipButton)
            }

            Text(model.strings.breakCardBody(model.prompt.cue))
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)

            HStack(spacing: 8) {
                Button(model.strings.breakConfirmButton) {
                    model.onConfirm()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.regular)

                Button(model.strings.breakSnoozeButton(model.snoozeMinutes)) {
                    model.onSnooze()
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)

                Spacer(minLength: 0)
            }
        }
        .padding(14)
        .frame(width: 296, alignment: .leading)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.75)
        )
        .environment(\.locale, Locale(identifier: model.strings.language.rawValue))
    }
}

@MainActor
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { false }
}

@MainActor
class BreakReminderPanel: NSPanel {
    private let effectView: NSVisualEffectView
    private let hostingView: FirstMouseHostingView<BreakReminderCardView>
    let cardModel: BreakReminderCardModel

    init(
        prompt: BreakPromptState,
        strings: AppStrings,
        snoozeMinutes: Int,
        appearance: AppAppearance,
        onConfirm: @escaping () -> Void,
        onSnooze: @escaping () -> Void,
        onSkip: @escaping () -> Void
    ) {
        let model = BreakReminderCardModel(
            prompt: prompt,
            strings: strings,
            snoozeMinutes: snoozeMinutes,
            onConfirm: onConfirm,
            onSnooze: onSnooze,
            onSkip: onSkip
        )
        self.cardModel = model

        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 296, height: 136))
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 14
        effect.layer?.masksToBounds = true
        self.effectView = effect

        let host = FirstMouseHostingView(rootView: BreakReminderCardView(model: model))
        host.translatesAutoresizingMaskIntoConstraints = false
        self.hostingView = host

        effect.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: effect.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: effect.trailingAnchor),
            host.topAnchor.constraint(equalTo: effect.topAnchor),
            host.bottomAnchor.constraint(equalTo: effect.bottomAnchor),
        ])

        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 296, height: 136),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isReleasedWhenClosed = false
        level = .floating
        hidesOnDeactivate = false
        isMovable = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        self.appearance = appearance.nsAppearance
        contentView = effect
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    var preferredSize: CGSize {
        hostingView.layoutSubtreeIfNeeded()
        let fitting = hostingView.fittingSize
        return CGSize(
            width: max(296, ceil(fitting.width)),
            height: max(116, ceil(fitting.height))
        )
    }

    private(set) var modelUpdateCountForTesting = 0

    func update(prompt: BreakPromptState, strings: AppStrings, snoozeMinutes: Int, appearance: AppAppearance) {
        var didMutate = false
        if cardModel.prompt != prompt {
            cardModel.prompt = prompt
            didMutate = true
        }
        if cardModel.strings != strings {
            cardModel.strings = strings
            didMutate = true
        }
        if cardModel.snoozeMinutes != snoozeMinutes {
            cardModel.snoozeMinutes = snoozeMinutes
            didMutate = true
        }
        if didMutate {
            modelUpdateCountForTesting += 1
        }
        let targetAppearance = appearance.nsAppearance
        if self.appearance !== targetAppearance {
            self.appearance = targetAppearance
        }
    }

    func present(at origin: CGPoint) {
        let target = CGRect(origin: origin, size: preferredSize)
        if frame != target { setFrame(target, display: true) }
        if !isVisible { orderFrontRegardless() }
    }
}
