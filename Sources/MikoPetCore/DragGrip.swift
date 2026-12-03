import Foundation
import CoreGraphics

extension AnimationState {
    /// Counter-translate the painted surface held by the pointer. Art uses a top-left
    /// origin, while the sprite layer has a bottom-left origin.
    public func gripCompensation(at fraction: CGPoint, frame: Int, size: CGSize) -> CGPoint {
        guard let grids = dragGripOffsets, grids.indices.contains(frame) else { return .zero }
        return Self.gripCompensation(in: grids[frame], at: fraction, size: size)
    }

    public static func gripCompensation(in data: Data, at fraction: CGPoint, size: CGSize) -> CGPoint {
        let gx = min(1, max(0, fraction.x)) * 24
        let gy = min(1, max(0, fraction.y)) * 24
        let x = min(23, Int(gx)), y = min(23, Int(gy))
        let u = gx - CGFloat(x), v = gy - CGFloat(y)
        func component(_ axis: Int) -> CGFloat {
            func sample(_ column: Int, _ row: Int) -> CGFloat {
                let i = 4 * (row * 25 + column) + 2 * axis
                let bits = UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
                return CGFloat(Int16(bitPattern: bits))
            }
            let top = (1 - u) * sample(x, y) + u * sample(x + 1, y)
            let bottom = (1 - u) * sample(x, y + 1) + u * sample(x + 1, y + 1)
            return (1 - v) * top + v * bottom
        }
        return CGPoint(x: -component(0) * size.width / 384, y: component(1) * size.height / 384)
    }
}
