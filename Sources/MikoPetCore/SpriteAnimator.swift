import Foundation

public struct SpriteAnimator: Equatable, Sendable {
    public static let defaultBlinkSeed: UInt64 = 0
    public let manifest: AnimationManifest
    public private(set) var state: PetStateName
    public private(set) var frameIndex: Int
    public private(set) var isFinished: Bool

    // The seated entry occupies the tail of the running sheet. Walk it backwards to stand.
    private enum WorkTransition: Equatable, Sendable { case sittingDown, standingUp }
    private var workTransition: WorkTransition?
    public var isInWorkTransition: Bool { workTransition != nil }
    // On return to idle, unwind the one-time entry of the held pose.
    private var releasingPose: PetStateName?
    private var finishingSip = false
    // During the receiving clip's first beat the hands stay on the key actually shown.
    private struct WorkPose: Equatable, Sendable {
        let state: PetStateName
        let frame: Int
    }
    private var heldWorkPose: WorkPose?
    public private(set) var isShowingNotice = false
    public private(set) var hasCompletedFirstSip = false
    public var isInPreFirstSipDrinking: Bool {
        state == .drinking && manifest.hasDeclaredState(.drinking) && releasingPose == nil && !isShowingNotice && !hasCompletedFirstSip
    }
    private var sliceEnd: Int?
    private var playedPrimaryBlink = false
    public enum FailurePlaybackID: Equatable, Sendable {
        case live(UInt64)
        case preview(UUID)
    }
    private var failureAlertID: FailurePlaybackID?
    private struct PlaybackPosition: Equatable, Sendable {
        let frame: Int
        let heldWorkPose: WorkPose?
        let finished: Bool
        let workTransition: WorkTransition?
    }
    private var coveredStatuses: [PetStateName: PlaybackPosition] = [:]
    private var typingPose: Int?
    private var showingRecoil = false
    private var breathsUntilBlink = 1
    private var blinkGenerator: SeededGenerator

    public var displayedState: PetStateName {
        if let releasingPose { return releasingPose }
        if isShowingNotice { return .notice }
        return heldWorkPose?.state ?? (workTransition == nil ? state : .running)
    }

    public var isDisplayingEdgePeek: Bool { displayedState.isEdgePeek }

    public var displayedFrameIndex: Int {
        if let heldWorkPose { return heldWorkPose.frame }
        if workTransition == nil, let typingPose {
            return manifest.resolvedTypingFrameIndex(forLegacyFrame: typingPose, recoil: showingRecoil)
        }
        return frameIndex
    }

    public init(manifest: AnimationManifest, initialState: PetStateName = .idle, blinkSeed: UInt64 = defaultBlinkSeed) {
        self.manifest = manifest
        self.state = initialState
        self.frameIndex = 0
        self.isFinished = false
        self.blinkGenerator = SeededGenerator(state: blinkSeed)
        enterTarget(allowLandingStumble: true)
    }

