import Foundation

public enum PetBadge: String, Equatable, Sendable {
    case waiting
    case failed
    case review
    case running
}

public struct PetPresentation: Equatable, Sendable {
    public let animation: PetStateName
    public let badge: PetBadge?
    public let manualFrameIndex: Int?

    public init(animation: PetStateName, badge: PetBadge?, manualFrameIndex: Int? = nil) {
        self.animation = animation
        self.badge = badge
        self.manualFrameIndex = manualFrameIndex
    }
}

public enum PetIdleActivity: Equatable, Sendable {
    public enum StrollDirection: Equatable, Sendable {
        case left
        case right
    }

    case sleeping
    case stretching
    case peeking
    case drinking
    case listening
    case sitting
    case strolling(direction: StrollDirection)

    public var animation: PetStateName {
        switch self {
        case .sleeping:
            return .sleeping
        case .stretching:
            return .stretching
        case .peeking:
            return .peeking
        case .drinking:
            return .drinking
        case .listening:
            return .listening
        case .sitting:
            return .sitting
        case let .strolling(direction):
            return direction == .right ? .runningRight : .runningLeft
        }
    }

    public var isOneShot: Bool {
        self == .stretching
    }
}

public enum PetInteraction: Equatable, Sendable {
    case dragging(direction: DragDirection)
    case clicking
    case doubleClicking
    case wakingStartled
    case hovering

    public enum DragDirection: Equatable, Sendable {
        case left
        case right
    }
}

/// Pure interaction + agent-state + autonomous idle companion controller.
/// Keeps temporary mouse reactions and idle micro-actions active without hiding important agent states (surfaced via `PetBadge`).
public struct PetStateController: Equatable, Sendable {
    public static let defaultDragThreshold: Double = 4.0
    public static let defaultDirectionDeadzone: Double = 2.0
    public static let defaultHoverCooldown: TimeInterval = 0

    public private(set) var baseState: PetStateName
    public private(set) var interaction: PetInteraction?
    public private(set) var idleActivity: PetIdleActivity?
    public private(set) var typingFrameIndex: Int?
    public var isTyping: Bool { typingFrameIndex != nil }
    public let hoverCooldown: TimeInterval
    public let directionDeadzone: Double

    private var lastHoverTriggerTime: TimeInterval?
    private var lastDragDirection: PetInteraction.DragDirection = .right

    public init(
        baseState: PetStateName = .idle,
        hoverCooldown: TimeInterval = defaultHoverCooldown,
        directionDeadzone: Double = defaultDirectionDeadzone
    ) {
        self.baseState = baseState
        self.interaction = nil
        self.idleActivity = nil
        self.hoverCooldown = hoverCooldown
        self.directionDeadzone = directionDeadzone
    }

    public var isDragging: Bool {
        if case .dragging = interaction {
            return true
        }
        return false
    }

    public var isSleeping: Bool {
        baseState == .idle && interaction == nil && !isTyping && idleActivity == .sleeping
    }

    public var presentation: PetPresentation {
        let animation = resolvedAnimation
        let badge = resolvedBadge(forActiveAnimation: animation)
        return PetPresentation(
            animation: animation,
            badge: badge,
            manualFrameIndex: interaction == nil ? typingFrameIndex : nil
        )
    }

    private var resolvedAnimation: PetStateName {
        switch interaction {
        case .none:
            if isTyping {
                return .running
            }
            if baseState == .idle, let idleActivity {
                return idleActivity.animation
            }
            return baseState
        case .dragging:
            return .dragged
        case .clicking:
            return .waving
        case .doubleClicking:
            return .jumping
        case .wakingStartled:
            return .startled
        case .hovering:
            return .petted
        }
    }

    private func resolvedBadge(forActiveAnimation animation: PetStateName) -> PetBadge? {
        guard animation != baseState else {
            return nil
        }
        switch baseState {
        case .waiting:
            return .waiting
        case .failed:
            return .failed
        case .review:
            return .review
        case .running:
            return .running
        case .idle, .runningRight, .runningLeft, .jumping, .waving,
             .dragged, .petted, .sleeping, .startled, .stretching,
             .drinking, .listening, .peeking, .sitting:
            return nil
        }
    }

