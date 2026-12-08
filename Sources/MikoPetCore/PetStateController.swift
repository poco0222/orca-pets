import Foundation

public enum PetIdleActivity: Equatable, Sendable {
    case sleeping
    case stretching
    case peeking
    case drinking
    case listening
    case sitting
    case tailGrooming, sneakSnack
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
        case .tailGrooming: return .tailGrooming
        case .sneakSnack: return .sneakSnack
        }
    }

    public var isOneShot: Bool {
        self == .stretching
    }
}

public enum PetInteraction: Equatable, Sendable {
    case dragging
    case clicking
    case doubleClicking
    case wakingStartled
    case hovering

}

public enum PetBreakOverlay: Equatable, Sendable {
    case beckon(BreakVisualCue)
    case celebrate
}

/// Pure interaction + agent-state + autonomous idle companion controller.
public struct PetStateController: Equatable, Sendable {
    public static let defaultDragThreshold: Double = 4.0
    public static let defaultHoverCooldown: TimeInterval = 0

    public private(set) var baseState: PetStateName
    public private(set) var interaction: PetInteraction?
    public private(set) var breakOverlay: PetBreakOverlay?
    public private(set) var idleActivity: PetIdleActivity?
    public private(set) var directorStep: DirectorStep?
    public private(set) var isTyping = false
    public private(set) var isPouting = false
    public let hoverCooldown: TimeInterval

    private var lastHoverTriggerTime: TimeInterval?

    public init(
        baseState: PetStateName = .idle,
        hoverCooldown: TimeInterval = defaultHoverCooldown
    ) {
        self.baseState = baseState
        self.interaction = nil
        self.idleActivity = nil
        self.hoverCooldown = hoverCooldown
    }

    public var isDragging: Bool {
        if case .dragging = interaction {
            return true
        }
        return false
    }

    public var isSleeping: Bool {
        baseState == .idle && interaction == nil && breakOverlay == nil && !isTyping && !isPouting && directorStep == nil && idleActivity == .sleeping
    }

    public var currentAnimation: PetStateName {
        switch interaction {
        case .none:
            if let breakOverlay {
                switch breakOverlay {
                case .beckon(.water): return .remindWater
                case .beckon(.stand): return .remindStand
                case .celebrate: return .cheerJump
                }
            }
            if isTyping {
                return .running
            }
            if isPouting { return .pouting }
            if let directorStep { return directorStep.animation }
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

    public mutating func setBaseState(_ newState: PetStateName) {
        directorStep = nil
        baseState = newState
        if newState != .idle {
            isPouting = false
            idleActivity = nil
        }
        if newState == .waiting || newState.isFailureAlert {
            breakOverlay = nil
        }
    }

    public mutating func setBreakOverlay(_ overlay: PetBreakOverlay?) {
        guard let overlay else {
            breakOverlay = nil
            return
        }
        guard interaction == nil, baseState != .waiting, !baseState.isFailureAlert else { return }
        isPouting = false
        idleActivity = nil
        breakOverlay = overlay
    }

    public mutating func clearBreakOverlay() {
        breakOverlay = nil
    }

    public mutating func setPouting(_ active: Bool) {
        isPouting = active && baseState == .idle && interaction == nil && !isTyping
        if isPouting {
            directorStep = nil
            idleActivity = nil
        }
    }

    public mutating func setDirectorStep(_ step: DirectorStep?) {
        guard let step else { clearDirectorStep(); return }
        guard interaction == nil, !isTyping, !isPouting, baseState == (step.allowsReviewBase ? .review : .idle) else { return }
        directorStep = step
        idleActivity = nil
    }

    public mutating func clearDirectorStep() {
        directorStep = nil
    }

    public mutating func setIdleActivity(_ newActivity: PetIdleActivity?) {
        guard let newActivity else {
            idleActivity = nil
            return
        }
        guard baseState == .idle, interaction == nil, !isTyping, !isPouting, directorStep == nil else {
            return
        }
        idleActivity = newActivity
    }

    public mutating func triggerSneakSnackHide() {
        guard idleActivity == .sneakSnack else { return }
        idleActivity = nil
    }

    public mutating func cancelIdleActivity() {
        idleActivity = nil
    }

    public mutating func setTyping(_ active: Bool) {
        isTyping = active
        if active {
            isPouting = false
            directorStep = nil
            idleActivity = nil
        }
    }

    public mutating func cancelTyping() {
        isTyping = false
    }

    public mutating func handleSingleClick() {
        guard !isDragging, !isPouting else { return }
        let wasSleeping = isSleeping
        breakOverlay = nil
        directorStep = nil
        idleActivity = nil
        interaction = wasSleeping ? .wakingStartled : .clicking
    }

    public mutating func handleDoubleClick() {
        guard !isDragging, !isPouting else { return }
        breakOverlay = nil
        idleActivity = nil
        directorStep = nil
        interaction = .doubleClicking
    }

    public mutating func beginDrag() {
        isPouting = false
        breakOverlay = nil
        idleActivity = nil
        directorStep = nil
        interaction = .dragging
    }

    public mutating func endDrag() {
        guard isDragging else { return }
        interaction = nil
    }

    @discardableResult
    public mutating func handleHoverEnter(now: TimeInterval) -> Bool {
        // Moving onto a sleeping pet must leave the following mouse-up free to wake her.
        guard interaction == nil, !isPouting, !isSleeping else { return false }
        if let last = lastHoverTriggerTime, now - last < hoverCooldown {
            return false
        }
        lastHoverTriggerTime = now
        breakOverlay = nil
        directorStep = nil
        idleActivity = nil
        interaction = .hovering
        return true
    }

    /// Ends looping headpat (`petted`) cleanly as soon as the cursor leaves Miko.
    @discardableResult
    public mutating func handleHoverExit() -> Bool {
        guard case .hovering = interaction else { return false }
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
            if breakOverlay != nil {
                breakOverlay = nil
                return true
            }
            if !isTyping, let directorStep, directorStep.duration == nil {
                self.directorStep = nil
                return true
            }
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

}
