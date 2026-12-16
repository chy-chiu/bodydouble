import Foundation

public struct ActivityInterval: Codable, Equatable, Sendable {
    public var id: UUID
    public var startedAt: Date
    public var endedAt: Date
    public var state: ActivityState
    public var category: ActivityCategory
    public var goalID: UUID?
    public var episodeID: UUID?

    public init(
        id: UUID = UUID(),
        startedAt: Date,
        endedAt: Date,
        state: ActivityState,
        category: ActivityCategory,
        goalID: UUID? = nil,
        episodeID: UUID? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.state = state
        self.category = category
        self.goalID = goalID
        self.episodeID = episodeID
    }

    public var durationMinutes: Double {
        max(0, endedAt.timeIntervalSince(startedAt) / 60)
    }
}

public struct DailyDashboardMetrics: Codable, Equatable, Sendable {
    public var onTaskMinutes: Double
    public var productiveOffTaskMinutes: Double
    public var distractedMinutes: Double
    public var idleMinutes: Double
    public var pausedMinutes: Double
    public var protectedMinutes: Double
    public var distractionMinutesByCategory: [ActivityCategory: Double]
    public var episodeCount: Int
    public var medianEpisodeDurationMinutes: Double?
    public var interventionCount: Int
    public var successfulReturns: Int
    public var medianTimeToReturnSeconds: Double?
    public var medianSubsequentFocusDurationSeconds: Double?
    public var score: ProductivityScore
}

public struct DailyDashboardTrend: Codable, Equatable, Sendable {
    public var localDate: String
    public var goalCompleted: Bool
    public var metrics: DailyDashboardMetrics

    public init(localDate: String, goalCompleted: Bool, metrics: DailyDashboardMetrics) {
        self.localDate = localDate
        self.goalCompleted = goalCompleted
        self.metrics = metrics
    }
}

public struct WeeklyDashboardMetrics: Codable, Equatable, Sendable {
    public var weekStartDate: String
    public var days: [DailyDashboardTrend]
    public var distractionMinutesByCategory: [ActivityCategory: Double]
    public var totalEpisodeCount: Int
    public var interventionSuccessRate: Double?

    public init(
        weekStartDate: String,
        days: [DailyDashboardTrend],
        distractionMinutesByCategory: [ActivityCategory: Double],
        totalEpisodeCount: Int,
        interventionSuccessRate: Double?
    ) {
        self.weekStartDate = weekStartDate
        self.days = days
        self.distractionMinutesByCategory = distractionMinutesByCategory
        self.totalEpisodeCount = totalEpisodeCount
        self.interventionSuccessRate = interventionSuccessRate
    }
}

public enum ActivityIntervalBuilder {
    /// Sampling gaps are monitoring gaps, not proof that the last classification continued indefinitely.
    public static func intervals(from events: [ActivityEvent], maximumInterval: TimeInterval = 90) -> [ActivityInterval] {
        let sorted = events.sorted { $0.observedAt < $1.observedAt }
        return zip(sorted, sorted.dropFirst()).compactMap { current, next in
            let duration = next.observedAt.timeIntervalSince(current.observedAt)
            guard duration > 0 else { return nil }
            let endedAt = current.observedAt.addingTimeInterval(min(duration, maximumInterval))
            return ActivityInterval(
                startedAt: current.observedAt,
                endedAt: endedAt,
                state: current.state,
                category: current.category,
                goalID: current.goalID,
                episodeID: current.episodeID
            )
        }
    }
}

