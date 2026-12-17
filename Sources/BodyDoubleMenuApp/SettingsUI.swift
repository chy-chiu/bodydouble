import BodyDoubleCore
import SwiftUI

// The Settings window. Everyday choices live in General; Blocking, AI and Timelapse each get a tab;
// permissions and data are under Privacy; rules, older v1 monitoring, the local model and developer
// switches are under Advanced. Changes save as they are made unless a field says otherwise.

struct SettingsWindowView: View {
    @ObservedObject var state: MenuAppState

    var body: some View {
        TabView {
            GeneralSettingsView(state: state, day: state.day, buddy: state.buddy)
                .tabItem { Label("General", systemImage: "gearshape") }
            BlocklistSettingsView(state: state, feed: state.feed)
                .tabItem { Label("Blocking", systemImage: "hand.raised.slash") }
            AISettingsView(state: state, feed: state.feed)
                .tabItem { Label("AI", systemImage: "sparkles") }
            TimelapseSettingsView(timelapse: state.timelapse, idleSeconds: state.idleThresholdSeconds)
                .tabItem { Label("Timelapse", systemImage: "film") }
            PrivacySettingsView(state: state)
                .tabItem { Label("Privacy", systemImage: "lock.shield") }
            AdvancedSettingsView(state: state, day: state.day, feed: state.feed)
                .tabItem { Label("Advanced", systemImage: "wrench.and.screwdriver") }
        }
        .frame(minWidth: 760, minHeight: 560)
    }
}

/// A caption under a control, in the system's secondary style.
private struct Hint: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(.caption).foregroundStyle(.secondary) }
}

// MARK: - General

struct GeneralSettingsView: View {
    @ObservedObject var state: MenuAppState
    @ObservedObject var day: DayController
    @ObservedObject var buddy: BuddyController

    var body: some View {
        Form {
            Section("Sessions") {
                Stepper("Deep work: \(day.settings.deepMinutes) min", value: $day.settings.deepMinutes, in: 15...120, step: 5)
                Stepper("Break after deep work: \(day.settings.deepBreakMinutes) min", value: $day.settings.deepBreakMinutes, in: 3...30)
                Stepper("Shallow work: \(day.settings.shallowMinutes) min", value: $day.settings.shallowMinutes, in: 10...60, step: 5)
                Stepper("Break after shallow work: \(day.settings.shallowBreakMinutes) min", value: $day.settings.shallowBreakMinutes, in: 2...20)
                if day.settings.shortenedForTesting {
                    Hint("Developer mode is on (Advanced), so sessions run 2 minutes and breaks 1 minute.")
                }
            }

            Section("Calendar") {
                switch day.calendarAccess {
                case .granted:
                    Picker("Add sessions to", selection: $day.calendarID) {
                        Text("Don't add").tag(String?.none)
                        ForEach(day.calendars) { calendar in
                            Text("\(calendar.title) (\(calendar.source))").tag(Optional(calendar.id))
                        }
                    }
                    HStack {
                        Hint("Plans are scheduled around your events. Add a Google account in System Settings → Internet Accounts.")
                        Spacer()
                        Button("Refresh") { day.refreshCalendars() }
                    }
                case .notDetermined:
                    LabeledContent("Calendar access") { Button("Allow…") { day.requestCalendarAccess() } }
                    Hint("Lets BodyDouble plan around meetings and add your sessions to a calendar.")
                case .denied:
                    LabeledContent("Calendar access", value: "Off")
                    Hint("Turn it on in System Settings → Privacy & Security → Calendars.")
                }
            }

            Section("Breaks") {
                TextField("Messaging apps", text: Binding(
                    get: { day.messagingBundleIDs.joined(separator: ", ") },
                    set: { day.messagingBundleIDs = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                ), prompt: Text("Bundle IDs, comma separated"))
                Hint("Allowed during a break when you choose “Reply to a message”.")
            }

            Section("Meep") {
                Toggle("Show the meep on screen", isOn: Binding(get: { buddy.visible }, set: { $0 ? buddy.show() : buddy.hide() }))
                Toggle("Speak session calls aloud", isOn: Binding(get: { buddy.speakCalls }, set: { buddy.setSpeakCalls($0) }))
            }

            Section("Away detection") {
                LabeledContent("Idle after") {
                    HStack {
                        Slider(value: $state.idleThresholdSeconds, in: 60...1800, step: 30).frame(width: 220)
                        Text(Self.duration(state.idleThresholdSeconds)).monospacedDigit().frame(width: 60, alignment: .trailing)
                    }
                }
                Hint("With no keyboard or mouse input for this long, and nobody seen on camera, you count as away: the meep sleeps and the timelapse pauses. The camera check runs on this Mac only.")
            }

            Section("App") {
                Toggle("Launch at login", isOn: Binding(get: { state.launchAtLoginEnabled }, set: { state.setLaunchAtLogin($0) }))
                Toggle("Reopen after a force quit", isOn: Binding(get: { state.reopenAfterForceQuit }, set: { state.setReopenAfterForceQuit($0) }))
                    .disabled(state.reopenAfterForceQuit && day.activeUnit != nil)
                Hint("Quitting always goes through Meep. If BodyDouble is force-quit or crashes instead, it opens again within about 10 seconds. This can't be turned off during a session.")
            }
        }
        .formStyle(.grouped)
        .onChange(of: day.settings) { _, _ in day.saveSettings() }
        .onChange(of: day.calendarID) { _, _ in day.saveSettings() }
        .onChange(of: day.messagingBundleIDs) { _, _ in day.saveSettings() }
        .onChange(of: state.idleThresholdSeconds) { _, _ in state.saveDeveloperSettings() }
    }

    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds)
        if total < 60 { return "\(total) s" }
        return total % 60 == 0 ? "\(total / 60) min" : "\(total / 60) m \(total % 60) s"
    }
}

