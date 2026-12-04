import Foundation

public struct DragShakeDetector: Equatable, Sendable {
    public static let minSegmentDisplacement = 18.0
    public private(set) var isDragging = false
    private var triggered = false
    private var anchorX = 0.0
    private var extremeX = 0.0
    private var direction = 0
    private var lastMove = 0.0
    private var reversals: [TimeInterval] = []
    private var lastLeanTime = 0.0
    private var largeLean = false
    private var leaningDuration = 0.0

    public init() {}

    public mutating func beginDrag(cursorX: Double, now: TimeInterval) {
        self = Self()
        isDragging = true
        anchorX = cursorX
        extremeX = cursorX
        lastMove = now
        lastLeanTime = now
    }

    public mutating func noteCursor(x: Double, now: TimeInterval) -> Bool {
        guard isDragging, !triggered else { return false }
        if now - lastMove > 0.6 {
            direction = 0
            anchorX = x
            extremeX = x
            lastMove = now
            return false
        }
        let delta = x - extremeX
        if direction != 0, delta * Double(direction) >= 0 {
            extremeX = x
            guard abs(x - anchorX) >= Self.minSegmentDisplacement else { return false }
        } else {
            guard abs(delta) >= Self.minSegmentDisplacement else { return false }
            if direction != 0 {
                reversals.removeAll { now - $0 > 2 }
                reversals.append(now)
            }
            direction = delta > 0 ? 1 : -1
            extremeX = x
        }
        anchorX = x
        lastMove = now
        triggered = reversals.count >= 4
        return triggered
    }

    public mutating func noteLean(_ lean: Double, now: TimeInterval) -> Bool {
        guard isDragging, !triggered else { return false }
        if largeLean { leaningDuration += max(0, now - lastLeanTime) }
        lastLeanTime = now
        largeLean = abs(lean) > 0.75
        triggered = leaningDuration > 2
        return triggered
    }

    public mutating func endDrag() { self = Self() }
}

public struct GrumpinessEngine: Equatable, Sendable {
    public enum Outcome: Equatable, Sendable { case soothed, expired }
    public private(set) var sleepStartedAt: TimeInterval?
    public private(set) var pendingPouting = false
    public var isPouting: Bool { expiresAt != nil }
    public var nextDeadline: TimeInterval? {
        guard let expiresAt else { return nil }
        return min(sootheAt ?? expiresAt, expiresAt)
    }
    private var expiresAt: TimeInterval?
    private var sootheAt: TimeInterval?
    private var interruptions: [TimeInterval] = []
    private var countedCurrentDrag = false

    public init() {}

    public mutating func noteSleeping(_ sleeping: Bool, now: TimeInterval) {
        sleepStartedAt = sleeping ? sleepStartedAt ?? now : nil
    }

    public mutating func cancelPouting() {
        expiresAt = nil
        sootheAt = nil
        pendingPouting = false
    }

    public mutating func beginDrag() {
        cancelPouting()
        countedCurrentDrag = false
    }

    public mutating func noteInterruption(preFirstSip: Bool, shook: Bool = false, dragging: Bool,
                                          eligible: Bool, now: TimeInterval) {
        guard eligible, !isPouting, !pendingPouting, !dragging || !countedCurrentDrag else { return }
        guard preFirstSip || (dragging && shook) || sleepStartedAt.map({ now - $0 < 15 }) == true else { return }
        if dragging { countedCurrentDrag = true }
        interruptions.removeAll { now - $0 > 60 }
        interruptions.append(now)
        if interruptions.count >= 2 {
            interruptions.removeAll()
            pendingPouting = true
        }
    }

    @discardableResult
    public mutating func activatePendingPoutingIfEligible(baseState: PetStateName, interaction: PetInteraction?,
                                                         isTyping: Bool, canPresent: Bool, now: TimeInterval) -> Bool {
        guard baseState == .idle, !isTyping, canPresent else { cancelPouting(); return false }
        guard pendingPouting, interaction == nil else { return false }
        pendingPouting = false
        expiresAt = now + 15
        return true
    }

    public mutating func noteHeadHoverEntered(now: TimeInterval) {
        if isPouting, sootheAt == nil { sootheAt = now + 2 }
    }

    public mutating func noteHeadHoverExited() { sootheAt = nil }

    public mutating func advance(now: TimeInterval) -> Outcome? {
        guard let deadline = nextDeadline, now >= deadline else { return nil }
        let result: Outcome = deadline == sootheAt ? .soothed : .expired
        cancelPouting()
        return result
    }
}
