import Foundation
import Testing
@testable import BodyDoubleCore

@Test func localJSONStorePersistsSnapshotWithUserOnlyPermissions() throws {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("BodyDoubleStoreTests-\(UUID().uuidString)", isDirectory: true)
    let url = directory.appendingPathComponent("store.json")

    let store = try LocalJSONStore(url: url)
    let goal = try GoalContext(localDate: "2026-07-18", primaryGoal: "Write a test")
    try store.update { snapshot in
        snapshot.goals.append(goal)
    }

    let reloaded = try LocalJSONStore(url: url)
    #expect(reloaded.read().goals == [goal])

    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    let permissions = attributes[.posixPermissions] as? NSNumber
    #expect(permissions?.intValue == 0o600)
}

@Test func monitoringEngineCreatesEpisodeAndInterventionForBlacklistedGame() throws {
    let now = Date()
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
        observedAt: now,
        appName: "Example Game",
        appBundleID: "com.example.game"
    )

    let result = engine.process(
        observation: observation,
        activeGoal: nil,
        activeEpisode: nil,
        now: now.addingTimeInterval(45)
    )

    #expect(result.event.state == .distracted)
    #expect(result.episode?.category == .game)
    #expect(result.action?.stage == 5)
    #expect(result.action?.shouldAttemptAppTermination == true)
    #expect(result.intervention?.episodeID == result.episode?.id)
}

@Test func unresolvedEpisodeDoesNotEscalateFromUnrelatedOnTaskActivity() throws {
    let now = Date()
    let rule = try Rule(type: .applicationAllowlist, pattern: "com.example.editor", matchMode: .exact, category: .work)
    let episode = DistractionEpisode(
        startedAt: now.addingTimeInterval(-600),
        confirmedAt: now.addingTimeInterval(-600),
        category: .game,
        triggerSource: .applicationRule,
        appBundleID: "com.example.game"
    )
    let result = MonitoringEngine(ruleEngine: RuleEngine(rules: [rule])).process(
        observation: ObservationMetadata(observedAt: now, appName: "Editor", appBundleID: "com.example.editor"),
        activeGoal: nil,
        activeEpisode: episode,
        now: now
    )

    #expect(result.event.state == .onTask)
    #expect(result.action == nil)
    #expect(result.intervention == nil)
}

@Test func protectedActivityEventRedactsSensitiveFields() throws {
    let rule = try Rule(
        type: .protectedDomain,
        pattern: "bank.example",
        matchMode: .exact
    )
    let engine = RuleEngine(rules: [rule])
    let observation = ObservationMetadata(
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        windowTitle: "Account",
        url: "https://bank.example/private",
        domain: "bank.example",
        pageTitle: "Private Account"
    )
    let classification = engine.classify(observation)
    let event = ActivityEvent(observation: observation, classification: classification)

    #expect(event.state == .protected)
    #expect(event.windowTitle == nil)
    #expect(event.url == nil)
    #expect(event.domain == nil)
    #expect(event.pageTitle == nil)
}

@Test func singleSubthresholdModelGameDoesNotCreateEpisode() {
    let now = Date()
    let observation = ObservationMetadata(observedAt: now, appName: "Unknown game", appBundleID: "unknown", processID: 8)
    let classification = ClassificationResult(
        state: .distracted,
        category: .game,
        confidence: 0.92,
        goalRelevance: 0,
        source: .model,
        reason: "Game visible."
    )
    let result = MonitoringEngine(
        ruleEngine: RuleEngine(rules: []),
        interventionPolicy: InterventionPolicy(thresholds: .shortenedTest)
    ).process(
        observation: observation,
        classification: classification,
        activeGoal: nil,
        activeEpisode: nil,
        now: now.addingTimeInterval(45)
    )

    #expect(result.event.state == .uncertain)
    #expect(result.episode == nil)
    #expect(result.action == nil)
}

@Test func repeatedModelGameCanCreateEpisodeButCannotAutoCloseWithoutRule() {
    let now = Date()
    let observation = ObservationMetadata(observedAt: now, appName: "Unknown game", appBundleID: "unknown", processID: 8)
    let classification = ClassificationResult(
        state: .distracted,
        category: .game,
        confidence: 0.92,
        goalRelevance: 0,
        source: .model,
        reason: "Game visible."
    )
    let earlierObservation = ObservationMetadata(
        observedAt: now.addingTimeInterval(-30),
        appName: "Unknown game",
        appBundleID: "unknown",
        processID: 8
    )
    let earlier = ActivityEvent(observation: earlierObservation, classification: classification)
    let result = MonitoringEngine(
        ruleEngine: RuleEngine(rules: []),
        interventionPolicy: InterventionPolicy(thresholds: .shortenedTest)
    ).process(
        observation: observation,
        classification: classification,
        activeGoal: nil,
        activeEpisode: nil,
        now: now.addingTimeInterval(45),
        recentClassifications: [earlier]
    )

    #expect(result.episode?.triggerSource == .model)
    #expect(result.action?.surface == .appTermination)
    #expect(result.action?.shouldAttemptAppTermination == false)
}