// MARK: - Privacy

struct PrivacySettingsView: View {
    @ObservedObject var state: MenuAppState
    @State private var confirmingDelete = false

    var body: some View {
        Form {
            Section("Permissions") {
                LabeledContent("Status", value: state.permissionStatus)
                HStack {
                    Button("Accessibility…") { state.requestAccessibility() }
                    Button("Screen Recording…") { state.requestScreenRecording() }
                    Button("Notifications…") { state.requestNotifications() }
                    Spacer()
                    Button("Open System Settings") { MacOSPermissionStatus.openPrivacySettings() }
                }
            }
            Section("Your data") {
                Hint("Screenshots for classification stay in memory and are never kept. Nothing is sent as telemetry. History, chat and settings live in a local database.")
                HStack {
                    Button("Export JSON…") { state.exportSnapshot(asCSV: false) }
                    Button("Export CSV…") { state.exportSnapshot(asCSV: true) }
                    Spacer()
                    Button("Delete All Data…", role: .destructive) { confirmingDelete = true }
                }
            }
        }
        .formStyle(.grouped)
        .alert("Permanently delete all local data?", isPresented: $confirmingDelete) {
            Button("Cancel", role: .cancel) {}
            Button("Delete everything", role: .destructive) { state.deleteAllLocalData() }
        } message: {
            Text("This removes goals, schedules, rules, activity history, interventions, summaries, chat, model records, and settings. It cannot be undone.")
        }
    }
}

// MARK: - Advanced

struct AdvancedSettingsView: View {
    @ObservedObject var state: MenuAppState
    @ObservedObject var day: DayController
    @ObservedObject var feed: FeedEnforcementController
    @State private var page = Page.developer