    public var currentAnimation: AnimationState {
        if let anim = manifest.state(for: isShowingNotice ? .notice : releasingPose ?? (workTransition == nil ? state : .running)) {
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
        let timingIndex = heldWorkPose == nil ? displayedFrameIndex : frameIndex
        return anim.frameDurationsMs.indices.contains(timingIndex) ? anim.frameDurationsMs[timingIndex] : nil
    }

    public var isOnLastFrame: Bool {
        frameIndex >= max(0, (sliceEnd ?? currentAnimation.frames) - 1)
    }

    /// Preserve a work cue when typing or pointer interaction covers its base state.
    @discardableResult
    public mutating func setState(
        _ newState: PetStateName, resetIfSame: Bool = false,
        baseState: PetStateName? = nil, failureAlertID newAlertID: FailurePlaybackID? = nil,
        allowStandingNotice: Bool = false, allowLandingStumble: Bool = true, useSneakSnackHide: Bool = false
    ) -> Bool {
        let base = baseState ?? newState
        if base != .waiting { coveredStatuses[.waiting] = nil }
        if base != .review { coveredStatuses[.review] = nil }
        let newFailure = newState.isFailureAlert && newAlertID != failureAlertID
        let sameFailure = newState.isFailureAlert && newAlertID != nil && !newFailure
        if newState == state && !newFailure && (!resetIfSame || sameFailure) {
            if isShowingNotice && !allowStandingNotice { finishNotice(); return true }
            return false
        }

        let oldState = state
        let previousTransition = workTransition
        let previousIndex = frameIndex
        let coversReview = base == .review && newState != .cheerJump
        if newState != oldState &&
            ((oldState.isFailureAlert && failureAlertID != nil) ||
             (oldState == base && (base == .waiting || coversReview || base.isFailureAlert))) {
            coveredStatuses[oldState] = PlaybackPosition(frame: isShowingNotice ? 0 : frameIndex, heldWorkPose: heldWorkPose, finished: isFinished, workTransition: workTransition)
        }
        if newState == .cheerJump { coveredStatuses[.review] = nil }
        if newState.isFailureAlert {
            if newFailure {
                coveredStatuses[.failed] = nil
                coveredStatuses[.rainShelter] = nil
            }
            failureAlertID = newAlertID
        }
        let outgoingFrame = displayedFrameIndex
        let previousRelease = releasingPose
        releasingPose = nil
        finishingSip = false
        let wasShowingNotice = isShowingNotice
        isShowingNotice = false
        let canHoldWork = oldState.isSeatedWork && !wasShowingNotice
        heldWorkPose = canHoldWork && manifest.state(for: newState)?.holdsPreviousWorkFrame == true
            ? WorkPose(state: previousTransition == .sittingDown ? .running : oldState, frame: outgoingFrame) : nil
        state = newState
        workTransition = nil
        typingPose = nil
        showingRecoil = false
        enterTarget(allowLandingStumble: allowLandingStumble)
        let saved = coveredStatuses.removeValue(forKey: newState)
        if let saved, !resetIfSame || sameFailure {
            frameIndex = saved.frame
            heldWorkPose = saved.heldWorkPose
            isFinished = saved.finished
            workTransition = saved.workTransition
            return true
        }
        isFinished = false
        if allowStandingNotice, oldState == .idle, previousTransition == nil, previousRelease == nil,
           !wasShowingNotice, saved == nil, manifest.hasDeclaredState(.notice),
           [.running, .workIntense, .waiting, .review, .failed, .waving, .stretching, .peeking, .drinking,
            .listening, .sitting, .runningLeft, .runningRight, .jumping, .rainShelter, .cheerJump, .tailGrooming,
            .sneakSnack, .tiptoeLeft, .tiptoeRight].contains(newState) {
            isShowingNotice = true
            frameIndex = 0
            return true
        }
        if useSneakSnackHide, newState == .idle, oldState == .sneakSnack, !wasShowingNotice,
           let hide = manifest.states[oldState.rawValue]?.slices?["hide"] {
            releasingPose = .sneakSnack
            frameIndex = hide.startFrame
            sliceEnd = hide.endFrame
        } else if newState == .idle, !wasShowingNotice, [.petted, .peeking, .sitting, .drinking, .drowsySit, .pouting,
            .tailGrooming, .edgePeekLeft, .edgePeekRight, .sneakSnack].contains(oldState),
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
        } else if newState == previousRelease, oldState == .idle, previousIndex < currentAnimation.primaryFrameCount {
            // A quick re-entry meets the hand at its current height.
            frameIndex = outgoingFrame
        }
        if let running = manifest.state(for: .running), let start = running.workEntryStartFrame {
            if ((oldState == .idle || wasShowingNotice) && newState.isSeatedWork) ||
                (oldState == .cheerJump && newState == .review && !wasShowingNotice) {
                workTransition = .sittingDown
                frameIndex = previousTransition == .standingUp ? previousIndex : start
            } else if previousTransition == .sittingDown && oldState.isSeatedWork && newState.isSeatedWork {
                workTransition = .sittingDown
                frameIndex = previousIndex
            } else if oldState.isSeatedWork && !wasShowingNotice && newState == .idle {
                workTransition = .standingUp
                frameIndex = previousTransition == .sittingDown ? previousIndex : running.frames - 1
            }
        }
        hasCompletedFirstSip = state == .drinking && !isShowingNotice && frameIndex >= manifest.resolvedFirstSipCompleteFrame()
        return true
    }

