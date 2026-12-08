import AppKit
import Foundation
import MikoPetCore
import MikoSpeedCore

struct SpeedStatusBarPresentation: Equatable, Sendable {
    let text: String
    let dimmed: Bool

    static func resolve(enabled: Bool, suspended: Bool, snapshot: SpeedSnapshot) -> SpeedStatusBarPresentation? {
        guard enabled else { return nil }
        if suspended {
            return SpeedStatusBarPresentation(text: " — t/s", dimmed: true)
        }
        if snapshot.generatingCount > 0 {
            if snapshot.liveOutputRate > 0 {
                return SpeedStatusBarPresentation(text: " \(SpeedFormat.speed(snapshot.liveOutputRate)) t/s", dimmed: false)
            }
            return SpeedStatusBarPresentation(text: " … t/s", dimmed: false)
        }
        if snapshot.holdRemainingMs > 0, let last = snapshot.lastTurn {
            return SpeedStatusBarPresentation(text: " · \(SpeedFormat.speed(last.outputRate)) t/s", dimmed: true)
        }
        return SpeedStatusBarPresentation(text: " — t/s", dimmed: true)
    }
}

/// Manages the live-updating Token Speed section at the top of MikoPet's unified status bar menu.
/// Reconciles custom `NSMenuItem.view` rows in-place while the menu is open so live updates never flicker
/// and closed menus incur zero row view refreshes.
@MainActor
final class SpeedMenuSectionController {
    private static let minMenuWidth: CGFloat = 370
    private static let maxMenuWidth: CGFloat = 560

    private var currentMenuWidth: CGFloat = minMenuWidth
    private let summaryView = SpeedSummaryRowView(width: minMenuWidth)
    private lazy var summaryItem: NSMenuItem = Self.makeViewItem(summaryView)
    private var agentsSeparator: NSMenuItem?
    private var agentItems: [NSMenuItem] = []
    private var remotesSeparator: NSMenuItem?
    private var remoteItems: [NSMenuItem] = []
    private var reconnectItem: NSMenuItem?
    private var trailingSeparator: NSMenuItem?

    private weak var reconnectTarget: AnyObject?
    private var reconnectAction: Selector?

    func configureReconnect(target: AnyObject, action: Selector) {
        reconnectTarget = target
        reconnectAction = action
    }

    /// Removes all speed section items from `menu` (used when Token Speed is disabled).
    func detach(from menu: NSMenu) {
        let managed: [NSMenuItem] = [summaryItem]
            + [agentsSeparator].compactMap { $0 }
            + agentItems
            + [remotesSeparator].compactMap { $0 }
            + remoteItems
            + [reconnectItem, trailingSeparator].compactMap { $0 }
        for item in managed where item.menu === menu {
            menu.removeItem(item)
        }
        agentsSeparator = nil
        agentItems.removeAll()
        remotesSeparator = nil
        remoteItems.removeAll()
        reconnectItem = nil
        trailingSeparator = nil
    }

