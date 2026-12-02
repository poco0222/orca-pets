import Foundation

public struct SpriteAnimator: Equatable, Sendable {
    public let manifest: AnimationManifest
    public private(set) var state: PetStateName
    public private(set) var frameIndex: Int
    public private(set) var isFinished: Bool

    public init(manifest: AnimationManifest, initialState: PetStateName = .idle) {
        self.manifest = manifest
        self.state = initialState
        self.frameIndex = 0
        self.isFinished = false
    }

    public var currentAnimation: AnimationState {
        if let anim = manifest.state(for: state) {
            return anim
        }
        return AnimationState(row: 0, frames: 1, frameDurationsMs: [1000], loop: true)
    }

    /// Remaining duration in milliseconds for the current frame, or `nil` when a non-looping state has finished.
    public var currentFrameDurationMs: Int? {
        guard !isFinished else { return nil }
        let anim = currentAnimation
        guard anim.frameDurationsMs.indices.contains(frameIndex) else { return nil }
        return anim.frameDurationsMs[frameIndex]
    }

    public var isOnLastFrame: Bool {
        frameIndex >= max(0, currentAnimation.frames - 1)
    }

    /// Switches to `newState`. When `resetIfSame` is `false` and `newState == state`, preserves current frame.
    @discardableResult
    public mutating func setState(_ newState: PetStateName, resetIfSame: Bool = false) -> Bool {
        if newState == state && !resetIfSame {
            return false
        }
        state = newState
        frameIndex = 0
        isFinished = false
        return true
    }

    public enum StepResult: Equatable, Sendable {
        case frameChanged(Int)
        case finished
        case unchanged
    }

    /// Advances by one scheduled frame tick.
    @discardableResult
    public mutating func advanceFrame() -> StepResult {
        guard !isFinished else { return .unchanged }
        let anim = currentAnimation
        let frameCount = max(1, anim.frames)

        if frameIndex + 1 < frameCount {
            frameIndex += 1
            return .frameChanged(frameIndex)
        }

        if anim.loop {
            frameIndex = 0
            return .frameChanged(0)
        } else {
            isFinished = true
            return .finished
        }
    }
}

public struct FrameClock: Sendable {
    public private(set) var nextDeadline: TimeInterval?

    public init() {}

    public mutating func reset() { nextDeadline = nil }

    public mutating func schedule(now: TimeInterval, frameDurationMs: Int) -> (interval: TimeInterval, tolerance: TimeInterval) {
        let duration = Double(frameDurationMs) / 1000
        let previous = nextDeadline ?? now
        let start = now - previous > max(0.15, duration * 2) ? now : previous
        let deadline = start + duration
        nextDeadline = deadline
        return (max(0.004, deadline - now), min(0.005, duration * 0.1))
    }
}

/// Ordered least- to most-recent. With four entries a linear lookup avoids a second index.
public struct StateFrameCache<Frames> {
    public let capacity: Int
    private var entries: [(state: PetStateName, frames: Frames)] = []
    public var count: Int { entries.count }

    public init(capacity: Int = 4) { self.capacity = max(1, capacity) }

    public func contains(_ state: PetStateName) -> Bool { entries.contains { $0.state == state } }

    public mutating func frames(for state: PetStateName) -> Frames? {
        if let last = entries.last, last.state == state { return last.frames }
        guard let index = entries.firstIndex(where: { $0.state == state }) else { return nil }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.frames
    }

    public mutating func insert(_ frames: Frames, for state: PetStateName) {
        entries.removeAll { $0.state == state }
        if entries.count == capacity { entries.removeFirst() }
        entries.append((state, frames))
    }
}
