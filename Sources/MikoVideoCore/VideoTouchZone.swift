public enum VideoTouchZone: String, Sendable { case head, body, tail, transparent }

public struct VideoHitZones: Codable, Equatable, Sendable {
    public struct Ellipse: Codable, Equatable, Sendable {
        public let x, y, radiusX, radiusY: Double
        func contains(_ px: Double, _ py: Double) -> Bool {
            let dx = (px - x) / radiusX, dy = (py - y) / radiusY
            return dx * dx + dy * dy <= 1
        }
        var valid: Bool {
            (0...1).contains(x) && (0...1).contains(y) && radiusX > 0 && radiusX <= 1 && radiusY > 0 && radiusY <= 1
        }
    }
    public var head = Ellipse(x: 0.49, y: 0.33, radiusX: 0.28, radiusY: 0.24)
    public var body = Ellipse(x: 0.47, y: 0.68, radiusX: 0.22, radiusY: 0.26)
    public var tail = Ellipse(x: 0.72, y: 0.68, radiusX: 0.20, radiusY: 0.21)
    public init() {}
    public func zone(x: Double, y: Double, alpha: UInt8) -> VideoTouchZone {
        guard alpha >= 128, (0...1).contains(x), (0...1).contains(y) else { return .transparent }
        if head.contains(x, y) { return .head }
        if body.contains(x, y) { return .body }
        if tail.contains(x, y) { return .tail }
        return .transparent
    }
}