@Test func sequentialRejectedModelGameEvidenceCanConfirmTheNextSample() {
    let now = Date()
    let engine = MonitoringEngine(ruleEngine: RuleEngine(rules: []))
    let classification = ClassificationResult(
        state: .distracted,
        category: .game,
        confidence: 0.92,
        goalRelevance: 0,
        source: .model,
        reason: "Game visible."
    )
    let firstObservation = ObservationMetadata(
        observedAt: now,
        appName: "Unknown game",
        appBundleID: "unknown",
        processID: 8
    )
    let first = engine.process(
        observation: firstObservation,
        classification: classification,
        activeGoal: nil,
        activeEpisode: nil,
        now: now
    )
    let secondObservation = ObservationMetadata(
        observedAt: now.addingTimeInterval(30),
        appName: "Unknown game",
        appBundleID: "unknown",
        processID: 8
    )
    let second = engine.process(
        observation: secondObservation,
        classification: classification,
        activeGoal: nil,
        activeEpisode: nil,
        now: secondObservation.observedAt,
        recentClassifications: [first.event]
    )

    #expect(first.event.state == .uncertain)
    #expect(second.event.state == .distracted)
    #expect(second.episode != nil)
}

@Test func sequentialRejectedGeneralEvidenceCanBecomeSustained() {
    let now = Date()
    let engine = MonitoringEngine(ruleEngine: RuleEngine(rules: []))
    let classification = ClassificationResult(
        state: .distracted,
        category: .generalBrowsing,
        confidence: 0.9,
        goalRelevance: 0,
        source: .model,
        reason: "Unrelated browsing."
    )
    let firstObservation = ObservationMetadata(
        observedAt: now,
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        browserTabID: 4,
        domain: "example.com"
    )
    let first = engine.process(
        observation: firstObservation,
        classification: classification,
        activeGoal: nil,
        activeEpisode: nil,
        now: now
    )
    let secondObservation = ObservationMetadata(
        observedAt: now.addingTimeInterval(61),
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        browserTabID: 4,
        domain: "example.com"
    )
    let second = engine.process(
        observation: secondObservation,
        classification: classification,
        activeGoal: nil,
        activeEpisode: nil,
        now: secondObservation.observedAt,
        recentClassifications: [first.event]
    )

    #expect(first.event.state == .uncertain)
    #expect(second.event.state == .distracted)
    #expect(second.episode != nil)
}

@Test func generalModelDistractionRequiresSixtySecondsOfEvidence() {
    let now = Date()
    let classification = ClassificationResult(
        state: .distracted,
        category: .generalBrowsing,
        confidence: 0.9,
        goalRelevance: 0,
        source: .model,
        reason: "Unrelated browsing."
    )
    let oldObservation = ObservationMetadata(
        observedAt: now.addingTimeInterval(-61),
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        browserTabID: 4,
        domain: "example.com"
    )
    let currentObservation = ObservationMetadata(
        observedAt: now,
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        browserTabID: 4,
        domain: "example.com"
    )
    let earlier = ActivityEvent(observation: oldObservation, classification: classification)
    let result = MonitoringEngine(ruleEngine: RuleEngine(rules: [])).process(
        observation: currentObservation,
        classification: classification,
        activeGoal: nil,
        activeEpisode: nil,
        now: now,
        recentClassifications: [earlier]
    )

    #expect(result.event.state == .distracted)
    #expect(result.episode != nil)
}

@Test func nativeMessagingCodecRoundTripsChromeFrame() throws {
    let command = CloseTabCommand(commandID: "abc", tabID: 123, expectedDomain: "example.com")
    let frame = try NativeMessagingCodec.encodeChromeFrame(command)
    let length = frame.prefix(4).withUnsafeBytes { rawBuffer -> UInt32 in
        rawBuffer.load(as: UInt32.self).littleEndian
    }
    let payload = frame.dropFirst(4)

    #expect(length == payload.count)
    #expect(try NativeMessagingCodec.messageType(from: Data(payload)) == .closeTab)
    let decoded = try NativeMessagingCodec.decodeChromePayload(CloseTabCommand.self, from: Data(payload))
    #expect(decoded == command)
}
