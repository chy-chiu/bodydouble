import Foundation

public struct MonitoringEngineResult: Codable, Equatable, Sendable {
    public var event: ActivityEvent
    public var episode: DistractionEpisode?
    public var intervention: StoredIntervention?
    public var action: InterventionAction?
}

public struct MonitoringEngine: Sendable {
    public var ruleEngine: RuleEngine
    public var interventionPolicy: InterventionPolicy

    public init(ruleEngine: RuleEngine, interventionPolicy: InterventionPolicy = InterventionPolicy()) {
        self.ruleEngine = ruleEngine
        self.interventionPolicy = interventionPolicy
    }

    public func process(
        observation: ObservationMetadata,
        activeGoal: GoalContext?,
        activeEpisode: DistractionEpisode?,
        now: Date,
        recentClassifications: [ActivityEvent] = []
    ) -> MonitoringEngineResult {
        let classification = ruleEngine.classify(observation)
        return process(
            observation: observation,
            classification: classification,
            activeGoal: activeGoal,
            activeEpisode: activeEpisode,
            now: now,
            recentClassifications: recentClassifications
        )
    }

    public func process(
        observation: ObservationMetadata,
        classification rawClassification: ClassificationResult,
        activeGoal: GoalContext?,
        activeEpisode: DistractionEpisode?,
        now: Date,
        recentClassifications: [ActivityEvent] = []
    ) -> MonitoringEngineResult {
        let classification = ClassificationConfidencePolicy.accepted(
            rawClassification,
            observation: observation,
            recentEvents: recentClassifications
        )
        var episode = activeEpisode

        // Feed rules act instantly through the extension, browser policy and reminder card
        // (spec §7). They never open an episode or escalate through the v1 ladder.
        if ruleEngine.matchingRule(id: classification.matchedRuleID)?.instantBlock == true {
            let event = ActivityEvent(
                observation: observation,
                classification: classification,
                goalID: activeGoal?.id,
                episodeID: nil,
                createdAt: now
            )
            return MonitoringEngineResult(event: event, episode: activeEpisode, intervention: nil, action: nil)
        }

        if episode == nil, classification.state == .distracted {
            episode = DistractionEpisode(
                startedAt: observation.observedAt,
                confirmedAt: observation.observedAt,
                category: classification.category,
                triggerSource: classification.source,
                appBundleID: observation.appBundleID,
                browserTabID: observation.browserTabID,
                domain: observation.domain
            )
        }

        let event = ActivityEvent(
            observation: observation,
            classification: classification,
            goalID: activeGoal?.id,
            episodeID: episode?.id,
            createdAt: now
        )

        guard var episode else {
            return MonitoringEngineResult(event: event, episode: nil, intervention: nil, action: nil)
        }

        // An unresolved episode may remain open while return-to-task verification gathers
        // observations. It must never keep escalating from an unrelated foreground app.
        guard classification.state == .distracted else {
            return MonitoringEngineResult(event: event, episode: episode, intervention: nil, action: nil)
        }

        let matchedRule = ruleEngine.matchingRule(id: classification.matchedRuleID)
        let isReopening = isReopeningEpisode(
            episode,
            with: observation,
            recentClassifications: recentClassifications
        )
        if isReopening {
            episode.outcome = nil
            if observation.browserTabID != nil,
               episode.domain?.caseInsensitiveCompare(observation.domain ?? "") == .orderedSame {
                episode.browserTabID = observation.browserTabID
            }
        }
        guard let action = interventionPolicy.action(
            episode: episode,
            now: now,
            matchedRule: matchedRule,
            isReopening: isReopening
        ) else {
            return MonitoringEngineResult(event: event, episode: episode, intervention: nil, action: nil)
        }

        if action.shouldAttemptAppTermination {
            let decision = AppTerminationPolicy.decision(observation: observation, matchedRule: matchedRule)
            guard decision.allowed else {
                let downgraded = InterventionAction(stage: action.stage, surface: .modal)
                episode.highestInterventionStage = max(episode.highestInterventionStage, downgraded.stage)
                let message = InterventionMessage.fallback(activity: observation.appName, goal: activeGoal?.primaryGoal ?? "today's goal")
                let intervention = StoredIntervention(
                    episodeID: episode.id,
                    createdAt: now,
                    action: downgraded,
                    message: message,
                    deliverySuccess: true
                )
                return MonitoringEngineResult(event: event, episode: episode, intervention: intervention, action: downgraded)
            }
        }

        if action.shouldAttemptTabClosure {
            let decision = BrowserTabClosurePolicy.decision(
                episode: episode,
                currentTabID: observation.browserTabID,
                currentDomain: observation.domain,
                matchedRule: matchedRule
            )
            guard decision.allowed else {
                let downgraded = InterventionAction(stage: action.stage, surface: .modal)
                episode.highestInterventionStage = max(episode.highestInterventionStage, downgraded.stage)
                let message = InterventionMessage.fallback(activity: observation.appName, goal: activeGoal?.primaryGoal ?? "today's goal")
                let intervention = StoredIntervention(
                    episodeID: episode.id,
                    createdAt: now,
                    action: downgraded,
                    message: message,
                    deliverySuccess: true
                )
                return MonitoringEngineResult(event: event, episode: episode, intervention: intervention, action: downgraded)
            }
        }

        episode.highestInterventionStage = max(episode.highestInterventionStage, action.stage)
        let message = InterventionMessage.fallback(activity: observation.appName, goal: activeGoal?.primaryGoal ?? "today's goal")
        let intervention = StoredIntervention(
            episodeID: episode.id,
            createdAt: now,
            action: action,
            message: message,
            modelID: nil,
            deliverySuccess: true
        )
        return MonitoringEngineResult(event: event, episode: episode, intervention: intervention, action: action)
    }

    private func isReopeningEpisode(
        _ episode: DistractionEpisode,
        with observation: ObservationMetadata,
        recentClassifications: [ActivityEvent]
    ) -> Bool {
        guard episode.highestInterventionStage > 0,
              let last = recentClassifications
                .filter({ $0.episodeID == episode.id })
                .max(by: { $0.observedAt < $1.observedAt }),
              last.state != .distracted else { return false }

        if let domain = episode.domain {
            return observation.domain?.caseInsensitiveCompare(domain) == .orderedSame
        }
        if let bundleID = episode.appBundleID {
            return observation.appBundleID == bundleID
        }
        return false
    }
}