    /// Reconciles the speed section at index `0` of `menu` in-place while preserving all Miko items below it.
    func reconcile(
        in menu: NSMenu,
        snapshot: SpeedSnapshot,
        suspended: Bool,
        strings: SpeedStrings,
        allowWidthResize: Bool
    ) {
        if summaryItem.menu !== menu {
            if summaryItem.menu != nil { summaryItem.menu?.removeItem(summaryItem) }
            menu.insertItem(summaryItem, at: 0)
        }
        summaryView.update(snapshot: snapshot, suspended: suspended, strings: strings)

        // 1. Per-agent rows (up to 12, quota-selected & tree-ordered by SpeedEngine)
        let agents = suspended ? [] : snapshot.agents
        var cursor = 1
        if agents.isEmpty {
            for item in agentItems where item.menu === menu { menu.removeItem(item) }
            agentItems.removeAll()
            if let sep = agentsSeparator {
                if sep.menu === menu { menu.removeItem(sep) }
                agentsSeparator = nil
            }
        } else {
            if agentsSeparator == nil {
                let sep = NSMenuItem.separator()
                agentsSeparator = sep
                menu.insertItem(sep, at: cursor)
            } else if agentsSeparator?.menu !== menu, let sep = agentsSeparator {
                menu.insertItem(sep, at: cursor)
            }
            cursor += 1
            while agentItems.count < agents.count {
                let view = SpeedAgentRowView(width: currentMenuWidth)
                let item = Self.makeViewItem(view)
                menu.insertItem(item, at: cursor + agentItems.count)
                agentItems.append(item)
            }
            while agentItems.count > agents.count {
                if let removed = agentItems.popLast(), removed.menu === menu {
                    menu.removeItem(removed)
                }
            }
            for (item, agent) in zip(agentItems, agents) {
                (item.view as? SpeedAgentRowView)?.update(agent: agent, strings: strings)
            }
            cursor += agentItems.count
        }

        // 2. Remote host statuses
        let remoteNames = suspended ? [] : snapshot.remoteStatuses.keys.sorted()
        if remoteNames.isEmpty {
            if let item = reconnectItem {
                if item.menu === menu { menu.removeItem(item) }
                reconnectItem = nil
            }
            for item in remoteItems where item.menu === menu { menu.removeItem(item) }
            remoteItems.removeAll()
            if let sep = remotesSeparator {
                if sep.menu === menu { menu.removeItem(sep) }
                remotesSeparator = nil
            }
        } else {
            if remotesSeparator == nil {
                let sep = NSMenuItem.separator()
                remotesSeparator = sep
                menu.insertItem(sep, at: cursor)
            } else if remotesSeparator?.menu !== menu, let sep = remotesSeparator {
                menu.insertItem(sep, at: cursor)
            }
            cursor += 1
            while remoteItems.count < remoteNames.count {
                let view = SpeedRemoteRowView(width: currentMenuWidth)
                let item = Self.makeViewItem(view)
                menu.insertItem(item, at: cursor + remoteItems.count)
                remoteItems.append(item)
            }
            while remoteItems.count > remoteNames.count {
                if let removed = remoteItems.popLast(), removed.menu === menu {
                    menu.removeItem(removed)
                }
            }
            for (item, name) in zip(remoteItems, remoteNames) {
                if let status = snapshot.remoteStatuses[name] {
                    (item.view as? SpeedRemoteRowView)?.update(name: name, status: status, strings: strings)
                }
            }
            cursor += remoteItems.count
            if let item = reconnectItem {
                item.title = strings.reconnectRemotes
                if item.menu !== menu { menu.insertItem(item, at: cursor) }
            } else {
                let item = NSMenuItem(title: strings.reconnectRemotes, action: reconnectAction, keyEquivalent: "")
                item.target = reconnectTarget
                reconnectItem = item
                menu.insertItem(item, at: cursor)
            }
            cursor += 1
        }

        // 3. Trailing separator separating speed section from Miko controls
        if trailingSeparator == nil {
            let sep = NSMenuItem.separator()
            trailingSeparator = sep
            menu.insertItem(sep, at: cursor)
        } else if trailingSeparator?.menu !== menu, let sep = trailingSeparator {
            menu.insertItem(sep, at: cursor)
        }

        if allowWidthResize {
            var desired = Self.minMenuWidth
            desired = max(desired, summaryView.preferredWidth)
            for item in agentItems {
                if let view = item.view as? SpeedAgentRowView {
                    desired = max(desired, view.preferredWidth)
                }
            }
            for item in remoteItems {
                if let view = item.view as? SpeedRemoteRowView {
                    desired = max(desired, view.preferredWidth)
                }
            }
            let clamped = min(Self.maxMenuWidth, ceil(desired))
            currentMenuWidth = clamped
            applyMenuWidth(clamped)
        }
    }

    var managedItemCount: Int {
        var count = summaryItem.menu != nil ? 1 : 0
        if agentsSeparator?.menu != nil { count += 1 }
        count += agentItems.count
        if remotesSeparator?.menu != nil { count += 1 }
        count += remoteItems.count
        if reconnectItem?.menu != nil { count += 1 }
        if trailingSeparator?.menu != nil { count += 1 }
        return count
    }

    private func applyMenuWidth(_ width: CGFloat) {
        let views: [NSView?] = [summaryView] + agentItems.map(\.view) + remoteItems.map(\.view)
        for case let view? in views {
            if abs(view.frame.width - width) > 0.5 {
                view.setFrameSize(NSSize(width: width, height: view.frame.height))
            }
        }
    }

    private static func makeViewItem(_ view: NSView) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = view
        return item
    }
}

// MARK: - Non-clickable, full-contrast menu rows

@MainActor
private func makeSpeedMenuLabel() -> NSTextField {
    let field = NSTextField(labelWithString: "")
    field.translatesAutoresizingMaskIntoConstraints = false
    field.lineBreakMode = .byTruncatingTail
    field.maximumNumberOfLines = 1
    field.usesSingleLineMode = true
    field.cell?.truncatesLastVisibleLine = true
    return field
}

