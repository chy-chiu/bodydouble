import AppKit
import BodyDoubleCore
import SwiftUI

// MARK: - Planning session (spec §6.2–6.5)

@MainActor
final class PlanningSession: ObservableObject {
    unowned let day: DayController

    /// Not @Published: the editor keeps its own state so typing doesn't re-render the whole window.
    var brainDump = ""
    @Published var drafts: [DraftUnit] = []
    @Published var questions: [String] = []
    @Published var inFlight = false
    @Published var status: String?
    @Published var startedAt = Date()
    @Published var replan = false
    @Published var padEstimates = false
    @Published var events: [BusyInterval] = []
    @Published var model = ClaudeClient.defaultModel

    private var claude: ClaudeClient { day.app.textClient }

    init(day: DayController) {
        self.day = day
    }

    func begin(replan: Bool) {
        self.replan = replan
        startedAt = Date()
        questions = []
        status = nil
        inFlight = false
        if let saved = try? day.app.store?.fetchSetting(key: "model_planning", as: String.self) { model = saved }
        let now = Date()
        events = day.busyIntervals(now: now, refresh: true).filter { $0.end > now }
        if replan {
            brainDump = day.plan?.brainDump ?? ""
            drafts = day.units.filter { $0.status == .planned }.map(DraftUnit.init)
        } else if drafts.isEmpty {
            brainDump = ""
        }
    }

    func end() {
        inFlight = false
    }

    var keptCount: Int { day.units.filter { $0.status != .planned }.count }
    var cap: Int { max(day.settings.maxUnitsPerDay - (replan ? keptCount : 0), 0) }
    var atCap: Bool { drafts.count >= cap }

    var multiplierHint: String? {
        let ready = day.estimateMultipliers.values.filter(\.isReady).sorted { $0.kind.rawValue < $1.kind.rawValue }
        guard !ready.isEmpty else { return nil }
        return ready.map { String(format: "You usually need %.1f× what you plan for %@ work.", $0.multiplier, $0.kind.rawValue) }.joined(separator: " ")
    }

    func propose() {
        guard !inFlight else { return }
        let text = brainDump.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || replan else {
            status = "Write what needs to happen today first."
            return
        }
        let settings = day.settings
        guard claude.hasAPIKey else {
            drafts = PlanningValidator.fallbackDrafts(brainDump: text, settings: settings)
            status = "No API key: one unit per line, as written. Make each goal concrete before committing."
            return
        }
        inFlight = true
        status = "Claude is planning…"
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        let now = Date()
        let calendarEvents = events.map { PlanningCalendarEvent(title: $0.title, start: iso.string(from: $0.start), end: iso.string(from: $0.end)) }
        var multipliers: [String: Double] = [:]
        for (kind, value) in day.estimateMultipliers where value.isReady { multipliers[kind.rawValue] = value.multiplier }
        let request = PlanningRequest(
            brainDump: text,
            calendarEvents: calendarEvents,
            currentTime: iso.string(from: now),
            dayStart: String(format: "%02d:%02d", settings.dayStart.hour, settings.dayStart.minute),
            dayEnd: String(format: "%02d:%02d", settings.dayEnd.hour, settings.dayEnd.minute),
            maxUnits: cap,
            deepMinutes: settings.minutes(for: .deep),
            shallowMinutes: settings.minutes(for: .shallow),
            estimateMultipliers: multipliers,
            existingUnits: replan ? day.units.map(PlanningRemainingUnit.init) : nil
        )
        let client = claude
        let model = model
        Task {
            defer { inFlight = false }
            do {
                let proposal = try await client.structured(
                    PlanningProposal.self,
                    model: model,
                    system: PlanningPrompts.system,
                    user: PlanningPrompts.userMessage(request),
                    effort: ClaudeFeature.planning.defaultEffort,
                    schemaJSON: PlanningPrompts.schema,
                    maxTokens: 16000,
                    timeout: 180
                )
                var settingsForCap = settings
                settingsForCap.maxUnitsPerDay = cap
                let cleaned = PlanningValidator.drafts(from: proposal, settings: settingsForCap)
                drafts = cleaned.units
                questions = cleaned.questions
                status = cleaned.units.isEmpty ? "Claude returned no sessions. Add them by hand." : "Edit anything, then commit."
            } catch {
                day.app.appendLog("Planning request failed: \(error)")
                if drafts.isEmpty { drafts = PlanningValidator.fallbackDrafts(brainDump: text, settings: settings) }
                status = "Claude planning failed (\(String(describing: error).prefix(120))). Edit the sessions by hand."
            }
        }
    }

