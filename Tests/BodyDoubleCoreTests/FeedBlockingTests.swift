import Foundation
import SQLite3
import Testing
@testable import BodyDoubleCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func tempDB() -> URL {
    URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-\(UUID().uuidString).sqlite")
}

private func event(
    _ bundle: String,
    state: ActivityState,
    at: Date = t0,
    tab: Int? = nil,
    domain: String? = nil,
    title: String? = nil
) -> ActivityEvent {
    ActivityEvent(
        observation: ObservationMetadata(
            observedAt: at,
            appName: bundle.components(separatedBy: ".").last ?? bundle,
            appBundleID: bundle,
            windowTitle: title,
            browserTabID: tab,
            url: domain.map { "https://\($0)/page" },
            domain: domain
        ),
        classification: ClassificationResult(state: state, category: .work, confidence: 1, goalRelevance: 1, source: .fallback, reason: "test")
    )
}

// MARK: - Day state

@Test func r1DayStateTreatsGoalWithMonitoringAsUnit() {
    #expect(DayStateResolver.resolveR1(monitoringPaused: false, hasGoal: true, monitoringWindowActive: true) == .unit)
    #expect(DayStateResolver.resolveR1(monitoringPaused: false, hasGoal: false, monitoringWindowActive: true) == .gap)
    #expect(DayStateResolver.resolveR1(monitoringPaused: false, hasGoal: true, monitoringWindowActive: false) == .off)
    #expect(DayStateResolver.resolveR1(monitoringPaused: true, hasGoal: true, monitoringWindowActive: true) == .paused)

    #expect(DayState.unit.blocksFeeds && DayState.unit.blocksOtherBrowsers && DayState.unit.countsStrikes)
    #expect(DayState.breakTime.blocksFeeds && DayState.breakTime.blocksOtherBrowsers && !DayState.breakTime.countsStrikes)
    #expect(DayState.gap.blocksFeeds && !DayState.gap.blocksOtherBrowsers)
    #expect(DayState.planning.blocksFeeds && !DayState.planning.blocksOtherBrowsers)
    #expect(!DayState.off.blocksFeeds && !DayState.paused.blocksFeeds)
}

// MARK: - Enforcement state

@Test func enforcementStateBlocksDuringSessionsAndBudgetsOtherwise() throws {
    var rules = FeedBlockingDefaults.feedRules(createdAt: t0)
    rules[0].enabled = false
    rules.append(try Rule(type: .domainBlacklist, pattern: "youtube.com", matchMode: .exactOrSubdomain))
    rules.append(try Rule(type: .urlKeywordBlacklist, pattern: "/shorts/", matchMode: .substring, instantBlock: true))
    let limits = ["x.com": SiteLimit(opensPerHour: 1, minutesPerDay: 5)]

    let session = EnforcementStateMessage.make(dayState: .unit, rules: rules, now: t0, limits: limits)
    #expect(session.active)
    #expect(session.mode == "block")
    #expect(session.blockUntil == t0.addingTimeInterval(1800))
    #expect(session.feedRules.map(\.pattern) == ["news.ycombinator.com", "x.com", "twitter.com", "/shorts/"])
    #expect(session.feedRules.last?.target == "url")
    #expect(session.feedRules.first?.matchMode == "exact_or_subdomain")
    #expect(session.feedRules[1].opensPerHour == 1 && session.feedRules[1].minutesPerDay == 5)
    #expect(session.feedRules[0].opensPerHour == 3 && session.feedRules[0].minutesPerDay == 20)

    for state in [DayState.off, .breakTime, .gap] {
        let budget = EnforcementStateMessage.make(dayState: state, rules: rules, now: t0)
        #expect(budget.active && budget.mode == "budget" && budget.blockUntil == nil)
        #expect(budget.enforcementUntil == t0.addingTimeInterval(7 * 86_400))
    }

    let paused = EnforcementStateMessage.make(dayState: .paused, rules: rules, now: t0)
    #expect(!paused.active)
    #expect(paused.enforcementUntil == t0)

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let json = try #require(try JSONSerialization.jsonObject(with: encoder.encode(session)) as? [String: Any])
    #expect(json["type"] as? String == "enforcement_state")
    #expect(json["day_state"] as? String == "unit")
    #expect(json["mode"] as? String == "block")
    #expect(json["block_until"] is String)
    #expect((json["feed_rules"] as? [[String: Any]])?.first?["opens_per_hour"] as? Int == 3)
    #expect((json["listing_patterns"] as? [String])?.contains("/r/[^/]+/?") == true)
}