@MainActor
private final class SpeedSummaryRowView: NSView {
    private static let horizontalInset: CGFloat = 14
    private static let height: CGFloat = 26

    private let label = makeSpeedMenuLabel()

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        autoresizingMask = [.width]
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -Self.horizontalInset),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var preferredWidth: CGFloat {
        label.attributedStringValue.size().width + Self.horizontalInset * 2 + 4
    }

    func update(snapshot: SpeedSnapshot, suspended: Bool, strings: SpeedStrings) {
        let primaryFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        let secondaryFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        let primaryAttrs: [NSAttributedString.Key: Any] = [
            .font: primaryFont,
            .foregroundColor: NSColor.labelColor,
        ]
        let secondaryAttrs: [NSAttributedString.Key: Any] = [
            .font: secondaryFont,
            .foregroundColor: NSColor.secondaryLabelColor,
        ]

        let text = NSMutableAttributedString()
        if suspended {
            text.append(NSAttributedString(string: strings.pausedForLockOrSleep, attributes: secondaryAttrs))
        } else if snapshot.generatingCount > 0 {
            let rate = snapshot.liveOutputRate > 0 ? "\(SpeedFormat.speed(snapshot.liveOutputRate)) t/s" : strings.calculating
            let estTag = snapshot.isEstimated ? strings.estimatedTag : ""
            text.append(NSAttributedString(string: "\(strings.liveOutputPrefix)\(rate)", attributes: primaryAttrs))
            text.append(NSAttributedString(string: "\(estTag)\(strings.activeCount(snapshot.generatingCount))", attributes: secondaryAttrs))
        } else if snapshot.holdRemainingMs > 0, let last = snapshot.lastTurn {
            let detail = "\(last.sourceLabel) · \(last.outputTokens) tok · \(SpeedFormat.duration(last.durationMs))"
            text.append(NSAttributedString(string: "\(strings.lastTurnPrefix)\(SpeedFormat.speed(last.outputRate)) t/s ", attributes: primaryAttrs))
            text.append(NSAttributedString(string: "(\(detail))", attributes: secondaryAttrs))
        } else if let last = snapshot.lastTurn {
            let detail = "\(last.sourceLabel) · \(last.outputTokens) tok · \(SpeedFormat.duration(last.durationMs))"
            text.append(NSAttributedString(string: strings.idleNow, attributes: primaryAttrs))
            text.append(NSAttributedString(string: strings.previousTurnDetail(rate: SpeedFormat.speed(last.outputRate), detail: detail), attributes: secondaryAttrs))
        } else {
            text.append(NSAttributedString(string: strings.idleNow, attributes: primaryAttrs))
            text.append(NSAttributedString(string: strings.noRecentOutput, attributes: secondaryAttrs))
        }

        if label.attributedStringValue != text {
            label.attributedStringValue = text
            needsDisplay = true
        }
    }
}

@MainActor
private final class SpeedStatusDotView: NSView {
    var color: NSColor? {
        didSet {
            guard oldValue != color else { return }
            isHidden = (color == nil)
            needsDisplay = true
        }
    }

    init(diameter: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
        color.setFill()
        circle.fill()
    }
}

@MainActor
private final class SpeedTreeBranchView: NSView {
    private var depth: Int = 0
    private var isLastChild: Bool = false
    private var ancestorHasNextSibling: [Bool] = []

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func configure(depth: Int, isLastChild: Bool, ancestorHasNextSibling: [Bool]) {
        if self.depth == depth && self.isLastChild == isLastChild && self.ancestorHasNextSibling == ancestorHasNextSibling {
            return
        }
        self.depth = depth
        self.isLastChild = isLastChild
        self.ancestorHasNextSibling = ancestorHasNextSibling
        isHidden = (depth == 0)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard depth > 0 else { return }
        let h = bounds.height
        let midY = round(h / 2) + 0.5
        let step = SpeedAgentRowView.indentStep
        let inset = SpeedAgentRowView.horizontalInset

        func stemX(for col: Int) -> CGFloat {
            let iconCenterOffset: CGFloat = col == 0 ? 7.5 : 6.5
            return floor(inset + CGFloat(col) * step + iconCenterOffset) + 0.5
        }

        NSColor.tertiaryLabelColor.setStroke()
        let path = NSBezierPath()
        path.lineWidth = 1.0
        path.lineCapStyle = .round

        for col in 0..<min(ancestorHasNextSibling.count, max(0, depth - 1)) where ancestorHasNextSibling[col] {
            let x = stemX(for: col)
            path.move(to: NSPoint(x: x, y: 0))
            path.line(to: NSPoint(x: x, y: h))
        }

        let col = depth - 1
        let x = stemX(for: col)
        let armEndX = inset + CGFloat(depth) * step - 2.5
        if isLastChild {
            let r: CGFloat = 3.0
            path.move(to: NSPoint(x: x, y: h))
            path.line(to: NSPoint(x: x, y: midY + r))
            path.curve(
                to: NSPoint(x: x + r, y: midY),
                controlPoint1: NSPoint(x: x, y: midY),
                controlPoint2: NSPoint(x: x, y: midY)
            )
            path.line(to: NSPoint(x: armEndX, y: midY))
        } else {
            path.move(to: NSPoint(x: x, y: 0))
            path.line(to: NSPoint(x: x, y: h))
            path.move(to: NSPoint(x: x, y: midY))
            path.line(to: NSPoint(x: armEndX, y: midY))
        }
        path.stroke()
    }
}

