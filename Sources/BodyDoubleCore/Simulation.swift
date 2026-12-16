import Foundation

public struct DeterministicMonitor: Sendable {
    public var ruleEngine: RuleEngine

    public init(ruleEngine: RuleEngine) {
        self.ruleEngine = ruleEngine
    }

    public func classify(_ observation: ObservationMetadata) -> ClassificationResult {
        ruleEngine.classify(observation)
    }

    public func startEpisodeIfNeeded(
        observation: ObservationMetadata,
        classification: ClassificationResult
    ) -> DistractionEpisode? {
        guard classification.state == .distracted else { return nil }
        return DistractionEpisode(
            startedAt: observation.observedAt,
            confirmedAt: observation.observedAt,
            category: classification.category,
            triggerSource: classification.source,
            appBundleID: observation.appBundleID,
            browserTabID: observation.browserTabID,
            domain: observation.domain
        )
    }
}