@Test func loosenedBlockedSitesNeedTheTypedSentence() {
    let id = UUID()
    let saved = [BlockedSiteSetting(id: id, pattern: "x.com", enabled: true, limit: .standard)]
    var tighter = saved
    tighter[0].limit.opensPerHour = 1
    tighter.append(BlockedSiteSetting(id: UUID(), pattern: "reddit.com", enabled: true, limit: .standard))
    #expect(!BlockedSiteChanges.loosens(saved: saved, edited: tighter))
    var more = saved
    more[0].limit.minutesPerDay = 30
    #expect(BlockedSiteChanges.loosens(saved: saved, edited: more))
    var off = saved
    off[0].enabled = false
    #expect(BlockedSiteChanges.loosens(saved: saved, edited: off))
    #expect(BlockedSiteChanges.loosens(saved: saved, edited: []))
    // Turning a disabled site back on is tighter.
    #expect(!BlockedSiteChanges.loosens(saved: off, edited: saved))
    #expect(BlockedSiteChanges.confirmed("  i am sure I want to modify those settings. "))
    #expect(!BlockedSiteChanges.confirmed("I am sure"))
}

// MARK: - Off-limits browsers

@Test func offLimitsBrowserIsHiddenFirstThenQuitAndRespectsExceptions() {
    let list = FeedBlockingDefaults.offLimitsBrowserBundleIDs
    func decide(_ bundle: String, _ state: DayState = .unit, prior: Int = 0, allowed: [String] = []) -> BrowserEnforcementAction {
        OffLimitsBrowserPolicy.decide(bundleID: bundle, dayState: state, offLimitsBundleIDs: list, allowedApps: allowed, ownBundleID: "dev.bodydouble.debug", priorAttemptsThisUnit: prior)
    }
    #expect(decide("com.apple.Safari") == .hide)
    #expect(decide("com.apple.Safari", prior: 1) == .terminate)
    #expect(decide("com.google.chrome", prior: 3) == .terminate)
    #expect(decide("com.apple.Safari", .breakTime) == .hide)
    #expect(decide("com.apple.Safari", .gap) == BrowserEnforcementAction.none)
    #expect(decide("com.apple.Safari", .off) == BrowserEnforcementAction.none)
    #expect(decide("com.google.Chrome", allowed: ["com.google.Chrome"]) == BrowserEnforcementAction.none)
    #expect(decide("com.vivaldi.Vivaldi") == BrowserEnforcementAction.none)
    #expect(decide("com.microsoft.VSCode") == BrowserEnforcementAction.none)
}

// MARK: - Strikes

@Test func strikesCountPerUnitResetAtUnitStartAndTurnIntoBlockerAtThree() {
    let unit = UUID()
    let other = UUID()
    let unitStart = t0
    var strikes = [
        Strike(unitID: unit, at: t0.addingTimeInterval(-60), source: .extensionBlock, target: "reddit.com", strikeNumber: 1),
        Strike(unitID: other, at: t0.addingTimeInterval(10), source: .extensionBlock, target: "reddit.com", strikeNumber: 1)
    ]
    #expect(StrikePolicy.nextStrikeNumber(strikes, unitID: unit, unitStartedAt: unitStart) == 1)
    strikes.append(Strike(unitID: unit, at: t0.addingTimeInterval(30), source: .extensionBlock, target: "x.com", strikeNumber: 1))
    strikes.append(Strike(unitID: unit, at: t0.addingTimeInterval(90), source: .browserApp, target: "com.apple.safari", strikeNumber: 2))
    #expect(StrikePolicy.nextStrikeNumber(strikes, unitID: unit, unitStartedAt: unitStart) == 3)
    #expect(StrikePolicy.priorBrowserAttempts(strikes, unitID: unit, unitStartedAt: unitStart) == 1)

    #expect(StrikePolicy.cardKind(strikeNumber: 1) == .roast)
    #expect(StrikePolicy.cardKind(strikeNumber: 2) == .roast)
    #expect(StrikePolicy.cardKind(strikeNumber: 3) == .blocker)
    #expect(StrikePolicy.cardKind(strikeNumber: 7) == .blocker)

    #expect(StrikePolicy.isDuplicate(target: "X.com", at: t0.addingTimeInterval(33), recent: strikes))
    #expect(!StrikePolicy.isDuplicate(target: "x.com", at: t0.addingTimeInterval(40), recent: strikes))
    #expect(!StrikePolicy.isDuplicate(target: "reddit.com", at: t0.addingTimeInterval(32), recent: [strikes[2]]))
}