@MainActor
private func makeSpeedDynamicColor(
    light: (CGFloat, CGFloat, CGFloat),
    dark: (CGFloat, CGFloat, CGFloat),
    lightAlpha: CGFloat = 1,
    darkAlpha: CGFloat = 1
) -> NSColor {
    NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let c = isDark ? dark : light
        return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: isDark ? darkAlpha : lightAlpha)
    }
}

@MainActor
private final class SpeedEffortBadgeView: NSView {
    private static let height: CGFloat = 16
    private static let padX: CGFloat = 5.5
    private static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)

    private struct Key: Equatable {
        let effort: String?
        let filled: Int
        let total: Int
    }

    private struct Style {
        let label: String
        let filled: Int
        let total: Int
        let foreground: NSColor
        let mutedBar: NSColor
        let background: NSColor
        let border: NSColor
    }

    private var lastKey: Key?
    private var style: Style?
    private var cachedWidth: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        style == nil ? .zero : NSSize(width: cachedWidth, height: Self.height)
    }

    func update(effort: String?, filled: Int, total: Int) {
        let key = Key(effort: effort, filled: filled, total: total)
        guard lastKey != key else { return }
        lastKey = key
        if let effort, !effort.isEmpty {
            let resolved = Self.resolveStyle(effort: effort, filled: filled, total: total)
            style = resolved
            let textW = (resolved.label as NSString).size(withAttributes: [.font: Self.font]).width
            let barsW = Self.barsBlockWidth(total: resolved.total)
            cachedWidth = ceil(Self.padX * 2 + barsW + textW)
            isHidden = false
        } else {
            style = nil
            cachedWidth = 0
            isHidden = true
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private static func barMetrics(total: Int) -> (width: CGFloat, gap: CGFloat) {
        total >= 6 ? (1.4, 0.95) : (1.6, 1.1)
    }

    private static func barsBlockWidth(total: Int) -> CGFloat {
        guard total > 0 else { return 0 }
        let m = barMetrics(total: total)
        return CGFloat(total) * m.width + CGFloat(max(0, total - 1)) * m.gap + 3.5
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let style else { return }
        let rect = bounds.insetBy(dx: 0.4, dy: 0.4)
        let path = NSBezierPath(roundedRect: rect, xRadius: 4.5, yRadius: 4.5)
        style.background.setFill()
        path.fill()
        style.border.setStroke()
        path.lineWidth = 0.75
        path.stroke()

        if style.total > 0 {
            let m = Self.barMetrics(total: style.total)
            let minH: CGFloat = 3.2
            let maxH: CGFloat = 9.6
            let baseY: CGFloat = 3.2
            for i in 0..<style.total {
                let frac = style.total == 1 ? 1.0 : CGFloat(i) / CGFloat(style.total - 1)
                let bh = minH + frac * (maxH - minH)
                let bx = Self.padX + CGFloat(i) * (m.width + m.gap)
                let fill = i < style.filled ? style.foreground : style.mutedBar
                fill.setFill()
                NSBezierPath(
                    roundedRect: NSRect(x: bx, y: baseY, width: m.width, height: bh),
                    xRadius: 0.65,
                    yRadius: 0.65
                ).fill()
            }
        }

        let text = NSAttributedString(
            string: style.label,
            attributes: [.font: Self.font, .foregroundColor: style.foreground]
        )
        let textSize = text.size()
        let textX = Self.padX + Self.barsBlockWidth(total: style.total)
        let textY = (bounds.height - textSize.height) / 2 + 0.2
        text.draw(at: NSPoint(x: textX, y: textY))
    }

    private static func makeStyle(
        label: String,
        filled: Int,
        total: Int,
        light: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat)
    ) -> Style {
        Style(
            label: label,
            filled: filled,
            total: total,
            foreground: makeSpeedDynamicColor(light: light, dark: dark),
            mutedBar: makeSpeedDynamicColor(light: light, dark: dark, lightAlpha: 0.20, darkAlpha: 0.26),
            background: makeSpeedDynamicColor(light: light, dark: dark, lightAlpha: 0.10, darkAlpha: 0.17),
            border: makeSpeedDynamicColor(light: light, dark: dark, lightAlpha: 0.24, darkAlpha: 0.34)
        )
    }

    private static func resolveStyle(effort raw: String, filled: Int, total: Int) -> Style {
        switch raw.lowercased() {
        case "ultra":
            return makeStyle(label: "Ultra", filled: filled, total: total, light: (0.80, 0.12, 0.20), dark: (1.00, 0.45, 0.48))
        case "max":
            return makeStyle(label: "Max", filled: filled, total: total, light: (0.74, 0.14, 0.56), dark: (0.96, 0.50, 0.84))
        case "xhigh":
            return makeStyle(label: "XHigh", filled: filled, total: total, light: (0.46, 0.22, 0.84), dark: (0.76, 0.60, 1.00))
        case "ultracode":
            return makeStyle(label: "UltraCode", filled: filled, total: total, light: (0.46, 0.22, 0.84), dark: (0.76, 0.60, 1.00))
        case "high":
            return makeStyle(label: "High", filled: filled, total: total, light: (0.82, 0.36, 0.04), dark: (1.00, 0.62, 0.26))
        case "medium":
            return makeStyle(label: "Med", filled: filled, total: total, light: (0.10, 0.45, 0.84), dark: (0.46, 0.76, 1.00))
        case "low":
            return makeStyle(label: "Low", filled: filled, total: total, light: (0.08, 0.54, 0.48), dark: (0.44, 0.84, 0.76))
        case "minimal":
            return makeStyle(label: "Min", filled: filled, total: total, light: (0.08, 0.54, 0.48), dark: (0.44, 0.84, 0.76))
        case "none", "off":
            return makeStyle(label: "Off", filled: 0, total: total, light: (0.42, 0.42, 0.44), dark: (0.70, 0.70, 0.72))
        case "thinking":
            return makeStyle(label: "Think", filled: filled, total: total, light: (0.46, 0.22, 0.84), dark: (0.76, 0.60, 1.00))
        default:
            return makeStyle(label: raw.capitalized, filled: 0, total: 0, light: (0.42, 0.42, 0.44), dark: (0.74, 0.74, 0.76))
        }
    }
}