    public mutating func setBaseState(_ newState: PetStateName) {
        baseState = newState
        if newState != .idle {
            idleActivity = nil
        }
    }

    public mutating func setIdleActivity(_ newActivity: PetIdleActivity?) {
        guard let newActivity else {
            idleActivity = nil
            return
        }
        guard baseState == .idle, interaction == nil, !isTyping else {
            return
        }
        idleActivity = newActivity
    }

    public mutating func cancelIdleActivity() {
        idleActivity = nil
    }

    public mutating func setTypingFrame(_ frameIndex: Int?) {
        typingFrameIndex = frameIndex
        if frameIndex != nil {
            idleActivity = nil
        }
    }

    public mutating func cancelTyping() {
        typingFrameIndex = nil
    }

    public mutating func handleSingleClick() {
        guard !isDragging else { return }
        let wasSleeping = (baseState == .idle && interaction == nil && !isTyping && idleActivity == .sleeping)
        idleActivity = nil
        interaction = wasSleeping ? .wakingStartled : .clicking
    }

    public mutating func handleDoubleClick() {
        guard !isDragging else { return }
        idleActivity = nil
        interaction = .doubleClicking
    }

    public mutating func beginDrag(deltaX: Double) {
        idleActivity = nil
        let direction = resolvedDragDirection(deltaX: deltaX)
        lastDragDirection = direction
        interaction = .dragging(direction: direction)
    }

    public mutating func updateDrag(deltaX: Double) {
        guard isDragging else {
            beginDrag(deltaX: deltaX)
            return
        }
        if deltaX >= directionDeadzone {
            lastDragDirection = .right
        } else if deltaX <= -directionDeadzone {
            lastDragDirection = .left
        }
        interaction = .dragging(direction: lastDragDirection)
    }

    public mutating func endDrag() {
        guard isDragging else { return }
        interaction = nil
    }

    @discardableResult
    public mutating func handleHoverEnter(now: TimeInterval) -> Bool {
        // Moving onto a sleeping pet must leave the following mouse-up free to wake her.
        guard interaction == nil, !isSleeping else { return false }
        if let last = lastHoverTriggerTime, now - last < hoverCooldown {
            return false
        }
        lastHoverTriggerTime = now
        idleActivity = nil
        interaction = .hovering
        return true
    }

    /// Ends looping headpat (`petted`) cleanly as soon as the cursor leaves Miko.
    @discardableResult
    public mutating func handleHoverExit(isOnFinalFrame: Bool = false) -> Bool {
        guard case .hovering = interaction else { return false }
        _ = isOnFinalFrame
        interaction = nil
        return true
    }

    /// Called when the animator advances to a new frame index.
    /// Ends double-click cleanly when `jumping` reaches its long 6000ms idle landing hold frame.
    @discardableResult
    public mutating func handleFrameAdvanced(reachedFinalFrame: Bool, currentFrameDurationMs: Int? = nil) -> Bool {
        handleFrameAdvanced(reachedLandingHold: reachedFinalFrame && (currentFrameDurationMs ?? 0) >= 1000)
    }

    @discardableResult
    public mutating func handleFrameAdvanced(reachedLandingHold: Bool) -> Bool {
        guard reachedLandingHold, case .doubleClicking = interaction else { return false }
        interaction = nil
        return true
    }

    /// Called when a non-looping animation completes its final frame duration.
    @discardableResult
    public mutating func handleAnimationFinished() -> Bool {
        switch interaction {
        case .clicking, .doubleClicking, .wakingStartled:
            interaction = nil
            return true
        case .hovering, .dragging:
            return false
        case .none:
            if let idleActivity, idleActivity.isOneShot {
                self.idleActivity = nil
                return true
            }
            return false
        }
    }

    public mutating func cancelTransientInteraction() {
        interaction = nil
    }

    private func resolvedDragDirection(deltaX: Double) -> PetInteraction.DragDirection {
        if deltaX >= directionDeadzone {
            return .right
        } else if deltaX <= -directionDeadzone {
            return .left
        }
        return lastDragDirection
    }
}
