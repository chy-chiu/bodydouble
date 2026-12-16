import Foundation
import Testing
@testable import BodyDoubleCore

@Test func protectedRuleTakesPrecedenceOverBlacklist() throws {
    let protected = try Rule(
        type: .protectedDomain,
        pattern: "example.com",
        matchMode: .exactOrSubdomain
    )
    let blacklisted = try Rule(
        type: .domainBlacklist,
        pattern: "example.com",
        matchMode: .exactOrSubdomain,
        category: .video,
        autoClose: true
    )
    let engine = RuleEngine(rules: [blacklisted, protected])
    let observation = ObservationMetadata(
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        domain: "media.example.com"
    )

    let result = engine.classify(observation)

    #expect(result.state == .protected)
    #expect(result.source == .protectedRule)
}

@Test func allowlistPrecedesBlacklistAfterProtection() throws {
    let allow = try Rule(
        type: .domainAllowlist,
        pattern: "docs.example.com",
        matchMode: .exact,
        category: .work
    )
    let blacklisted = try Rule(
        type: .domainBlacklist,
        pattern: "example.com",
        matchMode: .exactOrSubdomain,
        category: .generalBrowsing,
        autoClose: true
    )
    let engine = RuleEngine(rules: [blacklisted, allow])
    let observation = ObservationMetadata(
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        domain: "docs.example.com"
    )

    let result = engine.classify(observation)

    #expect(result.state == .onTask)
    #expect(result.source == .allowlistRule)
}

@Test func keywordMatchingIsCaseInsensitive() throws {
    let keyword = try Rule(
        type: .titleKeywordBlacklist,
        pattern: "MANGA",
        matchMode: .substring,
        category: .manga
    )
    let engine = RuleEngine(rules: [keyword])
    let observation = ObservationMetadata(
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        pageTitle: "latest manga chapter"
    )

    let result = engine.classify(observation)

    #expect(result.state == .distracted)
    #expect(result.category == .manga)
}

@Test func invalidRegexIsRejected() {
    #expect(throws: Error.self) {
        _ = try Rule(type: .urlKeywordBlacklist, pattern: "[", matchMode: .regex)
    }
}

@Test func idleOverridesRules() throws {
    let blacklisted = try Rule(
        type: .applicationBlacklist,
        pattern: "com.example.game",
        matchMode: .exact,
        category: .game,
        autoClose: true
    )
    let engine = RuleEngine(rules: [blacklisted], idleThreshold: 60)
    let observation = ObservationMetadata(
        appName: "Example Game",
        appBundleID: "com.example.game",
        idleSeconds: 120
    )

    let result = engine.classify(observation)

    #expect(result.state == .idle)
    #expect(result.source == .monitoringState)
}