@MainActor
private final class SpeedTierBadgeView: NSView {
    private static let height: CGFloat = 16
    private static let padX: CGFloat = 5.0
    private static let boltHeight: CGFloat = 9.5
    private static let boltWidth: CGFloat = 9.5 * (8.0 / 12.0)
    private static let font = NSFont.systemFont(ofSize: 10, weight: .semibold)

    private struct Style {
        let label: String
        let bolts: Int
        let foreground: NSColor
        let background: NSColor
        let border: NSColor
    }

    private var currentTier: String?
    private var style: Style?
    private var cachedWidth: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        isHidden = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        style == nil ? .zero : NSSize(width: cachedWidth, height: Self.height)
    }

    func update(tier: String?) {
        guard currentTier != tier else { return }
        currentTier = tier
        if let tier, let resolved = Self.resolveStyle(for: tier) {
            style = resolved
            let textW = (resolved.label as NSString).size(withAttributes: [.font: Self.font]).width
            let iconW = Self.iconBlockWidth(bolts: resolved.bolts)
            cachedWidth = ceil(Self.padX * 2 + iconW + textW)
            isHidden = false
        } else {
            style = nil
            cachedWidth = 0
            isHidden = true
        }
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    private static func iconBlockWidth(bolts: Int) -> CGFloat {
        switch bolts {
        case 1: boltWidth + 2.5
        case 2: boltWidth * 1.65 + 2.5
        default: 0
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let style else { return }
        let rect = bounds.insetBy(dx: 0.4, dy: 0.4)
        let path = NSBezierPath(roundedRect: rect, xRadius: 4.5, yRadius: 4.5)
        style.background.setFill()
        path.fill()
        style.border.setStroke()
        path.lineWidth = 0.75
        path.stroke()

        if style.bolts > 0, let ctx = NSGraphicsContext.current?.cgContext {
            let by = (bounds.height - Self.boltHeight) / 2
            Self.drawBolt(in: ctx, origin: CGPoint(x: Self.padX, y: by), color: style.foreground)
            if style.bolts == 2 {
                Self.drawBolt(in: ctx, origin: CGPoint(x: Self.padX + Self.boltWidth * 0.65, y: by), color: style.foreground)
            }
        }

        let text = NSAttributedString(
            string: style.label,
            attributes: [.font: Self.font, .foregroundColor: style.foreground]
        )
        let textSize = text.size()
        let textX = Self.padX + Self.iconBlockWidth(bolts: style.bolts)
        let textY = (bounds.height - textSize.height) / 2 + 0.2
        text.draw(at: NSPoint(x: textX, y: textY))
    }

    private static func drawBolt(in ctx: CGContext, origin: CGPoint, color: NSColor) {
        let s = boltHeight / 12.0
        ctx.saveGState()
        ctx.translateBy(x: origin.x, y: origin.y)
        ctx.scaleBy(x: s, y: s)
        let p = CGMutablePath()
        p.move(to: CGPoint(x: 4.8, y: 12.0))
        p.addLine(to: CGPoint(x: 0.5, y: 5.4))
        p.addLine(to: CGPoint(x: 3.6, y: 5.4))
        p.addLine(to: CGPoint(x: 2.6, y: 0.0))
        p.addLine(to: CGPoint(x: 7.5, y: 6.8))
        p.addLine(to: CGPoint(x: 4.3, y: 6.8))
        p.closeSubpath()
        ctx.addPath(p)
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
        ctx.restoreGState()
    }

    private static func resolveStyle(for tier: String) -> Style? {
        func make(label: String, bolts: Int, light: (CGFloat, CGFloat, CGFloat), dark: (CGFloat, CGFloat, CGFloat)) -> Style {
            Style(
                label: label,
                bolts: bolts,
                foreground: makeSpeedDynamicColor(light: light, dark: dark),
                background: makeSpeedDynamicColor(light: light, dark: dark, lightAlpha: 0.11, darkAlpha: 0.17),
                border: makeSpeedDynamicColor(light: light, dark: dark, lightAlpha: 0.26, darkAlpha: 0.36)
            )
        }
        switch tier.lowercased() {
        case "ultrafast":
            return make(label: "Ultrafast", bolts: 2, light: (0.00, 0.54, 0.72), dark: (0.26, 0.88, 0.98))
        case "fast":
            return make(label: "Fast", bolts: 1, light: (0.68, 0.49, 0.00), dark: (0.98, 0.85, 0.25))
        case "flex":
            return make(label: "Flex", bolts: 0, light: (0.40, 0.42, 0.46), dark: (0.72, 0.74, 0.78))
        default:
            return nil
        }
    }
}

@MainActor
private final class SpeedAgentRowView: NSView {
    static let horizontalInset: CGFloat = 14
    static let indentStep: CGFloat = 17
    private static let height: CGFloat = 26

    private let treeView = SpeedTreeBranchView()
    private let iconContainer = NSView()
    private let iconView = NSImageView()
    private let phaseDot = SpeedStatusDotView(diameter: 6.5)
    private let nameLabel = makeSpeedMenuLabel()
    private let effortBadge = SpeedEffortBadgeView()
    private let speedBadge = SpeedTierBadgeView()
    private let speedLabel = makeSpeedMenuLabel()

    private var iconLeadingConstraint: NSLayoutConstraint!
    private var iconWidthConstraint: NSLayoutConstraint!
    private var iconHeightConstraint: NSLayoutConstraint!
    private var containerWidthConstraint: NSLayoutConstraint!
    private var containerHeightConstraint: NSLayoutConstraint!
    private var effortLeadingConstraint: NSLayoutConstraint!
    private var speedBadgeLeadingConstraint: NSLayoutConstraint!

    private var lastSource: SpeedSourceKind?
    private var lastDepth: Int = -1
    private var currentDepth: Int = 0

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        autoresizingMask = [.width]

        iconContainer.translatesAutoresizingMaskIntoConstraints = false
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyDown
        iconContainer.addSubview(iconView)
        iconContainer.addSubview(phaseDot)

        speedLabel.alignment = .right
        nameLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentHuggingPriority(.defaultHigh, for: .horizontal)
        speedLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        speedLabel.setContentHuggingPriority(.required, for: .horizontal)

        addSubview(treeView)
        addSubview(iconContainer)
        addSubview(nameLabel)
        addSubview(effortBadge)
        addSubview(speedBadge)
        addSubview(speedLabel)

        iconLeadingConstraint = iconContainer.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset)
        containerWidthConstraint = iconContainer.widthAnchor.constraint(equalToConstant: 18)
        containerHeightConstraint = iconContainer.heightAnchor.constraint(equalToConstant: 18)
        iconWidthConstraint = iconView.widthAnchor.constraint(equalToConstant: 15)
        iconHeightConstraint = iconView.heightAnchor.constraint(equalToConstant: 15)
        effortLeadingConstraint = effortBadge.leadingAnchor.constraint(equalTo: nameLabel.trailingAnchor, constant: 0)
        speedBadgeLeadingConstraint = speedBadge.leadingAnchor.constraint(equalTo: effortBadge.trailingAnchor, constant: 0)

        NSLayoutConstraint.activate([
            treeView.leadingAnchor.constraint(equalTo: leadingAnchor),
            treeView.trailingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            treeView.topAnchor.constraint(equalTo: topAnchor),
            treeView.bottomAnchor.constraint(equalTo: bottomAnchor),

            iconLeadingConstraint,
            iconContainer.centerYAnchor.constraint(equalTo: centerYAnchor),
            containerWidthConstraint,
            containerHeightConstraint,

            iconView.leadingAnchor.constraint(equalTo: iconContainer.leadingAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconContainer.centerYAnchor),
            iconWidthConstraint,
            iconHeightConstraint,

            phaseDot.trailingAnchor.constraint(equalTo: iconContainer.trailingAnchor),
            phaseDot.bottomAnchor.constraint(equalTo: iconContainer.bottomAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: iconContainer.trailingAnchor, constant: 8),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            effortLeadingConstraint,
            effortBadge.centerYAnchor.constraint(equalTo: centerYAnchor),

            speedBadgeLeadingConstraint,
            speedBadge.centerYAnchor.constraint(equalTo: centerYAnchor),

            speedLabel.leadingAnchor.constraint(greaterThanOrEqualTo: speedBadge.trailingAnchor, constant: 14),
            speedLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            speedLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var preferredWidth: CGFloat {
        let indent = CGFloat(currentDepth) * Self.indentStep
        let iconW: CGFloat = currentDepth > 0 ? 16 : 18
        let nameW = nameLabel.attributedStringValue.size().width
        let effortW = effortBadge.isHidden ? 0 : (7 + effortBadge.intrinsicContentSize.width)
        let speedBadgeGap: CGFloat = effortBadge.isHidden ? 7 : 5
        let speedBadgeW = speedBadge.isHidden ? 0 : (speedBadgeGap + speedBadge.intrinsicContentSize.width)
        let speedW = speedLabel.attributedStringValue.size().width
        return Self.horizontalInset * 2 + indent + iconW + 8 + nameW + effortW + speedBadgeW + 16 + speedW + 4
    }

    func update(agent: SpeedAgentSummary, strings: SpeedStrings) {
        currentDepth = agent.depth
        let isChild = agent.depth > 0
        let targetIconSize: CGFloat = isChild ? 13 : 15

        if lastDepth != agent.depth {
            lastDepth = agent.depth
            iconLeadingConstraint.constant = Self.horizontalInset + CGFloat(agent.depth) * Self.indentStep
            containerWidthConstraint.constant = targetIconSize + 3
            containerHeightConstraint.constant = targetIconSize + 3
            iconWidthConstraint.constant = targetIconSize
            iconHeightConstraint.constant = targetIconSize
            lastSource = nil
        }

        treeView.configure(
            depth: agent.depth,
            isLastChild: agent.isLastChild,
            ancestorHasNextSibling: agent.ancestorHasNextSibling
        )

        if lastSource != agent.source {
            lastSource = agent.source
            let img = SpeedAgentIcons.image(for: agent.source, size: targetIconSize)
            iconView.image = img
            iconView.contentTintColor = img.isTemplate ? .labelColor : nil
        }

        switch agent.phase {
        case .generating:
            phaseDot.color = .systemGreen
        case .tools:
            phaseDot.color = .systemOrange
        case .idle:
            phaseDot.color = nil
        }

        let sourceWeight: NSFont.Weight = agent.phase == .generating ? .medium : .regular
        let titleText: String
        if isChild {
            titleText = agent.subagentName ?? strings.subagentFallback
        } else if agent.isSubagent {
            let sub = agent.subagentName ?? strings.subagentFallback
            titleText = "↳ \(agent.sourceLabel) · \(sub)"
        } else {
            titleText = agent.sourceLabel
        }

        let nameText = NSMutableAttributedString(
            string: titleText,
            attributes: [
                .font: NSFont.systemFont(ofSize: isChild ? 12 : 12.5, weight: sourceWeight),
                .foregroundColor: NSColor.labelColor,
            ]
        )
        if let model = agent.model {
            nameText.append(NSAttributedString(
                string: " · \(Self.shortModel(model))",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .regular),
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
            ))
        }
        if nameLabel.attributedStringValue != nameText {
            nameLabel.attributedStringValue = nameText
            needsDisplay = true
        }

        effortBadge.update(effort: agent.effort, filled: agent.effortFilled, total: agent.effortTotal)
        speedBadge.update(tier: agent.speedTier)
        let nextEffortGap: CGFloat = effortBadge.isHidden ? 0 : 7
        if effortLeadingConstraint.constant != nextEffortGap {
            effortLeadingConstraint.constant = nextEffortGap
        }
        let nextSpeedGap: CGFloat = speedBadge.isHidden ? 0 : (effortBadge.isHidden ? 7 : 5)
        if speedBadgeLeadingConstraint.constant != nextSpeedGap {
            speedBadgeLeadingConstraint.constant = nextSpeedGap
        }

        let speedText = Self.formatSpeed(for: agent, strings: strings)
        if speedLabel.attributedStringValue != speedText {
            speedLabel.attributedStringValue = speedText
            needsDisplay = true
        }
    }

    private static func formatSpeed(for agent: SpeedAgentSummary, strings: SpeedStrings) -> NSAttributedString {
        if agent.phase == .generating && agent.liveOutputRate > 0 {
            return NSAttributedString(
                string: "\(SpeedFormat.speed(agent.liveOutputRate)) t/s",
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold),
                    .foregroundColor: NSColor.labelColor,
                ]
            )
        }
        if agent.phase == .generating {
            return NSAttributedString(
                string: strings.generatingEllipsis,
                attributes: [
                    .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                ]
            )
        }
        if let lastRate = agent.lastTurnRate {
            return NSAttributedString(
                string: strings.avgRate(SpeedFormat.speed(lastRate)),
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .regular),
                    .foregroundColor: NSColor.labelColor,
                ]
            )
        }
        let color: NSColor = agent.phase == .tools ? .systemOrange : .secondaryLabelColor
        return NSAttributedString(
            string: strings.phaseTitle(agent.phase),
            attributes: [
                .font: NSFont.systemFont(ofSize: 12, weight: .regular),
                .foregroundColor: color,
            ]
        )
    }

    private static func shortModel(_ raw: String) -> String {
        if raw.count <= 24 { return raw }
        return String(raw.prefix(23)) + "…"
    }
}

