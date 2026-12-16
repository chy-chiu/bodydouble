import AppKit
import BodyDoubleCore
import ServiceManagement
import SwiftUI

enum ProductTab: String, CaseIterable, Identifiable {
    case today = "Today"
    case week = "Week"
    case timeline = "Timeline"
    case goals = "Goals"
    case chat = "Chat"

    var id: String { rawValue }
}

struct ProductWindowView: View {
    @ObservedObject var state: MenuAppState

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "person.crop.circle.badge.clock")
                    .font(.title2)
                VStack(alignment: .leading, spacing: 1) {
                    Text("BodyDouble").font(.headline)
                    Text(state.currentGoal?.primaryGoal ?? "Set today’s primary goal")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Label(state.activityState.displayName, systemImage: state.activityState.symbolName)
                    .foregroundStyle(state.activityState.tint)
                Button(state.monitoringPaused ? "Resume" : "Pause") {
                    state.toggleMonitoringPause()
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(12)
            Divider()

            TabView(selection: $state.selectedProductTab) {
                TodayDashboardView(state: state).tabItem { Label("Today", systemImage: "sun.max") }.tag(ProductTab.today)
                WeekDashboardView(state: state).tabItem { Label("Week", systemImage: "calendar") }.tag(ProductTab.week)
                TimelineView(state: state).tabItem { Label("Timeline", systemImage: "clock") }.tag(ProductTab.timeline)
                GoalEditorView(state: state).tabItem { Label("Goals", systemImage: "target") }.tag(ProductTab.goals)
                ChatView(state: state).tabItem { Label("Chat", systemImage: "bubble.left.and.bubble.right") }.tag(ProductTab.chat)
            }
            .padding(8)
        }
        .frame(minWidth: 860, minHeight: 620)
        .onAppear { state.refreshProductData() }
        .alert("BodyDouble", isPresented: Binding(
            get: { state.productError != nil },
            set: { if !$0 { state.productError = nil } }
        )) { Button("OK") { state.productError = nil } } message: {
            Text(state.productError ?? "")
        }
    }
}

struct TodayDashboardView: View {
    @ObservedObject var state: MenuAppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(alignment: .top, spacing: 12) {
                    MetricCard(title: "Focus", value: minutes(state.todayMetrics?.onTaskMinutes), symbol: "scope", tint: .green)
                    MetricCard(title: "Distracted", value: minutes(state.todayMetrics?.distractedMinutes), symbol: "exclamationmark.triangle", tint: .orange)
                    MetricCard(title: "Paused", value: minutes(state.todayMetrics?.pausedMinutes), symbol: "pause.circle", tint: .blue)
                    MetricCard(title: "Score", value: score(state.todayMetrics?.score.finalScore), symbol: "gauge.with.dots.needle.67percent", tint: .purple)
                }

                GroupBox("Today’s goal") {
                    HStack {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(state.currentGoal?.primaryGoal ?? "A primary goal is required during a work window.")
                                .font(.title3.weight(.semibold))
                            if let goal = state.currentGoal, !goal.secondaryGoals.isEmpty {
                                Text(goal.secondaryGoals.joined(separator: " • ")).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let goal = state.currentGoal {
                            Text("\(Int(goal.completionPercentage))%")
                                .font(.title2.monospacedDigit())
                            Button(goal.isComplete ? "Reopen" : "Mark complete") { state.toggleGoalCompletion() }
                        }
                        Button("Edit") { state.selectedProductTab = .goals }
                    }
                    .padding(8)
                }

                HStack(alignment: .top, spacing: 16) {
                    GroupBox("Activity") {
                        VStack(alignment: .leading, spacing: 8) {
                            ActivityBreakdownRow(label: "On task", minutes: state.todayMetrics?.onTaskMinutes ?? 0, color: .green)
                            ActivityBreakdownRow(label: "Productive off task", minutes: state.todayMetrics?.productiveOffTaskMinutes ?? 0, color: .blue)
                            ActivityBreakdownRow(label: "Distracted", minutes: state.todayMetrics?.distractedMinutes ?? 0, color: .orange)
                            ActivityBreakdownRow(label: "Idle", minutes: state.todayMetrics?.idleMinutes ?? 0, color: .gray)
                            ActivityBreakdownRow(label: "Paused", minutes: state.todayMetrics?.pausedMinutes ?? 0, color: .purple)
                        }
                        .padding(8)
                    }
                    GroupBox("Outcomes") {
                        VStack(alignment: .leading, spacing: 10) {
                            LabeledContent("Distraction episodes", value: "\(state.todayMetrics?.episodeCount ?? 0)")
                            LabeledContent("Interventions", value: "\(state.todayMetrics?.interventionCount ?? 0)")
                            LabeledContent("Verified returns", value: "\(state.todayMetrics?.successfulReturns ?? 0)")
                            LabeledContent("Monitoring gaps", value: "\(state.todayMonitoringGaps.count)")
                            LabeledContent("Unmonitored in gaps", value: String(format: "%.1f min", state.todayUnmonitoredMinutes))
                            if let duration = state.todayMetrics?.medianEpisodeDurationMinutes {
                                LabeledContent("Median episode", value: String(format: "%.1f min", duration))
                            }
                            if let seconds = state.todayMetrics?.medianTimeToReturnSeconds {
                                LabeledContent("Median return time", value: String(format: "%.1f min", seconds / 60))
                            }
                            if let seconds = state.todayMetrics?.medianSubsequentFocusDurationSeconds {
                                LabeledContent("Focus after interventions", value: String(format: "%.1f min", seconds / 60))
                            }
                            if let base = state.todayMetrics?.score.baseScore {
                                LabeledContent("Base score", value: String(format: "%.1f", base))
                                LabeledContent("LLM adjustment", value: String(format: "%+.1f", state.todayMetrics?.score.adjustment ?? 0))
                            }
                        }
                        .padding(8)
                    }
                }
                if let categories = state.todayMetrics?.distractionMinutesByCategory, !categories.isEmpty {
                    GroupBox("Distracted time by category") {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(categories.keys.sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { category in
                                LabeledContent(category.displayName, value: String(format: "%.1f min", categories[category] ?? 0))
                            }
                        }.padding(8)
                    }
                }
                GroupBox("Daily reflection") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(state.dailySummary?.summary ?? "Generate a local reflection from today’s structured aggregates.")
                            .foregroundStyle(state.dailySummary == nil ? .secondary : .primary)
                        if let reason = state.dailySummary?.adjustmentReason { Text("Score adjustment: \(reason)").font(.caption).foregroundStyle(.secondary) }
                        HStack {
                            Text(state.dailySummary?.modelIdentifier ?? "No model run").font(.caption2).foregroundStyle(.tertiary)
                            Spacer()
                            Button(state.dailySummary == nil ? "Generate" : "Regenerate") { state.generateDailySummary() }
                                .disabled(state.summaryGenerationInFlight)
                        }
                    }.padding(8)
                }
                HStack {
                    Button("Export JSON") { state.exportSnapshot(asCSV: false) }
                    Button("Export CSV") { state.exportSnapshot(asCSV: true) }
                    Spacer()
                    Button("Refresh") { state.refreshProductData() }
                }
            }
            .padding()
        }
    }

    private func minutes(_ value: Double?) -> String { String(format: "%.0f min", value ?? 0) }
    private func score(_ value: Double?) -> String { value.map { String(format: "%.0f", $0) } ?? "—" }
}

struct MetricCard: View {
    var title: String
    var value: String
    var symbol: String
    var tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).foregroundStyle(tint)
            Text(value).font(.title2.weight(.semibold).monospacedDigit())
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
    }
}

struct ActivityBreakdownRow: View {
    var label: String
    var minutes: Double
    var color: Color

    var body: some View {
        HStack {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(label)
            Spacer()
            Text(String(format: "%.1f min", minutes)).monospacedDigit()
        }
    }
}