    func addUnit() {
        guard !atCap else { return }
        drafts.append(DraftUnit(title: "", goal: "", minutes: day.settings.minutes(for: .deep)))
    }

    func delete(_ id: UUID) { drafts.removeAll { $0.id == id } }

    func move(_ id: UUID, by offset: Int) {
        guard let index = drafts.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard drafts.indices.contains(target) else { return }
        drafts.swapAt(index, target)
    }

    var commitDrafts: [DraftUnit] {
        let multipliers = day.estimateMultipliers
        return drafts.filter { !$0.goal.trimmingCharacters(in: .whitespaces).isEmpty || !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
            .map { draft in
                var copy = draft
                if copy.title.trimmingCharacters(in: .whitespaces).isEmpty { copy.title = String(copy.goal.prefix(60)) }
                if copy.goal.trimmingCharacters(in: .whitespaces).isEmpty { copy.goal = copy.title }
                if padEstimates, let m = multipliers[copy.kind], m.isReady, m.multiplier > 1 {
                    copy.minutes = min(Int((Double(copy.minutes) * m.multiplier).rounded()), 90)
                }
                return copy
            }
    }

    func commit() {
        try? day.app.store?.saveSetting(key: "model_planning", value: model)
        day.commit(drafts: commitDrafts, brainDump: brainDump)
        drafts = []
        brainDump = ""
    }
}

// MARK: - Planning window

struct PlanningWindowView: View {
    /// Not observed: DayController publishes `now` every second, which would rebuild this window.
    let day: DayController
    @ObservedObject var session: PlanningSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if !session.events.isEmpty { calendarStrip }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(session.replan ? "What changed? (optional)" : "What needs to happen today?").font(.headline)
                    BrainDumpEditor(session: session)
                    HStack {
                        Button(session.replan ? "Ask Claude to re-plan" : "Propose plan") { session.propose() }
                            .keyboardShortcut(.return, modifiers: .command)
                            .disabled(session.inFlight)
                        if session.inFlight { ProgressView().controlSize(.small) }
                    }
                    if let status = session.status { Text(status).font(.caption).foregroundStyle(.secondary) }
                    ForEach(session.questions, id: \.self) { question in
                        Label(question, systemImage: "questionmark.bubble").font(.callout)
                    }
                    if let hint = session.multiplierHint {
                        Text(hint).font(.callout)
                        Toggle("Pad session lengths automatically", isOn: $session.padEstimates)
                    }
                }
                .frame(width: 290)
                draftList
            }
            footer
        }
        .padding(18)
        .frame(minWidth: 860, minHeight: 680)
    }

    private var header: some View {
        HStack {
            VStack(alignment: .leading) {
                Text(session.replan ? "Re-plan the rest of today" : "Plan today").font(.title2.bold())
                Text("Concrete goals, tiny first steps. Times are a guide: sessions run as long as you work.").foregroundStyle(.secondary)
            }
            Spacer()
            SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = day.settings.planningTimerSeconds - context.date.timeIntervalSince(session.startedAt)
                VStack(alignment: .trailing) {
                    Text(left > 0 ? DayController.clock(left) : "0:00")
                        .font(.system(size: 30, weight: .semibold, design: .monospaced))
                        .foregroundStyle(left > 60 ? Color.primary : Color.orange)
                    if left <= 0 { Text("Good enough. Commit and start session 1.").font(.callout.bold()).foregroundStyle(.orange) }
                }
            }
        }
    }

    private var calendarStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(session.events, id: \.start) { event in
                    Text("\(DayController.time(event.start))–\(DayController.time(event.end)) \(event.title)")
                        .font(.caption)
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .background(.quaternary, in: Capsule())
                }
            }
        }
    }

    private var draftList: some View {
        let preview = day.preview(drafts: session.commitDrafts)
        let starts = Dictionary(uniqueKeysWithValues: preview.units.map { ($0.id, $0.plannedStart) })
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Sessions (\(session.drafts.count)/\(session.cap))").font(.headline)
                Spacer()
                Button("Add session") { session.addUnit() }.disabled(session.atCap)
            }
            if session.atCap { Text("Daily cap reached.").font(.caption).foregroundStyle(.orange) }
            ScrollView {
                VStack(spacing: 10) {
                    ForEach($session.drafts) { $draft in
                        DraftRow(
                            draft: $draft,
                            start: starts[draft.id],
                            overflow: preview.overflow.contains(draft.id),
                            onUp: { session.move(draft.id, by: -1) },
                            onDown: { session.move(draft.id, by: 1) },
                            onDelete: { session.delete(draft.id) }
                        )
                    }
                }
            }
        }
    }

    private var footer: some View {
        HStack {
            if !session.replan {
                Button("No work today") { day.noWorkToday() }
            }
            Spacer()
            Button("Cancel") { day.closePlanningWindow() }
            Button(session.replan ? "Confirm new plan" : "Commit plan") { session.commit() }
                .buttonStyle(.borderedProminent)
                .disabled(session.commitDrafts.isEmpty && !session.replan)
        }
    }
}