@MainActor
private final class SpeedRemoteRowView: NSView {
    private static let horizontalInset: CGFloat = 14
    private static let height: CGFloat = 23

    private let dot = SpeedStatusDotView(diameter: 7)
    private let nameLabel = makeSpeedMenuLabel()
    private let statusLabel = makeSpeedMenuLabel()

    init(width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: Self.height))
        autoresizingMask = [.width]

        nameLabel.font = NSFont.systemFont(ofSize: 12.5, weight: .regular)
        nameLabel.textColor = .labelColor
        statusLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .right
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        nameLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        addSubview(dot)
        addSubview(nameLabel)
        addSubview(statusLabel)

        NSLayoutConstraint.activate([
            dot.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalInset + 4),
            dot.centerYAnchor.constraint(equalTo: centerYAnchor),

            nameLabel.leadingAnchor.constraint(equalTo: dot.trailingAnchor, constant: 9),
            nameLabel.centerYAnchor.constraint(equalTo: centerYAnchor),

            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: nameLabel.trailingAnchor, constant: 12),
            statusLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalInset),
            statusLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var preferredWidth: CGFloat {
        let nameW = nameLabel.attributedStringValue.size().width
        let statusW = statusLabel.attributedStringValue.size().width
        return Self.horizontalInset * 2 + 11 + 9 + nameW + 14 + statusW + 4
    }

    func update(name: String, status: SpeedRemoteHostStatus, strings: SpeedStrings) {
        let nextName = strings.remoteLabel(name)
        if nameLabel.stringValue != nextName {
            nameLabel.stringValue = nextName
        }
        let nextStatus = strings.remoteStatusTitle(status)
        if statusLabel.stringValue != nextStatus {
            statusLabel.stringValue = nextStatus
        }
        switch status {
        case .connected:
            dot.color = .systemGreen
        case .connecting:
            dot.color = .systemOrange
        case .disconnected:
            dot.color = .systemRed
        }
    }
}
