import Foundation

public struct ClassificationConfidenceThresholds: Equatable, Sendable {
    public var hardSingleObservation: Double
    public var hardRepeatedObservation: Double
    public var hardRepeatWindow: TimeInterval
    public var generalDistraction: Double
    public var generalSustainedDuration: TimeInterval
    public var onTask: Double

    public init(
        hardSingleObservation: Double = 0.95,
        hardRepeatedObservation: Double = 0.85,
        hardRepeatWindow: TimeInterval = 45,
        generalDistraction: Double = 0.80,
        generalSustainedDuration: TimeInterval = 60,
        onTask: Double = 0.70
    ) {
        self.hardSingleObservation = hardSingleObservation
        self.hardRepeatedObservation = hardRepeatedObservation
        self.hardRepeatWindow = hardRepeatWindow
        self.generalDistraction = generalDistraction
        self.generalSustainedDuration = generalSustainedDuration
        self.onTask = onTask
    }
}

public enum ClassificationConfidencePolicy {
    private static let hardAwaitingReason = "Model-only game/porn evidence is awaiting a >=0.95 result or repeated >=0.85 confirmation."
    private static let generalAwaitingReason = "General model distraction requires at least 60 seconds of sustained evidence."

    public static func accepted(
        _ classification: ClassificationResult,
        observation: ObservationMetadata,
        recentEvents: [ActivityEvent],
        thresholds: ClassificationConfidenceThresholds = ClassificationConfidenceThresholds()
    ) -> ClassificationResult {
        guard classification.source == .model else { return classification }

        switch classification.state {
        case .distracted where classification.category == .game || classification.category == .porn:
            if classification.confidence >= thresholds.hardSingleObservation { return classification }
            let repeated = matchingRecentEvents(
                observation: observation,
                category: classification.category,
                minimumConfidence: thresholds.hardRepeatedObservation,
                within: thresholds.hardRepeatWindow,
                recentEvents: recentEvents
            )
            if classification.confidence >= thresholds.hardRepeatedObservation, !repeated.isEmpty {
                return classification
            }
            return uncertain(
                from: classification,
                reason: hardAwaitingReason
            )

        case .distracted:
            guard classification.confidence >= thresholds.generalDistraction else {
                return uncertain(from: classification, reason: "Model distraction confidence is below the 0.80 threshold.")
            }
            let recent = matchingRecentEvents(
                observation: observation,
                category: classification.category,
                minimumConfidence: thresholds.generalDistraction,
                within: max(180, thresholds.generalSustainedDuration * 2),
                recentEvents: recentEvents
            )
            guard let earliest = recent.map(\.observedAt).min(),
                  observation.observedAt.timeIntervalSince(earliest) >= thresholds.generalSustainedDuration else {
                return uncertain(from: classification, reason: generalAwaitingReason)
            }
            return classification

        case .onTask, .productiveOffTask:
            guard classification.confidence >= thresholds.onTask else {
                return uncertain(from: classification, reason: "Model work classification confidence is below the 0.70 threshold.")
            }
            return classification

        case .uncertain:
            return classification

        case .breakTime, .idle, .protected:
            return uncertain(from: classification, reason: "Pause, idle, and protected states require deterministic local evidence.")
        }
    }

    private static func matchingRecentEvents(
        observation: ObservationMetadata,
        category: ActivityCategory,
        minimumConfidence: Double,
        within window: TimeInterval,
        recentEvents: [ActivityEvent]
    ) -> [ActivityEvent] {
        recentEvents.filter { event in
            let age = observation.observedAt.timeIntervalSince(event.observedAt)
            return age >= 0
                && age <= window
                && event.classificationSource == .model
                && isPendingOrAcceptedDistraction(event)
                && event.category == category
                && event.confidence >= minimumConfidence
                && sameContext(event: event, observation: observation)
        }
    }

    private static func isPendingOrAcceptedDistraction(_ event: ActivityEvent) -> Bool {
        event.state == .distracted
            || (event.state == .uncertain
                && (event.reason == hardAwaitingReason || event.reason == generalAwaitingReason))
    }

    private static func sameContext(event: ActivityEvent, observation: ObservationMetadata) -> Bool {
        guard event.appBundleID == observation.appBundleID else { return false }
        if let tabID = observation.browserTabID { return event.browserTabID == tabID }
        if let domain = observation.domain { return event.domain?.lowercased() == domain.lowercased() }
        return true
    }

    private static func uncertain(from classification: ClassificationResult, reason: String) -> ClassificationResult {
        ClassificationResult(
            state: .uncertain,
            category: classification.category,
            confidence: classification.confidence,
            goalRelevance: classification.goalRelevance,
            source: classification.source,
            reason: reason,
            visibleActivitySummary: classification.visibleActivitySummary,
            sensitiveContentDetected: classification.sensitiveContentDetected
        )
    }
}