public enum DashboardAggregator {
    public static func dailyMetrics(
        intervals: [ActivityInterval],
        episodes: [DistractionEpisode],
        interventions: [StoredIntervention],
        goalCompletionPercentage: Double
    ) -> DailyDashboardMetrics {
        let onTask = minutes(intervals, state: .onTask)
        let productive = minutes(intervals, state: .productiveOffTask)
        let distracted = minutes(intervals, state: .distracted)
        let idle = minutes(intervals, state: .idle)
        let paused = minutes(intervals, state: .breakTime)
        let protected = minutes(intervals, state: .protected)
        let byCategory = Dictionary(grouping: intervals.filter { $0.state == .distracted }, by: \.category)
            .mapValues { $0.reduce(0) { $0 + $1.durationMinutes } }

        let episodeDurations = episodes.compactMap { episode -> Double? in
            guard let endedAt = episode.endedAt else { return nil }
            return max(0, endedAt.timeIntervalSince(episode.startedAt) / 60)
        }
        let returnTimes = episodes.compactMap(\.timeToReturnSeconds)
        let focusDurations = episodes.compactMap(\.subsequentFocusDurationSeconds)

        return DailyDashboardMetrics(
            onTaskMinutes: onTask,
            productiveOffTaskMinutes: productive,
            distractedMinutes: distracted,
            idleMinutes: idle,
            pausedMinutes: paused,
            protectedMinutes: protected,
            distractionMinutesByCategory: byCategory,
            episodeCount: episodes.count,
            medianEpisodeDurationMinutes: median(episodeDurations),
            interventionCount: interventions.count,
            successfulReturns: episodes.filter { $0.outcome == .returnedToTask }.count,
            medianTimeToReturnSeconds: median(returnTimes),
            medianSubsequentFocusDurationSeconds: median(focusDurations),
            score: ProductivityScorer.score(
                onTaskMinutes: onTask,
                productiveOffTaskMinutes: productive,
                distractedMinutes: distracted,
                goalCompletionPercentage: goalCompletionPercentage
            )
        )
    }

    public static func weeklyMetrics(
        events: [ActivityEvent],
        episodes: [DistractionEpisode],
        interventions: [StoredIntervention],
        goals: [GoalContext],
        weekStart: Date,
        calendar: Calendar = .current
    ) -> WeeklyDashboardMetrics {
        let start = calendar.startOfDay(for: weekStart)
        let allIntervals = ActivityIntervalBuilder.intervals(from: events)
        var days: [DailyDashboardTrend] = []

        for offset in 0..<7 {
            guard let dayStart = calendar.date(byAdding: .day, value: offset, to: start),
                  let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart) else { continue }
            let localDate = localDateString(dayStart, calendar: calendar)
            let goal = goals.first { $0.localDate == localDate }
            let metrics = dailyMetrics(
                intervals: allIntervals.filter { $0.startedAt >= dayStart && $0.startedAt < dayEnd },
                episodes: episodes.filter { $0.startedAt >= dayStart && $0.startedAt < dayEnd },
                interventions: interventions.filter { $0.createdAt >= dayStart && $0.createdAt < dayEnd },
                goalCompletionPercentage: goal?.completionPercentage ?? 0
            )
            days.append(DailyDashboardTrend(localDate: localDate, goalCompleted: goal?.isComplete ?? false, metrics: metrics))
        }

        var categories: [ActivityCategory: Double] = [:]
        for day in days {
            for (category, minutes) in day.metrics.distractionMinutesByCategory {
                categories[category, default: 0] += minutes
            }
        }
        let episodeCount = days.reduce(0) { $0 + $1.metrics.episodeCount }
        let successfulReturns = days.reduce(0) { $0 + $1.metrics.successfulReturns }
        return WeeklyDashboardMetrics(
            weekStartDate: localDateString(start, calendar: calendar),
            days: days,
            distractionMinutesByCategory: categories,
            totalEpisodeCount: episodeCount,
            interventionSuccessRate: episodeCount > 0 ? Double(successfulReturns) / Double(episodeCount) : nil
        )
    }

    private static func localDateString(_ date: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    private static func minutes(_ intervals: [ActivityInterval], state: ActivityState) -> Double {
        intervals.filter { $0.state == state }.reduce(0) { $0 + $1.durationMinutes }
    }

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count.isMultiple(of: 2) {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }
}

public enum StructuredExporter {
    public static func json<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }

    public static func csv(events: [ActivityEvent]) -> String {
        let header = "observed_at,app_name,app_bundle_id,domain,state,category,confidence,goal_relevance,classification_source,reason"
        let rows = events.map { event in
            [
                ISO8601DateFormatter().string(from: event.observedAt),
                event.appName,
                event.appBundleID,
                event.domain ?? "",
                event.state.rawValue,
                event.category.rawValue,
                String(event.confidence),
                String(event.goalRelevance),
                event.classificationSource.rawValue,
                event.reason
            ].map(escapeCSV).joined(separator: ",")
        }
        return ([header] + rows).joined(separator: "\n")
    }

    private static func escapeCSV(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return value
    }
}
