public enum PetStateName: String, CaseIterable, Codable, Hashable, Sendable {
    case idle = "idle"
    case jumping = "jumping"
    case waiting = "waiting"
    case running = "running"
    case review = "review"
    case waving = "waving"
    case failed = "failed"
    case dragged = "dragged"
    case petted = "petted"
    case sleeping = "sleeping"
    case startled = "startled"
    case stretching = "stretching"
    case drinking = "drinking"
    case listening = "listening"
    case peeking = "peeking"
    case sitting = "sitting"
    case workIntense = "work-intense"
    case drowsySit = "drowsy-sit"
    case pouting
    case rainShelter = "rain-shelter"
    case cheerJump = "cheer-jump"
    case tailGrooming = "tail-grooming"
    case sneakSnack = "sneak-snack"
    case remindWater = "remind-water"
    case remindStand = "remind-stand"

    public var isSeatedWork: Bool { self == .running || self == .workIntense }

    public var isFailureAlert: Bool { self == .failed || self == .rainShelter }
}
