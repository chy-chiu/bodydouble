import Foundation

public struct ClassificationCorrection: Codable, Equatable, Sendable {
    public var id: UUID
    public var activityEventID: UUID
    public var originalState: ActivityState
    public var originalCategory: ActivityCategory
    public var correctedState: ActivityState
    public var correctedCategory: ActivityCategory
    public var note: String?
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        activityEventID: UUID,
        originalState: ActivityState,
        originalCategory: ActivityCategory,
        correctedState: ActivityState,
        correctedCategory: ActivityCategory,
        note: String? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.activityEventID = activityEventID
        self.originalState = originalState
        self.originalCategory = originalCategory
        self.correctedState = correctedState
        self.correctedCategory = correctedCategory
        self.note = note
        self.createdAt = createdAt
    }
}

public struct ChatSession: Codable, Equatable, Sendable {
    public var id: UUID
    public var title: String?
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), title: String? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum ChatRole: String, Codable, Sendable {
    case user
    case assistant
    case system
    case tool
}

public struct ChatMessage: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var sessionID: UUID
    public var createdAt: Date
    public var role: ChatRole
    public var text: String
    public var relatedEpisodeID: UUID?
    public var relatedGoalID: UUID?
    public var toolCallsJSON: String?
    public var toolResultsJSON: String?
    public var modelIdentifier: String?

    public init(
        id: UUID = UUID(),
        sessionID: UUID,
        createdAt: Date = Date(),
        role: ChatRole,
        text: String,
        relatedEpisodeID: UUID? = nil,
        relatedGoalID: UUID? = nil,
        toolCallsJSON: String? = nil,
        toolResultsJSON: String? = nil,
        modelIdentifier: String? = nil
    ) {
        self.id = id
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.role = role
        self.text = text
        self.relatedEpisodeID = relatedEpisodeID
        self.relatedGoalID = relatedGoalID
        self.toolCallsJSON = toolCallsJSON
        self.toolResultsJSON = toolResultsJSON
        self.modelIdentifier = modelIdentifier
    }
}

public struct DailySummary: Codable, Equatable, Sendable {
    public var localDate: String
    public var baseScore: Double?
    public var scoreAdjustment: Double?
    public var finalScore: Double?
    public var adjustmentReason: String?
    public var modelIdentifier: String?
    public var summary: String?
    public var generatedAt: Date

    public init(
        localDate: String,
        baseScore: Double? = nil,
        scoreAdjustment: Double? = nil,
        finalScore: Double? = nil,
        adjustmentReason: String? = nil,
        modelIdentifier: String? = nil,
        summary: String? = nil,
        generatedAt: Date = Date()
    ) {
        self.localDate = localDate
        self.baseScore = baseScore
        self.scoreAdjustment = scoreAdjustment.map { min(max($0, -5), 5) }
        self.finalScore = finalScore.map { min(max($0, 0), 100) }
        self.adjustmentReason = adjustmentReason
        self.modelIdentifier = modelIdentifier
        self.summary = summary
        self.generatedAt = generatedAt
    }
}

public struct WeeklySummary: Codable, Equatable, Sendable {
    public var weekStartDate: String
    public var summary: String
    public var modelIdentifier: String?
    public var generatedAt: Date

    public init(weekStartDate: String, summary: String, modelIdentifier: String? = nil, generatedAt: Date = Date()) {
        self.weekStartDate = weekStartDate
        self.summary = summary
        self.modelIdentifier = modelIdentifier
        self.generatedAt = generatedAt
    }
}
