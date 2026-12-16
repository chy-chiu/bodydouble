import Foundation

public enum ActivityState: String, Codable, CaseIterable, Sendable {
    case onTask = "on_task"
    case productiveOffTask = "productive_off_task"
    case distracted
    case breakTime = "break_time"
    case idle
    case uncertain
    case protected
}

public enum ActivityCategory: String, Codable, CaseIterable, Sendable {
    case work
    case administration
    case communication
    case game
    case porn
    case socialMedia = "social_media"
    case video
    case manga
    case generalBrowsing = "general_browsing"
    case system
    case other
}

public enum ClassificationSource: String, Codable, Sendable {
    case monitoringState = "monitoring_state"
    case protectedRule = "protected_rule"
    case allowlistRule = "allowlist_rule"
    case blacklistRule = "blacklist_rule"
    case applicationRule = "application_rule"
    case domainRule = "domain_rule"
    case keywordRule = "keyword_rule"
    case metadataHeuristic = "metadata_heuristic"
    case reusedPrevious = "reused_previous"
    case model
    case fallback
}

public struct GoalContext: Codable, Equatable, Sendable {
    public var id: UUID
    public var localDate: String
    public var primaryGoal: String
    public var secondaryGoals: [String]
    public var acceptableSupportingActivities: [String]
    public var completionPercentage: Double
    public var isComplete: Bool

    public init(
        id: UUID = UUID(),
        localDate: String,
        primaryGoal: String,
        secondaryGoals: [String] = [],
        acceptableSupportingActivities: [String] = [],
        completionPercentage: Double = 0,
        isComplete: Bool = false
    ) throws {
        let trimmed = primaryGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw BodyDoubleError.invalidGoal("Primary goal must be non-empty.")
        }
        self.id = id
        self.localDate = localDate
        self.primaryGoal = trimmed
        self.secondaryGoals = secondaryGoals
        self.acceptableSupportingActivities = acceptableSupportingActivities
        self.completionPercentage = min(max(completionPercentage, 0), 100)
        self.isComplete = isComplete
    }
}

public struct ObservationMetadata: Codable, Equatable, Sendable {
    public var id: UUID
    public var observedAt: Date
    public var appName: String
    public var appBundleID: String
    public var processID: Int32
    public var windowTitle: String?
    public var browserTabID: Int?
    public var url: String?
    public var domain: String?
    public var pageTitle: String?
    public var idleSeconds: TimeInterval
    public var monitoringActive: Bool
    public var paused: Bool
    public var scheduleActive: Bool
    public var appOrTabChanged: Bool

    public init(
        id: UUID = UUID(),
        observedAt: Date = Date(),
        appName: String,
        appBundleID: String,
        processID: Int32 = 0,
        windowTitle: String? = nil,
        browserTabID: Int? = nil,
        url: String? = nil,
        domain: String? = nil,
        pageTitle: String? = nil,
        idleSeconds: TimeInterval = 0,
        monitoringActive: Bool = true,
        paused: Bool = false,
        scheduleActive: Bool = true,
        appOrTabChanged: Bool = true
    ) {
        self.id = id
        self.observedAt = observedAt
        self.appName = appName
        self.appBundleID = appBundleID
        self.processID = processID
        self.windowTitle = windowTitle
        self.browserTabID = browserTabID
        self.url = url
        self.domain = domain?.lowercased()
        self.pageTitle = pageTitle
        self.idleSeconds = idleSeconds
        self.monitoringActive = monitoringActive
        self.paused = paused
        self.scheduleActive = scheduleActive
        self.appOrTabChanged = appOrTabChanged
    }
}

public struct ClassificationResult: Codable, Equatable, Sendable {
    public var state: ActivityState
    public var category: ActivityCategory
    public var confidence: Double
    public var goalRelevance: Double
    public var source: ClassificationSource
    public var reason: String
    public var visibleActivitySummary: String?
    public var sensitiveContentDetected: Bool
    public var matchedRuleID: UUID?

    public init(
        state: ActivityState,
        category: ActivityCategory,
        confidence: Double,
        goalRelevance: Double,
        source: ClassificationSource,
        reason: String,
        visibleActivitySummary: String? = nil,
        sensitiveContentDetected: Bool = false,
        matchedRuleID: UUID? = nil
    ) {
        self.state = state
        self.category = category
        self.confidence = min(max(confidence, 0), 1)
        self.goalRelevance = min(max(goalRelevance, 0), 1)
        self.source = source
        self.reason = String(reason.prefix(300))
        self.visibleActivitySummary = visibleActivitySummary
        self.sensitiveContentDetected = sensitiveContentDetected
        self.matchedRuleID = matchedRuleID
    }
}

public enum EpisodeOutcome: String, Codable, Sendable {
    case returnedToTask = "returned_to_task"
    case stillDistracted = "still_distracted"
    case tookBreak = "took_break"
    case classificationCorrected = "classification_corrected"
    case appOrTabClosed = "app_or_tab_closed"
    case monitoringStopped = "monitoring_stopped"
    case unknown
}

public struct DistractionEpisode: Codable, Equatable, Sendable {
    public var id: UUID
    public var startedAt: Date
    public var confirmedAt: Date
    public var endedAt: Date?
    public var category: ActivityCategory
    public var triggerSource: ClassificationSource
    public var appBundleID: String?
    public var browserTabID: Int?
    public var domain: String?
    public var highestInterventionStage: Int
    public var timeToReturnSeconds: TimeInterval?
    public var verifiedReturnAt: Date?
    public var subsequentFocusDurationSeconds: TimeInterval?
    public var returnConfidence: Double?
    public var outcome: EpisodeOutcome?

    public init(
        id: UUID = UUID(),
        startedAt: Date,
        confirmedAt: Date,
        category: ActivityCategory,
        triggerSource: ClassificationSource,
        appBundleID: String? = nil,
        browserTabID: Int? = nil,
        domain: String? = nil,
        highestInterventionStage: Int = 0,
        timeToReturnSeconds: TimeInterval? = nil,
        verifiedReturnAt: Date? = nil,
        subsequentFocusDurationSeconds: TimeInterval? = nil,
        returnConfidence: Double? = nil,
        outcome: EpisodeOutcome? = nil
    ) {
        self.id = id
        self.startedAt = startedAt
        self.confirmedAt = confirmedAt
        self.endedAt = nil
        self.category = category
        self.triggerSource = triggerSource
        self.appBundleID = appBundleID
        self.browserTabID = browserTabID
        self.domain = domain?.lowercased()
        self.highestInterventionStage = highestInterventionStage
        self.timeToReturnSeconds = timeToReturnSeconds
        self.verifiedReturnAt = verifiedReturnAt
        self.subsequentFocusDurationSeconds = subsequentFocusDurationSeconds
        self.returnConfidence = returnConfidence.map { min(max($0, 0), 1) }
        self.outcome = outcome
    }
}

public enum ServiceHealth: String, Codable, Sendable {
    case healthy
    case starting
    case degraded
    case unavailable
    case modelMissing = "model_missing"
    case permissionMissing = "permission_missing"
}

public enum BodyDoubleError: Error, Equatable, Sendable {
    case invalidGoal(String)
    case invalidRegex(String)
}
