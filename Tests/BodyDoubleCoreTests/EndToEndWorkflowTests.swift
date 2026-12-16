import Foundation
import Testing
@testable import BodyDoubleCore

@Test func shortenedWorkflowEscalatesClosesAndVerifiesReturn() throws {
    let start = Date()
    let rule = try Rule(
        type: .applicationBlacklist,
        pattern: "com.example.game",
        matchMode: .exact,
        category: .game,
        autoClose: true
    )
    let engine = MonitoringEngine(
        ruleEngine: RuleEngine(rules: [rule]),
        interventionPolicy: InterventionPolicy(thresholds: .shortenedTest)
    )
    let observation = ObservationMetadata(
        observedAt: start,
        appName: "Example Game",
        appBundleID: "com.example.game",
        processID: 99
    )

    var episode: DistractionEpisode?
    var surfaces: [InterventionSurface] = []
    for elapsed: TimeInterval in [0, 10, 20, 30, 40] {
        let result = engine.process(observation: observation, activeGoal: nil, activeEpisode: episode, now: start.addingTimeInterval(elapsed))
        episode = result.episode
        if let surface = result.action?.surface { surfaces.append(surface) }
    }

    #expect(surfaces == [.notification, .persistentNotification, .overlay, .modal, .appTermination])
    #expect(episode?.highestInterventionStage == 5)

    let returnStart = start.addingTimeInterval(41)
    let returnSamples = (0..<15).map { minute in
        ReturnObservation(
            observedAt: returnStart.addingTimeInterval(Double(minute) * 60),
            state: minute < 12 ? .onTask : .uncertain,
            category: .work
        )
    }
    let verification = ReturnVerifier.verify(observations: returnSamples, interventionAt: returnStart)
    #expect(verification.successful)
}

@Test func reopenedGameResumesAtHighestReachedStage() throws {
    let start = Date()
    let rule = try Rule(
        type: .applicationBlacklist,
        pattern: "com.example.game",
        matchMode: .exact,
        category: .game,
        autoClose: true
    )
    let engine = MonitoringEngine(
        ruleEngine: RuleEngine(rules: [rule]),
        interventionPolicy: InterventionPolicy(thresholds: .shortenedTest)
    )
    var episode = DistractionEpisode(
        startedAt: start,
        confirmedAt: start,
        category: .game,
        triggerSource: .applicationRule,
        appBundleID: "com.example.game",
        highestInterventionStage: 5,
        outcome: .appOrTabClosed
    )
    let workObservation = ObservationMetadata(
        observedAt: start.addingTimeInterval(45),
        appName: "Editor",
        appBundleID: "com.example.editor",
        processID: 10
    )
    let work = ActivityEvent(
        observation: workObservation,
        classification: ClassificationResult(
            state: .onTask,
            category: .work,
            confidence: 1,
            goalRelevance: 1,
            source: .applicationRule,
            reason: "Allowed editor."
        ),
        episodeID: episode.id
    )
    let reopenedObservation = ObservationMetadata(
        observedAt: start.addingTimeInterval(50),
        appName: "Example Game",
        appBundleID: "com.example.game",
        processID: 11
    )
    let result = engine.process(
        observation: reopenedObservation,
        activeGoal: nil,
        activeEpisode: episode,
        now: reopenedObservation.observedAt,
        recentClassifications: [work]
    )
    episode = try #require(result.episode)

    #expect(result.action?.stage == 5)
    #expect(result.action?.surface == .appTermination)
    #expect(result.action?.shouldAttemptAppTermination == true)
    #expect(episode.outcome == nil)
}

@Test func inferenceFreshnessRejectsChangedAppTabDomainAndOldResult() {
    let now = Date()
    let request = ObservationMetadata(
        observedAt: now,
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        processID: 7,
        browserTabID: 10,
        domain: "example.com"
    )
    let same = ObservationMetadata(
        observedAt: now,
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        processID: 7,
        browserTabID: 10,
        domain: "example.com"
    )
    var changedTab = same
    changedTab.browserTabID = 11
    var changedApp = same
    changedApp.appBundleID = "com.example.Editor"

    #expect(InferenceFreshnessPolicy.isFresh(requestedObservation: request, currentObservation: same, receivedAt: now.addingTimeInterval(10)))
    #expect(!InferenceFreshnessPolicy.isFresh(requestedObservation: request, currentObservation: changedTab, receivedAt: now.addingTimeInterval(10)))
    #expect(!InferenceFreshnessPolicy.isFresh(requestedObservation: request, currentObservation: changedApp, receivedAt: now.addingTimeInterval(10)))
    #expect(!InferenceFreshnessPolicy.isFresh(requestedObservation: request, currentObservation: same, receivedAt: now.addingTimeInterval(46)))
}

@Test func inferenceEndpointPolicyAllowsOnlyLoopbackHosts() {
    #expect(LocalEndpointPolicy.allows(URL(string: "http://127.0.0.1:8080/v1")!))
    #expect(LocalEndpointPolicy.allows(URL(string: "http://localhost:8080/v1")!))
    #expect(LocalEndpointPolicy.allows(URL(string: "https://[::1]:8080/v1")!))
    #expect(!LocalEndpointPolicy.allows(URL(string: "https://example.com/v1")!))
    #expect(!LocalEndpointPolicy.allows(URL(string: "http://0.0.0.0:8080/v1")!))
}