    enum Page: String, CaseIterable {
        case developer = "Developer"
        case rules = "Rules"
        case monitoring = "Monitoring"
        case model = "Local model"
    }

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $page) {
                ForEach(Page.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
            .padding(.top, 12)
            switch page {
            case .developer: developer
            case .rules: AdvancedRulesView(state: state)
            case .monitoring: AdvancedMonitoringView(state: state)
            case .model: model
            }
        }
    }

    private var developer: some View {
        Form {
            Section {
                Toggle("Developer mode", isOn: $day.settings.shortenedForTesting)
                Hint("Shortens everything for testing: 2-minute sessions, 1-minute breaks, faster calls.")
            }
            Section("Status") {
                LabeledContent("Day state", value: feed.dayState.rawValue)
                LabeledContent("Monitoring", value: state.monitoringStatus)
                LabeledContent("Strikes today", value: "\(feed.todayStrikes.count)")
                LabeledContent("Median time to return", value: feed.medianTimeToReturnToday.map { String(format: "%.0f s", $0) } ?? "—")
            }
            Section("Vivaldi extension") {
                LabeledContent("Bridge", value: state.browserStatus)
                LabeledContent("Last event", value: feed.lastStatus)
                LabeledContent("Socket", value: state.bridgeSocketPath).textSelection(.enabled)
                HStack {
                    Hint("Install the host with scripts/install-native-host.sh, then load extension/ unpacked in Vivaldi.")
                    Spacer()
                    Button("Refresh") { state.refreshBrowserDebugState() }
                }
            }
            Section("Tuning") {
                LabeledContent("Screenshot longest side") {
                    HStack {
                        Slider(value: $state.montageMaximumSide, in: 512...4096, step: 256).frame(width: 200)
                        Text("\(Int(state.montageMaximumSide)) px").monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
                LabeledContent("Distraction episode timeout") {
                    HStack {
                        Slider(value: $state.episodeTimeoutSeconds, in: 3600...(12 * 3600), step: 1800).frame(width: 200)
                        Text(String(format: "%.1f h", state.episodeTimeoutSeconds / 3600)).monospacedDigit().frame(width: 64, alignment: .trailing)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onChange(of: day.settings) { _, _ in day.saveSettings() }
        .onChange(of: state.montageMaximumSide) { _, _ in state.saveDeveloperSettings() }
        .onChange(of: state.episodeTimeoutSeconds) { _, _ in state.saveDeveloperSettings() }
    }

    private var model: some View {
        Form {
            Section("Local vision model") {
                TextField("Endpoint", text: $state.inferenceHTTPBaseURL, prompt: Text("http://127.0.0.1:…"))
                TextField("Model", text: $state.inferenceModel)
                LabeledContent("Health", value: state.inferenceStatus)
                HStack {
                    Spacer()
                    Button("Check") { state.checkInferenceHealth() }
                    Button("Save") { state.saveModelSettings() }
                }
            }
            Section("Coaching voice") {
                TextField("Style", text: $state.coachingPrompt, axis: .vertical).lineLimit(4...10)
                TextField("Example lines, one per line", text: $state.coachingExamples, axis: .vertical).lineLimit(3...8)
                HStack {
                    Hint("Shapes roasts and nudges.")
                    Spacer()
                    Button("Save") { state.saveCoachingPrompt() }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Classification rules (apps, domains, keywords, protected contexts).
struct AdvancedRulesView: View {
    @ObservedObject var state: MenuAppState
    @State private var type = RuleType.applicationBlacklist
    @State private var pattern = ""
    @State private var category = ActivityCategory.game
    @State private var autoClose = false

    var body: some View {
        Form {
            Section {
                Picker("Type", selection: $type) { ForEach(RuleType.allCases, id: \.self) { Text($0.displayName).tag($0) } }
                TextField("Match", text: $pattern, prompt: Text("Bundle ID, app name, domain, or keyword"))
                Picker("Category", selection: $category) { ForEach(ActivityCategory.allCases, id: \.self) { Text($0.displayName).tag($0) } }
                Toggle("Allow closing it at the final stage", isOn: $autoClose)
                HStack {
                    Hint("Protected apps and domains skip capture and have titles and URLs redacted.")
                    Spacer()
                    Button("Add Rule") {
                        state.addRule(type: type, pattern: pattern, category: category, autoClose: autoClose)
                        pattern = ""
                    }
                    .disabled(pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: { Text("New rule") }
            Section("Rules (\(state.rules.count))") {
                ForEach(state.rules, id: \.id) { rule in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(rule.pattern).fontWeight(.medium)
                            Text("\(rule.type.displayName) · \(rule.category.displayName)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if rule.autoClose { Image(systemName: "lock.shield").foregroundStyle(.secondary).help("Can be closed at the final stage") }
                        Button(role: .destructive) { state.deleteRule(rule) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// v1 monitoring hours: outside a day plan, monitoring intervenes only inside these windows or
/// while manual monitoring is on.
struct AdvancedMonitoringView: View {
    @ObservedObject var state: MenuAppState
    @State private var weekdays: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]
    @State private var start = Calendar.current.date(from: DateComponents(hour: 9)) ?? Date()
    @State private var end = Calendar.current.date(from: DateComponents(hour: 17)) ?? Date()

    var body: some View {
        Form {
            Section {
                LabeledContent("Status", value: state.monitoringStatus)
                LabeledContent("Window", value: state.currentWorkWindow)
                Toggle("Monitor outside these hours too", isOn: Binding(
                    get: { state.manualMonitoringEnabled }, set: { _ in state.toggleManualMonitoring() }
                ))
                .disabled(state.schedule.windows.isEmpty)
            } footer: {
                Hint("A day plan or session always turns monitoring on. These hours only matter when no plan is running.")
            }
            Section("Monitoring hours") {
                ForEach(Array(state.schedule.windows.enumerated()), id: \.offset) { index, window in
                    HStack {
                        Text(window.weekdays.map(\.shortName).sorted().joined(separator: ", "))
                        Spacer()
                        Text(String(format: "%02d:%02d–%02d:%02d", window.start.hour, window.start.minute, window.end.hour, window.end.minute)).monospacedDigit()
                        Button(role: .destructive) { state.removeScheduleWindow(at: index) } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                    }
                }
                HStack(spacing: 4) {
                    ForEach(Weekday.allCases, id: \.self) { day in
                        Toggle(day.shortName, isOn: Binding(
                            get: { weekdays.contains(day) },
                            set: { if $0 { weekdays.insert(day) } else { weekdays.remove(day) } }
                        )).toggleStyle(.button)
                    }
                }
                HStack {
                    DatePicker("From", selection: $start, displayedComponents: .hourAndMinute)
                    DatePicker("to", selection: $end, displayedComponents: .hourAndMinute)
                    Spacer()
                    Button("Add Hours") { state.addScheduleWindow(weekdays: weekdays, start: start, end: end) }
                        .disabled(weekdays.isEmpty)
                }
            }
        }
        .formStyle(.grouped)
    }
}
