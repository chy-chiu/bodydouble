import AppKit
import BodyDoubleCore
import Security
import SwiftUI

// R1: feed blocking and the reminder card (spec §7). Policy decisions come from BodyDoubleCore;
// this file wires them to macOS, the Vivaldi bridge, the card panel and the Claude API.

// MARK: - API key storage (spec §12.1)

enum APIKeyStore {
    private static let service = "BodyDouble"

    private static func account(_ provider: TextProvider) -> String {
        provider == .anthropic ? "anthropic_api_key" : "openai_api_key"
    }

    private static func environmentKey(_ provider: TextProvider) -> String? {
        let name = provider == .anthropic ? "ANTHROPIC_API_KEY" : "OPENAI_API_KEY"
        guard let value = ProcessInfo.processInfo.environment[name], !value.isEmpty else { return nil }
        return value
    }

    /// The environment variable wins over the Keychain.
    static func load(_ provider: TextProvider = .anthropic) -> String? {
        if let env = environmentKey(provider) { return env }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(provider),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func source(_ provider: TextProvider = .anthropic) -> String {
        if environmentKey(provider) != nil { return "environment" }
        return load(provider) == nil ? "not set" : "Keychain"
    }

    static var source: String { source(.anthropic) }

    @discardableResult
    static func save(_ key: String, for provider: TextProvider = .anthropic) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account(provider)
        ]
        SecItemDelete(base as CFDictionary)
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(trimmed.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

// MARK: - Text AI provider (Anthropic or an OpenAI Responses endpoint)

extension MenuAppState {
    static let textProviderSettingKey = "text_provider"

    var textProviderSettings: TextProviderSettings {
        (try? store?.fetchSetting(key: Self.textProviderSettingKey, as: TextProviderSettings.self)) ?? TextProviderSettings()
    }

    /// Built fresh on each use so provider, URL and key changes apply at once.
    var textClient: ClaudeClient {
        let settings = textProviderSettings
        let provider = settings.provider
        return ClaudeClient(settings: settings, apiKeyProvider: { APIKeyStore.load(provider) })
    }
}

// MARK: - Card model

enum ReminderCardMode: Equatable {
    case roast
    case blocker
}

@MainActor
final class ReminderCardModel: ObservableObject {
    @Published var strikeID: UUID?
    @Published var mode: ReminderCardMode = .roast
    @Published var goal = ""
    @Published var firstStep: String?
    @Published var leftOff: String?
    @Published var roast = RoastLine(title: "Back to it", message: "")
    @Published var roastIsFromModel = false
    @Published var strikeNumber: Int?
    @Published var attempted = ""
    @Published var headline: String?
    // Blocker flow
    @Published var selectedChip: BlockerChip?
    @Published var blockerText = ""
    @Published var blockerInFlight = false
    @Published var blockerResponse: BlockerResponse?
}

// MARK: - Controller

@MainActor
final class FeedEnforcementController: ObservableObject {
    unowned let app: MenuAppState
    let card = ReminderCardModel()

    @Published var roastIntensity = 2
    @Published var roastModel = ClaudeClient.defaultModel
    @Published var blockerModel = ClaudeClient.defaultModel
    @Published var offLimitsText = FeedBlockingDefaults.offLimitsBrowserBundleIDs.joined(separator: "\n")
    @Published var apiKeyStatus = APIKeyStore.source
    @Published var readAfter: [ReadAfterItem] = []
    @Published private(set) var readLaterEnabled = false
    @Published var todayStrikes: [Strike] = []
    @Published var lastStatus = "Idle"

    private var tracker = WorkContextTracker()
    private var strikes: [Strike] = []
    private var unitID: UUID?
    private var unitStartedAt = Date()
    private var lastSavedOnTask: WorkContext?
    private var lastVisionVerdict: VisionVerdict?
    private var roastPool = RoastPool()
    private var poolRefillInFlight = false
    private var recentLines: [String] = []
    private var cardPanel: NSPanel?
    private var activationObserver: NSObjectProtocol?
    private var lastBackupCloseAt: Date?
    private var sweptNames: [String] = []
    private var sweepAnnounce: DispatchWorkItem?

    private var claude: ClaudeClient { app.textClient }
    private let ownBundleID = Bundle.main.bundleIdentifier

    init(app: MenuAppState) {
        self.app = app
    }

    // MARK: Lifecycle

    func start() {
        guard let store = app.store else { return }
        do {
            if try store.seedDefaultFeedRulesIfNeeded() {
                app.appendLog("Seeded default feed rules: \(FeedBlockingDefaults.feedDomains.joined(separator: ", ")).")
            }
        } catch {
            app.appendLog("Could not seed feed rules: \(error)")
        }
        loadSettings()
        let dayStart = Calendar.current.startOfDay(for: Date())
        strikes = (try? store.fetchStrikes(since: dayStart)) ?? []
        todayStrikes = strikes
        readAfter = (try? store.fetchReadAfter()) ?? []
        if let saved = try? store.fetchSetting(key: "work_context_tracker", as: WorkContextTracker.self) {
            tracker = saved
        }
        app.bridgeService.setEventHandler { [weak self] event in
            Task { @MainActor in self?.handle(event) }
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = app?.bundleIdentifier
            let pid = app?.processIdentifier
            MainActor.assumeIsolated {
                self?.handleActivation(bundleID: bundleID, processID: pid)
            }
        }
        syncUnit()
        pushEnforcementState()
    }

    func stop() {
        if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
        app.bridgeService.setEventHandler(nil)
    }

    private func loadSettings() {
        guard let store = app.store else { return }
        roastIntensity = (try? store.fetchSetting(key: "roast_intensity", as: Int.self)) ?? 2
        roastModel = (try? store.fetchSetting(key: "model_roast", as: String.self)) ?? ClaudeClient.defaultModel
        blockerModel = (try? store.fetchSetting(key: "model_blocker", as: String.self)) ?? ClaudeClient.defaultModel
        if let list = try? store.fetchSetting(key: "off_limits_browsers", as: [String].self) {
            offLimitsText = list.joined(separator: "\n")
        }
        if (try? store.fetchSetting(key: "off_limits_mail_added", as: Bool.self)) != true {
            if !offLimitsBundleIDs.contains(where: { $0.lowercased() == "com.apple.mail" }) {
                offLimitsText += (offLimitsText.isEmpty || offLimitsText.hasSuffix("\n") ? "" : "\n") + "com.apple.mail"
                try? store.saveSetting(key: "off_limits_browsers", value: offLimitsBundleIDs)
            }
            try? store.saveSetting(key: "off_limits_mail_added", value: true)
        }
        recentLines = (try? store.fetchSetting(key: "recent_roast_lines", as: [String].self)) ?? []
        readLaterEnabled = (try? store.fetchSetting(key: "read_later_enabled", as: Bool.self)) ?? false
        siteLimits = (try? store.fetchSetting(key: "site_limits", as: [String: SiteLimit].self)) ?? [:]
    }

    func setReadLaterEnabled(_ enabled: Bool) {
        readLaterEnabled = enabled
        try? app.store?.saveSetting(key: "read_later_enabled", value: enabled)
        pushEnforcementState()
    }

    func saveSettings() {
        guard let store = app.store else { return }
        do {
            try store.saveSetting(key: "roast_intensity", value: min(max(roastIntensity, 1), 3))
            try store.saveSetting(key: "model_roast", value: roastModel.trimmingCharacters(in: .whitespaces))
            try store.saveSetting(key: "model_blocker", value: blockerModel.trimmingCharacters(in: .whitespaces))
            try store.saveSetting(key: "off_limits_browsers", value: offLimitsBundleIDs)
        } catch {
            app.productError = "Could not save blocking settings: \(error)"
        }
    }

    func saveAPIKey(_ key: String, for provider: TextProvider) {
        if APIKeyStore.save(key, for: provider) {
            apiKeyStatus = APIKeyStore.source
            refillRoastPoolIfNeeded()
        } else {
            app.productError = "Could not save the API key to the Keychain."
        }
    }

    func saveAPIKey(_ key: String) {
        if APIKeyStore.save(key) {
            apiKeyStatus = APIKeyStore.source
            refillRoastPoolIfNeeded()
        } else {
            app.productError = "Could not save the API key to the Keychain."
        }
    }

    var offLimitsBundleIDs: [String] {
        offLimitsText.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    // MARK: Day state and units (R1: "monitoring on with a goal" is the unit)

    /// R2: the day-state machine drives enforcement (spec §4.1).
    var dayState: DayState { app.day.currentState() }

    var activeUnit: WorkUnit? { app.day.activeUnit }

    var unitGoal: String { activeUnit.map { $0.goal.isEmpty ? $0.title : $0.goal } ?? "the next session" }

    var unitStrikes: [Strike] {
        guard let unitID else { return [] }
        return StrikePolicy.strikesInUnit(strikes, unitID: unitID, unitStartedAt: effectiveUnitStart)
    }

    private var effectiveUnitStart: Date { unitStartedAt }

    /// Follows the active unit: strikes, the roast pool and "where you left off" are per unit.
    private func syncUnit() {
        guard let unit = activeUnit else {
            unitID = nil
            return
        }
        if unitID != unit.id {
            unitID = unit.id
            unitStartedAt = unit.actualStart ?? Date()
            if let saved = unit.lastOnTaskContext, tracker.lastOnTask.map({ $0.at < saved.at }) ?? true {
                tracker.lastOnTask = saved
            }
            roastPool.reset(unitID: unit.id)
            refillRoastPoolIfNeeded()
        }
    }

    // MARK: Site limits (opens per hour, minutes per day outside sessions)

    @Published private(set) var siteLimits: [String: SiteLimit] = [:]
    private var lastPushAt = Date.distantPast

    func limit(for pattern: String) -> SiteLimit { siteLimits[pattern.lowercased()] ?? .standard }

    /// The blocked sites as Settings shows them.
    var blockedSites: [BlockedSiteSetting] {
        app.rules.filter(\.isFeedRule).map {
            BlockedSiteSetting(id: $0.id, pattern: $0.pattern, enabled: $0.enabled, limit: limit(for: $0.pattern))
        }
    }

    /// Saves an edited list of blocked sites (the caller has checked the typed sentence if needed).
    func saveBlockedSites(_ edited: [BlockedSiteSetting]) {
        let existing = app.rules.filter(\.isFeedRule)
        for rule in existing where !edited.contains(where: { $0.id == rule.id }) {
            app.deleteRule(rule)
        }
        for site in edited {
            if var rule = existing.first(where: { $0.id == site.id }) {
                if rule.enabled != site.enabled {
                    rule.enabled = site.enabled
                    try? app.store?.save(rule: rule)
                }
            } else {
                addFeedRule(domain: site.pattern)
            }
            siteLimits[site.pattern.lowercased()] = site.limit
        }
        try? app.store?.saveSetting(key: "site_limits", value: siteLimits)
        app.refreshProductData()
        pushEnforcementState()
        app.appendLog("Blocked sites saved (\(edited.count) sites).")
    }

    /// During a session the block lapses 30 minutes after the last update; refresh it each minute.
    func refreshSessionBlockIfNeeded() {
        if dayState == .unit, Date().timeIntervalSince(lastPushAt) >= 60 { pushEnforcementState() }
    }

    /// Recomputes the extension's state; the bridge delivers it only when it changed.
    func pushEnforcementState() {
        syncUnit()
        lastPushAt = Date()
        var state = EnforcementStateMessage.make(
            dayState: dayState,
            rules: app.rules,
            now: Date(),
            limits: siteLimits,
            allowedDomains: dayState == .breakTime ? FeedBlockingDefaults.messagingDomains : []
        )
        state.saveReadAfter = readLaterEnabled
        app.bridgeService.updateEnforcementState(state)
    }

    // MARK: Bridge events

    private func handle(_ event: NativeBridgeEvent) {
        switch event {
        case .hello(let hello):
            lastStatus = "Extension \(hello.extensionVersion ?? "?") connected"
            app.appendLog("Vivaldi extension connected (\(hello.extensionVersion ?? "unknown version")); sent enforcement state.")
        case .navigationBlocked(let message):
            handleNavigationBlocked(message)
        case .activateTabResult(let result):
            if !result.success { app.appendLog("Vivaldi could not activate the tab: \(result.error ?? "unknown")") }
        case .agentEvent(let message):
            app.buddy.apply(message)
        case .activeTabChanged, .closeTabResult:
            break
        }
    }

    private func handleNavigationBlocked(_ message: NavigationBlockedMessage) {
        if message.savedToReadAfter {
            let item = ReadAfterItem(url: message.url, title: message.title, domain: message.domain, savedAt: message.timestamp)
            try? app.store?.save(readAfter: item)
            readAfter = (try? app.store?.fetchReadAfter()) ?? readAfter
        }
        guard message.trigger != .sync else { return }
        if message.trigger == .sweep {
            // Tabs already open when blocking began: no strike, but the meep says what went.
            let name = message.domain.hasPrefix("www.") ? String(message.domain.dropFirst(4)) : message.domain
            app.appendLog("Sweep closed \(message.url).")
            if !sweptNames.contains(name) { sweptNames.append(name) }
            sweepAnnounce?.cancel()
            let announce = DispatchWorkItem { [weak self] in
                guard let self, !self.sweptNames.isEmpty else { return }
                self.app.buddy.siteClosed(self.sweptNames, why: nil)
                self.sweptNames = []
            }
            sweepAnnounce = announce
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: announce)
            return
        }
        if message.trigger == .budget {
            // Outside a session: no strike, just say why the tab went away.
            let name = message.domain.hasPrefix("www.") ? String(message.domain.dropFirst(4)) : message.domain
            let why = message.detail ?? "limit reached"
            lastStatus = "Closed \(name): \(why)"
            app.appendLog("Budget closed \(message.url) (\(why)).")
            app.buddy.siteClosed([name], why: why)
            Task { await app.notifications?.deliver(identifier: "budget-\(name)", title: "\(name) closed", body: "\(why.prefix(1).uppercased() + why.dropFirst()).") }
            return
        }
        lastStatus = "Closed \(message.domain)"
        app.appendLog("Extension closed \(message.url)\(message.savedToReadAfter ? " (saved to read-after)" : "").")
        registerStrike(
            source: .extensionBlock,
            target: message.domain,
            ruleID: message.ruleID.flatMap(UUID.init(uuidString:)),
            headline: nil
        )
    }

    // MARK: Off-limits browsers (spec §7.3)

    private func handleActivation(bundleID: String?, processID: pid_t?) {
        guard let bundleID, let processID else { return }
        syncUnit()
        let action = OffLimitsBrowserPolicy.decide(
            bundleID: bundleID,
            dayState: dayState,
            offLimitsBundleIDs: offLimitsBundleIDs,
            allowedApps: activeUnit?.allowedApps ?? [],
            ownBundleID: ownBundleID,
            priorAttemptsThisUnit: unitID.map {
                StrikePolicy.priorBrowserAttempts(strikes, unitID: $0, unitStartedAt: effectiveUnitStart)
            } ?? 0
        )
        if action != .none, let running = NSRunningApplication(processIdentifier: processID) {
            let name = running.localizedName ?? bundleID
            switch action {
            case .hide:
                running.hide()
                app.appendLog("Hid off-limits browser \(name).")
            case .terminate:
                // Normal termination only; the browser may ask to save state. Never force.
                running.terminate()
                app.appendLog("Asked off-limits browser \(name) to quit.")
            case .none:
                break
            }
            registerStrike(source: .browserApp, target: bundleID, ruleID: nil, headline: "\(name) is off-limits during sessions")
            return
        }
        // Event-driven sampling so returns and drift register immediately (spec §5).
        if bundleID != ownBundleID {
            app.sampleForegroundApp()
        }
    }

    // MARK: Observations

    /// Called for every classified sample. Tracks where the user left off and detects returns.
    func observe(event: ActivityEvent, observation: ObservationMetadata) {
        syncUnit()
        let feedRule = matchingFeedRule(observation)
        let isOffLimits = offLimitsBundleIDs.contains { $0.lowercased() == event.appBundleID.lowercased() }
        let windowID = observation.browserTabID == nil ? nil : app.bridgeService.latestActiveTab?.windowID
        let before = tracker
        tracker.observe(event: event, browserWindowID: windowID, isFeed: feedRule != nil, isOffLimitsBrowser: isOffLimits, ownBundleID: ownBundleID)
        if tracker != before { try? app.store?.saveSetting(key: "work_context_tracker", value: tracker) }
        if let onTask = tracker.lastOnTask, onTask != lastSavedOnTask, dayState == .unit {
            lastSavedOnTask = onTask
            app.day.recordOnTaskContext(onTask)
        }

        detectReturn(event: event, isFeed: feedRule != nil)
        enforceTitleRules(event: event, observation: observation)
        app.buddy.observe(activity: feedRule != nil ? .distracted : event.state)

        // Backup for Layer 1: if the extension is not connected, close a feed tab from the app.
        if let feedRule, dayState.blocksFeeds, FeedBlockingDefaults.isVivaldi(event.appBundleID),
           let tabID = observation.browserTabID, let domain = observation.domain {
            let extensionQuiet = app.bridgeService.lastHostContactAt.map { Date().timeIntervalSince($0) > 30 } ?? true
            let notRecent = lastBackupCloseAt.map { Date().timeIntervalSince($0) > 10 } ?? true
            if extensionQuiet, notRecent {
                lastBackupCloseAt = Date()
                _ = app.bridgeService.queueCloseTab(tabID: tabID, expectedDomain: domain)
                registerStrike(source: .extensionBlock, target: domain, ruleID: feedRule.id, headline: nil)
            }
        }
    }

    // MARK: Layer 3 backstop (spec §7.4)

    /// Instant-block title rules: hide the app and show the card.
    private func enforceTitleRules(event: ActivityEvent, observation: ObservationMetadata) {
        guard dayState.blocksFeeds, event.appBundleID != ownBundleID,
              !(activeUnit?.allowedApps.contains { $0.lowercased() == event.appBundleID.lowercased() } ?? false),
              let rule = TitleBlockPolicy.match(rules: app.rules, bundleID: event.appBundleID, windowTitle: observation.windowTitle) else { return }
        if let running = NSRunningApplication(processIdentifier: pid_t(observation.processID)) {
            running.hide()
            app.appendLog("Hid \(observation.appName): window title matched “\(rule.pattern)”.")
        }
        registerStrike(source: .title, target: event.appBundleID, ruleID: rule.id, headline: "“\(rule.pattern)” is blocked during the day")
    }

    /// Local vision result for an uncovered app or page during a unit.
    func visionResult(_ classification: ClassificationResult, observation: ObservationMetadata) {
        let verdict = VisionVerdict(category: classification.category, confidence: classification.confidence, at: Date())
        defer { lastVisionVerdict = verdict }
        guard dayState == .unit, observation.appBundleID != ownBundleID,
              !(activeUnit?.allowedApps.contains { $0.lowercased() == observation.appBundleID.lowercased() } ?? false),
              matchingFeedRule(observation) == nil,
              VisionBackstopPolicy.shouldAct(current: verdict, previous: lastVisionVerdict) else { return }
        let target: String
        if FeedBlockingDefaults.isVivaldi(observation.appBundleID), let tabID = observation.browserTabID, let domain = observation.domain {
            _ = app.bridgeService.queueCloseTab(tabID: tabID, expectedDomain: domain)
            target = domain
        } else {
            NSRunningApplication(processIdentifier: pid_t(observation.processID))?.hide()
            target = observation.appBundleID
        }
        app.appendLog(String(format: "Vision backstop: %@ looked like %@ (%.2f).", target, classification.category.rawValue, classification.confidence))
        registerStrike(source: .vision, target: target, ruleID: nil, headline: "This looked like a feed")
        lastVisionVerdict = nil
    }

    private func matchingFeedRule(_ observation: ObservationMetadata) -> Rule? {
        guard observation.domain != nil || observation.url != nil else { return nil }
        return app.rules.first { $0.enabled && $0.isFeedRule && $0.matches(observation) }
    }

    private func detectReturn(event: ActivityEvent, isFeed: Bool) {
        let context = tracker.best(now: event.observedAt)
        guard ReturnDetector.isReturn(event: event, context: context, isFeed: isFeed) else { return }
        let window: TimeInterval = 15 * 60
        var returnedNow = false
        for index in strikes.indices {
            guard let shown = strikes[index].cardShownAt,
                  strikes[index].returnedAt == nil,
                  event.observedAt >= shown,
                  event.observedAt.timeIntervalSince(shown) <= window else { continue }
            strikes[index].recordReturn(at: event.observedAt)
            returnedNow = true
            try? app.store?.save(strike: strikes[index])
            if let seconds = strikes[index].timeToReturnSeconds {
                app.appendLog(String(format: "Returned to work %.0f s after the card.", seconds))
            }
        }
        todayStrikes = strikes
        if returnedNow {
            app.buddy.returned()
            app.timelapse.mark(.returned, at: event.observedAt)
        }
        // The card closes on its own when the user is back, but stays readable for a moment first.
        if let strikeID = card.strikeID,
           let strike = strikes.first(where: { $0.id == strikeID }),
           let shown = strike.cardShownAt,
           Date().timeIntervalSince(shown) >= 4,
           card.mode == .roast {
            closeCard(outcome: .returned)
        }
    }

    // MARK: Strikes and the card (spec §7.5, §7.6)

    private func registerStrike(source: StrikeSource, target: String, ruleID: UUID?, headline: String?) {
        syncUnit()
        let now = Date()
        let state = dayState
        guard state.blocksFeeds || source == .browserApp else { return }

        var strikeNumber: Int?
        var strike: Strike?
        if state.countsStrikes, let unitID {
            if StrikePolicy.isDuplicate(target: target, at: now, recent: strikes) { return }
            let number = StrikePolicy.nextStrikeNumber(strikes, unitID: unitID, unitStartedAt: effectiveUnitStart)
            let created = Strike(unitID: unitID, at: now, source: source, target: target, ruleID: ruleID, strikeNumber: number, cardShownAt: now)
            strikes.append(created)
            todayStrikes = strikes
            try? app.store?.save(strike: created)
            app.day.recordStrike()
            strikeNumber = number
            strike = created
        }

        let kind = strikeNumber.map(StrikePolicy.cardKind(strikeNumber:)) ?? .roast
        let context = roastContext(attempted: displayName(forTarget: target), strikeNumber: strikeNumber)
        let pooled = unitID.flatMap { roastPool.take(unitID: $0) }
        let line = pooled ?? RoastTemplates.fallback(context: context, seed: Int(now.timeIntervalSince1970))
        remember(line)

        showCard(strike: strike, kind: kind, line: line, fromModel: pooled != nil, attempted: displayName(forTarget: target), headline: headline)
        app.buddy.noticed(line.title)
        if strike != nil { app.timelapse.mark(.strike, at: now) }

        if let strike {
            let intervention = StoredIntervention(
                episodeID: strike.id,
                createdAt: now,
                action: InterventionAction(stage: strike.strikeNumber, surface: kind == .blocker ? .blockerCard : .blockCard),
                message: line.interventionMessage,
                modelID: pooled != nil ? roastModel : nil,
                unitID: strike.unitID,
                strikeID: strike.id
            )
            try? app.store?.save(intervention: intervention)
        }

        if pooled == nil, kind == .roast {
            requestSpecificRoast(context: context, strikeID: strike?.id)
        }
        refillRoastPoolIfNeeded()
    }

    private func displayName(forTarget target: String) -> String {
        if target.contains("."), !target.contains(" "),
           let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) {
            return FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        }
        return target
    }

    private func roastContext(attempted: String?, strikeNumber: Int?) -> RoastContext {
        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        let minutesIn = Int(now.timeIntervalSince(effectiveUnitStart) / 60)
        let units = app.day.units
        let waiting = app.buddy.agentsWaiting
        return RoastContext(
            unitGoal: unitGoal,
            firstStep: activeUnit?.firstStep,
            minutesIntoUnit: minutesIn,
            minutesLeft: activeUnit.flatMap { unit -> Int? in
                let left = Int(unit.dueEnd.timeIntervalSince(now) / 60)
                return left > 0 ? left : nil  // past the plan there is no "minutes left"
            },
            strikeNumber: strikeNumber,
            attempted: attempted,
            timeOfDay: formatter.string(from: now),
            unitsDoneToday: units.isEmpty ? nil : units.filter { $0.status == .done || $0.status == .partial }.count,
            unitsPlannedToday: units.isEmpty ? nil : units.filter { $0.status != .skipped }.count,
            agentsWaiting: waiting > 0 ? waiting : nil,
            roastIntensity: roastIntensity,
            coachingPrompt: app.coachingPrompt,
            recentLinesToAvoid: recentLines
        )
    }

    private func remember(_ line: RoastLine) {
        recentLines.append(line.message)
        recentLines = Array(recentLines.suffix(20))
        try? app.store?.saveSetting(key: "recent_roast_lines", value: recentLines)
    }

    func hideCardForMeeting() { cardPanel?.orderOut(nil) }

    private func showCard(strike: Strike?, kind: StrikeCardKind, line: RoastLine, fromModel: Bool, attempted: String, headline: String?) {
        guard !app.meeting.inMeeting else { return }
        card.strikeID = strike?.id
        card.mode = kind == .blocker ? .blocker : .roast
        card.goal = unitGoal
        card.firstStep = activeUnit?.firstStep
        card.leftOff = tracker.best(now: Date())?.displayText(now: Date())
        card.roast = line
        card.roastIsFromModel = fromModel
        card.strikeNumber = strike?.strikeNumber
        card.attempted = attempted
        card.headline = headline
        card.selectedChip = nil
        card.blockerText = ""
        card.blockerInFlight = false
        card.blockerResponse = nil
        presentPanel()
    }

    private func presentPanel() {
        let panel = cardPanel ?? makePanel()
        cardPanel = panel
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let frame = screen?.visibleFrame {
            panel.setContentSize(NSSize(width: 560, height: card.mode == .blocker ? 470 : 330))
            panel.setFrameOrigin(NSPoint(x: frame.midX - panel.frame.width / 2, y: frame.midY - panel.frame.height / 2 + 80))
        }
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    private func makePanel() -> NSPanel {
        let panel = ReminderPanel(
            contentRect: NSRect(x: 0, y: 0, width: 560, height: 330),
            styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.onEscape = { [weak self] in self?.closeCard(outcome: .dismissed) }
        panel.contentViewController = NSHostingController(rootView: ReminderCardView(card: card, controller: self))
        return panel
    }

    func closeCard(outcome: StrikeOutcome?) {
        if let outcome, let id = card.strikeID, let index = strikes.firstIndex(where: { $0.id == id }), strikes[index].outcome == nil {
            strikes[index].outcome = outcome
            try? app.store?.save(strike: strikes[index])
            todayStrikes = strikes
        }
        card.strikeID = nil
        cardPanel?.orderOut(nil)
    }

    // MARK: Card actions

    func backToIt() {
        closeCard(outcome: .returned)
        guard let context = tracker.best(now: Date()) else { return }
        if context.isBrowserTab, let tabID = context.browserTabID {
            NSRunningApplication.runningApplications(withBundleIdentifier: context.appBundleID).first?.activate()
            app.bridgeService.queueActivateTab(tabID: tabID, windowID: context.browserWindowID)
        } else if let running = NSRunningApplication.runningApplications(withBundleIdentifier: context.appBundleID).first {
            running.activate()
            if let title = context.windowTitle {
                AccessibilityWindowRaiser.raise(processID: running.processIdentifier, title: title)
            }
        } else if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: context.appBundleID) {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            self?.app.sampleForegroundApp()
        }
    }

    func openBlockerFlow() {
        card.mode = .blocker
        presentPanel()
    }

    func submitBlocker() {
        guard !card.blockerInFlight else { return }
        let strikeID = card.strikeID ?? UUID()
        let chip = card.selectedChip
        let text = card.blockerText
        card.blockerInFlight = true
        let request = BlockerRequest(
            unitGoal: unitGoal,
            firstStep: activeUnit?.firstStep,
            chip: chip,
            text: text,
            minutesIntoUnit: Int(Date().timeIntervalSince(effectiveUnitStart) / 60),
            strikes: unitStrikes.count,
            lastOnTaskContext: tracker.best(now: Date())?.displayText(now: Date())
        )
        let fallback = BlockerFallbacks.response(chip: chip, goal: unitGoal)
        let model = blockerModel
        let client = claude
        Task {
            var response = BlockerResponse(
                strikeID: strikeID, createdAt: Date(), chip: chip, text: text.isEmpty ? nil : text,
                nextStep: fallback.nextStep, encouragement: fallback.encouragement
            )
            if client.hasAPIKey {
                do {
                    let output = try await client.structured(
                        BlockerModelOutput.self,
                        model: model,
                        system: RoastPrompts.blockerSystem,
                        user: RoastPrompts.blockerUserMessage(request),
                        effort: ClaudeFeature.blocker.defaultEffort,
                        schemaJSON: RoastPrompts.blockerSchema,
                        maxTokens: 4000,
                        timeout: 30
                    )
                    if output.isValid {
                        response = BlockerResponse(
                            strikeID: strikeID, createdAt: Date(), chip: chip, text: text.isEmpty ? nil : text,
                            nextStep: output.nextStep, encouragement: output.encouragement,
                            proposedGoalRewrite: output.proposedGoalRewrite, modelID: model
                        )
                    }
                } catch {
                    app.appendLog("Blocker response from Claude failed; using fallback: \(error)")
                }
            }
            try? app.store?.save(blockerResponse: response)
            if card.strikeID == strikeID || card.strikeID == nil {
                card.blockerResponse = response
            }
            card.blockerInFlight = false
            if let index = strikes.firstIndex(where: { $0.id == strikeID }), strikes[index].outcome == nil {
                strikes[index].outcome = .blocker
                try? app.store?.save(strike: strikes[index])
            }
        }
    }

    /// The goal rewrite is a proposal; it changes the unit goal only when the user accepts it.
    func acceptGoalRewrite() {
        guard var response = card.blockerResponse, let rewrite = response.proposedGoalRewrite else { return }
        app.day.rewriteActiveUnitGoal(rewrite)
        response.accepted = true
        try? app.store?.save(blockerResponse: response)
        card.blockerResponse = response
        card.goal = unitGoal
    }

    /// "Tired": check the unit in as partly done and start its break now. Feeds and other browsers
    /// stay blocked during the break.
    func takeBreak() {
        closeCard(outcome: .blocker)
        app.day.tiredBreak()
        app.appendLog("Break started early after a blocker check-in.")
    }

    // MARK: Roast generation (spec §12.2)

    private func refillRoastPoolIfNeeded() {
        guard let unitID, roastPool.needsRefill, !poolRefillInFlight, claude.hasAPIKey, activeUnit != nil else { return }
        poolRefillInFlight = true
        let context = roastContext(attempted: nil, strikeNumber: nil)
        let model = roastModel
        let client = claude
        Task {
            defer { poolRefillInFlight = false }
            do {
                let batch = try await client.structured(
                    RoastBatch.self,
                    model: model,
                    system: RoastPrompts.system,
                    user: RoastPrompts.batchUserMessage(context: context, count: RoastPool.targetSize),
                    effort: ClaudeFeature.roast.defaultEffort,
                    schemaJSON: RoastPrompts.batchSchema,
                    maxTokens: 4000,
                    timeout: 60
                )
                roastPool.add(batch.roasts, unitID: unitID)
                app.appendLog("Pre-generated \(batch.roasts.filter(RoastValidator.isValid).count) roasts for this session.")
            } catch {
                app.appendLog("Roast pre-generation failed; templates will be used: \(error)")
            }
        }
    }

    /// Swaps a template line on the open card for a model-written one when it arrives.
    private func requestSpecificRoast(context: RoastContext, strikeID: UUID?) {
        guard claude.hasAPIKey else { return }
        let model = roastModel
        let client = claude
        Task {
            do {
                let batch = try await client.structured(
                    RoastBatch.self,
                    model: model,
                    system: RoastPrompts.system,
                    user: RoastPrompts.singleUserMessage(context: context),
                    effort: ClaudeFeature.roast.defaultEffort,
                    schemaJSON: RoastPrompts.batchSchema,
                    maxTokens: 4000,
                    timeout: 20
                )
                guard let line = batch.roasts.first(where: RoastValidator.isValid),
                      card.strikeID == strikeID, card.mode == .roast, cardPanel?.isVisible == true else { return }
                card.roast = line
                card.roastIsFromModel = true
                remember(line)
            } catch {
                app.appendLog("Roast generation failed; keeping the template line: \(error)")
            }
        }
    }

    // MARK: Read-after and blocklist

    func openReadAfter(_ item: ReadAfterItem) {
        guard let url = URL(string: item.url) else { return }
        try? app.store?.markReadAfterOpened(id: item.id)
        NSWorkspace.shared.open(url)
        readAfter = (try? app.store?.fetchReadAfter()) ?? readAfter
    }

    func addFeedRule(domain: String) {
        let cleaned = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            .split(separator: "/").first.map(String.init) ?? ""
        guard !cleaned.isEmpty else { return }
        do {
            let rule = try Rule(type: .domainBlacklist, pattern: cleaned, matchMode: .exactOrSubdomain, category: .socialMedia, instantBlock: true)
            try app.store?.save(rule: rule)
            app.refreshProductData()
        } catch {
            app.productError = "Could not add feed rule: \(error)"
        }
    }

    func addTitleRule(keyword: String) {
        let cleaned = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        do {
            let rule = try Rule(type: .titleKeywordBlacklist, pattern: cleaned, matchMode: .substring, category: .socialMedia, instantBlock: true)
            try app.store?.save(rule: rule)
            app.refreshProductData()
        } catch {
            app.productError = "Could not add title rule: \(error)"
        }
    }

    // MARK: Suggested feed domains (spec §7.1)

    @Published var suggestedDomains: [String] = []
    private var suggestionsAnnounced: Set<String> = []

    func refreshSuggestions() {
        let since = Date().addingTimeInterval(-24 * 60 * 60)
        let events = app.snapshot.activityEvents.filter { $0.observedAt >= since && FeedBlockingDefaults.isVivaldi($0.appBundleID) }
        let dismissed = Set((try? app.store?.fetchSetting(key: "dismissed_feed_suggestions", as: [String].self)) ?? [])
        suggestedDomains = FeedSuggestionDetector.candidates(
            events: events,
            strikes: strikes.filter { $0.at >= since },
            feedPatterns: app.rules.filter(\.isFeedRule).map(\.pattern),
            dismissed: dismissed
        )
        if let first = suggestedDomains.first(where: { !suggestionsAnnounced.contains($0) }) {
            suggestionsAnnounced.insert(first)
            app.buddy.say("You keep bouncing to \(first). Block it too? It's in Settings → Blocking.", mood: .noticed, seconds: 10)
        }
    }

    func dismissSuggestion(_ domain: String) {
        var dismissed = (try? app.store?.fetchSetting(key: "dismissed_feed_suggestions", as: [String].self)) ?? []
        dismissed.append(domain)
        try? app.store?.saveSetting(key: "dismissed_feed_suggestions", value: dismissed)
        suggestedDomains.removeAll { $0 == domain }
    }

    func setRule(_ rule: Rule, enabled: Bool) {
        var updated = rule
        updated.enabled = enabled
        try? app.store?.save(rule: updated)
        app.refreshProductData()
    }

    func attempts(for rule: Rule, days: Int = 7) -> Int {
        let since = Date().addingTimeInterval(TimeInterval(-days * 24 * 60 * 60))
        let all = (try? app.store?.fetchStrikes(since: since)) ?? []
        return all.filter { $0.ruleID == rule.id || $0.target == rule.pattern.lowercased() || $0.target.hasSuffix("." + rule.pattern.lowercased()) }.count
    }

    var medianTimeToReturnToday: TimeInterval? {
        let values = todayStrikes.compactMap(\.timeToReturnSeconds).sorted()
        guard !values.isEmpty else { return nil }
        let mid = values.count / 2
        return values.count % 2 == 0 ? (values[mid - 1] + values[mid]) / 2 : values[mid]
    }
}

// MARK: - Panel

final class ReminderPanel: NSPanel {
    var onEscape: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

// MARK: - Card view

struct ReminderCardView: View {
    @ObservedObject var card: ReminderCardModel
    let controller: FeedEnforcementController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                if let headline = card.headline {
                    Text(headline).font(.caption.weight(.semibold)).foregroundStyle(.orange)
                } else {
                    Text("Closed \(card.attempted)").font(.caption.weight(.semibold)).foregroundStyle(.orange)
                }
                Spacer()
                if let strike = card.strikeNumber {
                    Text("Strike \(strike) this session").font(.caption).foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("You're working on").font(.caption).foregroundStyle(.secondary)
                Text(card.goal).font(.title2.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                if let firstStep = card.firstStep {
                    Text("First step: \(firstStep)").font(.callout).foregroundStyle(.secondary)
                }
            }

            if let leftOff = card.leftOff {
                Label("Where you left off: \(leftOff)", systemImage: "arrow.uturn.backward.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            switch card.mode {
            case .roast:
                roastSection
            case .blocker:
                blockerSection
            }
        }
        .padding(24)
        .frame(width: 560)
        .background(.regularMaterial)
    }

    private var roastSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(card.roast.title).font(.headline)
                Text(card.roast.message).fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.orange.opacity(0.12)))

            HStack {
                Button("Something's blocking me") { controller.openBlockerFlow() }
                Spacer()
                Button("Back to it") { controller.backToIt() }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
            }
        }
    }

    private var blockerSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This bit is hard, isn't it? What's blocking you?").font(.headline)
            if let response = card.blockerResponse {
                VStack(alignment: .leading, spacing: 8) {
                    Label(response.nextStep, systemImage: "arrow.right.circle.fill").font(.body.weight(.medium))
                    Text(response.encouragement).foregroundStyle(.secondary)
                    if let rewrite = response.proposedGoalRewrite {
                        HStack {
                            Text("Smaller goal: \(rewrite)").font(.callout)
                            Spacer()
                            if response.accepted == true {
                                Label("Goal updated", systemImage: "checkmark").font(.caption)
                            } else {
                                Button("Use this goal") { controller.acceptGoalRewrite() }
                            }
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.blue.opacity(0.10)))
                HStack {
                    if response.chip == .tired {
                        Button("Take my break now") { controller.takeBreak() }
                    }
                    Spacer()
                    Button("Back to it") { controller.backToIt() }
                        .keyboardShortcut(.defaultAction)
                        .controlSize(.large)
                }
            } else {
                FlowChips(selected: $card.selectedChip)
                TextField("Or say it in one line", text: $card.blockerText)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { controller.submitBlocker() }
                HStack {
                    Button("Back to it") { controller.backToIt() }
                    Spacer()
                    if card.blockerInFlight { ProgressView().controlSize(.small) }
                    Button("Help me with the next step") { controller.submitBlocker() }
                        .keyboardShortcut(.defaultAction)
                        .controlSize(.large)
                        .disabled(card.blockerInFlight || (card.selectedChip == nil && card.blockerText.trimmingCharacters(in: .whitespaces).isEmpty))
                }
            }
        }
    }
}

