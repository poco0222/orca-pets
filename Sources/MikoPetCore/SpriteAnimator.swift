import Foundation

public struct SpriteAnimator: Equatable, Sendable {
    public let manifest: AnimationManifest
    public private(set) var state: PetStateName
    public private(set) var frameIndex: Int
    public private(set) var isFinished: Bool

    // The seated entry occupies the tail of the running sheet. Walk it backwards to stand.
    private enum WorkTransition: Equatable, Sendable { case sittingDown, standingUp }
    private var workTransition: WorkTransition?
    // On return to idle, unwind the one-time entry of the held pose.
    private var releasingPose: PetStateName?
    private var finishingSip = false
    // During the receiving clip's first beat the hands stay on the key actually shown.
    private var heldWorkFrame: Int?
    public enum FailurePlaybackID: Equatable, Sendable {
        case live(UInt64)
        case preview(UUID)
    }
    private var failureAlertID: FailurePlaybackID?
    private struct PlaybackPosition: Equatable, Sendable {
        let frame: Int
        let heldWorkFrame: Int?
        let finished: Bool
    }
    private var coveredStatuses: [PetStateName: PlaybackPosition] = [:]
    private var typingPose: Int?
    private var showingRecoil = false
    private var breathsUntilBlink = 1
    private var blinkIntervalIndex = 0

    public var displayedState: PetStateName {
        if let releasingPose { return releasingPose }
        return workTransition == nil && heldWorkFrame == nil ? state : .running
    }

    public var displayedFrameIndex: Int {
        if let heldWorkFrame { return heldWorkFrame }
        if workTransition == nil, let typingPose {
            return manifest.resolvedTypingFrameIndex(forLegacyFrame: typingPose, recoil: showingRecoil)
        }
        return frameIndex
    }

    public init(manifest: AnimationManifest, initialState: PetStateName = .idle) {
        self.manifest = manifest
        self.state = initialState
        self.frameIndex = manifest.state(for: initialState)?.dragNeutralFrame ?? 0
        self.isFinished = false
    }

    public var currentAnimation: AnimationState {
        if let anim = manifest.state(for: releasingPose ?? (workTransition == nil ? state : .running)) {
            return anim
        }
        return AnimationState(row: 0, frames: 1, frameDurationsMs: [1000], loop: true)
    }

    /// Time to the next visual change. A held keyboard pose has no frame deadline.
    public var currentFrameDurationMs: Int? {
        guard !isFinished else { return nil }
        let anim = currentAnimation
        if releasingPose == .petted { return max(1, anim.frameDurationsMs[frameIndex] / 2) }
        if anim.dragNeutralFrame != nil { return nil }
        if workTransition == nil, let typingPose,
           showingRecoil || displayedFrameIndex == manifest.resolvedTypingFrameIndex(forLegacyFrame: typingPose, recoil: true) {
            return nil
        }
        let timingIndex = heldWorkFrame == nil ? displayedFrameIndex : frameIndex
        return anim.frameDurationsMs.indices.contains(timingIndex) ? anim.frameDurationsMs[timingIndex] : nil
    }

    public var isOnLastFrame: Bool {
        frameIndex >= max(0, currentAnimation.frames - 1)
    }

