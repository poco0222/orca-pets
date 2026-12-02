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

public enum PetInteraction: Equatable, Sendable {
    case dragging(direction: DragDirection)
    case clicking
    case doubleClicking
    case hovering(exitRequested: Bool)

    public enum DragDirection: Equatable, Sendable {
        case left
        case right
    }
}

/// Pure interaction + agent-state coexistence controller.
/// Keeps temporary mouse reactions active without hiding important agent states (surfaces them via `PetBadge`).
public struct PetStateController: Equatable, Sendable {
    public static let defaultDragThreshold: Double = 4.0
    public static let defaultDirectionDeadzone: Double = 2.0
    public static let defaultHoverCooldown: TimeInterval = 2.5

    public private(set) var baseState: PetStateName
    public private(set) var interaction: PetInteraction?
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
        self.hoverCooldown = hoverCooldown
        self.directionDeadzone = directionDeadzone
    }

    public var isDragging: Bool {
        if case .dragging = interaction {
            return true
        }
        return false
    }

    public var presentation: PetPresentation {
        let animation = resolvedAnimation
        let badge = resolvedBadge(forActiveAnimation: animation)
        return PetPresentation(animation: animation, badge: badge, manualFrameIndex: interaction == nil ? typingFrameIndex : nil)
    }

    private var resolvedAnimation: PetStateName {
        switch interaction {
        case .none:
            return isTyping ? .running : baseState
        case let .dragging(direction):
            return direction == .right ? .runningRight : .runningLeft
        case .clicking:
            return .waving
        case .doubleClicking:
            return .jumping
        case .hovering:
            return .jumping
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
        case .idle, .runningRight, .runningLeft, .jumping, .waving:
            return nil
        }
    }

    public mutating func setBaseState(_ newState: PetStateName) {
        baseState = newState
    }

    public mutating func setTypingFrame(_ frameIndex: Int?) {
        typingFrameIndex = frameIndex
    }

    public mutating func cancelTyping() {
        typingFrameIndex = nil
    }

    public mutating func handleSingleClick() {
        guard !isDragging else { return }
        interaction = .clicking
    }

    public mutating func handleDoubleClick() {
        guard !isDragging else { return }
        interaction = .doubleClicking
    }

    public mutating func beginDrag(deltaX: Double) {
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
        guard interaction == nil else { return false }
        if let last = lastHoverTriggerTime, now - last < hoverCooldown {
            return false
        }
        lastHoverTriggerTime = now
        interaction = .hovering(exitRequested: false)
        return true
    }

    /// Handles mouse leaving the pet. If hover is already resting on its final frame (e.g. jumping's 6s landing hold),
    /// ends hover immediately; otherwise marks `exitRequested` so it ends right as the jump finishes.
    @discardableResult
    public mutating func handleHoverExit(isOnFinalFrame: Bool) -> Bool {
        guard case .hovering = interaction else { return false }
        if isOnFinalFrame {
            interaction = nil
            return true
        }
        interaction = .hovering(exitRequested: true)
        return false
    }

    /// Called when the animator advances to a new frame index.
    /// Ends hover once it reaches the resting final frame after cursor exit, and ends double-click
    /// when a jump enters a long resting hold frame (e.g. jumping's 6000ms idle landing frame).
    @discardableResult
    public mutating func handleFrameAdvanced(reachedFinalFrame: Bool, currentFrameDurationMs: Int? = nil) -> Bool {
        guard reachedFinalFrame else { return false }
        switch interaction {
        case .hovering(exitRequested: true):
            interaction = nil
            return true
        case .doubleClicking:
            if let durationMs = currentFrameDurationMs, durationMs >= 1000 {
                interaction = nil
                return true
            }
            return false
        case .hovering(exitRequested: false), .clicking, .dragging, .none:
            return false
        }
    }

    /// Called when a non-looping animation completes its final frame duration.
    @discardableResult
    public mutating func handleAnimationFinished() -> Bool {
        switch interaction {
        case .clicking, .doubleClicking, .hovering:
            interaction = nil
            return true
        case .dragging, .none:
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
