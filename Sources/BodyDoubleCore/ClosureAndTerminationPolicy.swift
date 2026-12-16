import Foundation

public struct AppTerminationDecision: Codable, Equatable, Sendable {
    public var allowed: Bool
    public var forceAllowed: Bool
    public var reason: String
}

public enum AppTerminationPolicy {
    public static let protectedBundleIDFragments = [
        "com.apple.finder",
        "com.apple.systempreferences",
        "com.apple.systemsettings",
        "com.apple.terminal",
        "com.googlecode.iterm2",
        "com.apple.dt.xcode",
        "com.microsoft.vscode",
        "com.apple.TextEdit"
    ].map { $0.lowercased() }

    public static func decision(
        observation: ObservationMetadata,
        matchedRule: Rule?,
        bodyDoubleBundleID: String = "com.bodydouble.app"
    ) -> AppTerminationDecision {
        let bundleID = observation.appBundleID.lowercased()
        if bundleID == bodyDoubleBundleID.lowercased() {
            return AppTerminationDecision(allowed: false, forceAllowed: false, reason: "BodyDouble must never terminate itself.")
        }
        if protectedBundleIDFragments.contains(where: { bundleID.contains($0) }) {
            return AppTerminationDecision(allowed: false, forceAllowed: false, reason: "Protected system, terminal, IDE, or document software must not be terminated.")
        }
        guard let matchedRule else {
            return AppTerminationDecision(allowed: false, forceAllowed: false, reason: "No explicit application blacklist rule matched.")
        }
        guard matchedRule.type == .applicationBlacklist else {
            return AppTerminationDecision(allowed: false, forceAllowed: false, reason: "Only application blacklist rules can permit termination.")
        }
        guard matchedRule.autoClose else {
            return AppTerminationDecision(allowed: false, forceAllowed: false, reason: "The matched rule does not enable automatic closure.")
        }
        return AppTerminationDecision(
            allowed: true,
            forceAllowed: matchedRule.allowForcedTermination,
            reason: "Explicit auto-close application blacklist matched."
        )
    }
}

public struct BrowserTabClosureDecision: Codable, Equatable, Sendable {
    public var allowed: Bool
    public var reason: String
}

public enum BrowserTabClosurePolicy {
    public static func decision(
        episode: DistractionEpisode,
        currentTabID: Int?,
        currentDomain: String?,
        matchedRule: Rule?
    ) -> BrowserTabClosureDecision {
        guard let matchedRule else {
            return BrowserTabClosureDecision(allowed: false, reason: "No explicit blacklist rule matched.")
        }
        guard matchedRule.autoClose else {
            return BrowserTabClosureDecision(allowed: false, reason: "The matched rule does not enable automatic closure.")
        }
        guard matchedRule.type == .domainBlacklist || matchedRule.type == .urlKeywordBlacklist || matchedRule.type == .titleKeywordBlacklist else {
            return BrowserTabClosureDecision(allowed: false, reason: "Only explicit browser blacklist rules can close tabs.")
        }
        guard let episodeTabID = episode.browserTabID, episodeTabID == currentTabID else {
            return BrowserTabClosureDecision(allowed: false, reason: "The active tab no longer matches the episode tab ID.")
        }
        guard let currentDomain = currentDomain?.lowercased(), let expectedDomain = episode.domain?.lowercased() else {
            return BrowserTabClosureDecision(allowed: false, reason: "Missing current or expected domain.")
        }
        let sameDomain = currentDomain == expectedDomain || currentDomain.hasSuffix("." + expectedDomain)
        let stillMatchesRule = matchedRule.matches(ObservationMetadata(
            appName: "Vivaldi",
            appBundleID: "com.vivaldi.Vivaldi",
            browserTabID: currentTabID,
            domain: currentDomain
        ))
        guard sameDomain || stillMatchesRule else {
            return BrowserTabClosureDecision(allowed: false, reason: "The tab navigated away from the distracting domain or rule.")
        }
        return BrowserTabClosureDecision(allowed: true, reason: "The exact episode tab still matches the explicit auto-close blacklist.")
    }
}
