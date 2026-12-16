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
    private var monitoringMenuItem: NSMenuItem?
    private var workWindowMenuItem: NSMenuItem?
    private var goalMenuItem: NSMenuItem?
    private var activityMenuItem: NSMenuItem?
    private var totalsMenuItem: NSMenuItem?
    private var episodeMenuItem: NSMenuItem?
    private var pauseMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        BodyDoubleDebugFileLog.write("applicationDidFinishLaunching")
        installMainMenu()
        installStatusMenu()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
            BodyDoubleDebugFileLog.write("auto-opening BodyDouble dashboard")
            self.state.showProductWindow(tab: .today)
            self.state.promptForGoalIfNeeded()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        state.stopManagedServices()
    }

    @objc private func openDashboard() { state.showProductWindow(tab: .today) }
    @objc private func openChat() { state.showProductWindow(tab: .chat) }
    @objc private func editGoals() { state.showProductWindow(tab: .goals) }
    @objc private func openSettings() { state.showSettingsWindow() }
    @objc private func openAssistant() { state.showAssistantWindow() }
    @objc private func toggleMonitoring() { state.toggleMonitoringPause() }

    @objc private func openDebugConsole() {
        BodyDoubleDebugFileLog.write("openDebugConsole menu action")
        state.showDebugConsole()
    }

    @objc private func sampleForegroundApp() {
        state.sampleForegroundApp()
    }

    @objc private func classifyScreen() {
        state.classifyScreenWithSidecar()
    }

    @objc private func sendTestNotification() {
        state.sendTestNotification()
    }

    @objc private func quit() {
        NSApplication.shared.terminate(nil)
    }

    private func installStatusMenu() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let image = NSImage(systemSymbolName: "person.crop.circle.badge.clock", accessibilityDescription: "BodyDouble") {
            image.isTemplate = true
            item.button?.image = image
        } else {
            item.button?.title = "BD"
        }
        let menu = NSMenu()
        menu.delegate = self
        monitoringMenuItem = addStatusLine("Monitoring: starting", to: menu)
        workWindowMenuItem = addStatusLine("Work window: loading", to: menu)
        goalMenuItem = addStatusLine("Goal: not set", to: menu)
        activityMenuItem = addStatusLine("Activity: uncertain", to: menu)
        totalsMenuItem = addStatusLine("Today: 0m focus · 0m distracted", to: menu)
        episodeMenuItem = addStatusLine("Episode: none", to: menu)
        menu.addItem(.separator())
        add(menuItem: "Open Dashboard", action: #selector(openDashboard), to: menu)
        add(menuItem: "Open Chat", action: #selector(openChat), to: menu)
        add(menuItem: "Edit Goals", action: #selector(editGoals), to: menu)
        add(menuItem: "Settings", action: #selector(openSettings), to: menu)
        add(menuItem: "Virtual Assistant", action: #selector(openAssistant), to: menu)
        let pause = NSMenuItem(title: "Pause", action: #selector(toggleMonitoring), keyEquivalent: "")
        pause.target = self
        menu.addItem(pause)
        pauseMenuItem = pause
        menu.addItem(.separator())
        add(menuItem: "Open Debug Console", action: #selector(openDebugConsole), to: menu)
        add(menuItem: "Sample Foreground App", action: #selector(sampleForegroundApp), to: menu)
        add(menuItem: "Classify Screen with HTTP VLM", action: #selector(classifyScreen), to: menu)
        add(menuItem: "Send Test Notification", action: #selector(sendTestNotification), to: menu)
        menu.addItem(.separator())
        add(menuItem: "Quit", action: #selector(quit), to: menu)
        item.menu = menu
        statusItem = item
        BodyDoubleDebugFileLog.write("status menu installed")
    }

    func menuWillOpen(_ menu: NSMenu) {
        state.refreshProductData()
        monitoringMenuItem?.title = "Monitoring: \(state.monitoringStatus)"
        workWindowMenuItem?.title = "Work window: \(state.currentWorkWindow)"
        goalMenuItem?.title = "Goal: \(state.currentGoal?.primaryGoal ?? "not set")"
        activityMenuItem?.title = "Activity: \(state.activityState.displayName)"
        totalsMenuItem?.title = String(
            format: "Today: %.0fm focus · %.0fm distracted",
            state.todayMetrics?.onTaskMinutes ?? 0,
            state.todayMetrics?.distractedMinutes ?? 0
        )
        episodeMenuItem?.title = state.activeEpisode.map { "Episode: \($0.category.displayName), stage \($0.highestInterventionStage)" } ?? "Episode: none"
        pauseMenuItem?.title = state.monitoringPaused ? "Resume" : "Pause"
    }

    private func installMainMenu() {
        let mainMenu = NSMenu()

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "BodyDouble")
        appMenu.addItem(withTitle: "Quit BodyDouble", action: #selector(quit), keyEquivalent: "q").target = self
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let debugMenuItem = NSMenuItem()
        let debugMenu = NSMenu(title: "Debug")
        let openItem = NSMenuItem(title: "Open Debug Console", action: #selector(openDebugConsole), keyEquivalent: "d")
        openItem.keyEquivalentModifierMask = [.command, .shift]
        openItem.target = self
        debugMenu.addItem(openItem)
        debugMenu.addItem(.separator())
        debugMenu.addItem(withTitle: "Sample Foreground App", action: #selector(sampleForegroundApp), keyEquivalent: "").target = self
        debugMenu.addItem(withTitle: "Classify Screen with HTTP VLM", action: #selector(classifyScreen), keyEquivalent: "").target = self
        debugMenu.addItem(withTitle: "Send Test Notification", action: #selector(sendTestNotification), keyEquivalent: "").target = self
        debugMenuItem.submenu = debugMenu
        mainMenu.addItem(debugMenuItem)

        let windowMenuItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Dashboard", action: #selector(openDashboard), keyEquivalent: "1").target = self
        windowMenu.addItem(withTitle: "Chat", action: #selector(openChat), keyEquivalent: "2").target = self
        windowMenu.addItem(withTitle: "Goals", action: #selector(editGoals), keyEquivalent: "3").target = self
        windowMenu.addItem(withTitle: "Settings", action: #selector(openSettings), keyEquivalent: ",").target = self
        windowMenuItem.submenu = windowMenu
        mainMenu.addItem(windowMenuItem)

        NSApplication.shared.mainMenu = mainMenu
        BodyDoubleDebugFileLog.write("main menu installed")
    }

    private func add(menuItem title: String, action: Selector, to menu: NSMenu) {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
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

struct DebugConsoleView: View {
    @ObservedObject var state: MenuAppState

    var body: some View {
        HSplitView {
            VStack(alignment: .leading, spacing: 10) {
                GroupBox("Actions") {
                    VStack(alignment: .leading, spacing: 8) {
                        Button("Refresh all state") { state.refreshAllDebugState() }
                        Button("Run deterministic sample") { state.runSample() }
                        Button("Sample foreground app") { state.sampleForegroundApp() }
                        Button("Capture screens in memory") { state.captureScreensInMemory() }
                        Button("Check inference health") { state.checkInferenceHealth() }
                        Button("Classify screen with HTTP VLM") { state.classifyScreenWithSidecar() }
                        Button("Refresh browser bridge") { state.refreshBrowserDebugState() }
                        Button("Queue close current browser tab") { state.queueCloseCurrentBrowserTab() }
                        Button("Refresh permissions") { state.refreshPermissionStatus() }
                        Button("Request Accessibility") { state.requestAccessibility() }
                        Button("Request Screen Recording") { state.requestScreenRecording() }
                        Button("Request notifications") { state.requestNotifications() }
                        Button("Open notification settings") { state.openNotificationSettings() }
                        Button("Send test notification") { state.sendTestNotification() }
                        Button("Clear log") { state.clearDebugLog() }
                    }
                    .buttonStyle(.bordered)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                }

                GroupBox("Sockets") {
                    VStack(alignment: .leading, spacing: 6) {
                        DebugRow("Bridge", state.bridgeSocketPath)
                        DebugRow("Inference HTTP", state.inferenceHTTPBaseURL)
                        DebugRow("Inference model", state.inferenceModel)
                        DebugRow("Legacy sidecar", state.inferenceSocketExists ? "exists" : "missing")
                    }
                    .padding(8)
                }

                Spacer()
            }
            .padding()
            .frame(minWidth: 280, idealWidth: 320, maxWidth: 360)

            VStack(alignment: .leading, spacing: 12) {
                GroupBox("State") {
                    VStack(alignment: .leading, spacing: 6) {
                        DebugRow("Monitoring", state.monitoringStatus)
                        DebugRow("Activity", state.activityState.rawValue)
                        DebugRow("Category", state.classificationCategory)
                        DebugRow("Confidence", state.classificationConfidence)
                        DebugRow("Goal relevance", state.classificationGoalRelevance)
                        DebugRow("Source", state.classificationSource)
                        DebugRow("Reason", state.classificationReason)
                        DebugRow("Foreground", state.foregroundStatus)
                        DebugRow("Window title", state.windowTitleStatus)
                        DebugRow("Browser", state.browserStatus)
                        DebugRow("Capture", state.captureStatus)
                        DebugRow("Inference", state.inferenceStatus)
                        DebugRow("Notifications", state.notificationStatus)
                        DebugRow("Permissions", state.permissionStatus)
                    }
                    .padding(8)
                }

                HSplitView {
                    DebugTextPanel(title: "Last Inference Payload", text: state.lastInferencePayload)
                    DebugTextPanel(title: "Last Response / Bridge Payload", text: state.lastResponsePayload)
                }
                .frame(minHeight: 220)

                DebugTextPanel(title: "Debug Log", text: state.debugLog)
                    .frame(minHeight: 260)
            }
            .padding()
        }
    }
}

struct DebugRow: View {
    var label: String
    var value: String

    init(_ label: String, _ value: String) {
        self.label = label
        self.value = value
    }

    var body: some View {
        HStack(alignment: .top) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 110, alignment: .leading)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DebugTextPanel: View {
    var title: String
    var text: String

    var body: some View {
        GroupBox(title) {
            ScrollView {
                Text(text.isEmpty ? "(empty)" : text)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
        }
    }
}

private enum DebugInferenceError: Error, CustomStringConvertible {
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
    @Published var assistantAlwaysOnTop = false
    @Published var coachingPrompt = "Be direct, calm, specific, and help me choose the smallest useful next action."
    @Published var coachingExamples = "This is avoidance. Close it before five minutes becomes two hours.\nYou do not need to feel ready. Do the smallest next step."
    @Published var pendingProposal: ChatWriteProposal?
    @Published var productError: String?
    @Published var dailySummary: DailySummary?
    @Published var weeklySummary: WeeklySummary?
    @Published var summaryGenerationInFlight = false
    @Published var goalPromptRepeatMinutes = 5.0
    @Published var idleThresholdSeconds = 300.0
    @Published var montageMaximumSide = 2048.0
    @Published var episodeTimeoutSeconds = 4 * 60 * 60.0
    @Published var currentWorkWindow = "Manual / always on"

    var store: SQLiteStore?
    let bridgeService = NativeBridgeService()
    lazy var feed = FeedEnforcementController(app: self)
    private let screenCapture = ScreenCaptureKitService()
    let notifications = NotificationService.sharedIfAvailable
    var inferenceClient: InferenceSidecarClient?
    private var sidecarSupervisor: SidecarProcessSupervisor?
    private var bridgeServer: NativeBridgeSocketServer?
    private var debugWindow: NSWindow?
    private var debugHostingController: NSHostingController<DebugConsoleView>?
    var productWindow: NSWindow?
    var settingsWindow: NSWindow?
    var assistantWindow: NSWindow?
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
            eventCount = (try? store?.fetchActivityEvents().count) ?? 0
            try startBridge()
            appendLog("App initialized. Store: \(storeURL.path)")
            refreshProductData()
            loadPreferences()
            updateCurrentWorkWindowStatus()
            startHeartbeatAndSampling()
            refreshPermissionStatus()
            refreshNotificationStatus()
            feed.start()
            refreshProductData()
        } catch {
            monitoringStatus = "Degraded: \(shortError(error))"
            appendLog("Initialization failed: \(String(reflecting: error))")
        }
    }

    func stopManagedServices() {
        feed.stop()
        samplingTimer?.invalidate()
        heartbeatTimer?.invalidate()
        sidecarSupervisor?.stop()
        bridgeServer?.stop()
    }

    private func configureManagedSidecar(inferenceSocket: URL) {
        let environment = ProcessInfo.processInfo.environment
        guard let executable = environment["BODYDOUBLE_SIDECAR_PYTHON"], !executable.isEmpty,
              let moduleRoot = environment["BODYDOUBLE_SIDECAR_MODULE_ROOT"], !moduleRoot.isEmpty else {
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

    func showDebugConsole() {
        BodyDoubleDebugFileLog.write("showDebugConsole called")
        NSApp.setActivationPolicy(.regular)
        if let debugWindow {
            BodyDoubleDebugFileLog.write("raising existing debug window visible=\(debugWindow.isVisible)")
            debugWindow.deminiaturize(nil)
            placeDebugWindow(debugWindow)
            debugWindow.makeKeyAndOrderFront(nil)
            debugWindow.orderFrontRegardless()
            NSApp.activate(ignoringOtherApps: true)
            appendLog("Raised existing debug console.")
            return
        }

        BodyDoubleDebugFileLog.write("creating debug window")
        let hostingController = NSHostingController(rootView: DebugConsoleView(state: self))
        hostingController.view.frame = NSRect(x: 0, y: 0, width: 1120, height: 760)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1120, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "BodyDouble Debug Console"
        window.contentViewController = hostingController
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 900, height: 620)
        window.setContentSize(NSSize(width: 1120, height: 760))
        window.level = .normal
        window.collectionBehavior = [.moveToActiveSpace]
        placeDebugWindow(window)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        NSApp.activate(ignoringOtherApps: true)
        debugWindow = window
        debugHostingController = hostingController
        BodyDoubleDebugFileLog.write("debug window ordered front visible=\(window.isVisible) frame=\(window.frame)")
        appendLog("Opened debug console.")
    }

    private func placeDebugWindow(_ window: NSWindow) {
        let size = NSSize(width: 1120, height: 760)
        let screenFrame = NSScreen.main?.visibleFrame ?? NSRect(x: 80, y: 80, width: 1440, height: 900)
        let width = min(size.width, max(900, screenFrame.width - 80))
        let height = min(size.height, max(620, screenFrame.height - 80))
        let origin = NSPoint(
            x: screenFrame.midX - width / 2,
            y: screenFrame.midY - height / 2
        )
        window.setFrame(NSRect(origin: origin, size: NSSize(width: width, height: height)), display: true)
        BodyDoubleDebugFileLog.write("placed debug window frame=\(window.frame) screen=\(screenFrame)")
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
        let scheduledWindowActive = schedule.windows.isEmpty || schedule.activeWindow(at: now) != nil
        let monitoringWindowActive = scheduledWindowActive || manualMonitoringEnabled
        updateCurrentWorkWindowStatus(at: now)
        if !monitoringWindowActive {
            monitoringStatus = "Outside work window"
            if activeEpisode != nil { finishEpisode(outcome: .monitoringStopped) }
            return
        }
        if let episode = activeEpisode,
           now.timeIntervalSince(episode.confirmedAt) >= episodeTimeoutSeconds {
            finishEpisode(outcome: .stillDistracted)
        }
        guard var observation = ForegroundApplicationReader.current() else {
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
        monitoringStatus = monitoringPaused ? "Paused" : (manualMonitoringEnabled && !scheduledWindowActive ? "Active (manual)" : "Active")
        foregroundStatus = "\(observation.appName) (\(observation.appBundleID), pid \(observation.processID))"
        windowTitleStatus = observation.windowTitle ?? "(no AX title)"
        lastResponsePayload = prettyJSON(observation) ?? String(describing: observation)
        appendLog("Foreground sample: \(foregroundStatus), title: \(windowTitleStatus)")
        let rules = (try? store?.fetchRules()) ?? []
        let engine = MonitoringEngine(ruleEngine: RuleEngine(rules: rules, idleThreshold: idleThresholdSeconds))
        let result = engine.process(
            observation: observation,
            activeGoal: currentGoal,
            activeEpisode: activeEpisode,
            now: Date(),
            recentClassifications: snapshot.activityEvents
        )
        activeEpisode = result.episode
        updateClassificationState(from: result.event)
        persist(result: result)
        handleIntervention(result)
        handleProductiveOffTask(event: result.event)
        observeReturn(event: result.event)
        feed.observe(event: result.event, observation: observation)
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
                let goal = currentGoal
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
                let goal = currentGoal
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
                activeEpisode = result.episode
                updateClassificationState(from: result.event)
                persist(result: result)
                handleIntervention(result)
                handleProductiveOffTask(event: result.event)
                observeReturn(event: result.event)
                feed.observe(event: result.event, observation: observation)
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
            eventCount = (try store?.fetchActivityEvents().count) ?? eventCount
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
            throw DebugInferenceError.invalidURL(trimmedBase)
        }
        guard LocalEndpointPolicy.allows(url) else {
            throw DebugInferenceError.invalidURL("Only localhost/loopback inference endpoints are allowed.")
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
            throw DebugInferenceError.httpStatus(http.statusCode, text)
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let choices = object?["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] else {
            throw DebugInferenceError.invalidResponse(String(data: data, encoding: .utf8) ?? "")
        }
        if let text = content as? String {
            return text
        }
        if let parts = content as? [[String: Any]] {
            return parts.compactMap { $0["text"] as? String }.joined()
        }
        throw DebugInferenceError.invalidResponse(String(describing: content))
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
            throw DebugInferenceError.invalidResponse(content)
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
            throw DebugInferenceError.invalidResponse(text)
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
