import Foundation
import Testing
@testable import BodyDoubleCore

@Test func dailyAggregatorComputesTransparentMetricsAndScore() {
    let start = Date()
    let intervals = [
        ActivityInterval(startedAt: start, endedAt: start.addingTimeInterval(60 * 30), state: .onTask, category: .work),
        ActivityInterval(startedAt: start, endedAt: start.addingTimeInterval(60 * 15), state: .productiveOffTask, category: .administration),
        ActivityInterval(startedAt: start, endedAt: start.addingTimeInterval(60 * 10), state: .distracted, category: .video),
        ActivityInterval(startedAt: start, endedAt: start.addingTimeInterval(60 * 5), state: .idle, category: .other),
        ActivityInterval(startedAt: start, endedAt: start.addingTimeInterval(60 * 7), state: .breakTime, category: .other)
    ]
    var episode = DistractionEpisode(
        startedAt: start,
        confirmedAt: start,
        category: .video,
        triggerSource: .metadataHeuristic
    )
    episode.endedAt = start.addingTimeInterval(60 * 10)
    episode.outcome = .returnedToTask
    episode.timeToReturnSeconds = 120

    let metrics = DashboardAggregator.dailyMetrics(
        intervals: intervals,
        episodes: [episode],
        interventions: [],
        goalCompletionPercentage: 50
    )

    #expect(metrics.onTaskMinutes == 30)
    #expect(metrics.productiveOffTaskMinutes == 15)
    #expect(metrics.distractedMinutes == 10)
    #expect(metrics.idleMinutes == 5)
    #expect(metrics.pausedMinutes == 7)
    #expect(metrics.distractionMinutesByCategory[.video] == 10)
    #expect(metrics.episodeCount == 1)
    #expect(metrics.successfulReturns == 1)
    #expect(metrics.medianTimeToReturnSeconds == 120)
    #expect(metrics.score.finalScore != nil)
}

@Test func structuredExporterCSVDoesNotIncludeScreenshotData() {
    let observation = ObservationMetadata(
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        domain: "example.com",
        pageTitle: "Title"
    )
    let classification = ClassificationResult(
        state: .distracted,
        category: .generalBrowsing,
        confidence: 1,
        goalRelevance: 0,
        source: .domainRule,
        reason: "Domain matched."
    )
    let event = ActivityEvent(observation: observation, classification: classification)

    let csv = StructuredExporter.csv(events: [event])

    #expect(csv.contains("observed_at,app_name"))
    #expect(csv.contains("example.com"))
    #expect(!csv.localizedCaseInsensitiveContains("screenshot"))
    #expect(!csv.localizedCaseInsensitiveContains("image_bytes"))
}

@Test func localChatToolsReadStructuredHistoryAndRequireConfirmationForWrites() throws {
    let goal = try GoalContext(localDate: "2026-07-18", primaryGoal: "Finish Methods")
    let rule = try Rule(
        type: .domainBlacklist,
        pattern: "example.com",
        matchMode: .exactOrSubdomain,
        category: .video,
        autoClose: false
    )
    let episode = DistractionEpisode(
        startedAt: Date(),
        confirmedAt: Date(),
        category: .video,
        triggerSource: .domainRule,
        domain: "example.com"
    )
    let tools = LocalChatTools(snapshot: BodyDoubleSnapshot(
        goals: [goal],
        rules: [rule],
        episodes: [episode]
    ))

    #expect(tools.getCurrentGoals(localDate: "2026-07-18") == [goal])
    #expect(tools.getRecentDistractionEpisodes(limit: 1) == [episode])
    #expect(tools.getRules() == [rule])

    let proposal = try tools.proposeRule(rule)
    #expect(proposal.kind == .ruleChange)
    #expect(proposal.requiresConfirmation)
    #expect(proposal.payloadJSON.contains("example.com"))
    #expect(try tools.proposeCoachingSettings(prompt: "Be concise").requiresConfirmation)
    #expect(try tools.proposeSchedule(Schedule(windows: [])).kind == .scheduleChange)
}

@Test func activityIntervalsCapMonitoringGapsAndWeeklyMetricsAggregateSevenDays() throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let start = DateComponents(calendar: calendar, timeZone: calendar.timeZone, year: 2026, month: 7, day: 20, hour: 9).date!
    let classification = ClassificationResult(
        state: .onTask,
        category: .work,
        confidence: 1,
        goalRelevance: 1,
        source: .allowlistRule,
        reason: "Work"
    )
    let first = ActivityEvent(
        observation: ObservationMetadata(observedAt: start, appName: "Editor", appBundleID: "editor"),
        classification: classification
    )
    let second = ActivityEvent(
        observation: ObservationMetadata(observedAt: start.addingTimeInterval(3_600), appName: "Editor", appBundleID: "editor"),
        classification: classification
    )
    let intervals = ActivityIntervalBuilder.intervals(from: [first, second])
    #expect(intervals.first?.durationMinutes == 1.5)

    let goal = try GoalContext(localDate: "2026-07-20", primaryGoal: "Ship", completionPercentage: 100, isComplete: true)
    let week = DashboardAggregator.weeklyMetrics(
        events: [first, second],
        episodes: [],
        interventions: [],
        goals: [goal],
        weekStart: start,
        calendar: calendar
    )
    #expect(week.days.count == 7)
    #expect(week.days.first?.goalCompleted == true)
    #expect(week.days.first?.metrics.onTaskMinutes == 1.5)
    #expect(week.interventionSuccessRate == nil)
}