    /// Preserve a work cue when typing or pointer interaction covers its base state.
    @discardableResult
    public mutating func setState(
        _ newState: PetStateName, resetIfSame: Bool = false,
        baseState: PetStateName? = nil, failureAlertID newAlertID: FailurePlaybackID? = nil
    ) -> Bool {
        let base = baseState ?? newState
        if base != .waiting { coveredStatuses[.waiting] = nil }
        if base != .review { coveredStatuses[.review] = nil }
        let newFailure = newState == .failed && newAlertID != failureAlertID
        let sameFailure = newState == .failed && newAlertID != nil && !newFailure
        if newState == state && !newFailure && (!resetIfSame || sameFailure) { return false }

        let oldState = state
        let previousTransition = workTransition
        let previousIndex = frameIndex
        if newState != oldState &&
            ((oldState == .failed && failureAlertID != nil) ||
             (oldState == base && (base == .waiting || base == .review))) {
            coveredStatuses[oldState] = PlaybackPosition(frame: frameIndex, heldWorkFrame: heldWorkFrame, finished: isFinished)
        }
        if newState == .failed {
            if !sameFailure { coveredStatuses[.failed] = nil }
            failureAlertID = newAlertID
        }
        let outgoingFrame = displayedFrameIndex
        let previousRelease = releasingPose
        releasingPose = nil
        finishingSip = false
        heldWorkFrame = oldState == .running && previousTransition == nil &&
            manifest.state(for: newState)?.holdsPreviousWorkFrame == true ? outgoingFrame : nil
        state = newState
        workTransition = nil
        typingPose = nil
        showingRecoil = false
        frameIndex = manifest.state(for: newState)?.dragNeutralFrame ?? 0
        if let saved = coveredStatuses.removeValue(forKey: newState), !resetIfSame || sameFailure {
            frameIndex = saved.frame
            heldWorkFrame = saved.heldWorkFrame
            isFinished = saved.finished
            return true
        }
        if newState == .idle, [.petted, .peeking, .sitting, .drinking].contains(oldState),
           let animation = manifest.state(for: oldState), let loopStart = animation.loopStartFrame {
            let release = min(outgoingFrame - 1, loopStart - 1)
            if oldState == .drinking, outgoingFrame > loopStart, outgoingFrame + 1 < animation.frames {
                // Finish lowering the cup before reversing the pickup and standing up.
                releasingPose = .drinking
                finishingSip = true
                frameIndex = outgoingFrame + 1
            } else if release > 0 {
                releasingPose = oldState
                frameIndex = release
            }
        } else if newState == previousRelease {
            // A quick re-entry meets the hand at its current height.
            frameIndex = outgoingFrame
        }
        if let running = manifest.state(for: .running), let start = running.workEntryStartFrame {
            if oldState == .idle && newState == .running {
                workTransition = .sittingDown
                frameIndex = previousTransition == .standingUp ? previousIndex : start
            } else if oldState == .running && newState == .idle {
                workTransition = .standingUp
                frameIndex = previousTransition == .sittingDown ? previousIndex : running.frames - 1
            }
        }
        isFinished = false
        return true
    }

    /// Keep the latest keyboard target during the sit. Its contact gets a full frame before release.
    @discardableResult
    public mutating func setTypingPose(_ pose: Int?) -> Bool {
        guard pose != typingPose else { return false }
        if pose == nil, workTransition == nil, currentAnimation.typingRecoilFrames != nil {
            frameIndex = displayedFrameIndex
        }
        typingPose = pose
        showingRecoil = false
        return workTransition == nil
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
        if releasingPose != nil {
            if finishingSip, frameIndex + 1 < anim.frames {
                frameIndex += 1
                return .frameChanged(frameIndex)
            }
            frameIndex = finishingSip ? max(0, (anim.loopStartFrame ?? 1) - 1) : frameIndex - 1
            finishingSip = false
            if frameIndex == 0 { releasingPose = nil }
            return .frameChanged(frameIndex)
        }
        if anim.dragNeutralFrame != nil { return .unchanged }
        heldWorkFrame = nil
        if let direction = workTransition, let start = anim.workEntryStartFrame {
            let next = frameIndex + (direction == .sittingDown ? 1 : -1)
            if (start..<anim.frames).contains(next) {
                frameIndex = next
            } else {
                workTransition = nil
                frameIndex = 0
            }
            return .frameChanged(displayedFrameIndex)
        }
        if typingPose != nil {
            guard currentFrameDurationMs != nil else { return .unchanged }
            showingRecoil = true
            return .frameChanged(displayedFrameIndex)
        }
        let frameCount = max(1, anim.workEntryStartFrame ?? anim.strollTurnStartFrame ?? anim.frames)
        if let start = anim.idleBlinkStartFrame, frameIndex + 1 == start {
            breathsUntilBlink -= 1
            if breathsUntilBlink > 0 {
                frameIndex = 0
                return .frameChanged(0)
            }
            let intervals = [2, 3, 2]
            breathsUntilBlink = intervals[blinkIntervalIndex]
            blinkIntervalIndex = (blinkIntervalIndex + 1) % intervals.count
        }

        if frameIndex + 1 < frameCount {
            frameIndex += 1
            return .frameChanged(frameIndex)
        }

        if anim.loop {
            frameIndex = anim.loopStartFrame ?? 0
            return .frameChanged(frameIndex)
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
