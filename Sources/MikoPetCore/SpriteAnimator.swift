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