private struct BrainDumpEditor: View {
    let session: PlanningSession
    @State private var text = ""

    var body: some View {
        TextEditor(text: $text)
            .font(.body)
            .frame(minHeight: 160)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            .onAppear { text = session.brainDump }
            .onChange(of: text) { _, value in session.brainDump = value }
    }
}

private struct DraftRow: View {
    @Binding var draft: DraftUnit
    let start: Date?
    let overflow: Bool
    let onUp: () -> Void
    let onDown: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(start.map(DayController.time) ?? "–").font(.caption.monospaced()).frame(width: 64, alignment: .leading)
                    .foregroundStyle(overflow ? Color.orange : Color.secondary)
                TextField("Title", text: $draft.title).font(.body.bold())
                Picker("", selection: $draft.kind) {
                    Text("Deep").tag(UnitKind.deep)
                    Text("Shallow").tag(UnitKind.shallow)
                }
                .frame(width: 100)
                Stepper("\(draft.minutes) min", value: $draft.minutes, in: 10...120, step: 5).frame(width: 120)
                Button(action: onUp) { Image(systemName: "chevron.up") }.buttonStyle(.borderless)
                Button(action: onDown) { Image(systemName: "chevron.down") }.buttonStyle(.borderless)
                Button(action: onDelete) { Image(systemName: "trash") }.buttonStyle(.borderless)
            }
            TextField("Concrete goal (what does done look like?)", text: $draft.goal)
            TextField("First step (open what, write what?)", text: $draft.firstStep).foregroundStyle(.secondary)
            TextField("Allowed extra apps for this session (bundle IDs, comma separated)", text: $draft.allowedApps).font(.caption)
            if overflow { Text("Runs past the end of your day.").font(.caption).foregroundStyle(.orange) }
        }
        .padding(10)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: - Unit call / check-in / ad-hoc / pause panel

