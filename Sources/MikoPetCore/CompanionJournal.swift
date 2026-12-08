import Foundation

public struct CompanionJournalSnapshot: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public private(set) var companionDays, headPats, completionsWitnessed, comebacksWitnessed, drinksShared, breaksTaken: Int
    public private(set) var lastCountedDayKey: String?

    public init(isEnabled: Bool = true, companionDays: Int = 0, lastCountedDayKey: String? = nil,
                headPats: Int = 0, completionsWitnessed: Int = 0, comebacksWitnessed: Int = 0,
                drinksShared: Int = 0, breaksTaken: Int = 0) {
        self.isEnabled = isEnabled
        self.companionDays = companionDays
        self.lastCountedDayKey = lastCountedDayKey
        self.headPats = headPats
        self.completionsWitnessed = completionsWitnessed
        self.comebacksWitnessed = comebacksWitnessed
        self.drinksShared = drinksShared
        self.breaksTaken = breaksTaken
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        companionDays = try c.decodeIfPresent(Int.self, forKey: .companionDays) ?? 0
        lastCountedDayKey = try c.decodeIfPresent(String.self, forKey: .lastCountedDayKey)
        headPats = try c.decodeIfPresent(Int.self, forKey: .headPats) ?? 0
        completionsWitnessed = try c.decodeIfPresent(Int.self, forKey: .completionsWitnessed) ?? 0
        comebacksWitnessed = try c.decodeIfPresent(Int.self, forKey: .comebacksWitnessed) ?? 0
        drinksShared = try c.decodeIfPresent(Int.self, forKey: .drinksShared) ?? 0
        breaksTaken = try c.decodeIfPresent(Int.self, forKey: .breaksTaken) ?? 0
    }

    public mutating func recordVisibleDay(at date: Date, calendar: Calendar = .current) {
        guard isEnabled else { return }
        let day = PresenceGreetingEvaluator.localDayKey(for: date, calendar: calendar)
        guard day != lastCountedDayKey else { return }
        lastCountedDayKey = day
        companionDays += 1
    }

    public mutating func recordHeadPat() { if isEnabled { headPats += 1 } }
    public mutating func recordCompletionWitnessed() { if isEnabled { completionsWitnessed += 1 } }
    public mutating func recordComebackWitnessed() { if isEnabled { comebacksWitnessed += 1 } }
    public mutating func recordDrinkShared() { if isEnabled { drinksShared += 1 } }
    public mutating func recordBreakTaken() { if isEnabled { breaksTaken += 1 } }
    public mutating func clear() { self = Self(isEnabled: isEnabled) }
}
