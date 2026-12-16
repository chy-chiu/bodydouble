import Foundation

// MARK: - Day state (spec §4.1)

public enum DayState: String, Codable, CaseIterable, Sendable {
    case off
    case planning
    case unit
    case breakTime = "break"
    case gap
    case paused

    /// Feed rules close tabs and raise cards.
    public var blocksFeeds: Bool {
        switch self {
        case .planning, .unit, .breakTime, .gap: true
        case .off, .paused: false
        }
    }

    /// Browsers other than Vivaldi are hidden, then quit.
    public var blocksOtherBrowsers: Bool {
        switch self {
        case .unit, .breakTime: true
        case .off, .planning, .gap, .paused: false
        }
    }

    /// Feed attempts count as strikes against the active unit.
    public var countsStrikes: Bool { self == .unit }
}

public enum DayStateResolver {
    /// R1 resolver, used until planning and units exist (spec §20): "monitoring on with a goal set" is `unit`.
    public static func resolveR1(
        monitoringPaused: Bool,
        hasGoal: Bool,
        monitoringWindowActive: Bool
    ) -> DayState {
        if monitoringPaused { return .paused }
        guard monitoringWindowActive else { return .off }
        return hasGoal ? .unit : .gap
    }
}

// MARK: - Defaults (spec §7.1, §7.2, §7.3, §8)

public enum FeedBlockingDefaults {
    public static let feedDomains = ["reddit.com", "news.ycombinator.com", "x.com", "twitter.com"]

    public static let listingPatterns = [
        "/", "/r/[^/]+/?", "/news", "/newest", "/front", "/home", "/explore", "/notifications"
    ]

    public static let offLimitsBrowserBundleIDs = [
        "com.apple.Safari", "com.apple.SafariTechnologyPreview",
        "com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta",
        "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.brave.Browser", "com.microsoft.edgemac", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition", "com.operasoftware.Opera",
        "app.zen-browser.zen", "org.chromium.Chromium"
    ]

    public static let messagingDomains = ["messenger.com"]

    public static let vivaldiBundleID = "com.vivaldi.Vivaldi"

    public static func feedRules(createdAt: Date = Date()) -> [Rule] {
        feedDomains.compactMap {
            try? Rule(
                type: .domainBlacklist,
                pattern: $0,
                matchMode: .exactOrSubdomain,
                category: .socialMedia,
                instantBlock: true,
                createdAt: createdAt
            )
        }
    }

    public static func isVivaldi(_ bundleID: String) -> Bool {
        bundleID.lowercased().hasPrefix("com.vivaldi.")
    }
}

extension Rule {
    /// A feed rule is an enabled instant-block rule that can be checked against a browser URL.
    public var isFeedRule: Bool {
        instantBlock && (type == .domainBlacklist || type == .urlKeywordBlacklist)
    }
}

// MARK: - Enforcement state pushed to the extension (spec §14)

public struct EnforcementFeedRule: Codable, Equatable, Sendable {
    public var id: String
    public var pattern: String
    public var matchMode: String
    /// `domain` matches the hostname; `url` matches the full URL.
    public var target: String

    enum CodingKeys: String, CodingKey {
        case id, pattern, target
        case matchMode = "match_mode"
    }
}