struct UnitPanelView: View {
    @ObservedObject var day: DayController
    @State private var skipping = false
    @State private var reason = ""
    @State private var note = ""
    @State private var goal = ""
    @State private var pauseMinutes = 15
    @State private var pauseOpenedAt = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch day.panelMode {
            case .call(let id, let escalated):
                if let unit = day.unit(id) { call(unit, escalated: escalated) }
            case .checkin(let id, let endDayAfter):
                if let unit = day.unit(id) { checkin(unit, endDayAfter: endDayAfter) }
            case .adHoc:
                adHoc
            case .pause:
                pause
            case .endDay:
                endDay
            case .none:
                EmptyView()
            }
            if let error = day.lastError { Text(error).font(.caption).foregroundStyle(.red) }
        }
        .padding(20)
        .frame(width: 520, alignment: .leading)
        .onChange(of: day.panelMode) { _, _ in
            skipping = false
            reason = ""
            note = ""
            goal = ""
        }
    }

    private func call(_ unit: WorkUnit, escalated: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Session \(day.unitNumber(unit)): \(unit.title)").font(.title2.bold())
            Text(unit.goal)
            if let first = unit.firstStep { Label(first, systemImage: "arrow.right.circle").foregroundStyle(.secondary) }
            if escalated, let called = unit.calledAt {
                let left = day.settings.effective.callAutoStartSeconds - day.now.timeIntervalSince(called)
                Text("Starts on its own in \(DayController.clock(left)).").font(.callout.bold()).foregroundStyle(.orange)
            }
            if skipping {
                HStack {
                    TextField("Why skip? (one line)", text: $reason).onSubmit { day.skipUnit(unit.id, reason: reason) }
                    Button("Skip") { day.skipUnit(unit.id, reason: reason) }.disabled(reason.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            HStack {
                Button("Start") { day.startUnit(unit.id) }.buttonStyle(.borderedProminent).keyboardShortcut(.return)
                Button("Push \(day.settings.effective.pushMinutes) min") { day.pushUnit(unit.id) }
                Button("Skip…") { skipping = true }
            }
        }
    }

    private func checkin(_ unit: WorkUnit, endDayAfter: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(endDayAfter ? "Before you end the day" : "Ending this session").font(.caption).foregroundStyle(.secondary)
            Text("Did you do it?").font(.title2.bold())
            Text(unit.goal).foregroundStyle(.secondary)
            TextField("Optional note", text: $note)
            HStack {
                Button("Done") { day.checkIn(.done, note: note, endDayAfter: endDayAfter) }.buttonStyle(.borderedProminent)
                Button("Partly") { day.checkIn(.partly, note: note, endDayAfter: endDayAfter) }
                Button("Not really") { day.checkIn(.not, note: note, endDayAfter: endDayAfter) }
                Spacer()
                Button(endDayAfter ? "Cancel" : "Keep going") { day.closePanel() }
            }
        }
    }

    private var adHoc: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Start a session now").font(.title2.bold())
            Text("\(day.settings.minutes(for: .deep)) minutes, then a \(day.settings.breakMinutes(for: .deep))-minute break.").foregroundStyle(.secondary)
            TextField("The one thing (concrete)", text: $goal).onSubmit { day.startAdHoc(goal: goal) }
            HStack {
                Button("Start") { day.startAdHoc(goal: goal) }.buttonStyle(.borderedProminent)
                    .disabled(goal.trimmingCharacters(in: .whitespaces).isEmpty)
                Button("Cancel") { day.closePanel() }
            }
        }
    }

    /// Pausing is deliberately slow: a real reason (four words or more) and a 20-second wait.
    private var pause: some View {
        let words = reason.split(whereSeparator: \.isWhitespace).count
        return VStack(alignment: .leading, spacing: 10) {
            Text("Pause everything?").font(.title2.bold())
            Text("Blocking, calls and budgets stop. The pause shows in your timeline and the weekly review. At most 30 minutes.")
                .foregroundStyle(.secondary)
            TextField("Why do you need to pause? (at least four words)", text: $reason)
            Stepper("\(pauseMinutes) minutes", value: $pauseMinutes, in: 5...PauseRecord.maximumMinutes, step: 5)
            SwiftUI.TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(0, 20 - Int(context.date.timeIntervalSince(pauseOpenedAt)))
                HStack {
                    Button("Never mind") { day.closePanel() }
                        .buttonStyle(.borderedProminent).keyboardShortcut(.return)
                    Spacer()
                    Button(left > 0 ? "Pause (\(left) s)" : "Pause") { day.startPause(minutes: pauseMinutes, reason: reason) }
                        .disabled(left > 0 || words < 4)
                }
            }
        }
        .onAppear { pauseOpenedAt = Date() }
    }

    private var endDay: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("End the working day?").font(.title2.bold())
            Text("Remaining sessions are dropped from today and their calendar events removed.").foregroundStyle(.secondary)
            HStack {
                Button("End day") { day.endDay(reason: "ended early") }.buttonStyle(.borderedProminent)
                Button("Cancel") { day.closePanel() }
            }
        }
    }
}

// MARK: - Break overlay (spec §8)

struct BreakOverlayView: View {
    @ObservedObject var day: DayController
    let primary: Bool
    @State private var extending = false
    @State private var reason = ""
    @State private var skipping = false
    @State private var skipReason = ""

    var body: some View {
        ZStack {
            Color.black.opacity(0.82).ignoresSafeArea()
            if primary {
                VStack(spacing: 22) {
                    if let rest = day.activeBreak {
                        resting(rest)
                    } else if case .call(let id, _) = day.panelMode, let unit = day.unit(id) {
                        ready(unit)
                    } else if let next = day.nextUnit, next.calledAt != nil {
                        ready(next)
                    }
                }
                .foregroundStyle(.white)
                .frame(maxWidth: 620)
            }
        }
    }

