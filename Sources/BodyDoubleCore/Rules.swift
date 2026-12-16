import Foundation

public enum RuleType: String, Codable, CaseIterable, Sendable {
    case applicationBlacklist = "APPLICATION_BLACKLIST"
    case domainBlacklist = "DOMAIN_BLACKLIST"
    case urlKeywordBlacklist = "URL_KEYWORD_BLACKLIST"
    case titleKeywordBlacklist = "TITLE_KEYWORD_BLACKLIST"
    case applicationAllowlist = "APPLICATION_ALLOWLIST"
    case domainAllowlist = "DOMAIN_ALLOWLIST"
    case protectedApplication = "PROTECTED_APPLICATION"
    case protectedDomain = "PROTECTED_DOMAIN"
}

public enum MatchMode: String, Codable, CaseIterable, Sendable {
    case exact
    case exactOrSubdomain = "exact_or_subdomain"
    case substring
    case regex
}

public struct Rule: Codable, Equatable, Sendable {
    public var id: UUID
    public var type: RuleType
    public var pattern: String
    public var matchMode: MatchMode
    public var category: ActivityCategory
    public var enabled: Bool
    public var autoClose: Bool
    public var allowForcedTermination: Bool
    /// Feed rule: acts the instant it matches (extension tab close, reminder card), never via the escalation ladder.
    public var instantBlock: Bool
    public var createdAt: Date

    public init(
        id: UUID = UUID(),
        type: RuleType,
        pattern: String,
        matchMode: MatchMode,
        category: ActivityCategory = .other,
        enabled: Bool = true,
        autoClose: Bool = false,
        allowForcedTermination: Bool = false,
        instantBlock: Bool = false,
        createdAt: Date = Date()
    ) throws {
        if matchMode == .regex {
            _ = try NSRegularExpression(pattern: pattern)
        }
        self.id = id
        self.type = type
        self.pattern = pattern
        self.matchMode = matchMode
        self.category = category
        self.enabled = enabled
        self.autoClose = autoClose
        self.allowForcedTermination = allowForcedTermination
        self.instantBlock = instantBlock
        self.createdAt = createdAt
    }

    public func matches(_ observation: ObservationMetadata) -> Bool {
        guard enabled else { return false }
        switch type {
        case .applicationBlacklist, .applicationAllowlist, .protectedApplication:
            return match(value: observation.appBundleID, pattern: pattern, mode: matchMode)
                || match(value: observation.appName, pattern: pattern, mode: matchMode)
        case .domainBlacklist, .domainAllowlist, .protectedDomain:
            guard let domain = observation.domain else { return false }
            return match(value: domain, pattern: pattern, mode: matchMode)
        case .urlKeywordBlacklist:
            guard let url = observation.url else { return false }
            return match(value: url, pattern: pattern, mode: matchMode)
        case .titleKeywordBlacklist:
            let title = observation.pageTitle ?? observation.windowTitle
            guard let title else { return false }
            return match(value: title, pattern: pattern, mode: matchMode)
        }
    }

    private func match(value: String, pattern: String, mode: MatchMode) -> Bool {
        let value = value.lowercased()
        let pattern = pattern.lowercased()
        switch mode {
        case .exact:
            return value == pattern
        case .exactOrSubdomain:
            return value == pattern || value.hasSuffix("." + pattern)
        case .substring:
            return value.localizedCaseInsensitiveContains(pattern)
        case .regex:
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return false
            }
            let range = NSRange(value.startIndex..<value.endIndex, in: value)
            return regex.firstMatch(in: value, range: range) != nil
        }
    }
}

public struct RuleEngine: Sendable {
    public var rules: [Rule]
    public var idleThreshold: TimeInterval

    public init(rules: [Rule], idleThreshold: TimeInterval = 300) {
        self.rules = rules
        self.idleThreshold = idleThreshold
    }