public struct EnforcementStateMessage: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var active: Bool
    public var dayState: DayState
    public var enforcementUntil: Date
    public var feedRules: [EnforcementFeedRule]
    public var listingPatterns: [String]
    public var allowedDomains: [String]

    public init(
        active: Bool,
        dayState: DayState,
        enforcementUntil: Date,
        feedRules: [EnforcementFeedRule],
        listingPatterns: [String],
        allowedDomains: [String]
    ) {
        self.type = NativeMessageType.enforcementState.rawValue
        self.protocolVersion = 1
        self.active = active
        self.dayState = dayState
        self.enforcementUntil = enforcementUntil
        self.feedRules = feedRules
        self.listingPatterns = listingPatterns
        self.allowedDomains = allowedDomains
    }

    enum CodingKeys: String, CodingKey {
        case type, active
        case protocolVersion = "protocol_version"
        case dayState = "day_state"
        case enforcementUntil = "enforcement_until"
        case feedRules = "feed_rules"
        case listingPatterns = "listing_patterns"
        case allowedDomains = "allowed_domains"
    }

    /// Builds the state the extension caches. `workingDayEnd` is when enforcement stops if the
    /// app goes silent: fail-closed during the working day, fail-open after it (spec §7.2).
    public static func make(
        dayState: DayState,
        rules: [Rule],
        now: Date,
        workingDayEnd: Date?,
        listingPatterns: [String] = FeedBlockingDefaults.listingPatterns,
        allowedDomains: [String] = []
    ) -> EnforcementStateMessage {
        let active = dayState.blocksFeeds
        let feedRules = rules.filter { $0.enabled && $0.isFeedRule }.map {
            EnforcementFeedRule(
                id: $0.id.uuidString,
                pattern: $0.pattern.lowercased(),
                matchMode: $0.matchMode.rawValue,
                target: $0.type == .domainBlacklist ? "domain" : "url"
            )
        }
        let until: Date
        if active {
            let endOfDay = Calendar.current.startOfDay(for: now).addingTimeInterval(24 * 60 * 60)
            until = max(workingDayEnd ?? endOfDay, now.addingTimeInterval(60))
        } else {
            until = now
        }
        return EnforcementStateMessage(
            active: active,
            dayState: dayState,
            enforcementUntil: until,
            feedRules: feedRules,
            listingPatterns: listingPatterns,
            allowedDomains: allowedDomains
        )
    }
}

// MARK: - Off-limits browsers (spec §7.3)

public enum BrowserEnforcementAction: String, Codable, Sendable {
    case none
    case hide
    case terminate
}

public enum OffLimitsBrowserPolicy {
    /// - Parameter priorAttemptsThisUnit: off-limits browser activations already handled in this unit.
    public static func decide(
        bundleID: String,
        dayState: DayState,
        offLimitsBundleIDs: [String],
        allowedApps: [String],
        ownBundleID: String?,
        priorAttemptsThisUnit: Int
    ) -> BrowserEnforcementAction {
        let id = bundleID.lowercased()
        guard dayState.blocksOtherBrowsers,
              !FeedBlockingDefaults.isVivaldi(id),
              id != ownBundleID?.lowercased(),
              offLimitsBundleIDs.contains(where: { $0.lowercased() == id }),
              !allowedApps.contains(where: { $0.lowercased() == id }) else { return .none }
        return priorAttemptsThisUnit == 0 ? .hide : .terminate
    }
}

// MARK: - Strikes (spec §7.6)

public enum StrikeSource: String, Codable, Sendable {
    case extensionBlock = "extension"
    case browserApp = "browser_app"
    case title
    case vision
}

public enum StrikeOutcome: String, Codable, Sendable {
    case returned
    case dismissed
    case blocker
}

public struct Strike: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var unitID: UUID
    public var at: Date
    public var source: StrikeSource
    public var target: String
    public var ruleID: UUID?
    public var strikeNumber: Int
    public var cardShownAt: Date?
    public var returnedAt: Date?
    public var timeToReturnSeconds: TimeInterval?
    public var outcome: StrikeOutcome?

    public init(
        id: UUID = UUID(),
        unitID: UUID,
        at: Date,
        source: StrikeSource,
        target: String,
        ruleID: UUID? = nil,
        strikeNumber: Int,
        cardShownAt: Date? = nil,
        returnedAt: Date? = nil,
        timeToReturnSeconds: TimeInterval? = nil,
        outcome: StrikeOutcome? = nil
    ) {
        self.id = id
        self.unitID = unitID
        self.at = at
        self.source = source
        self.target = target.lowercased()
        self.ruleID = ruleID
        self.strikeNumber = strikeNumber
        self.cardShownAt = cardShownAt
        self.returnedAt = returnedAt
        self.timeToReturnSeconds = timeToReturnSeconds
        self.outcome = outcome
    }

    /// Records the first return after the card appeared. Later returns do not overwrite it.
    public mutating func recordReturn(at date: Date) {
        guard returnedAt == nil, let shown = cardShownAt, date >= shown else { return }
        returnedAt = date
        timeToReturnSeconds = date.timeIntervalSince(shown)
    }
}

