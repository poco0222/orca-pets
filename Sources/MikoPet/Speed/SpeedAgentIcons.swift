import AppKit
import CoreGraphics
import MikoSpeedCore

/// Original minimalist geometric badges (MIT-licensed, zero third-party brand artwork).
/// Keeps compact 15pt/13pt row proportions and clear color/shape differentiation in Light & Dark Mode.
@MainActor
enum SpeedAgentIcons {
    private struct CacheKey: Hashable {
        let source: SpeedSourceKind
        let sizeTenths: Int
    }

    private static var cache: [CacheKey: NSImage] = [:]

    static func image(for source: SpeedSourceKind, size: CGFloat = 15) -> NSImage {
        let key = CacheKey(source: source, sizeTenths: Int((size * 10).rounded()))
        if let cached = cache[key] {
            return cached
        }
        let img: NSImage
        switch source {
        case .antigravity:
            img = renderAntigravityBadge(size: size)
        case .codex:
            img = renderCodexBadge(size: size)
        case .claudeCode:
            img = renderClaudeBadge(size: size)
        }
        cache[key] = img
        return img
    }

    // MARK: - Original geometric badge renderers (24x24 virtual canvas)

    /// Blue-to-cyan rounded square with a crisp geometric "A" monogram.
    private static func renderAntigravityBadge(size: CGFloat) -> NSImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let scale = min(rect.width, rect.height) / 24.0
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)

            let badge = CGPath(roundedRect: CGRect(x: 1, y: 1, width: 22, height: 22), cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.saveGState()
            ctx.addPath(badge)
            ctx.clip()
            let colors = [
                CGColor(colorSpace: colorSpace, components: [0.18, 0.44, 0.96, 1])!,
                CGColor(colorSpace: colorSpace, components: [0.04, 0.70, 0.86, 1])!,
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 2, y: 1), end: CGPoint(x: 22, y: 23), options: [])
            }
            ctx.restoreGState()

            ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.98])!)
            ctx.setLineWidth(2.45)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            let letter = CGMutablePath()
            letter.move(to: CGPoint(x: 7.2, y: 17.5))
            letter.addLine(to: CGPoint(x: 12.0, y: 6.4))
            letter.addLine(to: CGPoint(x: 16.8, y: 17.5))
            letter.move(to: CGPoint(x: 8.9, y: 14.1))
            letter.addLine(to: CGPoint(x: 15.1, y: 14.1))
            ctx.addPath(letter)
            ctx.strokePath()

            ctx.restoreGState()
            return true
        }
        image.isTemplate = false
        return image
    }

    /// Adaptive monochrome rounded terminal badge (`>_`) — template image tinted automatically to labelColor.
    private static func renderCodexBadge(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let scale = min(rect.width, rect.height) / 24.0
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)

            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(2.1)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)

            let frame = CGPath(roundedRect: CGRect(x: 2.0, y: 2.5, width: 20.0, height: 19.0), cornerWidth: 5.0, cornerHeight: 5.0, transform: nil)
            ctx.addPath(frame)
            ctx.strokePath()

            let prompt = CGMutablePath()
            prompt.move(to: CGPoint(x: 6.6, y: 8.8))
            prompt.addLine(to: CGPoint(x: 10.6, y: 12.0))
            prompt.addLine(to: CGPoint(x: 6.6, y: 15.2))
            prompt.move(to: CGPoint(x: 12.5, y: 15.2))
            prompt.addLine(to: CGPoint(x: 17.2, y: 15.2))
            ctx.setLineWidth(2.2)
            ctx.addPath(prompt)
            ctx.strokePath()

            ctx.restoreGState()
            return true
        }
        image.isTemplate = true
        return image
    }

    /// Warm terracotta rounded square with a crisp geometric "C" monogram.
    private static func renderClaudeBadge(size: CGFloat) -> NSImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let image = NSImage(size: NSSize(width: size, height: size), flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let scale = min(rect.width, rect.height) / 24.0
            ctx.saveGState()
            ctx.scaleBy(x: scale, y: scale)

            let badge = CGPath(roundedRect: CGRect(x: 1, y: 1, width: 22, height: 22), cornerWidth: 6, cornerHeight: 6, transform: nil)
            ctx.saveGState()
            ctx.addPath(badge)
            ctx.clip()
            let colors = [
                CGColor(colorSpace: colorSpace, components: [0.87, 0.49, 0.35, 1])!,
                CGColor(colorSpace: colorSpace, components: [0.78, 0.38, 0.25, 1])!,
            ] as CFArray
            if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
                ctx.drawLinearGradient(grad, start: CGPoint(x: 2, y: 1), end: CGPoint(x: 22, y: 23), options: [])
            }
            ctx.restoreGState()

            ctx.setStrokeColor(CGColor(colorSpace: colorSpace, components: [1, 1, 1, 0.98])!)
            ctx.setLineWidth(2.65)
            ctx.setLineCap(.round)
            let arc = CGMutablePath()
            arc.addArc(
                center: CGPoint(x: 12.4, y: 12.0),
                radius: 5.3,
                startAngle: -0.78,
                endAngle: 0.78,
                clockwise: true
            )
            ctx.addPath(arc)
            ctx.strokePath()

            ctx.restoreGState()
            return true
        }
        image.isTemplate = false
        return image
    }
}
