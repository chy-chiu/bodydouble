import Foundation
import Testing
@testable import BodyDoubleCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func strike(_ target: String, at: Date, ttr: Double?) -> Strike {
    Strike(unitID: UUID(), at: at, source: .extensionBlock, target: target, strikeNumber: 1, cardShownAt: at, timeToReturnSeconds: ttr)
}

@Test func medianHandlesOddEvenAndEmpty() {
    #expect(V2Metrics.median([]) == nil)
    #expect(V2Metrics.median([5, 1, 3]) == 3)
    #expect(V2Metrics.median([4, 1, 3, 2]) == 2.5)
}

@Test func dailyMetricsCountUnitsStrikesAndFocusInsideUnits() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let plan = UUID()
    var done = WorkUnit(planID: plan, position: 0, title: "A", goal: "A", plannedStart: t0, plannedMinutes: 50, breakMinutes: 10, status: .done)
    done.actualStart = t0
    done.actualEnd = t0 + 3000
    let skipped = WorkUnit(planID: plan, position: 1, title: "B", goal: "B", plannedStart: t0 + 3600, plannedMinutes: 50, breakMinutes: 10, status: .skipped)
    let intervals = [
        ActivityInterval(startedAt: t0 - 600, endedAt: t0 + 600, state: .onTask, category: .work),     // 10 min inside the unit
        ActivityInterval(startedAt: t0 + 600, endedAt: t0 + 1200, state: .distracted, category: .socialMedia),
        ActivityInterval(startedAt: t0 + 2400, endedAt: t0 + 4000, state: .onTask, category: .work)    // 10 min inside
    ]
    let strikes = [strike("reddit.com", at: t0 + 700, ttr: 30), strike("reddit.com", at: t0 + 800, ttr: 90), strike("x.com", at: t0 + 4000, ttr: nil)]
    let pause = try! PauseRecord(startedAt: t0 + 5000, minutes: 10, reason: "call", endedAt: t0 + 5300)
    let metrics = V2Metrics.daily(localDate: "x", units: [done, skipped], strikes: strikes, intervals: intervals, pauses: [pause], calendar: calendar)
    #expect(metrics.units.planned == 2)
    #expect(metrics.units.done == 1)
    #expect(metrics.units.skipped == 1)
    #expect(abs(metrics.focusedMinutesInUnits - 20) < 0.01)
    #expect(metrics.medianTimeToReturnSeconds == 60)
    #expect(metrics.strikeCount == 3)
    #expect(metrics.returnedWithin60 == 1)
    #expect(metrics.strikesBySite.first == NamedCount(name: "reddit.com", count: 2))
    #expect(metrics.strikesByHour.values.reduce(0, +) == 3)
    #expect(metrics.pausedMinutes == 5)
    #expect(metrics.returnSentence == "Cards were followed by a return within 60 s in 1 of 3 strikes.")
}

@Test func returnTrendComparesWithPreviousWeek() {
    let trend = V2Metrics.returnTrend(today: [strike("a", at: t0, ttr: 20)], previousSevenDays: [strike("a", at: t0 - 86400, ttr: 60), strike("a", at: t0 - 86400, ttr: 80)])
    #expect(trend.deltaSeconds == -50)
    #expect(trend.sentence == "50 s faster than the last 7 days.")
    #expect(V2Metrics.returnTrend(today: [], previousSevenDays: []).sentence == nil)
}

@Test func weekRowsGroupByLocalDay() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let day1 = calendar.date(from: DateComponents(year: 2027, month: 1, day: 4, hour: 10))!
    let day2 = calendar.date(from: DateComponents(year: 2027, month: 1, day: 5, hour: 10))!
    let plan = UUID()
    let units = [
        WorkUnit(planID: plan, position: 0, title: "a", goal: "a", plannedStart: day1, plannedMinutes: 50, breakMinutes: 10, status: .done),
        WorkUnit(planID: plan, position: 1, title: "b", goal: "b", plannedStart: day1, plannedMinutes: 50, breakMinutes: 10, status: .notDone),
        WorkUnit(planID: plan, position: 2, title: "c", goal: "c", plannedStart: day2, plannedMinutes: 50, breakMinutes: 10, status: .skipped)
    ]
    let rows = V2Week.rows(days: ["2027-01-04", "2027-01-05"], units: units, strikes: [strike("x.com", at: day2, ttr: 10)], calendar: calendar)
    #expect(rows[0].unitsDone == 1)
    #expect(rows[0].unitsPlanned == 2)
    #expect(rows[1].unitsPlanned == 0)
    #expect(rows[1].strikes == 1)
    #expect(rows[1].medianTimeToReturnSeconds == 10)
}
