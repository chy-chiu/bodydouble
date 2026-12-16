import Foundation
import Testing
@testable import BodyDoubleCore

@Test func terminationPolicyRejectsSystemAndDeveloperAppsEvenWithRule() throws {
    let rule = try Rule(
        type: .applicationBlacklist,
        pattern: "com.apple.Terminal",
        matchMode: .exact,
        category: .game,
        autoClose: true,
        allowForcedTermination: true
    )
    let observation = ObservationMetadata(appName: "Terminal", appBundleID: "com.apple.Terminal")

    let decision = AppTerminationPolicy.decision(observation: observation, matchedRule: rule)

    #expect(!decision.allowed)
    #expect(!decision.forceAllowed)
}

@Test func terminationPolicyRequiresExplicitAutoCloseApplicationBlacklist() throws {
    let domainRule = try Rule(
        type: .domainBlacklist,
        pattern: "example.com",
        matchMode: .exact,
        category: .game,
        autoClose: true
    )
    let observation = ObservationMetadata(appName: "Game", appBundleID: "com.example.game")

    let wrongRuleDecision = AppTerminationPolicy.decision(observation: observation, matchedRule: domainRule)
    let missingRuleDecision = AppTerminationPolicy.decision(observation: observation, matchedRule: nil)

    #expect(!wrongRuleDecision.allowed)
    #expect(!missingRuleDecision.allowed)
}

@Test func terminationPolicyAllowsExplicitGameRule() throws {
    let rule = try Rule(
        type: .applicationBlacklist,
        pattern: "com.example.game",
        matchMode: .exact,
        category: .game,
        autoClose: true,
        allowForcedTermination: true
    )
    let observation = ObservationMetadata(appName: "Game", appBundleID: "com.example.game")

    let decision = AppTerminationPolicy.decision(observation: observation, matchedRule: rule)

    #expect(decision.allowed)
    #expect(decision.forceAllowed)
}

@Test func browserTabClosureRequiresExactEpisodeTab() throws {
    let rule = try Rule(
        type: .domainBlacklist,
        pattern: "example.com",
        matchMode: .exactOrSubdomain,
        category: .porn,
        autoClose: true
    )
    let episode = DistractionEpisode(
        startedAt: Date(),
        confirmedAt: Date(),
        category: .porn,
        triggerSource: .domainRule,
        browserTabID: 123,
        domain: "example.com"
    )

    let decision = BrowserTabClosurePolicy.decision(
        episode: episode,
        currentTabID: 999,
        currentDomain: "example.com",
        matchedRule: rule
    )

    #expect(!decision.allowed)
}

@Test func browserTabClosureRejectsNavigatedAwayTab() throws {
    let rule = try Rule(
        type: .domainBlacklist,
        pattern: "example.com",
        matchMode: .exactOrSubdomain,
        category: .porn,
        autoClose: true
    )
    let episode = DistractionEpisode(
        startedAt: Date(),
        confirmedAt: Date(),
        category: .porn,
        triggerSource: .domainRule,
        browserTabID: 123,
        domain: "example.com"
    )

    let decision = BrowserTabClosurePolicy.decision(
        episode: episode,
        currentTabID: 123,
        currentDomain: "work.example.org",
        matchedRule: rule
    )

    #expect(!decision.allowed)
}

@Test func browserTabClosureAllowsSameEpisodeDomain() throws {
    let rule = try Rule(
        type: .domainBlacklist,
        pattern: "example.com",
        matchMode: .exactOrSubdomain,
        category: .porn,
        autoClose: true
    )
    let episode = DistractionEpisode(
        startedAt: Date(),
        confirmedAt: Date(),
        category: .porn,
        triggerSource: .domainRule,
        browserTabID: 123,
        domain: "example.com"
    )

    let decision = BrowserTabClosurePolicy.decision(
        episode: episode,
        currentTabID: 123,
        currentDomain: "media.example.com",
        matchedRule: rule
    )

    #expect(decision.allowed)
}

@Test func monitoringEngineDowngradesUnsafeTerminationToModal() throws {
    let now = Date()
    let rule = try Rule(
        type: .applicationBlacklist,
        pattern: "com.apple.Terminal",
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
        appName: "Terminal",
        appBundleID: "com.apple.Terminal"
    )

    let result = engine.process(
        observation: observation,
        activeGoal: nil,
        activeEpisode: nil,
        now: now.addingTimeInterval(45)
    )

    #expect(result.action?.surface == .modal)
    #expect(result.action?.shouldAttemptAppTermination == false)
}
