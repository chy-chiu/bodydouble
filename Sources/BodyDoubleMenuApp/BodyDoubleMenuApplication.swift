import BodyDoubleCore
import AppKit
import SwiftUI
import ServiceManagement

@main
enum BodyDoubleMenuApplication {
    static func main() {
        let app = NSApplication.shared
        let delegate = BodyDoubleAppDelegate.shared
        BodyDoubleDebugFileLog.write("main() entered")
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class BodyDoubleAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    static let shared = BodyDoubleAppDelegate()

    private let state = MenuAppState()
    private var statusItem: NSStatusItem?
    private var pauseMenuItem: NSMenuItem?
    private var startMenuItem: NSMenuItem?
    private var endSessionMenuItem: NSMenuItem?
    private var dayMenuItem: NSMenuItem?
    private var progressMenuItem: NSMenuItem?
    private var planMenuItem: NSMenuItem?
    private var statusTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        BodyDoubleDebugFileLog.write("applicationDidFinishLaunching")
        installMainMenu()
        installStatusMenu()
        state.applyWatchdog()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatusTitle() }
        }
        statusTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    /// The unit, break or pause countdown sits next to the menu bar icon.
    private func updateStatusTitle() {
        let text = state.day.menuBarText
        let title = text.map { " " + $0 } ?? ""
        if statusItem?.button?.title != title {
            statusItem?.button?.title = title
            statusItem?.button?.imagePosition = .imageLeading
        }
    }

    /// Quitting first goes through Meep (see QuitGate); logout, restart and shutdown don't.
    /// Then an open timelapse gets up to 3 s to finish writing.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let systemQuit = QuitGate.isSystemQuit
        if !state.quitGate.approved && !systemQuit {
            state.quitGate.present()
            return .terminateCancel
        }
        Watchdog.allowQuit()
        guard state.timelapse.isRecording else { return .terminateNow }
        let timelapse = state.timelapse
        Task { @MainActor in
            let finished = Task { await timelapse.finishForQuit() }
            let deadline = Task { try? await Task.sleep(for: .seconds(3)) }
            _ = await Task {
                await withTaskGroup(of: Void.self) { group in
                    group.addTask { await finished.value }
                    group.addTask { await deadline.value }
                    await group.next()
                    group.cancelAll()
                }
            }.value
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        state.stopManagedServices()
    }

    @objc private func openDashboard() { state.showProductWindow(tab: .today) }
    @objc private func openChat() { state.showProductWindow(tab: .chat) }
    @objc private func openSettings() { state.showSettingsWindow() }
    @objc private func toggleBuddy() { state.buddy.toggle() }
    @objc private func toggleMonitoring() { state.toggleMonitoringPause() }
    @objc private func openPlanning() { state.day.openPlanning() }
    @objc private func startUnitNow() { state.day.showAdHocPrompt() }
    @objc private func endDay() { state.day.requestEndDay() }
    @objc private func endSession() { state.day.endSessionPrompt() }





    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func installStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let image = AppIcons.menuBarImage() {
            item.button?.image = image
        } else {
            item.button?.title = "BD"
        }
        let menu = NSMenu()
        menu.delegate = self
        dayMenuItem = addStatusLine("No plan", to: menu)
        progressMenuItem = addStatusLine("", to: menu)
        menu.addItem(.separator())
        planMenuItem = add(menuItem: "Plan Today…", action: #selector(openPlanning), to: menu)
        startMenuItem = add(menuItem: "Start a Session Now", action: #selector(startUnitNow), to: menu)
        startMenuItem?.toolTip = "⌃⌥⌘B from anywhere"
        endSessionMenuItem = add(menuItem: "End Session…", action: #selector(endSession), to: menu)
        add(menuItem: "End Day…", action: #selector(endDay), to: menu)
        // Pause is hidden: it appears in place of End Day only while ⌥ is held (or while paused).
        let pause = add(menuItem: "Pause…", action: #selector(toggleMonitoring), to: menu)
        pause.keyEquivalentModifierMask = .option
        pause.isAlternate = true
        pauseMenuItem = pause
        menu.addItem(.separator())
        add(menuItem: "Dashboard", action: #selector(openDashboard), to: menu)
        add(menuItem: "Chat", action: #selector(openChat), to: menu)
        add(menuItem: "Show/Hide Buddy", action: #selector(toggleBuddy), to: menu)
        add(menuItem: "Settings…", action: #selector(openSettings), to: menu)
        menu.addItem(.separator())
        add(menuItem: "Quit BodyDouble", action: #selector(quit), to: menu)
        item.menu = menu
        statusItem = item
        BodyDoubleDebugFileLog.write("status menu installed")
    }

    /// Only cheap in-memory reads here: anything slow delays the menu appearing.
    func menuWillOpen(_ menu: NSMenu) {
        guard menu === statusItem?.menu else { return }
        let day = state.day
        dayMenuItem?.title = day.menuBarText.map { "\(day.statusLine) · \($0)" } ?? day.statusLine
        if state.meeting.inMeeting { dayMenuItem?.title = "In a meeting · " + (dayMenuItem?.title ?? "") }
        let planned = day.units.filter { $0.status != .skipped }.count
        let done = day.units.filter { $0.status == .done || $0.status == .partial }.count
        progressMenuItem?.title = planned == 0 ? "Today: nothing planned" : "Today: \(done)/\(planned) sessions · \(state.feed.todayStrikes.count) strikes"
        let inSession = day.activeUnit != nil
        startMenuItem?.isHidden = inSession
        endSessionMenuItem?.isHidden = !inSession
        let paused = day.activePause != nil
        pauseMenuItem?.title = paused ? "Resume" : "Pause…"
        pauseMenuItem?.isAlternate = !paused
        pauseMenuItem?.keyEquivalentModifierMask = paused ? [] : .option
        planMenuItem?.isHidden = day.plan?.committedAt != nil && day.plan?.noWork == false
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "BodyDouble")
        appMenu.addItem(withTitle: "Quit BodyDouble", action: #selector(quit), keyEquivalent: "q").target = self
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)


        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Dashboard", action: #selector(openDashboard), keyEquivalent: "1").target = self
        windowMenu.addItem(withTitle: "Chat", action: #selector(openChat), keyEquivalent: "2").target = self
        windowMenu.addItem(withTitle: "Settings", action: #selector(openSettings), keyEquivalent: ",").target = self
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApplication.shared.mainMenu = mainMenu
        BodyDoubleDebugFileLog.write("main menu installed")
    }

    @discardableResult
    private func add(menuItem title: String, action: Selector, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    private func addStatusLine(_ title: String, to menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
        return item
    }
}

enum BodyDoubleDebugFileLog {
    static let url = URL(fileURLWithPath: "/tmp/bodydouble-debug.log")

    static func write(_ message: String) {
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(message)\n"
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: url.path),
           let handle = try? FileHandle(forWritingTo: url) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }
}

private enum InferenceRequestError: Error, CustomStringConvertible {
    case invalidURL(String)
    case httpStatus(Int, String)
    case invalidResponse(String)

    var description: String {
        switch self {
        case .invalidURL(let url):
            return "Invalid inference URL: \(url)"
        case .httpStatus(let status, let body):
            return "HTTP \(status): \(String(body.prefix(300)))"
        case .invalidResponse(let body):
            return "Invalid inference response: \(String(body.prefix(300)))"
        }
    }
}

private struct DirectClassification: Decodable {
    var state: ActivityState
    var category: ActivityCategory
    var confidence: Double
    var goalRelevance: Double
    var reason: String
    var visibleActivitySummary: String?
    var sensitiveContentDetected: Bool

    enum CodingKeys: String, CodingKey {
        case state
        case category
        case confidence
        case goalRelevance = "goal_relevance"
        case reason
        case visibleActivitySummary = "visible_activity_summary"
        case sensitiveContentDetected = "sensitive_content_detected"
    }
}

@MainActor
final class MenuAppState: ObservableObject {
    @Published var monitoringStatus = "Development"
    @Published var primaryGoal = "No goal set"
    @Published var activityState = ActivityState.uncertain
    @Published var classificationCategory = "other"
    @Published var classificationConfidence = "0.00"
    @Published var classificationGoalRelevance = "0.00"
    @Published var classificationSource = "none"
    @Published var classificationReason = "No classification yet."
    @Published var eventCount = 0
    @Published var browserStatus = "Disconnected"
    @Published var captureStatus = "Not captured"
    @Published var notificationStatus = "Unknown"
    @Published var inferenceStatus = "Not checked"
    @Published var permissionStatus = "Unknown"
    @Published var foregroundStatus = "Not sampled"
    @Published var windowTitleStatus = "Not sampled"
    @Published var bridgeSocketPath = "Unknown"
    @Published var inferenceSocketPath = "Unknown"
    @Published var inferenceHTTPBaseURL = ProcessInfo.processInfo.environment["BODYDOUBLE_OPENAI_BASE_URL"] ?? "http://127.0.0.1:8080/v1"
    @Published var inferenceModel = ProcessInfo.processInfo.environment["BODYDOUBLE_OPENAI_MODEL"] ?? "Qwen/Qwen3.5-4B"
    @Published var inferenceSocketExists = false
    @Published var lastInferencePayload = ""
    @Published var lastResponsePayload = ""
    @Published var debugLog = ""
    @Published var selectedProductTab = ProductTab.today
    @Published var snapshot = BodyDoubleSnapshot()
    @Published var todayMetrics: DailyDashboardMetrics?
    @Published var weekMetrics: WeeklyDashboardMetrics?
    @Published var currentGoal: GoalContext?
    @Published var rules: [Rule] = []
    @Published var schedule = Schedule(windows: [])
    @Published var chatMessages: [ChatMessage] = []
    @Published var monitoringPaused = false
    @Published var manualMonitoringEnabled = false
    @Published var launchAtLoginEnabled = false
    /// The watchdog launch agent (see Watchdog): reopens the app after a force quit.
    @Published var reopenAfterForceQuit = true
    @Published var coachingPrompt = "Be direct, calm, specific, and help me choose the smallest useful next action."
    @Published var coachingExamples = "This is avoidance. Close it before five minutes becomes two hours.\nYou do not need to feel ready. Do the smallest next step."
    @Published var pendingProposal: ChatWriteProposal?
    @Published var productError: String?
    @Published var dailySummary: DailySummary?
    @Published var weeklySummary: WeeklySummary?
    @Published var summaryGenerationInFlight = false
    @Published var goalPromptRepeatMinutes = 5.0
    @Published var idleThresholdSeconds = 600.0
    private var presence = PresenceTracker()
    private var presenceCheckRunning = false

    /// Seconds since the user was last known to be at the Mac: input, or seen on camera.
    /// After a minute without input the camera is checked every 15 s (in the background).
    func presentIdleSeconds(now: Date = Date()) -> TimeInterval {
        let raw = IdleTimeReader.idleSeconds()
        if presence.shouldCheck(rawIdle: raw, now: now), !presenceCheckRunning {
            presenceCheckRunning = true
            let image = timelapse.presenceImage
            Task.detached(priority: .utility) {
                let visible = image.map(PresenceDetector.personVisible(in:))
                await MainActor.run {
                    self.presence.record(visible: visible, now: Date())
                    self.presenceCheckRunning = false
                }
            }
        }
        return presence.effectiveIdle(rawIdle: raw, now: now)
    }
    @Published var montageMaximumSide = 2048.0
    @Published var episodeTimeoutSeconds = 4 * 60 * 60.0
    @Published var currentWorkWindow = "Manual / always on"

    var store: SQLiteStore?
    let bridgeService = NativeBridgeService()
    lazy var feed = FeedEnforcementController(app: self)
    lazy var day = DayController(app: self)
    lazy var buddy = BuddyController(app: self)
    lazy var quitGate = QuitGate(app: self)
    let meeting = MeetingDetector()
    lazy var timelapse = TimelapseController(app: self)
    private let screenCapture = ScreenCaptureKitService()
    let notifications = NotificationService.sharedIfAvailable
    var inferenceClient: InferenceSidecarClient?
    private var sidecarSupervisor: SidecarProcessSupervisor?
    private var bridgeServer: NativeBridgeSocketServer?
    private var debugWindow: NSWindow?
    var productWindow: NSWindow?
    var settingsWindow: NSWindow?
    var goalPromptWindow: NSWindow?
    var overlayWindows: [NSWindow] = []
    var interventionWindow: NSWindow?
    var chatSession: ChatSession?
    var chatContextEpisodeID: UUID?
    var activeEpisode: DistractionEpisode?
    var returnVerificationStartedAt: Date?
    var returnVerificationInterventionID: UUID?
    var returnObservations: [ReturnObservation] = []
    var postReturnTrackingEpisodeID: UUID?
    var postReturnFocusStartedAt: Date?
    var productiveOffTaskBeganAt: Date?
    var productiveOffTaskPromptedForCurrentRun = false
    var pendingClosureCommandID: String?
    var pendingClosureInterventionID: UUID?
    var lastGoalPromptAt: Date?
    var lastAutomaticInferenceAt: Date?
    var automaticInferenceInFlight = false
    private var samplingTimer: Timer?
    private var heartbeatTimer: Timer?
    private var lastObservationContextKey: String?

    init() {
        do {
            let storeURL = try SQLiteStore.defaultURL()
            store = try SQLiteStore(url: storeURL)
            let inferenceSocket = try InferenceSocketPaths.defaultInferenceSocket()
            inferenceSocketPath = inferenceSocket.path
            inferenceClient = InferenceSidecarClient(socketURL: inferenceSocket)
            configureManagedSidecar(inferenceSocket: inferenceSocket)
            eventCount = (try? store?.countActivityEvents()) ?? 0
            try startBridge()
            appendLog("App initialized. Store: \(storeURL.path)")
            refreshProductData()
            loadPreferences()
            updateCurrentWorkWindowStatus()
            startHeartbeatAndSampling()
            refreshPermissionStatus()
            refreshNotificationStatus()
            UseCaseClassifier.shared.load(app: self)
            day.start()
            feed.start()
            timelapse.start()
            buddy.start()
            meeting.onChange = { [weak self] on in self?.meetingChanged(on) }
            meeting.start()
            refreshProductData()
        } catch {
            monitoringStatus = "Degraded: \(shortError(error))"
            appendLog("Initialization failed: \(String(reflecting: error))")
        }
    }

    /// Meeting mode (see MeetingDetector): BodyDouble gets off the screen until the call ends.
    func meetingChanged(_ on: Bool) {
        appendLog(on ? "Meeting mode on: a microphone is in use." : "Meeting mode off.")
        buddy.setMeeting(on)
        day.setMeeting(on)
        if on { feed.hideCardForMeeting(); dismissOverlays() }
    }

    func stopManagedServices() {
        day.stop()
        buddy.stop()
        timelapse.stopAll()
        feed.stop()
        samplingTimer?.invalidate()
        heartbeatTimer?.invalidate()
        sidecarSupervisor?.stop()
        bridgeServer?.stop()
    }

    private func configureManagedSidecar(inferenceSocket: URL) {
        let environment = ProcessInfo.processInfo.environment
        let info = Bundle.main.infoDictionary ?? [:]
        // Environment first (development), then the paths the build script wrote into Info.plist.
        guard let executable = environment["BODYDOUBLE_SIDECAR_PYTHON"] ?? info["BDSidecarPython"] as? String, !executable.isEmpty,
              let moduleRoot = environment["BODYDOUBLE_SIDECAR_MODULE_ROOT"] ?? info["BDSidecarModuleRoot"] as? String, !moduleRoot.isEmpty,
              FileManager.default.isExecutableFile(atPath: executable) else {
            inferenceStatus = "Local vision model not set up"
            return
        }
        var childEnvironment = environment
        let existingPythonPath = environment["PYTHONPATH"].map { ":\($0)" } ?? ""
        childEnvironment["PYTHONPATH"] = moduleRoot + existingPythonPath
        let restartLimit = Int(environment["BODYDOUBLE_SIDECAR_RESTART_LIMIT"] ?? "3") ?? 3
        let supervisor = SidecarProcessSupervisor(
            executableURL: URL(fileURLWithPath: executable),
            arguments: ["-m", "bodydouble_inference.server", "--socket", inferenceSocket.path],
            environment: childEnvironment,
            policy: SidecarRestartPolicy(maximumRestarts: restartLimit)
        ) { [weak self] health, reason in
            DispatchQueue.main.async {
                self?.inferenceStatus = reason.map { "\(health.rawValue): \($0)" } ?? health.rawValue
            }
        }
        sidecarSupervisor = supervisor
        supervisor.start()
    }

    func appendLogFromView(_ message: String) {
        appendLog(message)
    }

    func runSample() {
        let rule = try? Rule(
            type: .applicationBlacklist,
            pattern: "com.example.game",
            matchMode: .exact,
            category: .game,
            autoClose: true
        )
        guard let rule else { return }
        let engine = MonitoringEngine(
            ruleEngine: RuleEngine(rules: [rule]),
            interventionPolicy: InterventionPolicy(thresholds: .shortenedTest)
        )
        let observation = ObservationMetadata(appName: "Example Game", appBundleID: "com.example.game")
        let result = engine.process(observation: observation, activeGoal: nil, activeEpisode: nil, now: observation.observedAt)
        updateClassificationState(from: result.event)
        foregroundStatus = "\(observation.appName) (\(observation.appBundleID))"
        windowTitleStatus = observation.windowTitle ?? "(none)"
        appendLog("Ran deterministic sample.")
        persist(result: result)
    }

    func sampleForegroundApp() {
        defer { feed.pushEnforcementState() }
        let now = Date()
        let dayState = day.currentState(at: now)
        let scheduledWindowActive = dayState != .off || schedule.activeWindow(at: now) != nil
        let monitoringWindowActive = scheduledWindowActive || manualMonitoringEnabled
        updateCurrentWorkWindowStatus(at: now)
        // Outside the work window activity is still recorded and classified (for the timeline and
        // the weekly summary), but nothing intervenes: no episodes, nudges or returns.
        let intervening = monitoringWindowActive
        if !intervening, activeEpisode != nil { finishEpisode(outcome: .monitoringStopped) }
        if let episode = activeEpisode,
           now.timeIntervalSince(episode.confirmedAt) >= episodeTimeoutSeconds {
            finishEpisode(outcome: .stillDistracted)
        }
        guard var observation = ForegroundApplicationReader.current(idleSeconds: presentIdleSeconds(now: now)) else {
            monitoringStatus = "No foreground app"
            foregroundStatus = "No foreground app"
            appendLog("Foreground sample failed: NSWorkspace returned no frontmost app.")
            return
        }
        observation.paused = monitoringPaused
        observation.monitoringActive = !monitoringPaused
        observation.scheduleActive = scheduledWindowActive
        if observation.appBundleID.localizedCaseInsensitiveContains("vivaldi"), let tab = bridgeService.latestActiveTab {
            observation.browserTabID = tab.tabID
            observation.url = tab.url
            observation.domain = tab.domain
            observation.pageTitle = tab.title
        }
        let contextKey = [
            observation.appBundleID,
            String(observation.processID),
            observation.browserTabID.map(String.init) ?? "",
            observation.domain?.lowercased() ?? ""
        ].joined(separator: "|")
        observation.appOrTabChanged = contextKey != lastObservationContextKey
        lastObservationContextKey = contextKey
        monitoringStatus = monitoringPaused ? "Paused" : !intervening ? "Recording (outside work window)"
            : (manualMonitoringEnabled && !scheduledWindowActive ? "Active (manual)" : "Active")
        foregroundStatus = "\(observation.appName) (\(observation.appBundleID), pid \(observation.processID))"
        windowTitleStatus = observation.windowTitle ?? "(no AX title)"
        lastResponsePayload = prettyJSON(observation) ?? String(describing: observation)
        appendLog("Foreground sample: \(foregroundStatus), title: \(windowTitleStatus)")
        let rules = (try? store?.fetchRules()) ?? []
        let engine = MonitoringEngine(ruleEngine: RuleEngine(rules: rules, idleThreshold: idleThresholdSeconds))
        var result = engine.process(
            observation: observation,
            activeGoal: activeGoalContext,
            activeEpisode: intervening ? activeEpisode : nil,
            now: Date(),
            recentClassifications: snapshot.activityEvents
        )
        if !intervening {
            result.episode = nil
            result.intervention = nil
        }
        activeEpisode = result.episode
        updateClassificationState(from: result.event)
        buddy.setIdle(result.event.state == .idle)
        persist(result: result)
        if intervening {
            handleIntervention(result)
            handleProductiveOffTask(event: result.event)
            observeReturn(event: result.event)
            feed.observe(event: result.event, observation: observation)
        }
        refreshProductData()
        if result.event.state == .uncertain || result.event.classificationSource == .metadataHeuristic {
            classifyAmbiguousObservation(observation, replacingEventID: result.event.id)
        }
    }

    func queueCloseCurrentBrowserTab() {
        guard let tab = bridgeService.latestActiveTab,
              let domain = tab.domain else {
            browserStatus = "No active tab"
            appendLog("Browser close request failed: no active tab from extension/native host. This is expected until the browser extension and native host manifest are installed.")
            return
        }
        _ = bridgeService.queueCloseTab(tabID: tab.tabID, expectedDomain: domain)
        browserStatus = "Close queued for \(domain)"
        appendLog("Queued browser close command for tab \(tab.tabID), expected domain \(domain).")
    }

    func captureScreensInMemory() {
        captureStatus = "Capturing"
        appendLog("Starting ScreenCaptureKit montage capture.")
        Task {
            do {
                let result = try await screenCapture.captureAllDisplaysMontage(
                    configuration: ScreenCaptureConfiguration(maximumLongestSide: Int(montageMaximumSide))
                )
                await MainActor.run {
                    captureStatus = "\(result.displayCount) display(s), \(result.pixelWidth)x\(result.pixelHeight), \(result.montagePNGData.count) bytes"
                    lastResponsePayload = prettyJSON([
                        "operation": "capture_screens",
                        "display_count": result.displayCount,
                        "pixel_width": result.pixelWidth,
                        "pixel_height": result.pixelHeight,
                        "png_bytes": result.montagePNGData.count,
                        "observation_id": result.observationID.uuidString
                    ]) ?? "(failed to format capture payload)"
                    appendLog("Capture succeeded: \(captureStatus).")
                }
            } catch {
                await MainActor.run {
                    captureStatus = "Failed: \(shortError(error))"
                    appendLog("Capture failed: \(String(reflecting: error))")
                }
            }
        }
    }

    func checkInferenceHealth() {
        refreshInferenceSocketExists()
        inferenceStatus = "Checking local inference"
        appendLog("Checking local inference runtime.")
        Task {
            do {
                if inferenceSocketExists, let inferenceClient {
                    let status = try await Task.detached { try inferenceClient.health() }.value
                    inferenceStatus = "\(status.health) (\(status.backend ?? "sidecar"))"
                    lastResponsePayload = prettyJSON(status) ?? String(describing: status)
                    appendLog("Inference sidecar health succeeded: \(inferenceStatus).")
                    return
                }
                let messages: [[String: Any]] = [
                    ["role": "user", "content": "Say hi in 3 words."]
                ]
                await MainActor.run {
                    lastInferencePayload = prettyJSON(openAIChatPayload(messages: messages, maxTokens: 32)) ?? "(failed to format health payload)"
                }
                let content = try await sendOpenAIChat(messages: messages, maxTokens: 32)
                await MainActor.run {
                    inferenceStatus = "HTTP ok"
                    lastResponsePayload = content
                    appendLog("HTTP VLM health succeeded: \(content.prefix(120)).")
                }
            } catch {
                await MainActor.run {
                    inferenceStatus = "HTTP failed: \(shortError(error))"
                    lastResponsePayload = String(reflecting: error)
                    appendLog("HTTP VLM health failed: \(String(reflecting: error))")
                }
            }
        }
    }

    func classifyScreenWithSidecar() {
        inferenceStatus = "Classifying"
        appendLog("Starting local VLM classify screen workflow.")
        Task {
            do {
                guard MacOSPermissionStatus.snapshot().screenRecordingLikelyGranted else {
                    inferenceStatus = "permission_missing"
                    appendLog("Classification skipped because Screen Recording permission is missing.")
                    return
                }
                let capture = try await screenCapture.captureAllDisplaysMontage(
                    configuration: ScreenCaptureConfiguration(maximumLongestSide: Int(montageMaximumSide))
                )
                var observation = ForegroundApplicationReader.current() ?? ObservationMetadata(appName: "Unknown", appBundleID: "unknown")
                mergeBrowserMetadata(into: &observation)
                let goal = activeGoalContext
                foregroundStatus = "\(observation.appName) (\(observation.appBundleID), pid \(observation.processID))"
                windowTitleStatus = observation.windowTitle ?? "(no AX title)"
                lastInferencePayload = debugHTTPInferencePayload(
                    imageBytes: capture.montagePNGData.count,
                    pixelWidth: capture.pixelWidth,
                    pixelHeight: capture.pixelHeight,
                    displayCount: capture.displayCount,
                    metadata: observation,
                    goal: goal
                )
                let classification = try await requestLocalClassification(
                    imagePNGData: capture.montagePNGData,
                    observation: observation,
                    goal: goal
                )
                guard inferenceResultIsFresh(for: observation) else {
                    inferenceStatus = "Discarded stale result"
                    appendLog("Local VLM result discarded because the app/tab changed or the result was too old.")
                    return
                }
                updateClassificationState(from: classification)
                inferenceStatus = "\(classification.state.rawValue) \(classification.confidence)"
                lastResponsePayload = prettyJSON(classification) ?? String(describing: classification)
                appendLog("Local VLM classification succeeded: \(inferenceStatus).")
            } catch {
                inferenceStatus = "Failed: \(shortError(error))"
                lastResponsePayload = String(reflecting: error)
                appendLog("Local VLM classification failed: \(String(reflecting: error))")
            }
        }
    }

    func classifyAmbiguousObservation(_ observation: ObservationMetadata, replacingEventID: UUID) {
        let now = Date()
        guard !automaticInferenceInFlight,
              !monitoringPaused,
              MacOSPermissionStatus.snapshot().screenRecordingLikelyGranted,
              lastAutomaticInferenceAt.map({ now.timeIntervalSince($0) >= (observation.appOrTabChanged ? 10 : 30) }) ?? true else { return }
        automaticInferenceInFlight = true
        lastAutomaticInferenceAt = now
        Task {
            defer { automaticInferenceInFlight = false }
            do {
                let capture = try await screenCapture.captureAllDisplaysMontage(
                    configuration: ScreenCaptureConfiguration(maximumLongestSide: Int(montageMaximumSide))
                )
                let goal = activeGoalContext
                let classification = try await requestLocalClassification(
                    imagePNGData: capture.montagePNGData,
                    observation: observation,
                    goal: goal
                )
                guard inferenceResultIsFresh(for: observation) else {
                    inferenceStatus = "Discarded stale automatic result"
                    return
                }
                let engine = MonitoringEngine(ruleEngine: RuleEngine(rules: rules, idleThreshold: idleThresholdSeconds))
                var result = engine.process(
                    observation: observation,
                    classification: classification,
                    activeGoal: goal,
                    activeEpisode: activeEpisode,
                    now: Date(),
                    recentClassifications: snapshot.activityEvents
                )
                result.event.id = replacingEventID
                let intervening = observation.scheduleActive || manualMonitoringEnabled
                if !intervening {
                    result.episode = nil
                    result.intervention = nil
                }
                activeEpisode = result.episode
                updateClassificationState(from: result.event)
                persist(result: result)
                if intervening {
                    handleIntervention(result)
                    handleProductiveOffTask(event: result.event)
                    observeReturn(event: result.event)
                    feed.observe(event: result.event, observation: observation)
                    feed.visionResult(classification, observation: observation)
                }
                inferenceStatus = "Automatic: \(classification.state.rawValue)"
                refreshProductData()
            } catch {
                inferenceStatus = "Degraded: \(shortError(error))"
                appendLog("Automatic local inference failed; deterministic monitoring continues.")
            }
        }
    }

    private func requestLocalClassification(
        imagePNGData: Data,
        observation: ObservationMetadata,
        goal: GoalContext?
    ) async throws -> ClassificationResult {
        refreshInferenceSocketExists()
        if inferenceSocketExists, let inferenceClient {
            do {
                let recentClassifications = Array(snapshot.activityEvents.suffix(5))
                return try await Task.detached {
                    try inferenceClient.classifyScreenshot(
                        imagePNGData: imagePNGData,
                        metadata: observation,
                        goals: goal,
                        recentClassifications: recentClassifications
                    )
                }.value
            } catch {
                appendLog("Sidecar classification failed; trying configured localhost VLM.")
            }
        }
        let prompt = classificationPrompt(
            metadata: observation,
            goal: goal,
            recentClassifications: Array(snapshot.activityEvents.suffix(5))
        )
        let imageURL = "data:image/png;base64,\(imagePNGData.base64EncodedString())"
        let messages: [[String: Any]] = [[
            "role": "user",
            "content": [
                ["type": "text", "text": prompt],
                ["type": "image_url", "image_url": ["url": imageURL]]
            ]
        ]]
        let content = try await sendOpenAIChat(messages: messages, maxTokens: 1200)
        do {
            return try decodeClassification(fromModelContent: content)
        } catch {
            let correctionMessages = messages + [
                ["role": "assistant", "content": content],
                [
                    "role": "user",
                    "content": "The previous response failed strict schema validation. Return only one corrected JSON object with every required field; no markdown or explanation."
                ]
            ]
            let corrected = try await sendOpenAIChat(messages: correctionMessages, maxTokens: 1200)
            return try decodeClassification(fromModelContent: corrected)
        }
    }

    private func inferenceResultIsFresh(for observation: ObservationMetadata) -> Bool {
        var current = ForegroundApplicationReader.current()
        if var unwrapped = current {
            mergeBrowserMetadata(into: &unwrapped)
            current = unwrapped
        }
        return InferenceFreshnessPolicy.isFresh(
            requestedObservation: observation,
            currentObservation: current,
            receivedAt: Date()
        )
    }

    private func mergeBrowserMetadata(into observation: inout ObservationMetadata) {
        guard observation.appBundleID.localizedCaseInsensitiveContains("vivaldi"),
              let tab = bridgeService.latestActiveTab else { return }
        observation.browserTabID = tab.tabID
        observation.url = tab.url
        observation.domain = tab.domain
        observation.pageTitle = tab.title
    }

    func requestNotifications() {
        guard let notifications else {
            notificationStatus = "Unavailable in swift run"
            appendLog("Notification request unavailable: current process is not running from a .app bundle.")
            return
        }
        appendLog("Requesting notification authorization.")
        Task {
            do {
                let granted = try await notifications.requestAuthorization()
                await MainActor.run {
                    notificationStatus = granted ? "Authorized" : "Denied"
                    appendLog("Notification authorization result: \(notificationStatus).")
                }
            } catch {
                await MainActor.run {
                    notificationStatus = "Request failed: \(shortError(error))"
                    appendLog("Notification request failed: \(String(reflecting: error))")
                }
            }
        }
    }

    func refreshPermissionStatus() {
        let snapshot = MacOSPermissionStatus.snapshot()
        permissionStatus = [
            snapshot.accessibilityTrusted ? "AX ok" : "AX missing",
            snapshot.screenRecordingLikelyGranted ? "Screen ok" : "Screen missing"
        ].joined(separator: ", ")
        appendLog("Permissions: \(permissionStatus).")
    }

    func requestAccessibility() {
        MacOSPermissionStatus.requestAccessibilityPrompt()
        refreshPermissionStatus()
        appendLog("Requested Accessibility prompt.")
    }

    func requestScreenRecording() {
        MacOSPermissionStatus.requestScreenRecordingPrompt()
        refreshPermissionStatus()
        appendLog("Requested Screen Recording prompt.")
    }

    func openNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
            appendLog("Opened macOS notification settings.")
        }
    }

    func sendTestNotification() {
        guard let notifications else {
            notificationStatus = "Unavailable in swift run"
            appendLog("Test notification unavailable: current process is not running from a .app bundle.")
            return
        }
        appendLog("Sending test notification.")
        Task {
            do {
                try await notifications.deliverTestNotification()
                await MainActor.run {
                    notificationStatus = "Delivered"
                    appendLog("Test notification delivered to UserNotifications.")
                }
            } catch {
                await MainActor.run {
                    notificationStatus = "Delivery failed: \(shortError(error))"
                    appendLog("Test notification failed: \(String(reflecting: error))")
                }
            }
        }
    }

    func refreshAllDebugState() {
        refreshPermissionStatus()
        refreshInferenceSocketExists()
        refreshBrowserDebugState()
        refreshNotificationStatus()
        appendLog("Refreshed all debug state.")
    }

    func refreshBrowserDebugState() {
        if let tab = bridgeService.latestActiveTab {
            browserStatus = tab.domain ?? "Tab \(tab.tabID)"
            lastResponsePayload = prettyJSON(tab) ?? String(describing: tab)
            appendLog("Browser active tab: \(browserStatus).")
        } else {
            browserStatus = "No active tab message"
            lastResponsePayload = prettyJSON([
                "bridge_socket": bridgeSocketPath,
                "latest_active_tab": "none",
                "hint": "Install the native host manifest and load the browser extension."
            ]) ?? "(failed to format browser payload)"
            appendLog("No browser active-tab message has reached the bridge. This is expected until the extension/native host is installed.")
        }
    }

    func clearDebugLog() {
        debugLog = ""
    }

    private func startBridge() throws {
        let socketURL = try UnixSocketPaths.defaultBridgeSocket()
        bridgeSocketPath = socketURL.path
        let server = NativeBridgeSocketServer(service: bridgeService, socketURL: socketURL)
        try server.start()
        bridgeServer = server
        monitoringStatus = "Bridge listening"
        browserStatus = "Listening at \(socketURL.lastPathComponent)"
        appendLog("Browser bridge listening at \(socketURL.path).")
    }

    private func startHeartbeatAndSampling() {
        recordHeartbeat()
        DispatchQueue.main.async { [weak self] in self?.sampleForegroundApp() }

        let sampling = Timer(timeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.sampleForegroundApp()
                self?.refreshBrowserStatus()
                self?.promptForGoalIfNeeded()
            }
        }
        samplingTimer = sampling
        RunLoop.main.add(sampling, forMode: .common)

        let heartbeat = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.recordHeartbeat()
                self?.refreshPermissionStatus()
            }
        }
        heartbeatTimer = heartbeat
        RunLoop.main.add(heartbeat, forMode: .common)
    }

    private func recordHeartbeat() {
        let status = monitoringPaused ? "paused" : self.monitoringStatus
        let scheduleActive = schedule.windows.isEmpty || schedule.activeWindow(at: Date()) != nil
        try? store?.save(heartbeat: Heartbeat(timestamp: Date(), monitoringState: status, scheduleActive: scheduleActive))
    }

    func updateCurrentWorkWindowStatus(at date: Date = Date()) {
        if schedule.windows.isEmpty {
            currentWorkWindow = "Manual / always on"
        } else if let window = schedule.activeWindow(at: date) {
            currentWorkWindow = String(
                format: "%02d:%02d–%02d:%02d",
                window.start.hour,
                window.start.minute,
                window.end.hour,
                window.end.minute
            )
        } else if manualMonitoringEnabled {
            currentWorkWindow = "Manual extension"
        } else {
            currentWorkWindow = "Outside scheduled window"
        }
    }

    private func persist(result: MonitoringEngineResult) {
        do {
            try store?.save(activityEvent: result.event)
            if let episode = result.episode {
                try store?.save(episode: episode)
            }
            if let intervention = result.intervention {
                try store?.save(intervention: intervention)
            }
            eventCount = (try store?.countActivityEvents()) ?? eventCount
        } catch {
            monitoringStatus = "Persistence error"
        }
    }

    private func updateClassificationState(from event: ActivityEvent) {
        activityState = event.state
        classificationCategory = event.category.rawValue
        classificationConfidence = String(format: "%.2f", event.confidence)
        classificationGoalRelevance = String(format: "%.2f", event.goalRelevance)
        classificationSource = event.classificationSource.rawValue
        classificationReason = event.reason
    }

    private func updateClassificationState(from classification: ClassificationResult) {
        activityState = classification.state
        classificationCategory = classification.category.rawValue
        classificationConfidence = String(format: "%.2f", classification.confidence)
        classificationGoalRelevance = String(format: "%.2f", classification.goalRelevance)
        classificationSource = classification.source.rawValue
        classificationReason = classification.reason
    }

    private func refreshBrowserStatus() {
        if let commandID = pendingClosureCommandID,
           let result = bridgeService.closeResults.last(where: { $0.commandID == commandID }) {
            pendingClosureCommandID = nil
            if result.success {
                browserStatus = "Closed exact distracting tab"
                if let interventionID = pendingClosureInterventionID {
                    recordInterventionResult(id: interventionID, success: true, action: "exact_tab_closed")
                }
                markActiveEpisodeClosureObserved()
            } else {
                browserStatus = "Close refused: \(result.error ?? "unknown")"
                if let interventionID = pendingClosureInterventionID {
                    recordInterventionResult(id: interventionID, success: false, action: "tab_close_failed: \(result.error ?? "unknown")")
                }
            }
            pendingClosureInterventionID = nil
            return
        }
        if let tab = bridgeService.latestActiveTab {
            browserStatus = tab.domain ?? "Tab \(tab.tabID)"
        } else {
            browserStatus = "Listening, no tab message"
        }
    }

    private func refreshNotificationStatus() {
        guard let notifications else {
            notificationStatus = "Unavailable in swift run"
            appendLog("Notification center unavailable outside .app bundle.")
            return
        }
        Task {
            let status = await notifications.authorizationStatus()
            await MainActor.run {
                notificationStatus = String(describing: status)
                appendLog("Notification authorization status: \(notificationStatus).")
            }
        }
    }

    func refreshInferenceSocketExists() {
        guard let inferenceClient else {
            inferenceSocketExists = false
            return
        }
        inferenceSocketExists = FileManager.default.fileExists(atPath: inferenceClient.socketURL.path)
    }

    func appendLog(_ message: String) {
        let formatter = ISO8601DateFormatter()
        let line = "[\(formatter.string(from: Date()))] \(message)"
        debugLog = debugLog.isEmpty ? line : "\(line)\n\(debugLog)"
    }

    private func shortError(_ error: Error) -> String {
        String(String(reflecting: error).prefix(160))
    }

    private func debugHTTPInferencePayload(
        imageBytes: Int,
        pixelWidth: Int,
        pixelHeight: Int,
        displayCount: Int,
        metadata: ObservationMetadata,
        goal: GoalContext?
    ) -> String {
        prettyJSON([
            "url": "\(inferenceHTTPBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/chat/completions",
            "model": inferenceModel,
            "max_tokens": 1200,
            "operation": "http_vlm_classify_screenshot",
            "image": [
                "omitted": true,
                "png_bytes": imageBytes,
                "pixel_width": pixelWidth,
                "pixel_height": pixelHeight,
                "display_count": displayCount
            ],
            "metadata": jsonObject(metadata) ?? [:],
            "goals": goal.flatMap { jsonObject($0) } ?? NSNull()
        ]) ?? "(failed to format debug inference payload)"
    }

    private func openAIChatPayload(messages: [[String: Any]], maxTokens: Int) -> [String: Any] {
        [
            "model": inferenceModel,
            "messages": messages,
            "max_tokens": maxTokens,
            "temperature": 0
        ]
    }

    func sendOpenAIChat(messages: [[String: Any]], maxTokens: Int, timeout: TimeInterval = 120) async throws -> String {
        let trimmedBase = inferenceHTTPBaseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let url = URL(string: "\(trimmedBase)/chat/completions") else {
            throw InferenceRequestError.invalidURL(trimmedBase)
        }
        guard LocalEndpointPolicy.allows(url) else {
            throw InferenceRequestError.invalidURL("Only localhost/loopback inference endpoints are allowed.")
        }

        let payload = openAIChatPayload(messages: messages, maxTokens: maxTokens)
        let body = try JSONSerialization.data(withJSONObject: payload)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = timeout

        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw InferenceRequestError.httpStatus(http.statusCode, text)
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let choices = object?["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] else {
            throw InferenceRequestError.invalidResponse(String(data: data, encoding: .utf8) ?? "")
        }
        if let text = content as? String {
            return text
        }
        if let parts = content as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined()
        }
        throw InferenceRequestError.invalidResponse(String(describing: content))
    }

    private func classificationPrompt(
        metadata: ObservationMetadata,
        goal: GoalContext?,
        recentClassifications: [ActivityEvent]
    ) -> String {
        let schema: [String: Any] = [
            "state": "on_task|productive_off_task|distracted|break_time|idle|uncertain|protected",
            "category": "work|administration|communication|game|porn|social_media|video|manga|general_browsing|system|other",
            "confidence": "number 0..1",
            "goal_relevance": "number 0..1",
            "reason": "string <= 300 chars",
            "visible_activity_summary": "string or null",
            "sensitive_content_detected": "boolean"
        ]
        return [
            "You classify computer activity for a local productivity application.",
            "Return one JSON object only. Do not include markdown, prose, chain-of-thought, bullets, headings, or explanations outside JSON.",
            "Use only the declared goals, metadata, and visible screenshot content.",
            "Distinguish goal-relevant work from productive but unrelated work.",
            "Do not infer hidden intentions with high confidence; keep the reason factual and under 300 characters.",
            "Do not decide whether to notify, block, close, or terminate anything.",
            "Return only JSON matching the supplied schema. The first character of your response must be { and the last character must be }.",
            "If evidence is insufficient, return state \"uncertain\".",
            "Metadata JSON:",
            prettyJSON(metadata) ?? "{}",
            "Goals JSON:",
            goal.flatMap { prettyJSON($0) } ?? "null",
            "Recent classifications JSON:",
            prettyJSON(recentClassifications.suffix(5).map {
                [
                    "state": $0.state.rawValue,
                    "category": $0.category.rawValue,
                    "confidence": String($0.confidence),
                    "app_bundle_id": $0.appBundleID,
                    "domain": $0.domain ?? ""
                ]
            }) ?? "[]",
            "Return only this JSON schema:",
            prettyJSON(schema) ?? "{}"
        ].joined(separator: "\n")
    }

    private func decodeClassification(fromModelContent content: String) throws -> ClassificationResult {
        let jsonText = try extractJSONObjectText(from: content)
        guard let data = jsonText.data(using: .utf8) else {
            throw InferenceRequestError.invalidResponse(content)
        }
        let decoder = JSONDecoder()
        let dto = try decoder.decode(DirectClassification.self, from: data)
        return ClassificationResult(
            state: dto.state,
            category: dto.category,
            confidence: dto.confidence,
            goalRelevance: dto.goalRelevance,
            source: .model,
            reason: dto.reason,
            visibleActivitySummary: dto.visibleActivitySummary,
            sensitiveContentDetected: dto.sensitiveContentDetected
        )
    }

    func extractJSONObjectText(from text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("{"), trimmed.hasSuffix("}") {
            return trimmed
        }
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start <= end else {
            throw InferenceRequestError.invalidResponse(text)
        }
        return String(trimmed[start...end])
    }

    private func prettyJSON<T: Encodable>(_ value: T) -> String? {
        guard let object = jsonObject(value) else { return nil }
        return prettyJSON(object)
    }

    private func jsonObject<T: Encodable>(_ value: T) -> Any? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private func prettyJSON(_ object: Any) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