public enum StrikeCardKind: String, Codable, Sendable {
    case roast
    case blocker
}

public enum StrikePolicy {
    public static let blockerThreshold = 3
    /// One user action can produce two signals (extension close plus app sample); merge them.
    public static let duplicateWindow: TimeInterval = 5
    /// R1 pseudo-unit: without planned units, strikes reset after this much time.
    public static let pseudoUnitLength: TimeInterval = 60 * 60

    public static func isDuplicate(target: String, at: Date, recent: [Strike]) -> Bool {
        let target = target.lowercased()
        return recent.contains { $0.target == target && abs(at.timeIntervalSince($0.at)) < duplicateWindow }
    }

    public static func strikesInUnit(_ strikes: [Strike], unitID: UUID, unitStartedAt: Date) -> [Strike] {
        strikes.filter { $0.unitID == unitID && $0.at >= unitStartedAt }
    }

    public static func nextStrikeNumber(_ strikes: [Strike], unitID: UUID, unitStartedAt: Date) -> Int {
        strikesInUnit(strikes, unitID: unitID, unitStartedAt: unitStartedAt).count + 1
    }

    public static func cardKind(strikeNumber: Int) -> StrikeCardKind {
        strikeNumber >= blockerThreshold ? .blocker : .roast
    }

    /// Off-limits browser activations already in this unit, for hide-then-terminate.
    public static func priorBrowserAttempts(_ strikes: [Strike], unitID: UUID, unitStartedAt: Date) -> Int {
        strikesInUnit(strikes, unitID: unitID, unitStartedAt: unitStartedAt).filter { $0.source == .browserApp }.count
    }

    /// R1: the pseudo-unit started at the later of the goal being set and one pseudo-unit length ago.
    public static func pseudoUnitStart(goalSetAt: Date?, now: Date) -> Date {
        max(goalSetAt ?? .distantPast, now.addingTimeInterval(-pseudoUnitLength))
    }
}

// MARK: - Where you left off (spec §5, §7.5)

public struct WorkContext: Codable, Equatable, Sendable {
    public var appBundleID: String
    public var appName: String
    public var processID: Int32
    public var windowTitle: String?
    public var browserTabID: Int?
    public var browserWindowID: Int?
    public var url: String?
    public var domain: String?
    public var pageTitle: String?
    public var at: Date
    /// True when the observation classified `on_task`; false for the neutral fallback.
    public var onTask: Bool

    public init(
        appBundleID: String,
        appName: String,
        processID: Int32 = 0,
        windowTitle: String? = nil,
        browserTabID: Int? = nil,
        browserWindowID: Int? = nil,
        url: String? = nil,
        domain: String? = nil,
        pageTitle: String? = nil,
        at: Date,
        onTask: Bool
    ) {
        self.appBundleID = appBundleID
        self.appName = appName
        self.processID = processID
        self.windowTitle = windowTitle
        self.browserTabID = browserTabID
        self.browserWindowID = browserWindowID
        self.url = url
        self.domain = domain
        self.pageTitle = pageTitle
        self.at = at
        self.onTask = onTask
    }

    public var isBrowserTab: Bool { browserTabID != nil && FeedBlockingDefaults.isVivaldi(appBundleID) }

    /// "VS Code — paper.tex (2 min ago)"
    public func displayText(now: Date) -> String {
        let detail = isBrowserTab ? (pageTitle ?? domain) : windowTitle
        let base = [appName, detail].compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " — ")
        let minutes = Int(now.timeIntervalSince(at) / 60)
        let ago = minutes < 1 ? "just now" : "\(minutes) min ago"
        return "\(base) (\(ago))"
    }
}

/// Tracks the last on-task context, with a neutral fallback so "Back to it" works before
/// allowlist rules or the vision model have ever produced an `on_task` result.
public struct WorkContextTracker: Codable, Equatable, Sendable {
    public var lastOnTask: WorkContext?
    public var lastNeutral: WorkContext?

    public init(lastOnTask: WorkContext? = nil, lastNeutral: WorkContext? = nil) {
        self.lastOnTask = lastOnTask
        self.lastNeutral = lastNeutral
    }