    public func classify(_ observation: ObservationMetadata) -> ClassificationResult {
        if observation.paused {
            return ClassificationResult(
                state: .breakTime,
                category: .other,
                confidence: 1,
                goalRelevance: 0,
                source: .monitoringState,
                reason: "Monitoring is paused."
            )
        }

        if observation.idleSeconds >= idleThreshold {
            return ClassificationResult(
                state: .idle,
                category: .other,
                confidence: 1,
                goalRelevance: 0,
                source: .monitoringState,
                reason: "Input idle threshold was reached."
            )
        }

        if let match = firstMatch(types: [.protectedApplication, .protectedDomain], observation: observation) {
            return ClassificationResult(
                state: .protected,
                category: .other,
                confidence: 1,
                goalRelevance: 0,
                source: .protectedRule,
                reason: "A protected context matched; content observation is skipped.",
                matchedRuleID: match.id
            )
        }

        if let match = firstMatch(types: [.applicationAllowlist, .domainAllowlist], observation: observation) {
            return ClassificationResult(
                state: .onTask,
                category: match.category == .other ? .work : match.category,
                confidence: 1,
                goalRelevance: 1,
                source: .allowlistRule,
                reason: "An explicit allowlist rule matched.",
                matchedRuleID: match.id
            )
        }

        if let match = firstMatch(types: [.applicationBlacklist], observation: observation) {
            return distracted(match: match, source: .applicationRule, reason: "A user-blacklisted application is foregrounded during monitoring.")
        }

        if let match = firstMatch(types: [.domainBlacklist], observation: observation) {
            return distracted(match: match, source: .domainRule, reason: "A user-blacklisted domain is active during monitoring.")
        }

        if let match = firstMatch(types: [.urlKeywordBlacklist, .titleKeywordBlacklist], observation: observation) {
            return distracted(match: match, source: .keywordRule, reason: "A user-blacklisted URL or title keyword matched.")
        }

        if let heuristic = metadataHeuristic(observation) {
            return heuristic
        }

        return ClassificationResult(
            state: .uncertain,
            category: .other,
            confidence: 0,
            goalRelevance: 0,
            source: .fallback,
            reason: "No deterministic rule or metadata heuristic matched."
        )
    }

    public func matchingRule(id: UUID?) -> Rule? {
        guard let id else { return nil }
        return rules.first { $0.id == id }
    }

    private func firstMatch(types: [RuleType], observation: ObservationMetadata) -> Rule? {
        rules.first { types.contains($0.type) && $0.matches(observation) }
    }

    private func distracted(match: Rule, source: ClassificationSource, reason: String) -> ClassificationResult {
        ClassificationResult(
            state: .distracted,
            category: match.category,
            confidence: 1,
            goalRelevance: 0,
            source: source,
            reason: reason,
            sensitiveContentDetected: match.category == .porn,
            matchedRuleID: match.id
        )
    }

    private func metadataHeuristic(_ observation: ObservationMetadata) -> ClassificationResult? {
        let bundle = observation.appBundleID.lowercased()
        let domain = observation.domain?.lowercased() ?? ""
        if bundle == "com.apple.loginwindow" || bundle == "com.apple.screensaver.engine" {
            return ClassificationResult(
                state: .idle,
                category: .other,
                confidence: 1,
                goalRelevance: 0,
                source: .metadataHeuristic,
                reason: "The screen is locked."
            )
        }
        if bundle.hasPrefix("dev.bodydouble") || bundle.hasPrefix("com.bodydouble") {
            return ClassificationResult(
                state: .productiveOffTask,
                category: .system,
                confidence: 0.9,
                goalRelevance: 0.3,
                source: .metadataHeuristic,
                reason: "BodyDouble itself (planning, check-ins, dashboard)."
            )
        }
        if bundle.contains("finder") || bundle.contains("systemsettings") {
            return ClassificationResult(
                state: .productiveOffTask,
                category: .system,
                confidence: 0.65,
                goalRelevance: 0.2,
                source: .metadataHeuristic,
                reason: "System navigation is usually brief and not enough evidence for distraction."
            )
        }
        if ["youtube.com", "netflix.com", "twitch.tv"].contains(where: { domain == $0 || domain.hasSuffix("." + $0) }) {
            return ClassificationResult(
                state: .distracted,
                category: domain.contains("youtube") ? .video : .video,
                confidence: 0.8,
                goalRelevance: 0,
                source: .metadataHeuristic,
                reason: "A common entertainment video domain is active."
            )
        }
        return nil
    }
}