private struct FlowChips: View {
    @Binding var selected: BlockerChip?

    var body: some View {
        HStack(spacing: 6) {
            ForEach(BlockerChip.allCases, id: \.self) { chip in
                Button(chip.rawValue) { selected = selected == chip ? nil : chip }
                    .buttonStyle(.bordered)
                    .tint(selected == chip ? .accentColor : .gray)
                    .controlSize(.small)
            }
        }
    }
}

// MARK: - Settings: Blocklist tab (spec §7.1)

struct BlocklistSettingsView: View {
    @ObservedObject var state: MenuAppState
    @ObservedObject var feed: FeedEnforcementController
    @State private var newTitleKeyword = ""

    var body: some View {
        Form {
            BlockedSitesSection(feed: feed)
            if !feed.suggestedDomains.isEmpty {
                Section("Suggested: sites you keep bouncing to near blocked feeds") {
                    ForEach(feed.suggestedDomains, id: \.self) { domain in
                        HStack {
                            Text(domain).bold()
                            Spacer()
                            Button("Block") { feed.addFeedRule(domain: domain); feed.dismissSuggestion(domain) }
                            Button("Not a feed") { feed.dismissSuggestion(domain) }
                        }
                    }
                }
            }
            Section("Window-title keywords (any app except Vivaldi: hidden on match)") {
                ForEach(state.rules.filter { $0.instantBlock && $0.type == .titleKeywordBlacklist }, id: \.id) { rule in
                    HStack(spacing: 12) {
                        Toggle("", isOn: Binding(get: { rule.enabled }, set: { feed.setRule(rule, enabled: $0) }))
                            .labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        Text(rule.pattern).fontWeight(.medium).foregroundStyle(rule.enabled ? .primary : .secondary)
                        Spacer()
                        Button(role: .destructive) { state.deleteRule(rule) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack {
                    TextField("Add a keyword, e.g. Reddit", text: $newTitleKeyword)
                        .onSubmit { feed.addTitleRule(keyword: newTitleKeyword); newTitleKeyword = "" }
                    Button("Add") { feed.addTitleRule(keyword: newTitleKeyword); newTitleKeyword = "" }
                        .disabled(newTitleKeyword.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("Off-limits apps during sessions (other browsers, Mail, …)") {
                TextEditor(text: $feed.offLimitsText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 120)
                HStack {
                    Menu("Add a running app") {
                        ForEach(OffLimitsAppChoices.running(excluding: feed.offLimitsBundleIDs), id: \.bundleID) { choice in
                            Button(choice.name) {
                                feed.offLimitsText += (feed.offLimitsText.hasSuffix("\n") || feed.offLimitsText.isEmpty ? "" : "\n") + choice.bundleID
                                feed.saveSettings()
                            }
                        }
                    }
                    .fixedSize()
                    Button("Save") { feed.saveSettings(); feed.pushEnforcementState() }
                }
                Text("One bundle ID per line. Opening one during a session hides it and shows the reminder card; opening it again in the same session quits it (a normal quit, never forced). A session's allowed apps and Vivaldi are never blocked.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Read later") {
                Toggle("Save specific posts from blocked sites to Read later", isOn: Binding(
                    get: { feed.readLaterEnabled }, set: { feed.setReadLaterEnabled($0) }
                ))
                Text("Off: blocked pages are just closed. The list shows at the end of Today when it has anything in it.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if feed.readLaterEnabled {
            Section("Read later list (\(feed.readAfter.count))") {
                if feed.readAfter.isEmpty {
                    Text("Specific posts you tried to open during work land here.").foregroundStyle(.secondary)
                }
                ForEach(feed.readAfter.prefix(30)) { item in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(item.title ?? item.url).lineLimit(1)
                            Text(item.domain).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Open") { feed.openReadAfter(item) }
                            .disabled(feed.dayState.blocksFeeds)
                    }
                }
            }
            }
        }
        .formStyle(.grouped)
        .onAppear { feed.refreshSuggestions() }
    }

}


// MARK: - Settings: AI tab

struct AISettingsView: View {
    @ObservedObject var state: MenuAppState
    @ObservedObject var feed: FeedEnforcementController
    @State private var apiKey = ""

    var body: some View {
        Form {
            TextProviderSection(state: state, feed: feed)
            Section("Anthropic API key") {
                LabeledContent("Key", value: feed.apiKeyStatus)
                HStack {
                    SecureField("Paste an Anthropic API key to store it in the Keychain", text: $apiKey)
                    Button("Save key") { feed.saveAPIKey(apiKey); apiKey = "" }.disabled(apiKey.isEmpty)
                }
            }
            Section("Roasts and the blocker card") {
                Picker("Roast intensity", selection: $feed.roastIntensity) {
                    Text("1 · dry").tag(1)
                    Text("2 · cheeky").tag(2)
                    Text("3 · founder-ego").tag(3)
                }
                .pickerStyle(.segmented)
                TextField("Roast model", text: $feed.roastModel)
                TextField("Blocker model", text: $feed.blockerModel)
                Text("Without a key, cards use the built-in roast templates. Screenshots never go to any API.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Save") { feed.saveSettings() }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Settings: text AI provider

struct TextProviderSection: View {
    @ObservedObject var state: MenuAppState
    @ObservedObject var feed: FeedEnforcementController
    @State private var settings = TextProviderSettings()
    @State private var openAIKey = ""
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        Section("Text AI provider (planning, roasts, blocker card, chat, summaries)") {
            Picker("Provider", selection: $settings.provider) {
                ForEach(TextProvider.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            if settings.provider == .anthropic {
                TextField("Base URL (empty = https://api.anthropic.com)", text: $settings.anthropicBaseURL)
                LabeledContent("Key", value: "Anthropic key below (\(APIKeyStore.source(.anthropic)))")
            } else {
                TextField("Base URL, e.g. https://api.openai.com/v1", text: $settings.openAIBaseURL)
                TextField("Model (used wherever a feature still names a Claude model)", text: $settings.openAIModel)
                Toggle("Send reasoning effort (turn off if the model or server rejects it)", isOn: $settings.openAISendsReasoningEffort)
                LabeledContent("API key", value: APIKeyStore.source(.openAIResponses))
                HStack {
                    SecureField("Paste a key for this endpoint (stored in the Keychain)", text: $openAIKey)
                    Button("Save key") {
                        feed.saveAPIKey(openAIKey, for: .openAIResponses)
                        openAIKey = ""
                    }
                    .disabled(openAIKey.isEmpty)
                }
                Text("Calls POST {base URL}/responses. Works with OpenAI and compatible servers. Screenshots are never sent.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Save provider") { save() }
                Button("Test connection") { test() }.disabled(testing)
                if testing { ProgressView().controlSize(.small) }
            }
            if let testResult { Text(testResult).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
        }
        .onAppear { settings = state.textProviderSettings }
    }

    private func save() {
        do {
            try state.store?.saveSetting(key: MenuAppState.textProviderSettingKey, value: settings)
            testResult = "Saved. \(settings.provider.displayName) is now used for all text features."
        } catch {
            testResult = "Could not save: \(error)"
        }
    }

    private func test() {
        save()
        let client = state.textClient
        testing = true
        testResult = nil
        Task {
            defer { testing = false }
            do {
                let reply = try await client.text(
                    model: ClaudeClient.defaultModel,
                    system: "Reply with exactly: ok",
                    user: "Connection test.",
                    effort: .low,
                    maxTokens: 2000,
                    timeout: 30
                )
                testResult = "Connected. Reply: \(reply.prefix(80))"
            } catch {
                testResult = "Failed: \(error)"
            }
        }
    }
}


/// Regular apps that are running now, for the off-limits picker.
enum OffLimitsAppChoices {
    struct Choice { let name: String; let bundleID: String }

    @MainActor
    static func running(excluding: [String]) -> [Choice] {
        let skip = Set(excluding.map { $0.lowercased() })
        let own = Bundle.main.bundleIdentifier?.lowercased()
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular }
            .compactMap { app -> Choice? in
                guard let id = app.bundleIdentifier, !skip.contains(id.lowercased()), id.lowercased() != own,
                      !FeedBlockingDefaults.isVivaldi(id), seen.insert(id).inserted else { return nil }
                return Choice(name: app.localizedName ?? id, bundleID: id)
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}


/// Blocked sites: closed outright during sessions; otherwise allowed a few opens per hour and some
/// minutes per day. Edits are drafted and saved together; anything laxer needs the typed sentence.
struct BlockedSitesSection: View {
    @ObservedObject var feed: FeedEnforcementController
    @State private var draft: [BlockedSiteSetting] = []
    @State private var saved: [BlockedSiteSetting] = []
    @State private var newDomain = ""
    @State private var confirming = false
    @State private var typed = ""

    private var changed: Bool { draft != saved }
    private var loosens: Bool { BlockedSiteChanges.loosens(saved: saved, edited: draft) }

    var body: some View {
        Section {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 8) {
                GridRow {
                    Text("On").gridColumnAlignment(.center)
                    Text("Site")
                    Text("Opens / hour").gridColumnAlignment(.trailing)
                    Text("Minutes / day").gridColumnAlignment(.trailing)
                    Text("")
                }
                .font(.caption).foregroundStyle(.secondary)
                Divider().gridCellUnsizedAxes(.horizontal)
                ForEach($draft) { $site in
                    GridRow {
                        Toggle("", isOn: $site.enabled).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        Text(site.pattern).fontWeight(.medium).lineLimit(1)
                            .foregroundStyle(site.enabled ? .primary : .secondary)
                        LimitStepper(value: $site.limit.opensPerHour, range: SiteLimit.opensRange, step: 1)
                        LimitStepper(value: $site.limit.minutesPerDay, range: SiteLimit.minutesRange, step: 5)
                        Button(role: .destructive) { draft.removeAll { $0.id == site.id } } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Remove \(site.pattern)")
                    }
                }
            }
            HStack {
                TextField("Add a site, e.g. youtube.com", text: $newDomain).onSubmit(add)
                Button("Add", action: add).disabled(newDomain.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                if changed {
                    Text(loosens ? "These changes loosen blocking." : "These changes only tighten blocking.")
                        .font(.caption).foregroundStyle(loosens ? .orange : .secondary)
                }
                Spacer()
                Button("Revert") { draft = saved }.disabled(!changed)
                Button("Save") {
                    if loosens { typed = ""; confirming = true } else { save() }
                }
                    .buttonStyle(.borderedProminent).disabled(!changed)
            }
        } header: {
            Text("Blocked sites")
        } footer: {
            Text("Closed instantly during a session. The rest of the time each site gets a few opens per hour and some minutes per day (0 means fully blocked); after that it closes until the hour or day rolls over. Pausing turns this off.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear(perform: reload)
        .sheet(isPresented: $confirming) { confirmSheet }
    }

    private var confirmSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Loosen blocking?").font(.title3.bold())
            Text("You're removing or turning off a site, or allowing more opens or minutes. To go ahead, type:")
            Text(BlockedSiteChanges.confirmationPhrase).font(.callout.monospaced()).textSelection(.disabled)
                .padding(6).background(RoundedRectangle(cornerRadius: 4).fill(Color.secondary.opacity(0.1)))
            TextField("Type the sentence", text: $typed)
            HStack {
                Button("Keep my limits") { confirming = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { confirming = false; save() }
                    .disabled(!BlockedSiteChanges.confirmed(typed))
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func add() {
        let cleaned = newDomain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            .split(separator: "/").first.map(String.init) ?? ""
        newDomain = ""
        guard !cleaned.isEmpty, !draft.contains(where: { $0.pattern.lowercased() == cleaned }) else { return }
        draft.append(BlockedSiteSetting(id: UUID(), pattern: cleaned, enabled: true, limit: .standard))
    }

    private func save() {
        feed.saveBlockedSites(draft)
        reload()
    }

    private func reload() {
        saved = feed.blockedSites
        draft = saved
    }
}

/// A compact number with − / + buttons, right-aligned.
private struct LimitStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    let step: Int

    var body: some View {
        HStack(spacing: 6) {
            Text("\(value)").monospacedDigit().frame(minWidth: 26, alignment: .trailing)
            Stepper("", value: $value, in: range, step: step).labelsHidden()
        }
    }
}