    private mutating func enterTarget(allowLandingStumble: Bool) {
        let animation = manifest.state(for: state)
        frameIndex = animation?.dragNeutralFrame ?? 0
        sliceEnd = nil
        hasCompletedFirstSip = state == .drinking && manifest.resolvedFirstSipCompleteFrame() == 0
        if state == .sleeping, let yawn = manifest.states[state.rawValue]?.slices?["yawn"] {
            frameIndex = yawn.startFrame
            sliceEnd = yawn.endFrame
        }
        if state == .landing, let standard = animation?.slices?["standard"] {
            var slice = standard
            if allowLandingStumble, let stumble = animation?.slices?["stumble"], blinkGenerator.unitInterval() < 0.15 {
                slice = stumble
            }
            frameIndex = slice.startFrame
            sliceEnd = slice.endFrame
        }
    }

    public mutating func cancelEdgePeek() {
        guard isDisplayingEdgePeek else { return }
        setState(.idle)
        skipPoseRelease()
    }

    @discardableResult
    public mutating func skipPoseRelease() -> Bool {
        guard releasingPose != nil else { return false }
        releasingPose = nil
        finishingSip = false
        sliceEnd = nil
        frameIndex = 0
        return true
    }

    private mutating func finishNotice() {
        guard isShowingNotice else { return }
        isShowingNotice = false
        enterTarget(allowLandingStumble: false)
        if state.isSeatedWork, let start = manifest.state(for: .running)?.workEntryStartFrame {
            workTransition = .sittingDown
            frameIndex = start
        }
    }

    /// Keep the latest keyboard target during the sit. Its contact gets a full frame before release.
    @discardableResult
    public mutating func setTypingPose(_ pose: Int?) -> Bool {
        let interruptedNotice = isShowingNotice && pose != nil
        if interruptedNotice {
            if state == .running { finishNotice() }
            else { setState(.running, baseState: state) }
        }
        guard pose != typingPose else { return false }
        if pose == nil, workTransition == nil, currentAnimation.typingRecoilFrames != nil {
            frameIndex = displayedFrameIndex
        }
        typingPose = pose
        showingRecoil = false
        return interruptedNotice || workTransition == nil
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
        if isShowingNotice {
            if frameIndex + 1 < anim.frames { frameIndex += 1 }
            else { finishNotice() }
            return .frameChanged(displayedFrameIndex)
        }
        if releasingPose != nil {
            if releasingPose == .sneakSnack, let end = sliceEnd {
                frameIndex += 1
                if frameIndex == end {
                    frameIndex = 0
                    releasingPose = nil
                    sliceEnd = nil
                }
                return .frameChanged(frameIndex)
            }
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
        heldWorkPose = nil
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
        let frameCount = sliceEnd ?? anim.workEntryStartFrame ?? anim.strollTurnStartFrame ?? anim.primaryFrameCount
        if let start = anim.idleBlinkStartFrame, frameIndex + 1 == start {
            breathsUntilBlink -= 1
            if breathsUntilBlink > 0 {
                frameIndex = 0
                return .frameChanged(0)
            }
            let primaryEnd = anim.primaryFrameCount
            var chosen: AnimationSlice?
            if playedPrimaryBlink, let slices = anim.slices {
                let draw = blinkGenerator.unitInterval()
                if draw >= 0.80 { chosen = slices["earTwitch"] }
                else if draw >= 0.58 { chosen = slices["doubleBlink"] }
            }
            playedPrimaryBlink = true
            sliceEnd = chosen?.endFrame ?? primaryEnd
            frameIndex = chosen?.startFrame ?? start
            breathsUntilBlink = switch blinkGenerator.unitInterval() {
            case ..<0.12: 1
            case ..<0.46: 2
            case ..<0.76: 3
            case ..<0.92: 4
            default: 5
            }
            return .frameChanged(frameIndex)
        }

        if frameIndex + 1 < frameCount {
            frameIndex += 1
            if state == .drinking && frameIndex >= manifest.resolvedFirstSipCompleteFrame() { hasCompletedFirstSip = true }
            return .frameChanged(frameIndex)
        }

        if state == .sleeping, sliceEnd != nil {
            sliceEnd = nil
            frameIndex = 0
            return .frameChanged(0)
        }
        if anim.loop && !state.mustPlayOnce {
            sliceEnd = nil
            if state == .drinking { hasCompletedFirstSip = true }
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
