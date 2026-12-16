import Foundation

public enum ChatProposalKind: String, Codable, Sendable {
    case goalUpdate = "goal_update"
    case ruleChange = "rule_change"
    case scheduleChange = "schedule_change"
    case coachingSettingsChange = "coaching_settings_change"
    case dataDeletion = "data_deletion"
    case unitChange = "unit_change"
    case replan
    case blocklistRule = "blocklist_rule"
}

public struct ChatWriteProposal: Codable, Equatable, Sendable {
    public var id: UUID
    public var kind: ChatProposalKind
    public var summary: String
    public var payloadJSON: String
    public var requiresConfirmation: Bool

    public init(id: UUID = UUID(), kind: ChatProposalKind, summary: String, payloadJSON: String) {
        self.id = id
        self.kind = kind
        self.summary = summary
        self.payloadJSON = payloadJSON
        self.requiresConfirmation = true
    }
}

public struct LocalChatTools: Sendable {
    public var snapshot: BodyDoubleSnapshot

    public init(snapshot: BodyDoubleSnapshot) {
        self.snapshot = snapshot
    }

    public func getCurrentGoals(localDate: String) -> [GoalContext] {
        snapshot.goals.filter { $0.localDate == localDate }
    }

    public func getTodaySummary(localDate: String) -> DailyDashboardMetrics {
        let calendar = Calendar.current
        let intervals = intervalsForLocalDate(localDate, calendar: calendar)
        let episodes = snapshot.episodes.filter { calendar.localDateString(from: $0.startedAt) == localDate }
        let interventions = snapshot.interventions.filter { calendar.localDateString(from: $0.createdAt) == localDate }
        let completion = snapshot.goals.first { $0.localDate == localDate }?.completionPercentage ?? 0
        return DashboardAggregator.dailyMetrics(
            intervals: intervals,
            episodes: episodes,
            interventions: interventions,
            goalCompletionPercentage: completion
        )
    }

    public func getRecentDistractionEpisodes(limit: Int) -> [DistractionEpisode] {
        Array(snapshot.episodes.sorted { $0.startedAt > $1.startedAt }.prefix(max(0, limit)))
    }

    public func getActivityBetween(start: Date, end: Date) -> [ActivityEvent] {
        snapshot.activityEvents.filter { $0.observedAt >= start && $0.observedAt < end }
    }

    public func getInterventionOutcomes(start: Date, end: Date) -> [DistractionEpisode] {
        snapshot.episodes.filter { $0.startedAt >= start && $0.startedAt < end }
    }

    public func getRules() -> [Rule] {
        snapshot.rules
    }

    public func proposeGoalUpdate(_ goal: GoalContext) throws -> ChatWriteProposal {
        let data = try StructuredExporter.json(goal)
        return ChatWriteProposal(
            kind: .goalUpdate,
            summary: "Update goal for \(goal.localDate)",
            payloadJSON: String(decoding: data, as: UTF8.self)
        )
    }

    public func proposeRule(_ rule: Rule) throws -> ChatWriteProposal {
        let data = try StructuredExporter.json(rule)
        return ChatWriteProposal(
            kind: .ruleChange,
            summary: "Add or update \(rule.type.rawValue) rule",
            payloadJSON: String(decoding: data, as: UTF8.self)
        )
    }

    public func proposeSchedule(_ schedule: Schedule) throws -> ChatWriteProposal {
        let data = try StructuredExporter.json(schedule)
        return ChatWriteProposal(
            kind: .scheduleChange,
            summary: "Replace the recurring work schedule",
            payloadJSON: String(decoding: data, as: UTF8.self)
        )
    }

    public func proposeCoachingSettings(prompt: String) throws -> ChatWriteProposal {
        let data = try StructuredExporter.json(prompt)
        return ChatWriteProposal(
            kind: .coachingSettingsChange,
            summary: "Update the coaching prompt",
            payloadJSON: String(decoding: data, as: UTF8.self)
        )
    }

    private func intervalsForLocalDate(_ localDate: String, calendar: Calendar) -> [ActivityInterval] {
        ActivityIntervalBuilder.intervals(from: snapshot.activityEvents)
            .filter { calendar.localDateString(from: $0.startedAt) == localDate }
    }
}

extension Calendar {
    fileprivate func localDateString(from date: Date) -> String {
        let components = dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }
}
