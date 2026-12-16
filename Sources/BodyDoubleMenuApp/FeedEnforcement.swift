import AppKit
import BodyDoubleCore
import Security
import SwiftUI

// R1: feed blocking and the reminder card (spec §7). Policy decisions come from BodyDoubleCore;
// this file wires them to macOS, the Vivaldi bridge, the card panel and the Claude API.

// MARK: - API key storage (spec §12.1)

enum APIKeyStore {
    private static let service = "BodyDouble"
    private static let account = "anthropic_api_key"

    /// `ANTHROPIC_API_KEY` from the environment wins over the Keychain.
    static func load() -> String? {
        if let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !env.isEmpty { return env }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static var source: String {
        if let env = ProcessInfo.processInfo.environment["ANTHROPIC_API_KEY"], !env.isEmpty { return "environment" }
        return load() == nil ? "not set" : "Keychain"
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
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
    @Published var todayStrikes: [Strike] = []
    @Published var lastStatus = "Idle"
    @Published var breakUntil: Date?

    private var tracker = WorkContextTracker()
    private var strikes: [Strike] = []
    private var unitID: UUID?
    private var unitStartedAt = Date()
    private var roastPool = RoastPool()
    private var poolRefillInFlight = false
    private var recentLines: [String] = []
    private var cardPanel: NSPanel?
    private var activationObserver: NSObjectProtocol?
    private var lastBackupCloseAt: Date?

    private lazy var claude = ClaudeClient(apiKeyProvider: { APIKeyStore.load() })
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
        recentLines = (try? store.fetchSetting(key: "recent_roast_lines", as: [String].self)) ?? []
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

    var dayState: DayState {
        if let breakUntil, Date() < breakUntil, !app.monitoringPaused { return .breakTime }
        let now = Date()
        let windowActive = app.schedule.windows.isEmpty || app.schedule.activeWindow(at: now) != nil || app.manualMonitoringEnabled
        return DayStateResolver.resolveR1(
            monitoringPaused: app.monitoringPaused,
            hasGoal: app.currentGoal != nil,
            monitoringWindowActive: windowActive
        )
    }

    var unitGoal: String { app.currentGoal?.primaryGoal ?? "today's goal" }

    var unitStrikes: [Strike] {
        guard let unitID else { return [] }
        return StrikePolicy.strikesInUnit(strikes, unitID: unitID, unitStartedAt: effectiveUnitStart)
    }

    private var effectiveUnitStart: Date {
        StrikePolicy.pseudoUnitStart(goalSetAt: unitStartedAt, now: Date())
    }

    /// Starts a new pseudo-unit when the goal changes or a break ends.
    private func syncUnit() {
        if let breakUntil, Date() >= breakUntil {
            self.breakUntil = nil
            unitStartedAt = Date()
            app.appendLog("Break over: strikes reset.")
        }
        guard let goal = app.currentGoal else {
            unitID = nil
            return
        }
        if unitID != goal.id {
            let saved = try? app.store?.fetchSetting(key: "r1_unit", as: R1UnitRecord.self)
            unitID = goal.id
            unitStartedAt = saved?.goalID == goal.id ? saved!.startedAt : Date()
            try? app.store?.saveSetting(key: "r1_unit", value: R1UnitRecord(goalID: goal.id, startedAt: unitStartedAt))
            roastPool.reset(unitID: goal.id)
            refillRoastPoolIfNeeded()
        }
    }

    private struct R1UnitRecord: Codable {
        var goalID: UUID
        var startedAt: Date
    }

    private var workingDayEnd: Date? {
        let now = Date()
        guard let window = app.schedule.activeWindow(at: now) else { return nil }
        let calendar = Calendar.current
        var end = calendar.date(bySettingHour: window.end.hour, minute: window.end.minute, second: 0, of: now) ?? now
        if end <= now { end = calendar.date(byAdding: .day, value: 1, to: end) ?? end }
        return end
    }

    /// Recomputes the extension's state; the bridge delivers it only when it changed.
    func pushEnforcementState() {
        syncUnit()
        let state = EnforcementStateMessage.make(
            dayState: dayState,
            rules: app.rules,
            now: Date(),
            workingDayEnd: workingDayEnd,
            allowedDomains: dayState == .breakTime ? FeedBlockingDefaults.messagingDomains : []
        )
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
        guard message.trigger != .sweep, message.trigger != .sync else { return }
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
            allowedApps: [],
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
            registerStrike(source: .browserApp, target: bundleID, ruleID: nil, headline: "Vivaldi only during units")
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

        detectReturn(event: event, isFeed: feedRule != nil)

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

    private func matchingFeedRule(_ observation: ObservationMetadata) -> Rule? {
        guard observation.domain != nil || observation.url != nil else { return nil }
        return app.rules.first { $0.enabled && $0.isFeedRule && $0.matches(observation) }
    }

    private func detectReturn(event: ActivityEvent, isFeed: Bool) {
        let context = tracker.best(now: event.observedAt)
        guard ReturnDetector.isReturn(event: event, context: context, isFeed: isFeed) else { return }
        let window: TimeInterval = 15 * 60
        for index in strikes.indices {
            guard let shown = strikes[index].cardShownAt,
                  strikes[index].returnedAt == nil,
                  event.observedAt >= shown,
                  event.observedAt.timeIntervalSince(shown) <= window else { continue }
            strikes[index].recordReturn(at: event.observedAt)
            try? app.store?.save(strike: strikes[index])
            if let seconds = strikes[index].timeToReturnSeconds {
                app.appendLog(String(format: "Returned to work %.0f s after the card.", seconds))
            }
        }
        todayStrikes = strikes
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
            strikeNumber = number
            strike = created
        }

        let kind = strikeNumber.map(StrikePolicy.cardKind(strikeNumber:)) ?? .roast
        let context = roastContext(attempted: displayName(forTarget: target), strikeNumber: strikeNumber)
        let pooled = unitID.flatMap { roastPool.take(unitID: $0) }
        let line = pooled ?? RoastTemplates.fallback(context: context, seed: Int(now.timeIntervalSince1970))
        remember(line)

        showCard(strike: strike, kind: kind, line: line, fromModel: pooled != nil, attempted: displayName(forTarget: target), headline: headline)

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
        return RoastContext(
            unitGoal: unitGoal,
            minutesIntoUnit: minutesIn,
            strikeNumber: strikeNumber,
            attempted: attempted,
            timeOfDay: formatter.string(from: now),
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

    private func showCard(strike: Strike?, kind: StrikeCardKind, line: RoastLine, fromModel: Bool, attempted: String, headline: String?) {
        card.strikeID = strike?.id
        card.mode = kind == .blocker ? .blocker : .roast
        card.goal = unitGoal
        card.firstStep = nil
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
            firstStep: nil,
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

    /// The goal rewrite is a proposal; it changes the goal only when the user accepts it.
    func acceptGoalRewrite() {
        guard var response = card.blockerResponse, let rewrite = response.proposedGoalRewrite, let goal = app.currentGoal else { return }
        app.saveGoal(
            primary: rewrite,
            secondaryText: goal.secondaryGoals.joined(separator: "\n"),
            supportingText: goal.acceptableSupportingActivities.joined(separator: "\n"),
            completion: goal.completionPercentage
        )
        response.accepted = true
        try? app.store?.save(blockerResponse: response)
        card.blockerResponse = response
        card.goal = unitGoal
    }

    /// "Tired": end this stretch and take a real break. Feeds and other browsers stay blocked.
    func takeBreak(minutes: Int = 10) {
        breakUntil = Date().addingTimeInterval(TimeInterval(minutes * 60))
        closeCard(outcome: .blocker)
        pushEnforcementState()
        app.appendLog("Break started for \(minutes) minutes after a blocker check-in.")
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(minutes * 60 + 1)) { [weak self] in
            self?.pushEnforcementState()
        }
    }

    // MARK: Roast generation (spec §12.2)

    private func refillRoastPoolIfNeeded() {
        guard let unitID, roastPool.needsRefill, !poolRefillInFlight, claude.hasAPIKey, app.currentGoal != nil else { return }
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
                app.appendLog("Pre-generated \(batch.roasts.filter(RoastValidator.isValid).count) roasts for this unit.")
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
                    Text("Strike \(strike) this unit").font(.caption).foregroundStyle(.secondary)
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
                        Button("Take a 10-minute break") { controller.takeBreak() }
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
    @State private var newDomain = ""
    @State private var apiKey = ""

    var body: some View {
        Form {
            Section("Feed sites (closed instantly during the working day)") {
                ForEach(state.rules.filter(\.isFeedRule), id: \.id) { rule in
                    HStack {
                        Toggle(isOn: Binding(get: { rule.enabled }, set: { feed.setRule(rule, enabled: $0) })) {
                            Text(rule.pattern).bold()
                        }
                        Spacer()
                        Text("\(feed.attempts(for: rule)) attempts / 7 days").font(.caption).foregroundStyle(.secondary)
                        Button(role: .destructive) { state.deleteRule(rule) } label: { Image(systemName: "trash") }
                    }
                }
                HStack {
                    TextField("Add a site, e.g. youtube.com", text: $newDomain)
                        .onSubmit { add() }
                    Button("Add") { add() }.disabled(newDomain.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            Section("Today") {
                LabeledContent("Day state", value: feed.dayState.rawValue)
                LabeledContent("Strikes today", value: "\(feed.todayStrikes.count)")
                LabeledContent("Median time to return", value: feed.medianTimeToReturnToday.map { String(format: "%.0f s", $0) } ?? "—")
                LabeledContent("Extension", value: feed.lastStatus)
            }
            Section("Other browsers (hidden, then quit, during units)") {
                TextEditor(text: $feed.offLimitsText)
                    .font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 120)
                Text("One bundle ID per line. Vivaldi is never blocked. Quitting is always a normal quit, never forced.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Roasts and Claude API") {
                Picker("Roast intensity", selection: $feed.roastIntensity) {
                    Text("1 · dry").tag(1)
                    Text("2 · cheeky").tag(2)
                    Text("3 · founder-ego").tag(3)
                }
                .pickerStyle(.segmented)
                TextField("Roast model", text: $feed.roastModel)
                TextField("Blocker model", text: $feed.blockerModel)
                LabeledContent("API key", value: feed.apiKeyStatus)
                HStack {
                    SecureField("Paste an Anthropic API key to store it in the Keychain", text: $apiKey)
                    Button("Save key") { feed.saveAPIKey(apiKey); apiKey = "" }.disabled(apiKey.isEmpty)
                }
                Text("Without a key, cards use the built-in roast templates. Screenshots never go to the API.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Save blocking settings") { feed.saveSettings(); feed.pushEnforcementState() }
            }
            Section("Read after (\(feed.readAfter.count))") {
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
        .formStyle(.grouped)
    }

    private func add() {
        feed.addFeedRule(domain: newDomain)
        newDomain = ""
    }
}