@Test func pseudoUnitStartsAtGoalOrRollsAfterAnHour() {
    let now = t0
    #expect(StrikePolicy.pseudoUnitStart(goalSetAt: now.addingTimeInterval(-600), now: now) == now.addingTimeInterval(-600))
    #expect(StrikePolicy.pseudoUnitStart(goalSetAt: now.addingTimeInterval(-7200), now: now) == now.addingTimeInterval(-3600))
    #expect(StrikePolicy.pseudoUnitStart(goalSetAt: nil, now: now) == now.addingTimeInterval(-3600))
}

@Test func timeToReturnIsFirstReturnAfterTheCard() {
    var strike = Strike(unitID: UUID(), at: t0, source: .extensionBlock, target: "reddit.com", strikeNumber: 1, cardShownAt: t0)
    strike.recordReturn(at: t0.addingTimeInterval(-5))
    #expect(strike.returnedAt == nil)
    strike.recordReturn(at: t0.addingTimeInterval(12))
    strike.recordReturn(at: t0.addingTimeInterval(40))
    #expect(strike.returnedAt == t0.addingTimeInterval(12))
    #expect(strike.timeToReturnSeconds == 12)

    var noCard = Strike(unitID: UUID(), at: t0, source: .extensionBlock, target: "x.com", strikeNumber: 1)
    noCard.recordReturn(at: t0.addingTimeInterval(3))
    #expect(noCard.returnedAt == nil)
}

// MARK: - Where you left off, and returns

@Test func workContextPrefersOnTaskAndSkipsFeedsBrowsersAndSelf() {
    var tracker = WorkContextTracker()
    tracker.observe(event: event("com.microsoft.VSCode", state: .uncertain, title: "paper.tex"), browserWindowID: nil, isFeed: false, isOffLimitsBrowser: false, ownBundleID: "dev.bodydouble.debug")
    #expect(tracker.best(now: t0)?.windowTitle == "paper.tex")
    #expect(tracker.best(now: t0)?.onTask == false)

    tracker.observe(event: event("com.vivaldi.Vivaldi", state: .onTask, at: t0.addingTimeInterval(60), tab: 9, domain: "overleaf.com"), browserWindowID: 4, isFeed: false, isOffLimitsBrowser: false, ownBundleID: nil)
    tracker.observe(event: event("com.vivaldi.Vivaldi", state: .distracted, at: t0.addingTimeInterval(70), tab: 10, domain: "reddit.com"), browserWindowID: 4, isFeed: true, isOffLimitsBrowser: false, ownBundleID: nil)
    tracker.observe(event: event("com.apple.Safari", state: .uncertain, at: t0.addingTimeInterval(80)), browserWindowID: nil, isFeed: false, isOffLimitsBrowser: true, ownBundleID: nil)
    tracker.observe(event: event("dev.bodydouble.debug", state: .uncertain, at: t0.addingTimeInterval(90)), browserWindowID: nil, isFeed: false, isOffLimitsBrowser: false, ownBundleID: "dev.bodydouble.debug")
    tracker.observe(event: event("com.apple.finder", state: .productiveOffTask, at: t0.addingTimeInterval(95)), browserWindowID: nil, isFeed: false, isOffLimitsBrowser: false, ownBundleID: nil)

    let best = try! #require(tracker.best(now: t0.addingTimeInterval(100)))
    #expect(best.onTask)
    #expect(best.browserTabID == 9)
    #expect(best.browserWindowID == 4)
    #expect(best.isBrowserTab)
    #expect(tracker.lastNeutral?.appBundleID == "com.microsoft.VSCode")

    // Stale on-task context gives way to the recent neutral one.
    #expect(tracker.best(now: t0.addingTimeInterval(3 * 3600))?.appBundleID == "com.microsoft.VSCode")
    #expect(best.displayText(now: t0.addingTimeInterval(60 + 125)).hasSuffix("(2 min ago)"))
}

