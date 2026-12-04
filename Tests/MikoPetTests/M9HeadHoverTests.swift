import AppKit
@testable import MikoPet
import MikoPetCore
import Testing

@MainActor
private final class HoverTestWindow: NSWindow {
    var cursor = CGPoint.zero
    override var mouseLocationOutsideOfEventStream: NSPoint { cursor }
}

@MainActor
struct M9HeadHoverTests {
    @Test(arguments: [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .mouseMoved])
    func pressedPointerLeavingChinCancelsSoothing(exitVia: NSEvent.EventType) throws {
        _ = NSApplication.shared
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let window = HoverTestWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = PetContentView(frame: rect)
        window.contentView = view
        view.screenMouseLocation = { [weak window] in
            guard let window else { return .zero }
            return window.convertPoint(toScreen: window.cursor)
        }
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        view.update(frameImage: context.makeImage(), state: .pouting, badge: nil)
        var now = 0.0
        var pout = GrumpinessEngine()
        for _ in 0..<2 { pout.noteInterruption(preFirstSip: true, dragging: false, eligible: true, now: now) }
        let active = pout.activatePendingPoutingIfEligible(baseState: .idle, interaction: nil, isTyping: false,
                                                          canPresent: true, now: now)
        #expect(active)
        var enters = 0, exits = 0
        view.onHoverEnter = { enters += 1; pout.noteHeadHoverEntered(now: now) }
        view.onHoverExit = { exits += 1; pout.noteHeadHoverExited() }
        view.onDragBegan = { _, _, _ in Issue.record("Two points must remain below the drag threshold") }
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(with: type, location: window.cursor, modifierFlags: [], timestamp: now,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        // The fallback chin is at y = 48 in this unflipped 100-point view.
        let inside = CGPoint(x: 48, y: 49), outside = CGPoint(x: 48, y: 47)
        window.cursor = inside
        view.refreshHeadHover()
        #expect(enters == 1 && pout.nextDeadline == 2)
        now = 1.9
        if exitVia == .leftMouseDown { window.cursor = outside }
        view.mouseDown(with: try event(.leftMouseDown))
        window.cursor = outside
        if exitVia == .leftMouseDragged { view.mouseDragged(with: try event(.leftMouseDragged)) }
        if exitVia == .mouseMoved { view.refreshHeadHover() }
        #expect(exits == 1 && pout.nextDeadline == 15)
        window.cursor = inside
        view.refreshHeadHover()
        #expect(enters == 1 && pout.advance(now: 2) == nil && pout.isPouting)
    }
}