struct WeekDashboardView: View {
    @ObservedObject var state: MenuAppState

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Seven-day view").font(.title2.weight(.semibold))
                if let week = state.weekMetrics {
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                        GridRow {
                            Text("Day").bold(); Text("Score").bold(); Text("Focus").bold(); Text("Distracted").bold(); Text("Episodes").bold(); Text("Goal").bold()
                        }
                        Divider()
                        ForEach(week.days, id: \.localDate) { day in
                            GridRow {
                                Text(day.localDate)
                                Text(day.metrics.score.finalScore.map { String(format: "%.0f", $0) } ?? "—")
                                Text(String(format: "%.0f min", day.metrics.onTaskMinutes))
                                Text(String(format: "%.0f min", day.metrics.distractedMinutes))
                                Text("\(day.metrics.episodeCount)")
                                Image(systemName: day.goalCompleted ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(day.goalCompleted ? .green : .secondary)
                            }
                        }
                    }
                    .padding()
                    .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))

                    HStack(alignment: .top, spacing: 16) {
                        GroupBox("Distraction categories") {
                            VStack(alignment: .leading) {
                                if week.distractionMinutesByCategory.isEmpty { Text("No categorized distraction yet.").foregroundStyle(.secondary) }
                                ForEach(week.distractionMinutesByCategory.keys.sorted(by: { $0.rawValue < $1.rawValue }), id: \.self) { category in
                                    LabeledContent(category.displayName, value: String(format: "%.1f min", week.distractionMinutesByCategory[category] ?? 0))
                                }
                            }.padding(8)
                        }
                        GroupBox("Interventions") {
                            VStack(alignment: .leading) {
                                LabeledContent("Episodes", value: "\(week.totalEpisodeCount)")
                                LabeledContent("Return within verification window", value: week.interventionSuccessRate.map { String(format: "%.0f%%", $0 * 100) } ?? "—")
                                Text("This reports what followed interventions; it does not claim they caused the return.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }.padding(8)
                        }
                    }
                    GroupBox("Weekly reflection") {
                        HStack(alignment: .top) {
                            Text(state.weeklySummary?.summary ?? "Generate a local, uncertainty-aware weekly reflection.")
                                .foregroundStyle(state.weeklySummary == nil ? .secondary : .primary)
                            Spacer()
                            Button(state.weeklySummary == nil ? "Generate" : "Regenerate") { state.generateWeeklySummary() }
                                .disabled(state.summaryGenerationInFlight)
                        }.padding(8)
                    }
                    GroupBox("Most common distracting apps/domains") {
                        VStack(alignment: .leading, spacing: 6) {
                            if state.weeklyTopDistractions.isEmpty { Text("No distracting contexts recorded.").foregroundStyle(.secondary) }
                            ForEach(Array(state.weeklyTopDistractions.enumerated()), id: \.offset) { _, item in
                                LabeledContent(item.name, value: "\(item.count) samples")
                            }
                        }.padding(8)
                    }
                } else {
                    ContentUnavailableView("No weekly history", systemImage: "calendar.badge.clock", description: Text("Activity will appear here as it is recorded."))
                }
            }.padding()
        }
    }
}

struct TimelineView: View {
    @ObservedObject var state: MenuAppState
    @State private var correctingEvent: ActivityEvent?

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("Structured activity timeline").font(.title2.weight(.semibold))
                Spacer()
                Text("Screenshots are never retained").font(.caption).foregroundStyle(.secondary)
            }
            List(state.snapshot.activityEvents.sorted(by: { $0.observedAt > $1.observedAt }), id: \.id) { event in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: event.state.symbolName).foregroundStyle(event.state.tint).frame(width: 20)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack {
                            Text(event.appName).bold()
                            Text(event.state.displayName).foregroundStyle(event.state.tint)
                            Text("• \(event.category.displayName)").foregroundStyle(.secondary)
                            if event.wasCorrected { Text("Corrected").font(.caption2).padding(3).background(.blue.opacity(0.15), in: Capsule()) }
                        }
                        Text(event.reason).font(.caption).foregroundStyle(.secondary)
                        Text(event.observedAt.formatted(date: .omitted, time: .standard)).font(.caption2).monospacedDigit()
                    }
                    Spacer()
                    Button("Why / Correct") { correctingEvent = event }
                }.padding(.vertical, 4)
            }
        }
        .padding()
        .sheet(item: $correctingEvent) { event in CorrectionView(state: state, event: event) }
    }
}

struct CorrectionView: View {
    @ObservedObject var state: MenuAppState
    var event: ActivityEvent
    @Environment(\.dismiss) private var dismiss
    @State private var correctedState: ActivityState
    @State private var correctedCategory: ActivityCategory
    @State private var note = ""

    init(state: MenuAppState, event: ActivityEvent) {
        self.state = state
        self.event = event
        _correctedState = State(initialValue: event.state)
        _correctedCategory = State(initialValue: event.category)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Why was this classified?").font(.title2.weight(.semibold))
            LabeledContent("Detected activity", value: event.appName)
            LabeledContent("Original state", value: "\(event.state.displayName) / \(event.category.displayName)")
            LabeledContent("Source", value: event.classificationSource.rawValue)
            LabeledContent("Confidence", value: String(format: "%.0f%%", event.confidence * 100))
            LabeledContent("Goal active", value: state.snapshot.goals.first(where: { $0.id == event.goalID })?.primaryGoal ?? "None recorded")
            LabeledContent("Evidence used", value: [event.appName, event.domain, event.windowTitle].compactMap { $0 }.joined(separator: " · "))
            if let latest = relatedInterventions.last {
                LabeledContent("Escalation reason", value: "Sustained episode reached stage \(latest.stage) (\(latest.surface.rawValue)).")
            } else {
                LabeledContent("Escalation reason", value: "No intervention was delivered for this event.")
            }
            Text(event.reason).foregroundStyle(.secondary)
            Divider()
            Picker("Correct state", selection: $correctedState) { ForEach(ActivityState.allCases, id: \.self) { Text($0.displayName).tag($0) } }
            Picker("Correct category", selection: $correctedCategory) { ForEach(ActivityCategory.allCases, id: \.self) { Text($0.displayName).tag($0) } }
            TextField("Optional note", text: $note)
            HStack {
                Button("Cancel") { dismiss() }
                Menu("Save + create rule") {
                    Button("Allow this app/domain") {
                        state.correct(event: event, state: correctedState, category: correctedCategory, note: note)
                        state.addRule(for: event, allow: true)
                        dismiss()
                    }
                    Button("Blacklist this app/domain") {
                        state.correct(event: event, state: correctedState, category: correctedCategory, note: note)
                        state.addRule(for: event, allow: false)
                        dismiss()
                    }
                }
                Spacer()
                Button("Save correction") {
                    state.correct(event: event, state: correctedState, category: correctedCategory, note: note)
                    dismiss()
                }.buttonStyle(.borderedProminent)
            }
        }.padding(24).frame(width: 520)
    }

    private var relatedInterventions: [StoredIntervention] {
        guard let episodeID = event.episodeID else { return [] }
        return state.snapshot.interventions
            .filter { $0.episodeID == episodeID && $0.createdAt <= event.createdAt }
            .sorted { $0.createdAt < $1.createdAt }
    }
}

struct GoalEditorView: View {
    @ObservedObject var state: MenuAppState
    @State private var primary = ""
    @State private var secondary = ""
    @State private var supporting = ""
    @State private var completion = 0.0

    var body: some View {
        Form {
            Section("Today’s primary goal") {
                TextField("A concrete result to finish today", text: $primary)
                Slider(value: $completion, in: 0...100, step: 5) { Text("Completion") }
                Text("\(Int(completion))% complete").foregroundStyle(.secondary)
            }
            Section("Secondary goals") {
                TextField("One goal per line", text: $secondary, axis: .vertical).lineLimit(4...8)
            }
            Section("Acceptable supporting activities") {
                TextField("One activity per line", text: $supporting, axis: .vertical).lineLimit(4...8)
            }
            HStack {
                Spacer()
                Button("Save goal") { state.saveGoal(primary: primary, secondaryText: secondary, supportingText: supporting, completion: completion) }
                    .buttonStyle(.borderedProminent).disabled(primary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .formStyle(.grouped)
        .onAppear { load() }
        .onChange(of: state.currentGoal?.id) { _, _ in load() }
    }

    private func load() {
        primary = state.currentGoal?.primaryGoal ?? ""
        secondary = state.currentGoal?.secondaryGoals.joined(separator: "\n") ?? ""
        supporting = state.currentGoal?.acceptableSupportingActivities.joined(separator: "\n") ?? ""
        completion = state.currentGoal?.completionPercentage ?? 0
    }
}

struct ChatView: View {
    @ObservedObject var state: MenuAppState
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 10) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 10) {
                        if state.chatMessages.isEmpty {
                            ContentUnavailableView("Talk it through", systemImage: "bubble.left.and.text.bubble.right", description: Text("Ask about today’s goal, activity, distraction episodes, or rules."))
                        }
                        ForEach(state.chatMessages) { message in
                            ChatBubble(message: message).id(message.id)
                        }
                    }.padding()
                }
                .onChange(of: state.chatMessages.count) { _, _ in
                    if let id = state.chatMessages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            if let proposal = state.pendingProposal {
                HStack {
                    Image(systemName: "exclamationmark.shield")
                    VStack(alignment: .leading) {
                        Text("Confirmation required").bold()
                        Text(proposal.summary).font(.caption)
                    }
                    Spacer()
                    Button("Cancel") { state.cancelProposal() }
                    Button("Confirm change") { state.confirmProposal() }.buttonStyle(.borderedProminent)
                }.padding(10).background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            }
            HStack(alignment: .bottom) {
                TextField("Ask about your local history…", text: $draft, axis: .vertical)
                    .lineLimit(1...5)
                    .onSubmit { send() }
                Button("Send") { send() }.buttonStyle(.borderedProminent).disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }.padding()
        }
    }

    private func send() {
        let text = draft
        draft = ""
        state.sendChat(text)
    }
}

