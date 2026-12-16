import Foundation

public struct ActivityEvent: Codable, Equatable, Sendable {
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
    public var state: ActivityState
    public var category: ActivityCategory
    public var confidence: Double
    public var goalRelevance: Double
    public var classificationSource: ClassificationSource
    public var reason: String
    public var goalID: UUID?
    public var episodeID: UUID?
    public var wasCorrected: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        observation: ObservationMetadata,
        classification: ClassificationResult,
        goalID: UUID? = nil,
        episodeID: UUID? = nil,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.observedAt = observation.observedAt
        self.appName = observation.appName
        self.appBundleID = observation.appBundleID
        self.processID = observation.processID
        self.windowTitle = classification.state == .protected ? nil : observation.windowTitle
        self.browserTabID = observation.browserTabID
        self.url = classification.state == .protected ? nil : observation.url
        self.domain = classification.state == .protected ? nil : observation.domain
        self.pageTitle = classification.state == .protected ? nil : observation.pageTitle
        self.idleSeconds = observation.idleSeconds
        self.state = classification.state
        self.category = classification.category
        self.confidence = classification.confidence
        self.goalRelevance = classification.goalRelevance
        self.classificationSource = classification.source
        self.reason = classification.reason
        self.goalID = goalID
        self.episodeID = episodeID
        self.wasCorrected = false
        self.createdAt = createdAt
    }
}

public struct StoredIntervention: Codable, Equatable, Sendable {
    public var id: UUID
    public var episodeID: UUID
    public var createdAt: Date
    public var stage: Int
    public var surface: InterventionSurface
    public var title: String
    public var message: String
    public var suggestedNextAction: String?
    public var modelID: String?
    public var deliverySuccess: Bool
    public var userAction: String?
    public var unitID: UUID?
    public var strikeID: UUID?

    public init(
        id: UUID = UUID(),
        episodeID: UUID,
        createdAt: Date,
        action: InterventionAction,
        message: InterventionMessage,
        modelID: String? = nil,
        deliverySuccess: Bool = true,
        userAction: String? = nil,
        unitID: UUID? = nil,
        strikeID: UUID? = nil
    ) {
        self.id = id
        self.episodeID = episodeID
        self.createdAt = createdAt
        self.stage = action.stage
        self.surface = action.surface
        self.title = message.title
        self.message = message.message
        self.suggestedNextAction = message.suggestedNextAction
        self.modelID = modelID
        self.deliverySuccess = deliverySuccess
        self.userAction = userAction
        self.unitID = unitID
        self.strikeID = strikeID
    }
}
