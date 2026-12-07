import AppKit
@testable import MikoPet
import MikoPetCore
import Testing
import MikoVideoCore
import MikoVideo

@MainActor
private final class HoverTestWindow: NSWindow {
    var cursor = CGPoint.zero
    override var mouseLocationOutsideOfEventStream: NSPoint { cursor }
}

@MainActor
struct M9HeadHoverTests {
    @Test(arguments: [NSEvent.EventType.leftMouseDown, .leftMouseDragged, .mouseMoved])
    func pressedPointerLeavingChinCancelsSoothing(exitVia: NSEvent.EventType) async throws {
        _ = NSApplication.shared
        let rect = CGRect(x: 0, y: 0, width: 100, height: 100)
        let window = HoverTestWindow(contentRect: rect, styleMask: .borderless, backing: .buffered, defer: false)
        let view = PetContentView(frame: rect)
        window.contentView = view
        view.screenMouseLocation = { [weak window] in
            guard let window else { return .zero }
            return window.convertPoint(toScreen: window.cursor)
        }
        let video = VideoPetView(frame: rect)
        view.installVideo(video)
        defer { video.unload() }
        let manifest = try VideoPackManifest.load(in: VideoTestDesktop.packRoot)
        var director = VideoDirectorEngine(manifest: manifest, seed: 0)
        video.setVisible(true)
        let initial = director.request(.idle)
        video.play(try #require(initial), root: VideoTestDesktop.packRoot)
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
        try await waitForVideo { video.zone(at: CGPoint(x: 48, y: 60)) == .head }
        let y = try #require((1..<99).first {
            video.zone(at: CGPoint(x: 48, y: $0)) == .head && video.zone(at: CGPoint(x: 48, y: $0 - 1)) == .body
        })
        let inside = CGPoint(x: 48, y: y), outside = CGPoint(x: 48, y: y - 1)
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