struct ChatBubble: View {
    var message: ChatMessage
    var body: some View {
        HStack {
            if message.role == .user { Spacer(minLength: 100) }
            VStack(alignment: .leading, spacing: 4) {
                Text(message.role == .user ? "You" : "BodyDouble").font(.caption.bold()).foregroundStyle(.secondary)
                Text(message.text).textSelection(.enabled)
            }
            .padding(10)
            .background(message.role == .user ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            if message.role != .user { Spacer(minLength: 100) }
        }
    }
}

struct SettingsWindowView: View {
    @ObservedObject var state: MenuAppState
    @State private var ruleType = RuleType.applicationBlacklist
    @State private var rulePattern = ""
    @State private var ruleCategory = ActivityCategory.game
    @State private var ruleAutoClose = false
    @State private var startTime = Calendar.current.date(from: DateComponents(hour: 9)) ?? Date()
    @State private var endTime = Calendar.current.date(from: DateComponents(hour: 17)) ?? Date()
    @State private var showingDeleteConfirmation = false
    @State private var weekdays: Set<Weekday> = [.monday, .tuesday, .wednesday, .thursday, .friday]

    var body: some View {
        TabView {
            Form {
                Section("Monitoring") {
                    Toggle("Pause monitoring", isOn: Binding(get: { state.monitoringPaused }, set: { _ in state.toggleMonitoringPause() }))
                    Toggle("Launch at login", isOn: Binding(get: { state.launchAtLoginEnabled }, set: { state.setLaunchAtLogin($0) }))
                    HStack {
                        Text("Repeat missing-goal prompt")
                        Slider(value: $state.goalPromptRepeatMinutes, in: 1...30, step: 1)
                        Text("\(Int(state.goalPromptRepeatMinutes)) min").monospacedDigit().frame(width: 55)
                    }
                    Button("Save prompt interval") { state.saveGoalPromptInterval() }
                    Button(state.manualMonitoringEnabled ? "Stop manual extension" : "Start manual monitoring") {
                        state.toggleManualMonitoring()
                    }
                    .disabled(state.schedule.windows.isEmpty)
                    LabeledContent("Current status", value: state.monitoringStatus)
                    LabeledContent("Work window", value: state.currentWorkWindow)
                }
                Section("Permissions") {
                    LabeledContent("Status", value: state.permissionStatus)
                    HStack {
                        Button("Request Accessibility") { state.requestAccessibility() }
                        Button("Request Screen Recording") { state.requestScreenRecording() }
                        Button("Request Notifications") { state.requestNotifications() }
                        Button("Open Privacy Settings") { MacOSPermissionStatus.openPrivacySettings() }
                    }
                }
            }.formStyle(.grouped).tabItem { Label("Monitoring", systemImage: "waveform.path.ecg") }

            Form {
                Section("Add recurring window") {
                    HStack {
                        ForEach(Weekday.allCases, id: \.self) { day in
                            Toggle(day.shortName, isOn: Binding(
                                get: { weekdays.contains(day) },
                                set: { enabled in if enabled { weekdays.insert(day) } else { weekdays.remove(day) } }
                            )).toggleStyle(.button)
                        }
                    }
                    DatePicker("Start", selection: $startTime, displayedComponents: .hourAndMinute)
                    DatePicker("End", selection: $endTime, displayedComponents: .hourAndMinute)
                    Button("Add window") { state.addScheduleWindow(weekdays: weekdays, start: startTime, end: endTime) }
                }
                Section("Configured windows") {
                    ForEach(Array(state.schedule.windows.enumerated()), id: \.offset) { index, window in
                        HStack {
                            Text(window.weekdays.map(\.shortName).sorted().joined(separator: ", "))
                            Spacer()
                            Text(String(format: "%02d:%02d–%02d:%02d", window.start.hour, window.start.minute, window.end.hour, window.end.minute)).monospacedDigit()
                            Button(role: .destructive) { state.removeScheduleWindow(at: index) } label: { Image(systemName: "trash") }
                        }
                    }
                }
            }.formStyle(.grouped).tabItem { Label("Schedule", systemImage: "calendar") }

            VStack(alignment: .leading, spacing: 12) {
                GroupBox("Add rule") {
                    Form {
                        Picker("Type", selection: $ruleType) { ForEach(RuleType.allCases, id: \.self) { Text($0.displayName).tag($0) } }
                        TextField("Bundle ID, app name, domain, or keyword", text: $rulePattern)
                        Picker("Category", selection: $ruleCategory) { ForEach(ActivityCategory.allCases, id: \.self) { Text($0.displayName).tag($0) } }
                        Toggle("Allow automatic close at final stage", isOn: $ruleAutoClose)
                        Button("Add rule") {
                            state.addRule(type: ruleType, pattern: rulePattern, category: ruleCategory, autoClose: ruleAutoClose)
                            rulePattern = ""
                        }.disabled(rulePattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }.formStyle(.columns)
                }
                List(state.rules, id: \.id) { rule in
                    HStack {
                        VStack(alignment: .leading) { Text(rule.pattern).bold(); Text(rule.type.displayName).font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        Text(rule.category.displayName)
                        if rule.autoClose { Label("Auto-close", systemImage: "lock.shield") }
                        Button(role: .destructive) { state.deleteRule(rule) } label: { Image(systemName: "trash") }
                    }
                }
            }.padding().tabItem { Label("Rules", systemImage: "list.bullet.rectangle") }

            BlocklistSettingsView(state: state, feed: state.feed)
                .tabItem { Label("Blocklist", systemImage: "hand.raised.slash") }

            Form {
                Section("Coaching prompt") {
                    TextField("Local assistant style", text: $state.coachingPrompt, axis: .vertical).lineLimit(5...12)
                    TextField("Example messages — one per line", text: $state.coachingExamples, axis: .vertical).lineLimit(3...8)
                    Button("Save prompt") { state.saveCoachingPrompt() }
                }
                Section("Local models") {
                    TextField("Loopback endpoint", text: $state.inferenceHTTPBaseURL)
                    TextField("Model identifier", text: $state.inferenceModel)
                    LabeledContent("Health", value: state.inferenceStatus)
                    HStack {
                        Button("Save") { state.saveModelSettings() }
                        Button("Check local model") { state.checkInferenceHealth() }
                    }
                }
                Section("Privacy and data") {
                    Text("Screenshots are processed in memory and are never retained. No telemetry is sent. Chat and structured history stay in the local SQLite database.")
                    HStack { Button("Export JSON") { state.exportSnapshot(asCSV: false) }; Button("Export CSV") { state.exportSnapshot(asCSV: true) } }
                    Button("Delete all local BodyDouble data…", role: .destructive) {
                        showingDeleteConfirmation = true
                    }
                }
            }
            .formStyle(.grouped)
            .alert("Permanently delete all local data?", isPresented: $showingDeleteConfirmation) {
                Button("Cancel", role: .cancel) {}
                Button("Delete everything", role: .destructive) { state.deleteAllLocalData() }
            } message: {
                Text("This removes goals, schedules, rules, activity history, interventions, summaries, chat, model records, and settings. It cannot be undone.")
            }
            .tabItem { Label("Coaching & Privacy", systemImage: "hand.raised") }

            Form {
                Section("Vivaldi Extension") {
                    LabeledContent("Status", value: state.browserStatus)
                    LabeledContent("Unix socket", value: state.bridgeSocketPath)
                    Text("Install the native-host manifest with scripts/install-native-host.sh, then load extension/ as an unpacked Vivaldi extension.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Refresh bridge status") { state.refreshBrowserDebugState() }
                }
                Section("Protected Contexts") {
                    let protectedCount = state.rules.filter { $0.type == .protectedApplication || $0.type == .protectedDomain }.count
                    LabeledContent("Configured protected rules", value: "\(protectedCount)")
                    Text("Add PROTECTED_APPLICATION or PROTECTED_DOMAIN entries in the Rules tab. Protected contexts skip capture and redact titles and URLs.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section("Developer") {
                    HStack {
                        Text("Idle threshold")
                        Slider(value: $state.idleThresholdSeconds, in: 60...1800, step: 30)
                        Text("\(Int(state.idleThresholdSeconds / 60)) min").monospacedDigit().frame(width: 55)
                    }
                    HStack {
                        Text("Montage longest side")
                        Slider(value: $state.montageMaximumSide, in: 512...4096, step: 256)
                        Text("\(Int(state.montageMaximumSide)) px").monospacedDigit().frame(width: 75)
                    }
                    HStack {
                        Text("Episode timeout")
                        Slider(value: $state.episodeTimeoutSeconds, in: 3600...(12 * 3600), step: 1800)
                        Text(String(format: "%.1f h", state.episodeTimeoutSeconds / 3600)).monospacedDigit().frame(width: 55)
                    }
                    HStack {
                        Button("Save developer settings") { state.saveDeveloperSettings() }
                        Button("Open Debug Console") { state.showDebugConsole() }
                    }
                }
            }.formStyle(.grouped).tabItem { Label("Integrations", systemImage: "wrench.and.screwdriver") }
        }
        .frame(minWidth: 760, minHeight: 560)
    }
}

struct GoalPromptView: View {
    @ObservedObject var state: MenuAppState
    @State private var goal = ""
    @State private var secondary = ""
    @State private var supporting = ""
    @FocusState private var primaryFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "target").font(.largeTitle).foregroundStyle(.tint)
            Text("What will you finish in this work period?").font(.title2.weight(.semibold))
            Text("A concrete primary goal helps BodyDouble distinguish useful work from productive-looking detours.").foregroundStyle(.secondary)
            TextField("Primary goal", text: $goal)
                .textFieldStyle(.roundedBorder)
                .focused($primaryFocused)
            TextField("Secondary goals — one per line", text: $secondary, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
            TextField("Acceptable supporting activities — one per line", text: $supporting, axis: .vertical)
                .lineLimit(2...4)
                .textFieldStyle(.roundedBorder)
            HStack {
                Button("Edit full goal") { state.dismissGoalPrompt(); state.showProductWindow(tab: .goals) }
                Spacer()
                Button("Start monitoring") {
                    state.startMonitoringWithGoal(primary: goal, secondaryText: secondary, supportingText: supporting)
                    state.dismissGoalPrompt()
                }
                    .buttonStyle(.borderedProminent).disabled(goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(28)
        .frame(width: 540)
        .onAppear { primaryFocused = true }
    }
}

struct InterventionOverlayView: View {
    var message: StoredIntervention
    var body: some View {
        ZStack {
            Color.black.opacity(0.08)
            RoundedRectangle(cornerRadius: 20).stroke(Color.orange.opacity(0.9), lineWidth: 10).padding(6)
            VStack { Spacer(); Text(message.title).font(.title.bold()); Text(message.message).font(.headline); Spacer().frame(height: 40) }
                .padding().foregroundStyle(.primary)
        }
    }
}

struct InterventionModalView: View {
    @ObservedObject var state: MenuAppState
    var intervention: StoredIntervention

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Image(systemName: "arrow.uturn.backward.circle.fill").font(.system(size: 42)).foregroundStyle(.orange)
            Text(intervention.title).font(.title.weight(.bold))
            Text(intervention.message).font(.title3)
            if let next = intervention.suggestedNextAction { Text(next).foregroundStyle(.secondary) }
            Divider()
            HStack {
                Button("Return to goal") { state.beginReturnVerification() }.buttonStyle(.borderedProminent)
                Button("Take tracked break") { state.takeTrackedBreak() }
                Button("This classification is wrong") { state.correctCurrentEpisode() }
                Button("Talk it through") { state.openChatForActiveEpisode() }
            }
        }.padding(28).frame(width: 720)
    }
}

extension MenuAppState {
    var todayMonitoringGaps: [MonitoringGap] {
        let start = Calendar.current.startOfDay(for: Date())
        return HeartbeatAnalyzer.gaps(in: snapshot.heartbeats).filter { $0.startedAt >= start }
    }
    var todayUnmonitoredMinutes: Double { todayMonitoringGaps.reduce(0) { $0 + $1.duration } / 60 }
    var weeklyTopDistractions: [(name: String, count: Int)] {
        let weekStart = Calendar.current.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date.distantPast
        let contexts = snapshot.activityEvents.filter { $0.observedAt >= weekStart && $0.state == .distracted }
            .map { $0.domain ?? $0.appName }
        return Dictionary(grouping: contexts, by: { $0 }).map { (name: $0.key, count: $0.value.count) }
            .sorted { $0.count > $1.count }
            .prefix(8)
            .map { $0 }
    }

    func showProductWindow(tab: ProductTab) {
        selectedProductTab = tab
        refreshProductData()
        if let productWindow {
            productWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = makeWindow(title: "BodyDouble", size: NSSize(width: 1040, height: 760), root: ProductWindowView(state: self))
        productWindow = window
    }

    func openChatForActiveEpisode() {
        chatContextEpisodeID = activeEpisode?.id
        dismissInterventions()
        showProductWindow(tab: .chat)
    }

    func showSettingsWindow() {
        refreshProductData()
        if let settingsWindow { settingsWindow.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        settingsWindow = makeWindow(title: "BodyDouble Settings", size: NSSize(width: 860, height: 640), root: SettingsWindowView(state: self))
    }

    func promptForGoalIfNeeded() {
        guard currentGoal == nil, !monitoringPaused else { return }
        if !schedule.windows.isEmpty, schedule.activeWindow(at: Date()) == nil, !manualMonitoringEnabled { return }
        if goalPromptWindow?.isVisible == true { return }
        if let lastGoalPromptAt,
           Date().timeIntervalSince(lastGoalPromptAt) < goalPromptRepeatMinutes * 60 { return }
        if let goalPromptWindow {
            goalPromptWindow.makeKeyAndOrderFront(nil)
            lastGoalPromptAt = Date()
            return
        }
        goalPromptWindow = makeWindow(title: "Set today’s goal", size: NSSize(width: 540, height: 470), root: GoalPromptView(state: self))
        lastGoalPromptAt = Date()
    }

    func dismissGoalPrompt() { goalPromptWindow?.close(); goalPromptWindow = nil }

    func refreshProductData() {
        guard let store else { return }
        do {
            let loaded = try store.snapshot()
            snapshot = loaded
            if activeEpisode == nil,
               let unresolved = loaded.episodes.last(where: { $0.endedAt == nil }) {
                activeEpisode = unresolved
                if returnVerificationStartedAt == nil,
                   let latest = loaded.interventions.last(where: { $0.episodeID == unresolved.id }),
                   Date().timeIntervalSince(latest.createdAt) <= 20 * 60 {
                    returnVerificationInterventionID = latest.id
                    returnVerificationStartedAt = latest.createdAt
                    returnObservations = try store.fetchReturnObservations(episodeID: unresolved.id)
                }
            }
            rules = loaded.rules
            schedule = try store.fetchSchedule()
            updateCurrentWorkWindowStatus()
            let localDate = localDateString(Date())
            currentGoal = loaded.goals.last { $0.localDate == localDate }
            primaryGoal = currentGoal?.primaryGoal ?? "No goal set"
            let day = Calendar.current.startOfDay(for: Date())
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: day) ?? Date.distantFuture
            let intervals = ActivityIntervalBuilder.intervals(from: loaded.activityEvents).filter { $0.startedAt >= day && $0.startedAt < tomorrow }
            todayMetrics = DashboardAggregator.dailyMetrics(
                intervals: intervals,
                episodes: loaded.episodes.filter { $0.startedAt >= day && $0.startedAt < tomorrow },
                interventions: loaded.interventions.filter { $0.createdAt >= day && $0.createdAt < tomorrow },
                goalCompletionPercentage: currentGoal?.completionPercentage ?? 0
            )
            dailySummary = try store.fetchDailySummary(localDate: localDate)
            if let adjustment = dailySummary?.scoreAdjustment, var metrics = todayMetrics {
                metrics.score = ProductivityScorer.score(
                    onTaskMinutes: metrics.onTaskMinutes,
                    productiveOffTaskMinutes: metrics.productiveOffTaskMinutes,
                    distractedMinutes: metrics.distractedMinutes,
                    goalCompletionPercentage: currentGoal?.completionPercentage ?? 0,
                    requestedAdjustment: adjustment,
                    reason: dailySummary?.adjustmentReason
                )
                todayMetrics = metrics
            }
            let weekStart = Calendar.current.dateInterval(of: .weekOfYear, for: Date())?.start ?? day
            weekMetrics = DashboardAggregator.weeklyMetrics(
                events: loaded.activityEvents,
                episodes: loaded.episodes,
                interventions: loaded.interventions,
                goals: loaded.goals,
                weekStart: weekStart
            )
            weeklySummary = try weekMetrics.flatMap { try store.fetchWeeklySummary(weekStartDate: $0.weekStartDate) }
            loadChat()
            feed.pushEnforcementState()
        } catch {
            productError = "Could not refresh local data: \(error)"
        }
    }

    func loadPreferences() {
        guard let store else { return }
        coachingPrompt = (try? store.fetchSetting(key: "coaching_prompt", as: String.self)) ?? coachingPrompt
        coachingExamples = (try? store.fetchSetting(key: "coaching_examples", as: String.self)) ?? coachingExamples
        monitoringPaused = (try? store.fetchSetting(key: "monitoring_paused", as: Bool.self)) ?? false
        manualMonitoringEnabled = (try? store.fetchSetting(key: "manual_monitoring_enabled", as: Bool.self)) ?? false
        assistantAlwaysOnTop = (try? store.fetchSetting(key: "assistant_always_on_top", as: Bool.self)) ?? false
        goalPromptRepeatMinutes = (try? store.fetchSetting(key: "goal_prompt_repeat_minutes", as: Double.self)) ?? 5
        idleThresholdSeconds = (try? store.fetchSetting(key: "idle_threshold_seconds", as: Double.self)) ?? 300
        montageMaximumSide = (try? store.fetchSetting(key: "montage_maximum_side", as: Double.self)) ?? 2048
        episodeTimeoutSeconds = (try? store.fetchSetting(key: "episode_timeout_seconds", as: Double.self)) ?? (4 * 60 * 60)
        inferenceHTTPBaseURL = (try? store.fetchSetting(key: "inference_http_base_url", as: String.self)) ?? inferenceHTTPBaseURL
        inferenceModel = (try? store.fetchSetting(key: "inference_model", as: String.self)) ?? inferenceModel
        launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
    }

    func saveGoal(primary: String, secondaryText: String, supportingText: String, completion: Double) {
        do {
            let goal = try GoalContext(
                id: currentGoal?.id ?? UUID(),
                localDate: localDateString(Date()),
                primaryGoal: primary,
                secondaryGoals: nonemptyLines(secondaryText),
                acceptableSupportingActivities: nonemptyLines(supportingText),
                completionPercentage: completion,
                isComplete: completion >= 100
            )
            try store?.save(goal: goal)
            currentGoal = goal
            refreshProductData()
        } catch { productError = "Could not save goal: \(error)" }
    }

    func toggleGoalCompletion() {
        guard let goal = currentGoal else { return }
        do {
            let updated = try GoalContext(
                id: goal.id, localDate: goal.localDate, primaryGoal: goal.primaryGoal,
                secondaryGoals: goal.secondaryGoals, acceptableSupportingActivities: goal.acceptableSupportingActivities,
                completionPercentage: goal.isComplete ? 0 : 100, isComplete: !goal.isComplete
            )
            try store?.save(goal: updated)
            refreshProductData()
        } catch { productError = "Could not update goal: \(error)" }
    }

    func startMonitoringWithGoal(primary: String, secondaryText: String, supportingText: String) {
        saveGoal(primary: primary, secondaryText: secondaryText, supportingText: supportingText, completion: 0)
        guard currentGoal != nil else { return }
        monitoringPaused = false
        try? store?.saveSetting(key: "monitoring_paused", value: false)
        monitoringStatus = "Active"
    }

    func toggleManualMonitoring() {
        manualMonitoringEnabled.toggle()
        try? store?.saveSetting(key: "manual_monitoring_enabled", value: manualMonitoringEnabled)
        updateCurrentWorkWindowStatus()
        if manualMonitoringEnabled {
            monitoringStatus = monitoringPaused ? "Paused" : "Active (manual)"
            promptForGoalIfNeeded()
        } else if schedule.activeWindow(at: Date()) == nil {
            monitoringStatus = "Outside work window"
            if activeEpisode != nil { finishEpisode(outcome: .monitoringStopped) }
        }
    }

    func toggleMonitoringPause() {
        monitoringPaused.toggle()
        updateCurrentWorkWindowStatus()
        let scheduled = schedule.windows.isEmpty || schedule.activeWindow(at: Date()) != nil
        monitoringStatus = monitoringPaused ? "Paused" : (manualMonitoringEnabled && !scheduled ? "Active (manual)" : scheduled ? "Active" : "Outside work window")
        try? store?.saveSetting(key: "monitoring_paused", value: monitoringPaused)
        if monitoringPaused { finishEpisode(outcome: .tookBreak) }
        else { promptForGoalIfNeeded() }
        feed.pushEnforcementState()
    }

    func correct(event: ActivityEvent, state: ActivityState, category: ActivityCategory, note: String) {
        let correction = ClassificationCorrection(
            activityEventID: event.id,
            originalState: event.state,
            originalCategory: event.category,
            correctedState: state,
            correctedCategory: category,
            note: note.isEmpty ? nil : note
        )
        do { try store?.save(correction: correction); refreshProductData() }
        catch { productError = "Could not save correction: \(error)" }
    }

    func addRule(type: RuleType, pattern: String, category: ActivityCategory, autoClose: Bool) {
        do {
            let mode: MatchMode = type == .domainBlacklist || type == .domainAllowlist || type == .protectedDomain ? .exactOrSubdomain : .exact
            let rule = try Rule(type: type, pattern: pattern, matchMode: mode, category: category, autoClose: autoClose)
            try store?.save(rule: rule)
            refreshProductData()
        } catch { productError = "Could not add rule: \(error)" }
    }

    func addRule(for event: ActivityEvent, allow: Bool) {
        if let domain = event.domain, !domain.isEmpty {
            addRule(
                type: allow ? .domainAllowlist : .domainBlacklist,
                pattern: domain,
                category: allow ? .work : event.category,
                autoClose: false
            )
        } else {
            addRule(
                type: allow ? .applicationAllowlist : .applicationBlacklist,
                pattern: event.appBundleID,
                category: allow ? .work : event.category,
                autoClose: false
            )
        }
    }

    func deleteRule(_ rule: Rule) {
        do { try store?.deleteRule(id: rule.id); refreshProductData() }
        catch { productError = "Could not delete rule: \(error)" }
    }

    func deleteAllLocalData() {
        do {
            try store?.deleteAllUserData()
            activeEpisode = nil
            returnVerificationStartedAt = nil
            returnVerificationInterventionID = nil
            returnObservations = []
            postReturnTrackingEpisodeID = nil
            postReturnFocusStartedAt = nil
            currentGoal = nil
            rules = []
            schedule = Schedule(windows: [])
            chatSession = nil
            chatMessages = []
            pendingProposal = nil
            monitoringPaused = false
            manualMonitoringEnabled = false
            coachingPrompt = "Be direct, calm, specific, and help me choose the smallest useful next action."
            coachingExamples = "This is avoidance. Close it before five minutes becomes two hours.\nYou do not need to feel ready. Do the smallest next step."
            dismissInterventions()
            refreshProductData()
        } catch {
            productError = "Could not delete local data: \(error)"
        }
    }

    func addScheduleWindow(weekdays: Set<Weekday>, start: Date, end: Date) {
        guard !weekdays.isEmpty else { productError = "Choose at least one weekday."; return }
        let startComponents = Calendar.current.dateComponents([.hour, .minute], from: start)
        let endComponents = Calendar.current.dateComponents([.hour, .minute], from: end)
        schedule.windows.append(WorkWindow(
            weekdays: weekdays,
            start: TimeOfDay(hour: startComponents.hour ?? 9, minute: startComponents.minute ?? 0),
            end: TimeOfDay(hour: endComponents.hour ?? 17, minute: endComponents.minute ?? 0)
        ))
        do { try store?.save(schedule: schedule); refreshProductData() }
        catch { productError = "Could not save schedule: \(error)" }
    }

    func removeScheduleWindow(at index: Int) {
        guard schedule.windows.indices.contains(index) else { return }
        schedule.windows.remove(at: index)
        do { try store?.save(schedule: schedule); refreshProductData() }
        catch { productError = "Could not save schedule: \(error)" }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLoginEnabled = SMAppService.mainApp.status == .enabled
            productError = "Launch at login could not be changed. This requires running the signed .app bundle: \(error.localizedDescription)"
        }
    }

    func saveCoachingPrompt() {
        do {
            try store?.saveSetting(key: "coaching_prompt", value: coachingPrompt)
            try store?.saveSetting(key: "coaching_examples", value: coachingExamples)
        }
        catch { productError = "Could not save coaching prompt: \(error)" }
    }

    func saveGoalPromptInterval() {
        do { try store?.saveSetting(key: "goal_prompt_repeat_minutes", value: goalPromptRepeatMinutes) }
        catch { productError = "Could not save goal prompt interval: \(error)" }
    }

    func saveModelSettings() {
        guard let endpoint = URL(string: inferenceHTTPBaseURL), LocalEndpointPolicy.allows(endpoint) else {
            productError = "The model endpoint must be localhost, 127.0.0.1, or ::1."
            return
        }
        do {
            try store?.saveSetting(key: "inference_http_base_url", value: inferenceHTTPBaseURL)
            try store?.saveSetting(key: "inference_model", value: inferenceModel)
        } catch {
            productError = "Could not save model settings: \(error)"
        }
    }

    func saveDeveloperSettings() {
        do {
            try store?.saveSetting(key: "idle_threshold_seconds", value: idleThresholdSeconds)
            try store?.saveSetting(key: "montage_maximum_side", value: montageMaximumSide)
            try store?.saveSetting(key: "episode_timeout_seconds", value: episodeTimeoutSeconds)
        } catch {
            productError = "Could not save developer settings: \(error)"
        }
    }

    func generateDailySummary() {
        guard let metrics = todayMetrics, !summaryGenerationInFlight else { return }
        summaryGenerationInFlight = true
        let localDate = localDateString(Date())
        Task {
            var adjustment = 0.0
            var reason = "No model adjustment was applied."
            var summary = deterministicDailySummary(metrics)
            var modelID = "deterministic-local-fallback"
            do {
                let aggregate = String(decoding: try StructuredExporter.json(metrics), as: UTF8.self)
                let prompt = """
                Use only this precomputed local aggregate. Return JSON with keys summary (string), adjustment (number -5...5), and reason (string). Describe observations and patterns with uncertainty-aware language. Do not diagnose or make causal claims. Aggregate: \(aggregate)
                """
                let output = try await sendOpenAIChat(messages: [["role": "user", "content": prompt]], maxTokens: 420)
                if let value = summaryJSONObject(output) {
                    summary = value["summary"] as? String ?? summary
                    adjustment = min(max(value["adjustment"] as? Double ?? 0, -5), 5)
                    reason = value["reason"] as? String ?? reason
                    modelID = inferenceModel
                }
            } catch {
                // Reporting remains available when the local model service is offline.
            }
            let score = ProductivityScorer.score(
                onTaskMinutes: metrics.onTaskMinutes,
                productiveOffTaskMinutes: metrics.productiveOffTaskMinutes,
                distractedMinutes: metrics.distractedMinutes,
                goalCompletionPercentage: currentGoal?.completionPercentage ?? 0,
                requestedAdjustment: adjustment,
                reason: reason
            )
            let stored = DailySummary(
                localDate: localDate,
                baseScore: score.baseScore,
                scoreAdjustment: score.adjustment,
                finalScore: score.finalScore,
                adjustmentReason: reason,
                modelIdentifier: modelID,
                summary: String(summary.prefix(1200))
            )
            do { try store?.save(dailySummary: stored) }
            catch { productError = "Could not save daily summary: \(error)" }
            summaryGenerationInFlight = false
            refreshProductData()
        }
    }

    func generateWeeklySummary() {
        guard let week = weekMetrics, !summaryGenerationInFlight else { return }
        summaryGenerationInFlight = true
        Task {
            var summary = deterministicWeeklySummary(week)
            var modelID = "deterministic-local-fallback"
            do {
                let aggregate = String(decoding: try StructuredExporter.json(week), as: UTF8.self)
                let prompt = """
                Use only this precomputed local weekly aggregate. Write a concise reflection with observations and possible patterns, explicitly avoiding diagnoses and causal claims. Return plain text only. Aggregate: \(aggregate)
                """
                summary = try await sendOpenAIChat(messages: [["role": "user", "content": prompt]], maxTokens: 500)
                modelID = inferenceModel
            } catch {
                // Deterministic structured fallback is intentionally usable offline.
            }
            do {
                try store?.save(weeklySummary: WeeklySummary(
                    weekStartDate: week.weekStartDate,
                    summary: String(summary.prefix(1600)),
                    modelIdentifier: modelID
                ))
            } catch { productError = "Could not save weekly summary: \(error)" }
            summaryGenerationInFlight = false
            refreshProductData()
        }
    }

    func sendChat(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let store else { return }
        do {
            let session = try ensureChatSession()
            let user = ChatMessage(
                sessionID: session.id,
                role: .user,
                text: text,
                relatedEpisodeID: chatContextEpisodeID,
                relatedGoalID: currentGoal?.id
            )
            try store.save(chatMessage: user)
            let response = groundedChatResponse(to: text)
            chatMessages.append(user)
            Task {
                let proposedWrite = response.tool?.hasPrefix("propose_") == true
                let generated = proposedWrite ? nil : await localGroundedChatResponse(
                    userText: text,
                    toolName: response.tool,
                    toolResult: response.result,
                    deterministicEvidence: response.text
                )
                let assistant = ChatMessage(
                    sessionID: session.id,
                    role: .assistant,
                    text: generated?.text ?? response.text,
                    relatedEpisodeID: chatContextEpisodeID,
                    relatedGoalID: currentGoal?.id,
                    toolCallsJSON: response.tool,
                    toolResultsJSON: response.result,
                    modelIdentifier: generated?.modelID ?? "bodydouble-grounded-local-v1"
                )
                do {
                    try store.save(chatMessage: assistant)
                    chatMessages.append(assistant)
                } catch {
                    productError = "Chat could not save its local response: \(error)"
                }
            }
        } catch { productError = "Chat could not save its local history: \(error)" }
    }

    private func localGroundedChatResponse(
        userText: String,
        toolName: String?,
        toolResult: String?,
        deterministicEvidence: String
    ) async -> (text: String, modelID: String)? {
        let context = [
            "tool": toolName ?? "none",
            "tool_result": toolResult ?? "No additional structured result.",
            "grounded_evidence": deterministicEvidence
        ]
        let messages = [
            ["role": "system", "content": "Answer using only the supplied local structured evidence. Separate observations from hypotheses, do not diagnose, and do not claim unsupported causes. Never claim that you changed settings or data."],
            ["role": "user", "content": userText]
        ]

        refreshInferenceSocketExists()
        if inferenceSocketExists, let inferenceClient {
            do {
                let socketURL = inferenceClient.socketURL
                let output = try await Task.detached {
                    try InferenceSidecarClient(socketURL: socketURL, timeoutMilliseconds: 15_000)
                        .chat(messages: messages, groundedContext: context)
                }.value
                if !output.hasPrefix("Local mock chat") {
                    return (String(output.prefix(2_000)), inferenceModel)
                }
            } catch {
                appendLog("Local sidecar chat was unavailable; trying the configured loopback model.")
            }
        }

        let prompt = """
        Answer the user's request using only the grounded evidence below. Distinguish observed patterns from hypotheses. Do not diagnose, make unsupported causal claims, or claim that any setting or data was changed. Keep the answer concise.
        User request: \(userText)
        Grounded context JSON: \(jsonString(context))
        """
        do {
            let output = try await sendOpenAIChat(
                messages: [["role": "user", "content": prompt]],
                maxTokens: 500,
                timeout: 15
            )
            let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : (String(trimmed.prefix(2_000)), inferenceModel)
        } catch {
            return nil
        }
    }

    func confirmProposal() {
        guard let pendingProposal else { return }
        do {
            let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
            guard let data = pendingProposal.payloadJSON.data(using: .utf8) else { return }
            switch pendingProposal.kind {
            case .goalUpdate: try store?.save(goal: decoder.decode(GoalContext.self, from: data))
            case .ruleChange: try store?.save(rule: decoder.decode(Rule.self, from: data))
            case .scheduleChange: try store?.save(schedule: decoder.decode(Schedule.self, from: data))
            case .coachingSettingsChange:
                coachingPrompt = try decoder.decode(String.self, from: data)
                try store?.saveSetting(key: "coaching_prompt", value: coachingPrompt)
            case .dataDeletion:
                throw NSError(domain: "BodyDouble", code: 1, userInfo: [NSLocalizedDescriptionKey: "Data deletion must be performed from Privacy and Data settings."])
            }
            self.pendingProposal = nil
            refreshProductData()
        } catch { productError = "Could not apply confirmed proposal: \(error)" }
    }

    func cancelProposal() { pendingProposal = nil }

    func exportSnapshot(asCSV: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = asCSV ? "bodydouble-activity.csv" : "bodydouble-export.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = asCSV ? Data(StructuredExporter.csv(events: snapshot.activityEvents).utf8) : try StructuredExporter.json(snapshot)
            try data.write(to: url, options: .atomic)
        } catch { productError = "Export failed: \(error)" }
    }

    func handleIntervention(_ result: MonitoringEngineResult) {
        guard let intervention = result.intervention, let action = result.action else { return }
        if returnVerificationInterventionID != intervention.id {
            returnVerificationInterventionID = intervention.id
            returnVerificationStartedAt = intervention.createdAt
            returnObservations = []
        }
        if action.surface == .appTermination || action.surface == .tabClosure {
            presentIntervention(intervention, action: action, event: result.event)
            return
        }
        let fallback = InterventionMessage(
            title: intervention.title,
            message: intervention.message,
            suggestedNextAction: intervention.suggestedNextAction
        )
        presentIntervention(intervention, action: action, event: result.event)
        Task {
            guard let message = await personalizedInterventionMessage(for: result), message != fallback else { return }
            guard activeEpisode?.id == intervention.episodeID else { return }
            var updated = intervention
            updated.title = message.title
            updated.message = message.message
            updated.suggestedNextAction = message.suggestedNextAction
            updated.modelID = inferenceModel
            try? store?.save(intervention: updated)
            if action.surface == .overlay || action.surface == .modal {
                presentIntervention(updated, action: action, event: result.event)
            }
            refreshProductData()
        }
    }

    private func presentIntervention(_ intervention: StoredIntervention, action: InterventionAction, event: ActivityEvent) {
        switch action.surface {
        case .notification, .persistentNotification, .gentleNotification:
            Task {
                do {
                    try await notifications?.deliver(intervention: intervention)
                    recordInterventionResult(id: intervention.id, success: true, action: "notification_delivered")
                } catch {
                    recordInterventionResult(id: intervention.id, success: false, action: "notification_failed")
                }
            }
            if action.surface == .persistentNotification { NSApp.requestUserAttention(.criticalRequest) }
        case .overlay:
            showOverlays(intervention)
        case .modal:
            showInterventionModal(intervention)
        case .appTermination:
            attemptAppTermination(event: event, interventionID: intervention.id)
        case .tabClosure:
            attemptTabClosure(event: event, interventionID: intervention.id)
        case .blockCard, .blockerCard:
            break // Feed cards are presented by the reminder card controller, never by the ladder.
        }
    }

    private func personalizedInterventionMessage(for result: MonitoringEngineResult) async -> InterventionMessage? {
        guard let intervention = result.intervention else { return nil }
        let recentActivity = snapshot.activityEvents.suffix(5).map {
            "\($0.appName): \($0.state.rawValue) / \($0.category.rawValue)"
        }
        let recentMessages = snapshot.interventions.suffix(5).map(\.message)
        let context: [String: String] = [
            "primary_goal": currentGoal?.primaryGoal ?? "today's goal",
            "secondary_goals_json": jsonString(currentGoal?.secondaryGoals ?? []),
            "detected_activity": result.event.domain ?? result.event.appName,
            "category": result.event.category.rawValue,
            "episode_duration_seconds": String(Int(activeEpisode.map { Date().timeIntervalSince($0.confirmedAt) } ?? 0)),
            "intervention_stage": String(intervention.stage),
            "recent_activity_json": jsonString(recentActivity),
            "coaching_prompt": coachingPrompt,
            "example_messages_json": jsonString(nonemptyLines(coachingExamples)),
            "recent_interventions_to_avoid_repeating_json": jsonString(recentMessages)
        ]

        refreshInferenceSocketExists()
        if inferenceSocketExists, let inferenceClient {
            do {
                let socketURL = inferenceClient.socketURL
                let generated = try await Task.detached {
                    try InferenceSidecarClient(socketURL: socketURL, timeoutMilliseconds: 5_000)
                        .generateIntervention(context: context)
                }.value
                guard !generated.title.isEmpty,
                      !generated.message.isEmpty,
                      !containsDisallowedInterventionText(
                        [generated.title, generated.message, generated.suggestedNextAction ?? ""].joined(separator: " ")
                      ) else {
                    appendLog("Rejected an invalid local sidecar intervention response; using deterministic fallback.")
                    return nil
                }
                return generated
            } catch {
                appendLog("Local text sidecar missed the 5-second intervention budget; using fallback or loopback model.")
            }
        }

        let schema = [
            "title": "string <= 60 chars",
            "message": "string <= 300 chars",
            "suggested_next_action": "string <= 160 chars or null"
        ]
        let prompt = [
            "Generate a concise intervention for a user who is currently distracted during a declared work period.",
            "Follow the coaching prompt and examples. Be supportive but firm. Give one concrete small next action.",
            "Do not fabricate facts, diagnose, provide URLs or markdown, or issue software commands.",
            "Return only one JSON object matching the supplied schema.",
            "Context JSON: \(jsonString(context))",
            "Schema JSON: \(jsonString(schema))"
        ].joined(separator: "\n")
        do {
            let content = try await sendOpenAIChat(
                messages: [["role": "user", "content": prompt]],
                maxTokens: 220,
                timeout: 5
            )
            let objectText = try extractJSONObjectText(from: content)
            guard let data = objectText.data(using: .utf8),
                  let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let title = value["title"] as? String,
                  let body = value["message"] as? String,
                  !title.isEmpty, title.count <= 60,
                  !body.isEmpty, body.count <= 300 else { return nil }
            let nextAction = value["suggested_next_action"] as? String
            guard nextAction == nil || nextAction!.count <= 160,
                  !containsDisallowedInterventionText([title, body, nextAction ?? ""].joined(separator: " ")) else { return nil }
            return InterventionMessage(
                title: title,
                message: body,
                suggestedNextAction: nextAction
            )
        } catch {
            return nil
        }
    }

    private func containsDisallowedInterventionText(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("http://") || lower.contains("https://") || lower.contains("```")
    }

    func handleProductiveOffTask(event: ActivityEvent) {
        guard event.state == .productiveOffTask else {
            productiveOffTaskBeganAt = nil
            productiveOffTaskPromptedForCurrentRun = false
            return
        }
        if productiveOffTaskBeganAt == nil {
            productiveOffTaskBeganAt = event.observedAt
        }
        guard let beganAt = productiveOffTaskBeganAt,
              !productiveOffTaskPromptedForCurrentRun,
              let action = InterventionPolicy().productiveOffTaskAction(
                sustainedDuration: event.observedAt.timeIntervalSince(beganAt)
              ) else { return }

        productiveOffTaskPromptedForCurrentRun = true
        let message = InterventionMessage(
            title: "Still the right goal?",
            message: "This looks productive, but it is outside your current goal. Is “\(currentGoal?.primaryGoal ?? "today’s goal")” still the priority?",
            suggestedNextAction: "Return to it, or update your goal if the priority changed."
        )
        let notification = StoredIntervention(
            episodeID: event.episodeID ?? UUID(),
            createdAt: event.observedAt,
            action: action,
            message: message
        )
        Task { try? await notifications?.deliver(intervention: notification) }
        appendLog("Delivered the five-minute productive-off-task goal check.")
    }

    func showOverlays(_ intervention: StoredIntervention) {
        dismissOverlays()
        overlayWindows = NSScreen.screens.map { screen in
            let hosting = NSHostingController(rootView: InterventionOverlayView(message: intervention))
            let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentViewController = hosting
            window.level = .floating
            window.backgroundColor = .clear
            window.isOpaque = false
            window.ignoresMouseEvents = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.orderFrontRegardless()
            return window
        }
    }

    func showInterventionModal(_ intervention: StoredIntervention) {
        if let interventionWindow { interventionWindow.close() }
        interventionWindow = makeWindow(title: "BodyDouble intervention", size: NSSize(width: 720, height: 350), root: InterventionModalView(state: self, intervention: intervention))
        NSApp.requestUserAttention(.criticalRequest)
    }

    func beginReturnVerification() {
        dismissInterventions()
    }

    func observeReturn(event: ActivityEvent) {
        updatePostReturnFocus(event: event)
        guard let started = returnVerificationStartedAt else { return }
        let observation = ReturnObservation(observedAt: event.observedAt, state: event.state, category: event.category)
        returnObservations.append(observation)
        if let episodeID = activeEpisode?.id {
            try? store?.save(returnObservation: observation, episodeID: episodeID, id: event.id)
        }
        let initialReturn = returnObservations
            .filter { $0.observedAt >= started && $0.observedAt <= started.addingTimeInterval(5 * 60) && $0.state == .onTask }
            .map(\.observedAt)
            .min()
        if initialReturn == nil, event.observedAt >= started.addingTimeInterval(5 * 60) {
            returnVerificationStartedAt = nil
            returnVerificationInterventionID = nil
            returnObservations = []
            return
        }
        guard let initialReturn, event.observedAt >= initialReturn.addingTimeInterval(14 * 60) else { return }
        let result = ReturnVerifier.verify(observations: returnObservations, interventionAt: started)
        if result.successful {
            if var episode = activeEpisode {
                episode.timeToReturnSeconds = result.timeToInitialReturnSeconds
                episode.verifiedReturnAt = result.verifiedReturnAt
                episode.subsequentFocusDurationSeconds = result.verifiedReturnAt?.timeIntervalSince(initialReturn)
                episode.returnConfidence = result.returnConfidence
                activeEpisode = episode
                postReturnTrackingEpisodeID = episode.id
                postReturnFocusStartedAt = initialReturn
            }
            finishEpisode(outcome: .returnedToTask)
        } else {
            returnVerificationStartedAt = nil
            returnVerificationInterventionID = nil
            returnObservations = []
        }
    }

    private func updatePostReturnFocus(event: ActivityEvent) {
        guard let episodeID = postReturnTrackingEpisodeID,
              let focusStartedAt = postReturnFocusStartedAt else { return }
        if event.state == .onTask {
            guard var episode = snapshot.episodes.first(where: { $0.id == episodeID }) else { return }
            episode.subsequentFocusDurationSeconds = max(
                episode.subsequentFocusDurationSeconds ?? 0,
                event.observedAt.timeIntervalSince(focusStartedAt)
            )
            try? store?.save(episode: episode)
        } else if event.state != .uncertain && event.category != .system {
            postReturnTrackingEpisodeID = nil
            postReturnFocusStartedAt = nil
        }
    }

    func takeTrackedBreak() { monitoringPaused = true; try? store?.saveSetting(key: "monitoring_paused", value: true); finishEpisode(outcome: .tookBreak) }

    func correctCurrentEpisode() {
        if let event = snapshot.activityEvents.last(where: { $0.episodeID == activeEpisode?.id }) {
            correct(event: event, state: .onTask, category: .work, note: "Corrected from intervention modal")
        }
        finishEpisode(outcome: .classificationCorrected)
    }

    func finishEpisode(outcome: EpisodeOutcome) {
        if var episode = activeEpisode {
            episode.endedAt = Date(); episode.outcome = outcome
            try? store?.save(episode: episode)
        }
        activeEpisode = nil
        returnVerificationStartedAt = nil
        returnVerificationInterventionID = nil
        returnObservations = []
        dismissInterventions()
        refreshProductData()
    }

    func dismissInterventions() {
        dismissOverlays()
        interventionWindow?.close(); interventionWindow = nil
    }

    private func dismissOverlays() { overlayWindows.forEach { $0.close() }; overlayWindows = [] }

    private func attemptAppTermination(event: ActivityEvent, interventionID: UUID) {
        let observation = ObservationMetadata(appName: event.appName, appBundleID: event.appBundleID, processID: event.processID)
        let rule = rules.first { $0.type == .applicationBlacklist && $0.matches(observation) }
        let decision = AppTerminationPolicy.decision(observation: observation, matchedRule: rule)
        guard decision.allowed, let app = NSRunningApplication(processIdentifier: event.processID), app.bundleIdentifier == event.appBundleID else {
            productError = "Automatic termination was refused: \(decision.reason)"
            recordInterventionResult(id: interventionID, success: false, action: "termination_refused")
            return
        }
        let normalRequested = app.terminate()
        guard normalRequested else {
            productError = "macOS refused the normal termination request."
            recordInterventionResult(id: interventionID, success: false, action: "normal_termination_refused")
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            if app.isTerminated {
                self.recordInterventionResult(id: interventionID, success: true, action: "normal_termination_succeeded")
                self.markActiveEpisodeClosureObserved()
            } else if decision.forceAllowed {
                app.forceTerminate()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    if app.isTerminated {
                        self.recordInterventionResult(id: interventionID, success: true, action: "forced_termination_succeeded")
                        self.markActiveEpisodeClosureObserved()
                    } else {
                        self.productError = "The explicitly blacklisted app did not terminate."
                        self.recordInterventionResult(id: interventionID, success: false, action: "forced_termination_failed")
                    }
                }
            } else {
                self.productError = "The app did not quit normally; forced termination is disabled for this rule."
                self.recordInterventionResult(id: interventionID, success: false, action: "normal_termination_timed_out")
            }
        }
    }