    private func resting(_ rest: BreakRecord) -> some View {
        VStack(spacing: 18) {
            Text("Break").font(.title.weight(.medium)).opacity(0.7)
            Text(DayController.clock(rest.plannedEnd.timeIntervalSince(day.now)))
                .font(.system(size: 120, weight: .thin, design: .rounded))
                .monospacedDigit()
            Text(day.breakSuggestion).font(.title2)
            Text("Away from the screen. Feeds stay blocked.").opacity(0.6)
            HStack(spacing: 14) {
                Button("Reply to a message (\(Int(day.settings.effective.dmExceptionSeconds / 60)) min)") { day.startDMException() }
                Button("End break early") { day.finishBreak(early: true) }
                Button("Extend…") { extending = true }
            }
            .controlSize(.large)
            if extending {
                HStack {
                    TextField("Why do you need longer?", text: $reason).frame(width: 300)
                    Button("+5 min") { day.extendBreak(minutes: 5, reason: reason); extending = false; reason = "" }
                        .disabled(reason.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            if let error = day.lastError { Text(error).foregroundStyle(.orange) }
        }
    }

    private func ready(_ unit: WorkUnit) -> some View {
        VStack(spacing: 16) {
            Text("Session \(day.unitNumber(unit)): \(unit.title)").font(.system(size: 40, weight: .semibold))
            Text("Ready?").font(.title)
            Text(unit.goal).font(.title3).opacity(0.8).multilineTextAlignment(.center)
            if let first = unit.firstStep { Text("First step: \(first)").opacity(0.7).multilineTextAlignment(.center) }
            HStack(spacing: 14) {
                Button("Start") { day.startUnit(unit.id) }.keyboardShortcut(.return).buttonStyle(.borderedProminent)
                Button("Push \(day.settings.effective.pushMinutes) min") { day.pushUnit(unit.id) }
                Button("Skip…") { skipping = true }
            }
            .controlSize(.large)
            if skipping {
                HStack {
                    TextField("Why skip?", text: $skipReason).frame(width: 300)
                    Button("Skip") { day.skipUnit(unit.id, reason: skipReason) }
                        .disabled(skipReason.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}

// MARK: - Settings tab

struct DaySettingsView: View {
    @ObservedObject var day: DayController

    var body: some View {
        Form {
            Section("Sessions") {
                Stepper("Deep: \(day.settings.deepMinutes) min work", value: $day.settings.deepMinutes, in: 15...120, step: 5)
                Stepper("Deep break: \(day.settings.deepBreakMinutes) min", value: $day.settings.deepBreakMinutes, in: 3...30)
                Stepper("Shallow: \(day.settings.shallowMinutes) min work", value: $day.settings.shallowMinutes, in: 10...60, step: 5)
                Stepper("Shallow break: \(day.settings.shallowBreakMinutes) min", value: $day.settings.shallowBreakMinutes, in: 2...20)
                Stepper("Day starts: \(String(format: "%02d:%02d", day.settings.dayStart.hour, day.settings.dayStart.minute))",
                        value: Binding(get: { day.settings.dayStart.hour }, set: { day.settings.dayStart = TimeOfDay(hour: $0, minute: 0) }), in: 0...12)
                Stepper("Day ends: \(String(format: "%02d:%02d", day.settings.dayEnd.hour, day.settings.dayEnd.minute))",
                        value: Binding(get: { day.settings.dayEnd.hour }, set: { day.settings.dayEnd = TimeOfDay(hour: $0, minute: 0) }), in: 13...23)
                Toggle("Developer mode: 2-minute sessions, 1-minute breaks", isOn: $day.settings.shortenedForTesting)
            }
            Section("Calendar") {
                switch day.calendarAccess {
                case .granted:
                    Picker("Write session events to", selection: $day.calendarID) {
                        Text("Don't write events").tag(String?.none)
                        ForEach(day.calendars) { calendar in
                            Text("\(calendar.title) (\(calendar.source))").tag(Optional(calendar.id))
                        }
                    }
                    Button("Refresh calendars") { day.refreshCalendars() }
                case .notDetermined:
                    Button("Allow calendar access") { day.requestCalendarAccess() }
                case .denied:
                    Text("Calendar access is off. Turn it on in System Settings → Privacy & Security → Calendars.").font(.caption)
                }
                Text("Add your Google account in System Settings → Internet Accounts; BodyDouble writes through macOS Calendar.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Breaks") {
                TextField("Messaging apps allowed by “Reply to a message” (bundle IDs, comma separated)", text: Binding(
                    get: { day.messagingBundleIDs.joined(separator: ", ") },
                    set: { day.messagingBundleIDs = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
                ))
            }
            Button("Save") { day.saveSettings() }
        }
        .formStyle(.grouped)
    }
}
