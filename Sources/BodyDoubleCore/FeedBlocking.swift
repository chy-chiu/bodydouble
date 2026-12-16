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
    /// Outside sessions the site is allowed until one of these runs out.
    public var opensPerHour: Int?
    public var minutesPerDay: Int?

    public init(id: String, pattern: String, matchMode: String, target: String, opensPerHour: Int? = nil, minutesPerDay: Int? = nil) {
        self.id = id
        self.pattern = pattern
        self.matchMode = matchMode
        self.target = target
        self.opensPerHour = opensPerHour
        self.minutesPerDay = minutesPerDay
    }

    enum CodingKeys: String, CodingKey {
        case id, pattern, target
        case matchMode = "match_mode"
        case opensPerHour = "opens_per_hour"
        case minutesPerDay = "minutes_per_day"
    }
}

/// How much of a blocked site is allowed outside sessions. During a session it is blocked outright.
public struct SiteLimit: Codable, Equatable, Sendable {
    public var opensPerHour: Int
    public var minutesPerDay: Int

    public static let standard = SiteLimit(opensPerHour: 3, minutesPerDay: 20)
    public static let opensRange = 0...30
    public static let minutesRange = 0...240

    public init(opensPerHour: Int, minutesPerDay: Int) {
        self.opensPerHour = opensPerHour
        self.minutesPerDay = minutesPerDay
    }

    enum CodingKeys: String, CodingKey {
        case opensPerHour = "opens_per_hour"
        case minutesPerDay = "minutes_per_day"
    }
}

/// One blocked site as edited in Settings.
public struct BlockedSiteSetting: Equatable, Sendable, Identifiable {
    public var id: UUID
    public var pattern: String
    public var enabled: Bool
    public var limit: SiteLimit

    public init(id: UUID, pattern: String, enabled: Bool, limit: SiteLimit) {
        self.id = id
        self.pattern = pattern
        self.enabled = enabled
        self.limit = limit
    }
}

public enum BlockedSiteChanges {
    /// The sentence to type before saving changes that make blocking laxer.
    public static let confirmationPhrase = "I am sure I want to modify those settings"

    /// True when `edited` lets anything through that `saved` did not: a site removed or turned
    /// off, or more opens per hour or minutes per day. Adding sites or lowering limits is not.
    public static func loosens(saved: [BlockedSiteSetting], edited: [BlockedSiteSetting]) -> Bool {
        for old in saved where old.enabled {
            guard let new = edited.first(where: { $0.id == old.id }), new.enabled,
                  new.pattern.lowercased() == old.pattern.lowercased() else { return true }
            if new.limit.opensPerHour > old.limit.opensPerHour || new.limit.minutesPerDay > old.limit.minutesPerDay { return true }
        }
        return false
    }