    private func attemptTabClosure(event: ActivityEvent, interventionID: UUID) {
        guard let episode = activeEpisode,
              let tab = bridgeService.latestActiveTab,
              let rule = rules.first(where: { $0.autoClose && $0.matches(ObservationMetadata(appName: "Vivaldi", appBundleID: event.appBundleID, browserTabID: tab.tabID, url: tab.url, domain: tab.domain, pageTitle: tab.title)) }) else {
            recordInterventionResult(id: interventionID, success: false, action: "tab_close_context_missing")
            return
        }
        let decision = BrowserTabClosurePolicy.decision(episode: episode, currentTabID: tab.tabID, currentDomain: tab.domain, matchedRule: rule)
        guard decision.allowed, let domain = tab.domain else {
            productError = "Tab closure was refused: \(decision.reason)"
            recordInterventionResult(id: interventionID, success: false, action: "tab_close_refused")
            return
        }
        let command = bridgeService.queueCloseTab(tabID: tab.tabID, expectedDomain: domain)
        pendingClosureCommandID = command.commandID
        pendingClosureInterventionID = interventionID
    }

    func recordInterventionResult(id: UUID, success: Bool, action: String) {
        guard var intervention = try? store?.fetchInterventions().first(where: { $0.id == id }) else { return }
        intervention.deliverySuccess = success
        intervention.userAction = action
        try? store?.save(intervention: intervention)
    }