@Test func returnDetectionMatchesTheCardContext() {
    let editor = WorkContext(appBundleID: "com.microsoft.VSCode", appName: "Code", windowTitle: "paper.tex", at: t0, onTask: false)
    let tab = WorkContext(appBundleID: "com.vivaldi.Vivaldi", appName: "Vivaldi", browserTabID: 9, domain: "overleaf.com", at: t0, onTask: true)

    #expect(ReturnDetector.isReturn(event: event("com.microsoft.VSCode", state: .uncertain), context: editor, isFeed: false))
    #expect(!ReturnDetector.isReturn(event: event("com.apple.Notes", state: .uncertain), context: editor, isFeed: false))
    #expect(ReturnDetector.isReturn(event: event("com.apple.Notes", state: .onTask), context: editor, isFeed: false))
    #expect(!ReturnDetector.isReturn(event: event("com.microsoft.VSCode", state: .distracted), context: editor, isFeed: false))

    #expect(ReturnDetector.isReturn(event: event("com.vivaldi.Vivaldi", state: .uncertain, tab: 9, domain: "overleaf.com"), context: tab, isFeed: false))
    #expect(ReturnDetector.isReturn(event: event("com.vivaldi.Vivaldi", state: .uncertain, tab: 12, domain: "overleaf.com"), context: tab, isFeed: false))
    #expect(!ReturnDetector.isReturn(event: event("com.vivaldi.Vivaldi", state: .uncertain, tab: 12, domain: "github.com"), context: tab, isFeed: false))
    #expect(!ReturnDetector.isReturn(event: event("com.vivaldi.Vivaldi", state: .onTask, tab: 9, domain: "reddit.com"), context: tab, isFeed: true))
}

// MARK: - Monitoring engine

@Test func feedRulesNeverOpenAnEpisodeOrEscalate() throws {
    let feed = FeedBlockingDefaults.feedRules(createdAt: t0)
    let engine = MonitoringEngine(ruleEngine: RuleEngine(rules: feed), interventionPolicy: InterventionPolicy(thresholds: .shortenedTest))
    let observation = ObservationMetadata(observedAt: t0, appName: "Vivaldi", appBundleID: "com.vivaldi.Vivaldi", browserTabID: 3, url: "https://reddit.com/", domain: "reddit.com")
    let result = engine.process(observation: observation, activeGoal: nil, activeEpisode: nil, now: t0.addingTimeInterval(600))
    #expect(result.event.state == .distracted)
    #expect(result.episode == nil)
    #expect(result.action == nil)
    #expect(result.event.episodeID == nil)
}

// MARK: - Store

@Test func storePersistsFeedRulesStrikesBlockerResponsesAndReadAfter() throws {
    let store = try SQLiteStore(url: tempDB())

    #expect(try store.seedDefaultFeedRulesIfNeeded(now: t0))
    #expect(try store.fetchRules().filter(\.instantBlock).map(\.pattern) == FeedBlockingDefaults.feedDomains)
    let reddit = try #require(try store.fetchRules().first { $0.pattern == "reddit.com" })
    try store.deleteRule(id: reddit.id)
    #expect(try store.seedDefaultFeedRulesIfNeeded(now: t0) == false)
    #expect(try store.fetchRules().count == 3)

    let unit = UUID()
    var strike = Strike(unitID: unit, at: t0, source: .browserApp, target: "com.apple.Safari", ruleID: nil, strikeNumber: 2, cardShownAt: t0)
    try store.save(strike: strike)
    strike.recordReturn(at: t0.addingTimeInterval(8))
    strike.outcome = .returned
    try store.save(strike: strike)
    #expect(try store.fetchStrikes() == [strike])
    #expect(try store.fetchStrikes(since: t0.addingTimeInterval(1)).isEmpty)

    let response = BlockerResponse(strikeID: strike.id, createdAt: t0, chip: .tooBig, text: "it's huge", nextStep: "Write the topic sentence.", encouragement: "Small is fine.", proposedGoalRewrite: "  ", accepted: nil)
    #expect(response.proposedGoalRewrite == nil)
    try store.save(blockerResponse: response)
    #expect(try store.fetchBlockerResponses() == [response])

    let item = ReadAfterItem(url: "https://news.ycombinator.com/item?id=1", title: "HN", domain: "news.ycombinator.com", savedAt: t0)
    try store.save(readAfter: item)
    try store.save(readAfter: ReadAfterItem(url: item.url, domain: item.domain, savedAt: t0.addingTimeInterval(5)))
    #expect(try store.fetchReadAfter() == [item])
    try store.markReadAfterOpened(id: item.id, at: t0.addingTimeInterval(9))
    #expect(try store.fetchReadAfter().isEmpty)
    #expect(try store.fetchReadAfter(includeOpened: true).first?.openedAt == t0.addingTimeInterval(9))

    let card = StoredIntervention(
        episodeID: strike.id,
        createdAt: t0,
        action: InterventionAction(stage: 2, surface: .blockCard),
        message: InterventionMessage(title: "Back to it", message: "m"),
        unitID: unit,
        strikeID: strike.id
    )
    try store.save(intervention: card)
    #expect(try store.fetchInterventions() == [card])

    try store.deleteAllUserData()
    #expect(try store.fetchStrikes().isEmpty)
    #expect(try store.fetchReadAfter(includeOpened: true).isEmpty)
}

