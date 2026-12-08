import Foundation
import MikoPetCore
import Testing

struct TimeCompanionTests {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    static func date(_ day: Int = 8, hour: Int = 12, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    @Test func ritualsFollowLocalTimeBoundaries() {
        let cases: [(Int, Int, DailyRitualKind?)] = [
            (0, 0, .nightWatchCheer), (5, 59, .nightWatchCheer), (6, 0, .morningGreeting),
            (10, 59, .morningGreeting), (11, 0, nil), (14, 59, nil),
            (15, 0, .afternoonTea), (21, 59, .afternoonTea), (22, 0, .nightWatchCheer)
        ]
        for (hour, minute, expected) in cases {
            #expect(DailyRitualEvaluator.availableRitual(at: Self.date(hour: hour, minute: minute),
                                                        calendar: Self.calendar) == expected)
        }
    }

    @Test func ledgerRollsForwardAndRejectsClockRollback() throws {
        var journal = CompanionJournalSnapshot()
        let morning = Self.date(hour: 9), teaTime = Self.date(hour: 20), nextDay = Self.date(9, hour: 1)
        let calendar = Self.calendar
        journal.record(.headPat, at: morning, calendar: calendar)
        journal.record(.completion, at: morning, calendar: calendar)
        journal.record(.comeback, at: morning, calendar: calendar)
        journal.record(.confirmedBreak, at: teaTime, calendar: calendar)
        journal.record(.automaticDrink, at: teaTime, calendar: calendar)
        #expect(journal.dayLedger.completedRituals.isEmpty && journal.ritualsCompleted == 0)
        journal.record(.ritual(.afternoonTea), at: teaTime, calendar: calendar)
        journal.record(.ritual(.afternoonTea), at: teaTime, calendar: calendar)
        #expect(journal.drinksShared == 1 && journal.ritualsCompleted == 1)
        #expect(journal.dayLedger.dayKey == "2026-12-08")
        #expect(journal.dayLedger.activePhases == [.morning, .evening])
        #expect(journal.dayLedger.headPats == 1 && journal.dayLedger.completionsWitnessed == 1)
        #expect(journal.dayLedger.comebacksWitnessed == 1 && journal.dayLedger.breaksTaken == 1)
        #expect(journal.dayLedger.resolved(for: nextDay, calendar: calendar) == .init(dayKey: "2026-12-09"))

        journal.record(.ritual(.nightWatchCheer), at: nextDay, calendar: calendar)
        let newest = journal
        #expect(newest.companionDays == 2 && newest.ritualsCompleted == 2)
        #expect(newest.dayLedger.activePhases == [.lateNight])
        #expect(newest.dayLedger.completedRituals == [.nightWatchCheer])
        #expect(newest.dayLedger.headPats == 0 && newest.dayLedger.breaksTaken == 0)
        for event: CompanionJournalEvent in [.presence, .headPat, .completion, .comeback, .confirmedBreak,
                                             .automaticDrink, .ritual(.afternoonTea)] {
            journal.record(event, at: teaTime, calendar: calendar)
            #expect(journal == newest)
        }
        journal.record(.ritual(.nightWatchCheer), at: nextDay, calendar: calendar)
        #expect(journal == newest)
        #expect(journal.dayLedger.resolved(for: teaTime, calendar: calendar) == .init(dayKey: "2026-12-08"))
        #expect(try JSONDecoder().decode(CompanionJournalSnapshot.self, from: JSONEncoder().encode(journal)) == newest)
    }

    @Test func progressUsesLifetimeCountsAndOldJournalDefaults() throws {
        let legacy = try JSONDecoder().decode(CompanionJournalSnapshot.self, from: Data(#"{"companionDays":7,"headPats":20}"#.utf8))
        #expect(legacy.ritualsCompleted == 0 && legacy.dayLedger == .init())
        let oldProgress = CompanionProgress(journal: legacy)
        #expect(oldProgress.sparkPoints == 27 && oldProgress.rank == .deskPartner)
        #expect(oldProgress.nextRank == .dawnDuskCompanion && oldProgress.pointsToNextRank == 3)
        #expect(oldProgress.milestones == [.firstSpark, .weekTogether, .gentlePats])

        var journal = CompanionJournalSnapshot(companionDays: 7, headPats: 20, completionsWitnessed: 24,
                                               comebacksWitnessed: 3, breaksTaken: 5, ritualsCompleted: 3)
        let all = CompanionProgress(journal: journal)
        #expect(all.sparkPoints == 62 && all.rank == .sparkRanger && all.nextRank == nil && all.pointsToNextRank == nil)
        #expect(all.milestones == Set(CompanionMilestone.allCases))
        journal.record(.presence, at: Self.date(), calendar: Self.calendar)
        journal.record(.presence, at: Self.date(9), calendar: Self.calendar)
        #expect(CompanionProgress(journal: journal).milestones == all.milestones)
        #expect(CompanionProgress(journal: journal).rank == all.rank)
    }
}
