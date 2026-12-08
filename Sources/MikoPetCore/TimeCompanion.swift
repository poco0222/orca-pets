import Foundation

public enum DailyRitualKind: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    case morningGreeting, afternoonTea, nightWatchCheer

    public var animation: PetStateName {
        switch self {
        case .morningGreeting: .waving
        case .afternoonTea: .drinking
        case .nightWatchCheer: .cheerJump
        }
    }
}

public enum DailyRitualEvaluator {
    public static func availableRitual(at date: Date, calendar: Calendar = .current) -> DailyRitualKind? {
        switch calendar.component(.hour, from: date) {
        case 6..<11: .morningGreeting
        case 11..<15: nil
        case 15..<22: .afternoonTea
        default: .nightWatchCheer
        }
    }
}

public struct CompanionDayLedger: Codable, Equatable, Sendable {
    public private(set) var dayKey: String?
    public internal(set) var activePhases: Set<TimeOfDayPhase> = []
    public internal(set) var headPats = 0
    public internal(set) var completionsWitnessed = 0
    public internal(set) var comebacksWitnessed = 0
    public internal(set) var breaksTaken = 0
    public internal(set) var completedRituals: Set<DailyRitualKind> = []

    public init(dayKey: String? = nil) {
        self.dayKey = dayKey
    }

    @discardableResult
    public mutating func rolloverIfNeeded(at date: Date, calendar: Calendar = .current) -> Bool {
        let newDay = PresenceGreetingEvaluator.localDayKey(for: date, calendar: calendar)
        if let dayKey, newDay <= dayKey { return newDay == dayKey }
        self = Self(dayKey: newDay)
        return true
    }

    public func resolved(for date: Date, calendar: Calendar = .current) -> Self {
        let currentDay = PresenceGreetingEvaluator.localDayKey(for: date, calendar: calendar)
        return dayKey == currentDay ? self : Self(dayKey: currentDay)
    }
}

public enum CompanionJournalEvent: Equatable, Sendable {
    case presence, headPat, completion, comeback, automaticDrink, confirmedBreak
    case ritual(DailyRitualKind)
}

public enum CompanionRank: Int, CaseIterable, Equatable, Sendable {
    case sparkApprentice = 0, deskPartner = 10, dawnDuskCompanion = 30, sparkRanger = 60

    public var minimumSparkPoints: Int { rawValue }
}

public enum CompanionMilestone: String, CaseIterable, Equatable, Hashable, Sendable {
    case firstSpark, weekTogether, gentlePats, comebackWitness, healthyBreaks, teaAndTime
}

public struct CompanionProgress: Equatable, Sendable {
    public let sparkPoints: Int
    public let rank: CompanionRank
    public let nextRank: CompanionRank?
    public let pointsToNextRank: Int?
    public let milestones: Set<CompanionMilestone>

    public init(journal: CompanionJournalSnapshot) {
        let counts = [journal.companionDays, journal.headPats, journal.completionsWitnessed,
                      journal.comebacksWitnessed, journal.drinksShared, journal.breaksTaken, journal.ritualsCompleted]
        let points = counts.reduce(0) { total, count in
            let (sum, overflow) = total.addingReportingOverflow(max(0, count))
            return overflow ? Int.max : sum
        }
        sparkPoints = points
        rank = CompanionRank.allCases.last { $0.minimumSparkPoints <= points } ?? .sparkApprentice
        nextRank = CompanionRank.allCases.first { $0.minimumSparkPoints > points }
        pointsToNextRank = nextRank.map { $0.minimumSparkPoints - points }
        let thresholds: [(CompanionMilestone, Int, Int)] = [
            (.firstSpark, journal.companionDays, 1), (.weekTogether, journal.companionDays, 7),
            (.gentlePats, journal.headPats, 20), (.comebackWitness, journal.comebacksWitnessed, 3),
            (.healthyBreaks, journal.breaksTaken, 5), (.teaAndTime, journal.ritualsCompleted, 3)
        ]
        milestones = Set(thresholds.filter { $0.1 >= $0.2 }.map { $0.0 })
    }
}