@Test func migration002UpgradesAV1DatabaseAndKeepsInterventions() throws {
    let url = tempDB()
    var db: OpaquePointer?
    #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
    let v1 = """
    PRAGMA foreign_keys = ON;
    CREATE TABLE schema_migrations (identifier TEXT PRIMARY KEY, applied_at TIMESTAMP NOT NULL);
    \(DatabaseMigrations.initialSchema)
    INSERT INTO schema_migrations VALUES ('001_initial_schema', '2026-07-19T00:00:00.000Z');
    INSERT INTO rules VALUES ('11111111-1111-1111-1111-111111111111', 'APPLICATION_BLACKLIST', 'com.example.game', 'exact', 'game', 1, 1, 0, '2026-07-19T00:00:00.000Z');
    INSERT INTO distraction_episodes (id, started_at, confirmed_at, state, category, trigger_source, highest_intervention_stage)
        VALUES ('22222222-2222-2222-2222-222222222222', '2026-07-19T00:00:00.000Z', '2026-07-19T00:00:00.000Z', 'ended', 'game', 'application_rule', 1);
    INSERT INTO interventions (id, episode_id, created_at, stage, surface, title, message, delivery_success)
        VALUES ('33333333-3333-3333-3333-333333333333', '22222222-2222-2222-2222-222222222222', '2026-07-19T00:00:00.000Z', 1, 'notification', 't', 'm', 1);
    """
    #expect(sqlite3_exec(db, v1, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)

    let store = try SQLiteStore(url: url)
    let rules = try store.fetchRules()
    #expect(rules.count == 1)
    #expect(rules.first?.instantBlock == false)
    let interventions = try store.fetchInterventions()
    #expect(interventions.count == 1)
    #expect(interventions.first?.surface == .notification)
    #expect(interventions.first?.strikeID == nil)
    try store.save(strike: Strike(unitID: UUID(), at: t0, source: .extensionBlock, target: "x.com", strikeNumber: 1))
    #expect(try store.fetchStrikes().count == 1)
}

// MARK: - Bridge

