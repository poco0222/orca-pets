import Foundation

public struct CompanionJournalSnapshot: Codable, Equatable, Sendable {
    public var isEnabled: Bool
    public private(set) var companionDays, headPats, completionsWitnessed, comebacksWitnessed, drinksShared: Int
    public private(set) var lastCountedDayKey: String?

    public init(isEnabled: Bool = true, companionDays: Int = 0, lastCountedDayKey: String? = nil,
                headPats: Int = 0, completionsWitnessed: Int = 0, comebacksWitnessed: Int = 0, drinksShared: Int = 0) {
        self.isEnabled = isEnabled
        self.companionDays = companionDays
        self.lastCountedDayKey = lastCountedDayKey
        self.headPats = headPats
        self.completionsWitnessed = completionsWitnessed
        self.comebacksWitnessed = comebacksWitnessed
        self.drinksShared = drinksShared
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
    public mutating func clear() { self = Self(isEnabled: isEnabled) }
}