    /// On-task context wins when it is recent enough; otherwise the most recent neutral one.
    public func best(now: Date, onTaskMaxAge: TimeInterval = 2 * 60 * 60) -> WorkContext? {
        if let onTask = lastOnTask, now.timeIntervalSince(onTask.at) <= onTaskMaxAge {
            return onTask
        }
        return lastNeutral ?? lastOnTask
    }

    public mutating func observe(
        event: ActivityEvent,
        browserWindowID: Int?,
        isFeed: Bool,
        isOffLimitsBrowser: Bool,
        ownBundleID: String?
    ) {
        let bundle = event.appBundleID.lowercased()
        guard bundle != ownBundleID?.lowercased(),
              bundle != "unknown",
              !isFeed,
              !isOffLimitsBrowser else { return }
        let context = WorkContext(
            appBundleID: event.appBundleID,
            appName: event.appName,
            processID: event.processID,
            windowTitle: event.windowTitle,
            browserTabID: event.browserTabID,
            browserWindowID: browserWindowID,
            url: event.url,
            domain: event.domain,
            pageTitle: event.pageTitle,
            at: event.observedAt,
            onTask: event.state == .onTask
        )
        switch event.state {
        case .onTask:
            lastOnTask = context
        case .uncertain, .productiveOffTask:
            if !Self.neutralIgnoredBundles.contains(where: { bundle.contains($0) }) {
                lastNeutral = context
            }
        case .distracted, .breakTime, .idle, .protected:
            break
        }
    }

    static let neutralIgnoredBundles = ["com.apple.finder", "com.apple.systempreferences", "com.apple.systemsettings", "com.apple.loginwindow", "com.apple.dock"]
}

// MARK: - Return detection (spec §13)

public enum ReturnDetector {
    /// An observation counts as a return when it is `on_task`, or when it is back in the context
    /// shown on the card (same app; for a Vivaldi tab, the same tab or domain) and not distracted.
    public static func isReturn(event: ActivityEvent, context: WorkContext?, isFeed: Bool) -> Bool {
        guard !isFeed, event.state != .distracted else { return false }
        if event.state == .onTask { return true }
        guard let context, event.appBundleID.lowercased() == context.appBundleID.lowercased() else { return false }
        if context.isBrowserTab {
            if let tab = context.browserTabID, event.browserTabID == tab { return true }
            if let domain = context.domain, let current = event.domain { return current == domain }
            return false
        }
        return true
    }
}

// MARK: - Read-after list (spec §7.2)

public struct ReadAfterItem: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var url: String
    public var title: String?
    public var domain: String
    public var savedAt: Date
    public var openedAt: Date?

    public init(id: UUID = UUID(), url: String, title: String? = nil, domain: String, savedAt: Date, openedAt: Date? = nil) {
        self.id = id
        self.url = url
        self.title = title
        self.domain = domain.lowercased()
        self.savedAt = savedAt
        self.openedAt = openedAt
    }
}

// MARK: - Blocker flow (spec §7.6, §12.3)

public enum BlockerChip: String, Codable, CaseIterable, Sendable {
    case unclear = "Unclear what to do"
    case tooBig = "Too big"
    case boring = "Boring"
    case anxious = "Anxious about it"
    case tired = "Tired"
}

public struct BlockerResponse: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var strikeID: UUID
    public var createdAt: Date
    public var chip: BlockerChip?
    public var text: String?
    public var nextStep: String
    public var encouragement: String
    public var proposedGoalRewrite: String?
    public var accepted: Bool?
    public var modelID: String?

    public init(
        id: UUID = UUID(),
        strikeID: UUID,
        createdAt: Date,
        chip: BlockerChip?,
        text: String?,
        nextStep: String,
        encouragement: String,
        proposedGoalRewrite: String? = nil,
        accepted: Bool? = nil,
        modelID: String? = nil
    ) {
        self.id = id
        self.strikeID = strikeID
        self.createdAt = createdAt
        self.chip = chip
        self.text = text
        self.nextStep = String(nextStep.prefix(160))
        self.encouragement = String(encouragement.prefix(160))
        let rewrite = proposedGoalRewrite?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.proposedGoalRewrite = rewrite?.isEmpty == false ? rewrite : nil
        self.accepted = accepted
        self.modelID = modelID
    }
}
