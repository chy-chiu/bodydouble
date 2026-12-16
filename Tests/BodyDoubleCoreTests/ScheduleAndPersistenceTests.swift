import Foundation
import Testing
@testable import BodyDoubleCore

@Test func scheduleDetectsActiveWorkWindow() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let date = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: 2026, month: 7, day: 20, hour: 10, minute: 0).date!
    let schedule = Schedule(windows: [
        WorkWindow(
            weekdays: [.monday, .tuesday, .wednesday, .thursday, .friday],
            start: TimeOfDay(hour: 9, minute: 0),
            end: TimeOfDay(hour: 12, minute: 30)
        )
    ])

    #expect(schedule.activeWindow(at: date, calendar: calendar) != nil)
}

@Test func scheduleSupportsOvernightWindowsAndEndBoundary() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let window = WorkWindow(
        weekdays: [.monday],
        start: TimeOfDay(hour: 22, minute: 0),
        end: TimeOfDay(hour: 2, minute: 0)
    )
    let mondayLate = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: 2026, month: 7, day: 20, hour: 23).date!
    let tuesdayEarly = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: 2026, month: 7, day: 21, hour: 1, minute: 59).date!
    let tuesdayEnd = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: 2026, month: 7, day: 21, hour: 2).date!

    #expect(window.contains(mondayLate, calendar: calendar))
    #expect(window.contains(tuesdayEarly, calendar: calendar))
    #expect(!window.contains(tuesdayEnd, calendar: calendar))
}

@Test func heartbeatAnalyzerFindsRelaunchGaps() {
    let start = Date()
    let heartbeats = [
        Heartbeat(timestamp: start, monitoringState: "active", scheduleActive: true),
        Heartbeat(timestamp: start.addingTimeInterval(30), monitoringState: "active", scheduleActive: true),
        Heartbeat(timestamp: start.addingTimeInterval(150), monitoringState: "active", scheduleActive: true)
    ]

    let gaps = HeartbeatAnalyzer.gaps(in: heartbeats)

    #expect(gaps.count == 1)
    #expect(gaps[0].duration == 120)
}

@Test func initialMigrationContainsRequiredTables() {
    let sql = DatabaseMigrations.initialSchema
    for table in [
        "settings",
        "schedules",
        "goals",
        "goal_supporting_activities",
        "activity_events",
        "activity_intervals",
        "classification_corrections",
        "rules",
        "distraction_episodes",
        "interventions",
        "return_observations",
        "chat_sessions",
        "chat_messages",
        "daily_summaries",
        "weekly_summaries",
        "heartbeats",
        "model_registry",
        "model_runs"
    ] {
        #expect(sql.contains("CREATE TABLE IF NOT EXISTS \(table)"))
    }
}