    func markActiveEpisodeClosureObserved() {
        if var episode = activeEpisode {
            episode.outcome = .appOrTabClosed
            activeEpisode = episode
            try? store?.save(episode: episode)
        }
        dismissInterventions()
        refreshProductData()
    }

    private func loadChat() {
        guard let store else { return }
        do {
            if chatSession == nil { chatSession = try store.fetchChatSessions().first }
            if let session = chatSession { chatMessages = try store.fetchChatMessages(sessionID: session.id) }
        } catch { productError = "Could not load chat history: \(error)" }
    }

    private func ensureChatSession() throws -> ChatSession {
        if let chatSession { return chatSession }
        let session = ChatSession(title: "BodyDouble chat")
        try store?.save(chatSession: session)
        chatSession = session
        return session
    }

    private func groundedChatResponse(to text: String) -> (text: String, tool: String?, result: String?) {
        let lower = text.lowercased()
        let tools = LocalChatTools(snapshot: snapshot)
        if lower.hasPrefix("change my goal to ") || lower.hasPrefix("set my goal to ") {
            let prefix = lower.hasPrefix("change my goal to ") ? "change my goal to " : "set my goal to "
            let value = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if let goal = try? GoalContext(localDate: localDateString(Date()), primaryGoal: value),
               let proposal = try? tools.proposeGoalUpdate(goal) {
                pendingProposal = proposal
                return ("I prepared that goal change. Review and confirm it below before anything persistent is changed.", "propose_goal_update", proposal.payloadJSON)
            }
        }
        if lower.hasPrefix("change coaching prompt to ") {
            let value = String(text.dropFirst("change coaching prompt to ".count)).trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty, let proposal = try? tools.proposeCoachingSettings(prompt: value) {
                pendingProposal = proposal
                return ("I prepared that coaching-prompt change. Confirm it below before it is saved.", "propose_coaching_settings", proposal.payloadJSON)
            }
        }
        for command in [("blacklist domain ", false), ("allow domain ", true)] where lower.hasPrefix(command.0) {
            let domain = String(text.dropFirst(command.0.count)).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !domain.isEmpty,
               let rule = try? Rule(
                type: command.1 ? .domainAllowlist : .domainBlacklist,
                pattern: domain,
                matchMode: .exactOrSubdomain,
                category: command.1 ? .work : .generalBrowsing
               ),
               let proposal = try? tools.proposeRule(rule) {
                pendingProposal = proposal
                return ("I prepared that domain-rule change. Confirm it below before it is saved.", "propose_rule", proposal.payloadJSON)
            }
        }
        if lower.contains("goal") {
            let goals = tools.getCurrentGoals(localDate: localDateString(Date()))
            let answer = goals.first.map { "Today’s primary goal is “\($0.primaryGoal)”. It is recorded as \(Int($0.completionPercentage))% complete." }
                ?? "There is no primary goal saved for today yet. Open the Goals tab to set one."
            return (answer, "get_current_goals", "\(goals.count) goal(s)")
        }
        if lower.contains("rule") || lower.contains("blacklist") {
            let storedRules = tools.getRules()
            let list = storedRules.prefix(8).map { "• \($0.type.displayName): \($0.pattern)" }.joined(separator: "\n")
            return (storedRules.isEmpty ? "No rules are configured yet." : "Your local rules are:\n\(list)", "get_rules", "\(storedRules.count) rule(s)")
        }
        if lower.contains("why") || lower.contains("distract") || lower.contains("episode") {
            let episodes = tools.getRecentDistractionEpisodes(limit: 5)
            guard !episodes.isEmpty else { return ("I don’t see a recorded distraction episode yet.", "get_recent_distraction_episodes", "0 episodes") }
            let list = episodes.map { episode in
                let context = episode.domain ?? episode.appBundleID ?? episode.category.displayName
                return "• \(episode.startedAt.formatted(date: .abbreviated, time: .shortened)): \(context), stage \(episode.highestInterventionStage), outcome \(episode.outcome?.rawValue ?? "unknown")"
            }.joined(separator: "\n")
            return ("Here are the most recent recorded episodes:\n\(list)\nThese are observations, not evidence of what caused the behavior.", "get_recent_distraction_episodes", "\(episodes.count) episodes")
        }
        let summary = tools.getTodaySummary(localDate: localDateString(Date()))
        let response = "Today I can account for \(Int(summary.onTaskMinutes)) focused minutes and \(Int(summary.distractedMinutes)) distracted minutes across \(summary.episodeCount) distraction episode(s). What feels like the smallest useful next action toward “\(currentGoal?.primaryGoal ?? "today’s goal")”?"
        return (response, "get_today_summary", "focused=\(summary.onTaskMinutes), distracted=\(summary.distractedMinutes)")
    }

