import Foundation
import Testing
@testable import BodyDoubleCore

@Test func hardDistractionEscalatesToAutoCloseOnlyWithExplicitRule() throws {
    let now = Date()
    let rule = try Rule(
        type: .applicationBlacklist,
        pattern: "com.example.game",
        matchMode: .exact,
        category: .game,
        autoClose: true
    )
    let episode = DistractionEpisode(
        startedAt: now,
        confirmedAt: now,
        category: .game,
        triggerSource: .applicationRule,
        appBundleID: "com.example.game"
    )
    let policy = InterventionPolicy(thresholds: .shortenedTest)

    let action = policy.action(
        episode: episode,
        now: now.addingTimeInterval(45),
        matchedRule: rule
    )

    #expect(action?.stage == 5)
    #expect(action?.surface == .appTermination)
    #expect(action?.shouldAttemptAppTermination == true)
}

@Test func hardDistractionDoesNotAutoCloseWithoutRulePermission() throws {
    let now = Date()
    let rule = try Rule(
        type: .applicationBlacklist,
        pattern: "com.example.game",
        matchMode: .exact,
        category: .game,
        autoClose: false
    )
    let episode = DistractionEpisode(
        startedAt: now,
        confirmedAt: now,
        category: .game,
        triggerSource: .applicationRule,
        appBundleID: "com.example.game"
    )
    let policy = InterventionPolicy(thresholds: .shortenedTest)

    let action = policy.action(
        episode: episode,
        now: now.addingTimeInterval(45),
        matchedRule: rule
    )

    #expect(action?.stage == 5)
    #expect(action?.shouldAttemptAppTermination == false)
}

@Test func generalDistractionNeverClosesWithoutHardPolicy() throws {
    let now = Date()
    let rule = try Rule(
        type: .domainBlacklist,
        pattern: "example.com",
        matchMode: .exact,
        category: .generalBrowsing,
        autoClose: true
    )
    let episode = DistractionEpisode(
        startedAt: now,
        confirmedAt: now,
        category: .generalBrowsing,
        triggerSource: .domainRule,
        browserTabID: 4,
        domain: "example.com"
    )
    let policy = InterventionPolicy(thresholds: .shortenedTest)

    let action = policy.action(
        episode: episode,
        now: now.addingTimeInterval(45),
        matchedRule: rule
    )

    #expect(action?.surface == .modal)
    #expect(action?.shouldAttemptTabClosure == false)
}

@Test func productiveOffTaskPromptAfterConfiguredDuration() {
    let policy = InterventionPolicy(thresholds: .shortenedTest)

    #expect(policy.productiveOffTaskAction(sustainedDuration: 9) == nil)
    #expect(policy.productiveOffTaskAction(sustainedDuration: 10)?.surface == .gentleNotification)
}