@Test func bridgeAnswersHelloWithEnforcementStateAndSendsChangesOnce() throws {
    let service = NativeBridgeService()
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let poll = try encoder.encode(NativeHostStatusMessage(status: "ready"))
    let hello = Data(#"{"type":"hello","protocol_version":1,"extension_version":"0.2.0"}"#.utf8)

    #expect(service.handleExtensionPayload(hello) == nil)
    #expect(service.extensionVersion == "0.2.0")

    let state = EnforcementStateMessage.make(dayState: .unit, rules: FeedBlockingDefaults.feedRules(createdAt: t0), now: t0)
    service.updateEnforcementState(state)
    let first = try #require(service.handleExtensionPayload(poll))
    #expect(try NativeMessagingCodec.messageType(from: first) == .enforcementState)
    #expect(service.handleExtensionPayload(poll) == nil)
    service.updateEnforcementState(state)
    #expect(service.handleExtensionPayload(poll) == nil)

    // A reconnecting extension always gets the current state.
    let again = try #require(service.handleExtensionPayload(hello))
    let decoded = try NativeMessagingCodec.decodeChromePayload(EnforcementStateMessage.self, from: again)
    #expect(decoded == state)

    let activate = service.queueActivateTab(tabID: 9, windowID: 4)
    let command = try #require(service.handleExtensionPayload(poll))
    #expect(try NativeMessagingCodec.decodeChromePayload(ActivateTabCommand.self, from: command) == activate)
    #expect(NativeMessagingCodec.isExtensionOutboundMessage(command))
    #expect(NativeMessageType.navigationBlocked.isExtensionToApp)
    #expect(!NativeMessageType.enforcementState.isExtensionToApp)
}

@Test func bridgeEmitsNavigationBlockedEvents() throws {
    final class Box: @unchecked Sendable { var events: [NativeBridgeEvent] = [] }
    let box = Box()
    let service = NativeBridgeService()
    service.setEventHandler { box.events.append($0) }
    let payload = Data("""
    {"type":"navigation_blocked","protocol_version":1,"timestamp":"2026-12-16T18:00:00Z","tab_id":123,"window_id":42,
     "url":"https://news.ycombinator.com/item?id=1","domain":"news.ycombinator.com","title":null,"rule_id":"r2",
     "saved_to_read_after":true,"incognito":false,"trigger":"navigation"}
    """.utf8)
    _ = service.handleExtensionPayload(payload)
    guard case .navigationBlocked(let message)? = box.events.first else {
        Issue.record("expected navigation_blocked event")
        return
    }
    #expect(message.tabID == 123)
    #expect(message.savedToReadAfter)
    #expect(message.trigger == .navigation)
}

// MARK: - Claude client

private struct MockTransport: HTTPTransport {
    let status: Int
    let body: String
    let onRequest: @Sendable (URLRequest) -> Void

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        onRequest(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        return (Data(body.utf8), response)
    }
}

@Test func claudeClientSendsStructuredOutputEffortAndFallbacks() async throws {
    final class Captured: @unchecked Sendable { var request: URLRequest? }
    let captured = Captured()
    let reply = #"{"stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":"{\"roasts\":[{\"title\":\"T\",\"message\":\"M\",\"suggested_next_action\":\"N\"}]}"}]}"#
    let client = ClaudeClient(transport: MockTransport(status: 200, body: reply) { captured.request = $0 }, apiKeyProvider: { "sk-test" })

    let batch = try await client.structured(RoastBatch.self, model: "claude-opus-5-5", system: "S", user: "U", effort: .low, schemaJSON: RoastPrompts.batchSchema)
    #expect(batch.roasts == [RoastLine(title: "T", message: "M", suggestedNextAction: "N")])

    let request = try #require(captured.request)
    #expect(request.value(forHTTPHeaderField: "x-api-key") == "sk-test")
    #expect(request.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21")
    #expect(request.value(forHTTPHeaderField: "anthropic-beta") == "server-side-fallback-2026-07-01")
    let body = try #require(try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any])
    #expect(body["model"] as? String == "claude-opus-5-5")
    #expect(body["fallbacks"] as? String == "default")
    #expect(body["thinking"] == nil)
    let output = try #require(body["output_config"] as? [String: Any])
    #expect(output["effort"] as? String == "low")
    let format = try #require(output["format"] as? [String: Any])
    #expect(format["type"] as? String == "json_schema")
    #expect((format["schema"] as? [String: Any])?["type"] as? String == "object")
}

@Test func claudeClientChecksStopReasonAndErrors() async throws {
    #expect(throws: ClaudeClientError.refusal(category: "cyber")) {
        try ClaudeClient.extractJSON(fromResponse: Data(#"{"stop_reason":"refusal","stop_details":{"type":"refusal","category":"cyber"},"content":[]}"#.utf8))
    }
    #expect(throws: ClaudeClientError.truncated) {
        try ClaudeClient.extractJSON(fromResponse: Data(#"{"stop_reason":"max_tokens","content":[{"type":"text","text":"{\"a\":"}]}"#.utf8))
    }
    #expect(throws: ClaudeClientError.noText) {
        try ClaudeClient.extractJSON(fromResponse: Data(#"{"stop_reason":"end_turn","content":[]}"#.utf8))
    }

    let noKey = ClaudeClient(transport: MockTransport(status: 200, body: "{}") { _ in }, apiKeyProvider: { nil })
    #expect(!noKey.hasAPIKey)
    await #expect(throws: ClaudeClientError.missingAPIKey) {
        _ = try await noKey.structuredJSON(model: "m", system: "s", user: "u", effort: .low, schemaJSON: RoastPrompts.batchSchema)
    }

    let failing = ClaudeClient(transport: MockTransport(status: 529, body: "overloaded") { _ in }, apiKeyProvider: { "k" })
    await #expect(throws: ClaudeClientError.http(status: 529, body: "overloaded")) {
        _ = try await failing.structuredJSON(model: "m", system: "s", user: "u", effort: .low, schemaJSON: RoastPrompts.batchSchema)
    }
}

// MARK: - Roasts

@Test func roastTemplateBankIsLargeValidAndRespectsIntensity() {
    #expect(RoastTemplates.all.count >= 20)
    let longGoal = String(repeating: "Write the related-work section for the first three papers ", count: 4)
    for intensity in 1...3 {
        let context = RoastContext(unitGoal: longGoal, minutesIntoUnit: 22, minutesLeft: 28, strikeNumber: 2, attempted: "news.ycombinator.com", timeOfDay: "16:12", roastIntensity: intensity, coachingPrompt: "")
        for template in RoastTemplates.all {
            let line = RoastTemplates.render(template, context: context)
            #expect(RoastValidator.isValid(line), "\(template.title)")
            #expect(!line.message.contains("{"))
        }
        for seed in 0..<50 {
            let picked = RoastTemplates.fallback(context: context, seed: seed)
            let template = RoastTemplates.all.first { RoastTemplates.render($0, context: context) == picked }
            #expect((template?.minIntensity ?? 99) <= intensity)
        }
    }
}

@Test func roastFallbackAvoidsRecentLinesAndMissingSlots() {
    var context = RoastContext(unitGoal: "Draft Methods", minutesIntoUnit: 5, strikeNumber: 1, attempted: "reddit.com", timeOfDay: "10:00", roastIntensity: 1, coachingPrompt: "")
    let allowed = RoastTemplates.all.filter { $0.minIntensity <= 1 && !$0.message.contains("{left}") && !$0.title.contains("{left}") }
    context.recentLinesToAvoid = allowed.dropLast().map { RoastTemplates.render($0, context: context).message }
    let expected = RoastTemplates.render(allowed.last!, context: context)
    for seed in 0..<10 {
        #expect(RoastTemplates.fallback(context: context, seed: seed) == expected)
    }
}

@Test func roastValidatorRejectsLinksMarkdownAndLongLines() {
    #expect(RoastValidator.isValid(RoastLine(title: "Back", message: "Go write.")))
    #expect(!RoastValidator.isValid(RoastLine(title: "", message: "Go write.")))
    #expect(!RoastValidator.isValid(RoastLine(title: "Back", message: "See https://x.com")))
    #expect(!RoastValidator.isValid(RoastLine(title: "**Back**", message: "Go")))
    #expect(!RoastValidator.isValid(RoastLine(title: String(repeating: "a", count: 61), message: "Go")))
    #expect(!RoastValidator.isValid(RoastLine(title: "Back", message: String(repeating: "a", count: 201))))
    #expect(!RoastValidator.isValid(RoastLine(title: "Back", message: "Go", suggestedNextAction: String(repeating: "a", count: 161))))
}

@Test func roastPoolIsPerUnitAndDropsInvalidLines() {
    let unit = UUID()
    var pool = RoastPool()
    pool.reset(unitID: unit)
    pool.add([RoastLine(title: "A", message: "one"), RoastLine(title: "B", message: "https://bad"), RoastLine(title: "C", message: "two")], unitID: unit)
    pool.add([RoastLine(title: "D", message: "other unit")], unitID: UUID())
    #expect(pool.lines.count == 2)
    #expect(pool.take(unitID: UUID()) == nil)
    #expect(pool.take(unitID: unit)?.title == "A")
    #expect(pool.needsRefill)
    pool.reset(unitID: unit)
    #expect(pool.lines.count == 1)
    pool.reset(unitID: UUID())
    #expect(pool.lines.isEmpty)
}

@Test func blockerFallbacksAndModelOutputValidation() {
    for chip in BlockerChip.allCases + [nil] as [BlockerChip?] {
        let response = BlockerFallbacks.response(chip: chip, goal: String(repeating: "Write the paper ", count: 10))
        #expect(!response.nextStep.isEmpty && !response.encouragement.isEmpty)
        #expect(response.encouragement.count <= 160)
    }
    #expect(BlockerModelOutput(nextStep: "Open the file.", encouragement: "You can.", proposedGoalRewrite: "").isValid)
    #expect(!BlockerModelOutput(nextStep: "", encouragement: "You can.", proposedGoalRewrite: "").isValid)
    #expect(!BlockerModelOutput(nextStep: "See https://a.b", encouragement: "x", proposedGoalRewrite: "").isValid)
    let request = BlockerRequest(unitGoal: "G", firstStep: nil, chip: .boring, text: "   ", minutesIntoUnit: 3, strikes: 3, lastOnTaskContext: nil)
    #expect(request.text == nil)
    #expect(request.chip == "Boring")
}

// MARK: - Layer 3 backstop and suggestions

@Test func titleRulesMatchNonVivaldiAppsOnly() throws {
    let rule = try Rule(type: .titleKeywordBlacklist, pattern: "Reddit", matchMode: .substring, category: .socialMedia, instantBlock: true)
    let plain = try Rule(type: .titleKeywordBlacklist, pattern: "Netflix", matchMode: .substring, category: .video)
    #expect(TitleBlockPolicy.match(rules: [rule, plain], bundleID: "com.apple.Safari", windowTitle: "r/swift - reddit")?.id == rule.id)
    #expect(TitleBlockPolicy.match(rules: [rule], bundleID: "com.vivaldi.Vivaldi", windowTitle: "Reddit") == nil)
    #expect(TitleBlockPolicy.match(rules: [plain], bundleID: "com.apple.Safari", windowTitle: "Netflix") == nil)
    #expect(TitleBlockPolicy.match(rules: [rule], bundleID: "com.apple.Safari", windowTitle: nil) == nil)
}

@Test func visionBackstopNeedsHighOrRepeatedConfidence() {
    let high = VisionVerdict(category: .socialMedia, confidence: 0.92, at: t0)
    let mid = VisionVerdict(category: .video, confidence: 0.85, at: t0 + 30)
    let mid2 = VisionVerdict(category: .socialMedia, confidence: 0.82, at: t0 + 60)
    let work = VisionVerdict(category: .work, confidence: 0.99, at: t0)
    #expect(VisionBackstopPolicy.shouldAct(current: high, previous: nil))
    #expect(!VisionBackstopPolicy.shouldAct(current: mid, previous: nil))
    #expect(VisionBackstopPolicy.shouldAct(current: mid2, previous: mid))
    #expect(!VisionBackstopPolicy.shouldAct(current: mid2, previous: VisionVerdict(category: .video, confidence: 0.85, at: t0 - 600)))
    #expect(!VisionBackstopPolicy.shouldAct(current: work, previous: nil))
    #expect(!VisionBackstopPolicy.shouldAct(current: mid, previous: work))
}

@Test func feedSuggestionsNeedRepeatedVisitsNearStrikes() {
    let strikes = [Strike(unitID: UUID(), at: t0, source: .extensionBlock, target: "reddit.com", strikeNumber: 1)]
    var events: [ActivityEvent] = []
    for i in 0..<3 {
        events.append(event("com.vivaldi.Vivaldi", state: .distracted, at: t0 + Double(i) * 120, tab: 1, domain: "www.lobste.rs"))
        events.append(event("com.vivaldi.Vivaldi", state: .onTask, at: t0 + Double(i) * 120 + 60, tab: 1, domain: "github.com"))
    }
    events.append(event("com.vivaldi.Vivaldi", state: .distracted, at: t0 + 30, tab: 1, domain: "old.reddit.com"))
    #expect(FeedSuggestionDetector.candidates(events: events, strikes: strikes, feedPatterns: ["reddit.com"], dismissed: []) == ["lobste.rs"])
    #expect(FeedSuggestionDetector.candidates(events: events, strikes: strikes, feedPatterns: ["reddit.com"], dismissed: ["lobste.rs"]).isEmpty)
    #expect(FeedSuggestionDetector.candidates(events: events, strikes: [], feedPatterns: [], dismissed: []).isEmpty)
}