    private func deterministicDailySummary(_ metrics: DailyDashboardMetrics) -> String {
        "Recorded activity includes \(Int(metrics.onTaskMinutes)) focused minutes, \(Int(metrics.productiveOffTaskMinutes)) productive off-task minutes, and \(Int(metrics.distractedMinutes)) distracted minutes. There were \(metrics.episodeCount) distraction episode(s) and \(metrics.successfulReturns) verified return(s). This describes the recorded intervals and does not establish what caused them."
    }

    private func deterministicWeeklySummary(_ week: WeeklyDashboardMetrics) -> String {
        let focus = week.days.reduce(0) { $0 + $1.metrics.onTaskMinutes }
        let distraction = week.days.reduce(0) { $0 + $1.metrics.distractedMinutes }
        let completed = week.days.filter(\.goalCompleted).count
        return "Across the recorded week, BodyDouble observed \(Int(focus)) focused minutes and \(Int(distraction)) distracted minutes; goals were marked complete on \(completed) day(s). \(week.totalEpisodeCount) distraction episode(s) were recorded. These patterns may be useful to review, but the data does not show what caused them."
    }

    private func summaryJSONObject(_ output: String) -> [String: Any]? {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let start = trimmed.firstIndex(of: "{"), let end = trimmed.lastIndex(of: "}"), start <= end,
              let data = String(trimmed[start...end]).data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private func makeWindow<Content: View>(title: String, size: NSSize, root: Content) -> NSWindow {
        let hosting = NSHostingController(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        return window
    }

    private func localDateString(_ date: Date) -> String {
        let components = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
    }

    private func jsonString<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(value) else { return "null" }
        return String(data: data, encoding: .utf8) ?? "null"
    }

    private func nonemptyLines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
}

extension ActivityState {
    var displayName: String { rawValue.replacingOccurrences(of: "_", with: " ").capitalized }
    var symbolName: String {
        switch self { case .onTask: "checkmark.circle.fill"; case .productiveOffTask: "arrow.triangle.branch"; case .distracted: "exclamationmark.triangle.fill"; case .breakTime: "cup.and.saucer.fill"; case .idle: "moon.zzz"; case .uncertain: "questionmark.circle"; case .protected: "lock.shield" }
    }
    var tint: Color {
        switch self { case .onTask: .green; case .productiveOffTask: .blue; case .distracted: .orange; case .breakTime: .purple; case .idle: .gray; case .uncertain: .secondary; case .protected: .indigo }
    }
}

extension ActivityCategory { var displayName: String { rawValue.replacingOccurrences(of: "_", with: " ").capitalized } }
extension RuleType { var displayName: String { rawValue.replacingOccurrences(of: "_", with: " ").capitalized } }
extension Weekday {
    var shortName: String { switch self { case .sunday: "Sun"; case .monday: "Mon"; case .tuesday: "Tue"; case .wednesday: "Wed"; case .thursday: "Thu"; case .friday: "Fri"; case .saturday: "Sat" } }
}

extension ActivityEvent: Identifiable {}