    public static func confirmed(_ typed: String) -> Bool {
        typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: ".!"))
            == confirmationPhrase.lowercased()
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
    /// When false the extension closes feed pages without saving them to Read later.
    public var saveReadAfter: Bool = true
    /// "block" during a session (every rule closes instantly until `blockUntil`), else "budget".
    public var mode: String = "budget"
    public var blockUntil: Date?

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
        case saveReadAfter = "save_read_after"
        case mode
        case blockUntil = "block_until"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        protocolVersion = try c.decode(Int.self, forKey: .protocolVersion)
        active = try c.decode(Bool.self, forKey: .active)
        dayState = try c.decode(DayState.self, forKey: .dayState)
        enforcementUntil = try c.decode(Date.self, forKey: .enforcementUntil)
        feedRules = try c.decode([EnforcementFeedRule].self, forKey: .feedRules)
        listingPatterns = try c.decode([String].self, forKey: .listingPatterns)
        allowedDomains = try c.decode([String].self, forKey: .allowedDomains)
        saveReadAfter = try c.decodeIfPresent(Bool.self, forKey: .saveReadAfter) ?? true
        mode = try c.decodeIfPresent(String.self, forKey: .mode) ?? "budget"
        blockUntil = try c.decodeIfPresent(Date.self, forKey: .blockUntil)
    }

    /// Builds the state the extension caches. Blocked sites are enforced all the time: closed
    /// outright during a session ("block" mode, which lapses 30 minutes after the last update so a
    /// crashed app cannot block forever), and limited by each site's opens per hour and minutes per
    /// day otherwise ("budget" mode, kept for a week without the app). Pausing turns both off.
    public static func make(
        dayState: DayState,
        rules: [Rule],
        now: Date,
        limits: [String: SiteLimit] = [:],
        listingPatterns: [String] = FeedBlockingDefaults.listingPatterns,
        allowedDomains: [String] = []
    ) -> EnforcementStateMessage {
        let active = dayState != .paused
        let feedRules = rules.filter { $0.enabled && $0.isFeedRule }.map { rule -> EnforcementFeedRule in
            let limit = limits[rule.pattern.lowercased()] ?? .standard
            return EnforcementFeedRule(
                id: rule.id.uuidString,
                pattern: rule.pattern.lowercased(),
                matchMode: rule.matchMode.rawValue,
                target: rule.type == .domainBlacklist ? "domain" : "url",
                opensPerHour: limit.opensPerHour,
                minutesPerDay: limit.minutesPerDay
            )
        }
        var message = EnforcementStateMessage(
            active: active,
            dayState: dayState,
            enforcementUntil: active ? now.addingTimeInterval(7 * 24 * 3600) : now,
            feedRules: feedRules,
            listingPatterns: listingPatterns,
            allowedDomains: allowedDomains
        )
        if dayState == .unit {
            message.mode = "block"
            message.blockUntil = now.addingTimeInterval(30 * 60)
        }
        return message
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

// MARK: - Layer 3 backstop (spec §7.4)

public enum TitleBlockPolicy {
    /// Instant-block title-keyword rules match window titles of any app except Vivaldi
    /// (Vivaldi is covered by the extension).
    public static func match(rules: [Rule], bundleID: String, windowTitle: String?) -> Rule? {
        guard let title = windowTitle?.lowercased(), !title.isEmpty, !FeedBlockingDefaults.isVivaldi(bundleID) else { return nil }
        return rules.first { rule in
            rule.enabled && rule.instantBlock && rule.type == .titleKeywordBlacklist
                && !rule.pattern.isEmpty && title.contains(rule.pattern.lowercased())
        }
    }
}

public struct VisionVerdict: Equatable, Sendable {
    public var category: ActivityCategory
    public var confidence: Double
    public var at: Date

    public init(category: ActivityCategory, confidence: Double, at: Date) {
        self.category = category
        self.confidence = confidence
        self.at = at
    }

    public var looksLikeFeedOrEntertainment: Bool {
        [.socialMedia, .video, .manga, .game].contains(category)
    }
}

public enum VisionBackstopPolicy {
    public static let singleThreshold = 0.9
    public static let pairThreshold = 0.8
    /// Two results count as consecutive only if they are this close together.
    public static let pairWindow: TimeInterval = 90

    /// Act on one result ≥ 0.9, or two consecutive feed/entertainment results ≥ 0.8.
    public static func shouldAct(current: VisionVerdict, previous: VisionVerdict?) -> Bool {
        guard current.looksLikeFeedOrEntertainment else { return false }
        if current.confidence >= singleThreshold { return true }
        guard current.confidence >= pairThreshold, let previous, previous.looksLikeFeedOrEntertainment,
              previous.confidence >= pairThreshold, current.at.timeIntervalSince(previous.at) <= pairWindow else { return false }
        return true
    }
}

// MARK: - Suggested feed domains (spec §7.1)

public enum FeedSuggestionDetector {
    public static let minimumVisits = 3
    public static let nearStrikeWindow: TimeInterval = 10 * 60

    /// Domains the user drifted to repeatedly near feed strikes (cycling between them and blocked feeds)
    /// that are not feed rules yet. Each distinct visit is a run of consecutive samples on the domain.
    public static func candidates(events: [ActivityEvent], strikes: [Strike], feedPatterns: [String], dismissed: Set<String>) -> [String] {
        let feeds = feedPatterns.map { $0.lowercased() }
        func isFeed(_ domain: String) -> Bool {
            feeds.contains { domain == $0 || domain.hasSuffix("." + $0) }
        }
        let strikeTimes = strikes.map(\.at)
        var visits: [String: Int] = [:]
        var previousDomain: String?
        for event in events.sorted(by: { $0.observedAt < $1.observedAt }) {
            let domain = event.domain?.lowercased().replacingOccurrences(of: "www.", with: "")
            defer { previousDomain = domain }
            guard let domain, !isFeed(domain), !dismissed.contains(domain), event.state != .onTask,
                  domain != previousDomain,
                  strikeTimes.contains(where: { abs($0.timeIntervalSince(event.observedAt)) <= nearStrikeWindow }) else { continue }
            visits[domain, default: 0] += 1
        }
        return visits.filter { $0.value >= minimumVisits }.sorted { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }.map(\.key)
    }
}
