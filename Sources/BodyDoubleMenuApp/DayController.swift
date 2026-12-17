import AppKit
import BodyDoubleCore
import Carbon
import Foundation
import SwiftUI

// R2: runs the day model (spec §4, §6, §8). Owns today's plan, units, breaks and pauses, ticks the
// unit lifecycle once a second, and presents the call / check-in panel, the break overlay and the
// planning window. Enforcement reads `currentState()`.

enum CallPanelMode: Equatable {
    case none
    case call(UUID, escalated: Bool)
    case checkin(UUID, endDayAfter: Bool)
    case adHoc
    case pause
    case endDay
}

@MainActor
final class DayController: ObservableObject {
    unowned let app: MenuAppState

    @Published private(set) var plan: DailyPlan?
    @Published private(set) var units: [WorkUnit] = []
    @Published private(set) var activeBreak: BreakRecord?
    @Published private(set) var activePause: PauseRecord?
    @Published private(set) var planningOpen = false
    @Published private(set) var state: DayState = .off
    @Published private(set) var now = Date()
    @Published private(set) var dmExceptionUntil: Date?
    @Published var settings = PlanningSettings()
    @Published var calendarID: String?
    @Published private(set) var calendars: [CalendarInfo] = []
    @Published private(set) var calendarAccess: CalendarAccess = .notDetermined
    @Published var panelMode: CallPanelMode = .none
    @Published var lastError: String?
    @Published var messagingBundleIDs = BreakPolicy.defaultMessagingBundleIDs
    @Published var hotKeyRegistered = false
    @Published private(set) var todayV2: V2DailyMetrics?
    @Published private(set) var returnTrend = ReturnTrend(todaySeconds: nil, previousSevenDaySeconds: nil)
    @Published private(set) var weekRows: [V2WeekRow] = []
    @Published private(set) var weekTopSites: [NamedCount] = []
    @Published private(set) var weekMultipliers: [UnitKind: EstimateMultiplier] = [:]

    let calendarService = CalendarService()
    lazy var planning = PlanningSession(day: self)

    private var memory = LifecycleMemory()
    private var timer: Timer?
    private var lastPlanningPromptAt: Date?
    private var lastTriggerCheckAt = Date.distantPast
    private var callPanel: ReminderPanel?
    private var overlayWindows: [NSWindow] = []
    private var planningWindow: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var hotKey: GlobalHotKey?
    private let ownBundleID = Bundle.main.bundleIdentifier

    init(app: MenuAppState) {
        self.app = app
    }

    // MARK: Lifecycle

    func start() {
        loadSettings()
        reload()
        calendarAccess = calendarService.access
        refreshCalendars()
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)

        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPlanningTrigger(force: true) }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            let running = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let bundleID = running?.bundleIdentifier
            MainActor.assumeIsolated { self?.handleActivation(bundleID: bundleID) }
        })
        distributedObservers.append(DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPlanningTrigger(force: true) }
        })
        // ⌃⌥⌘B starts an on-demand unit (spec §4.3).
        hotKey = GlobalHotKey(keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(cmdKey | optionKey | controlKey)) { [weak self] in
            MainActor.assumeIsolated { self?.showAdHocPrompt() }
        }
        hotKeyRegistered = hotKey != nil
        tick()
    }

    func stop() {
        timer?.invalidate()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        distributedObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        hotKey = nil
    }

    private func loadSettings() {
        guard let store = app.store else { return }
        if let saved = try? store.fetchSetting(key: "planning_settings", as: PlanningSettings.self) { settings = saved }
        settings.maxUnitsPerDay = PlanningSettings.sessionLimit
        calendarID = try? store.fetchSetting(key: "unit_calendar_id", as: String.self)
        if let ids = try? store.fetchSetting(key: "break_messaging_apps", as: [String].self) { messagingBundleIDs = ids }
    }

    func saveSettings() {
        try? app.store?.saveSetting(key: "planning_settings", value: settings)
        try? app.store?.saveSetting(key: "unit_calendar_id", value: calendarID)
        try? app.store?.saveSetting(key: "break_messaging_apps", value: messagingBundleIDs)
    }

    /// Loads today's plan and records from the store.
    func reload() {
        guard let store = app.store else { return }
        let today = LocalDate.string(Date())
        let dayStart = Calendar.current.startOfDay(for: Date())
        plan = try? store.fetchPlan(localDate: today)
        units = plan.flatMap { try? store.fetchUnits(planID: $0.id) } ?? []
        activeBreak = (try? store.fetchBreaks(since: dayStart))?.last { $0.endedAt == nil }
        activePause = (try? store.fetchPauses(since: dayStart))?.last { $0.endedAt == nil }
        memory = LifecycleMemory()
    }

    var snapshot: DaySnapshot {
        DaySnapshot(plan: plan, units: units, activeBreak: activeBreak, activePause: activePause, planningOpen: planningOpen)
    }

    func currentState(at date: Date = Date()) -> DayState {
        DayStateMachine.state(snapshot, now: date)
    }

    var activeUnit: WorkUnit? { units.first { $0.status == .active } }
    var nextUnit: WorkUnit? { snapshot.nextPlannedUnit }
    var workingDayEnd: Date? { DayStateMachine.workingDayEnd(snapshot) }

    func unitNumber(_ unit: WorkUnit) -> Int {
        (units.sorted { $0.position < $1.position }.firstIndex { $0.id == unit.id } ?? 0) + 1
    }

    func unit(_ id: UUID) -> WorkUnit? { units.first { $0.id == id } }

    // MARK: Tick

    private func tick() {
        now = Date()
        rolloverIfNeeded()
        if let until = dmExceptionUntil, now >= until {
            dmExceptionUntil = nil
            if activeBreak != nil { showBreakOverlay() }
        }
        var reflowNeeded = false
        for event in UnitLifecycle.events(snapshot, now: now, settings: settings, memory: memory) {
            switch event {
            case .call(let id): callUnit(id)
            case .escalateCall(let id): escalate(id)
            case .autoStart(let id):
                app.appendLog("Session auto-started after being ignored for \(Int(settings.effective.callAutoStartSeconds / 60)) minutes.")
                startUnit(id)
            case .requestCheckin(let id): requestCheckin(id)
            case .breakOver: finishBreak(early: false)
            case .pauseOver: endPause()
            case .missed: reflowNeeded = true
            }
        }
        if reflowNeeded { reflowRemaining(reason: "missed units rescheduled") }
        updateState(reason: "tick")
        app.feed.refreshSessionBlockIfNeeded()
        syncOverrunningSession(now: now)
        if now.timeIntervalSince(lastTriggerCheckAt) >= 60 { checkPlanningTrigger(force: false) }
    }

    private func updateState(reason: String) {
        let newState = currentState(at: now)
        guard newState != state else { return }
        let old = state
        state = newState
        try? app.store?.append(dayStateLog: DayStateLogEntry(at: now, state: newState, reason: reason))
        app.appendLog("Day state: \(old.rawValue) → \(newState.rawValue) (\(reason)).")
        app.monitoringPaused = newState == .paused
        app.feed.pushEnforcementState()
        app.timelapse.dayStateChanged(to: newState, unit: activeUnit)
        app.buddy.dayStateChanged(to: newState)
        if newState != .breakTime { hideBreakOverlay() }
    }

    private func rolloverIfNeeded() {
        guard activeUnit == nil, activeBreak == nil else { return }
        let today = LocalDate.string(now)
        if let plan, plan.localDate != today { reload() }
    }

    // MARK: Planning trigger (spec §6.1)

    func checkPlanningTrigger(force: Bool) {
        lastTriggerCheckAt = Date()
        guard planningWindow?.isVisible != true, activeUnit == nil, activePause == nil else { return }
        if plan.map({ LocalDate.string(Date()) != $0.localDate }) ?? false { reload() }
        let should = PlanningTrigger.shouldPrompt(
            now: Date(),
            todayPlan: plan,
            dayStart: settings.dayStart,
            lastPromptAt: force ? nil : lastPlanningPromptAt,
            repromptSeconds: settings.planningRepromptSeconds
        )
        guard should else { return }
        if force, let last = lastPlanningPromptAt, Date().timeIntervalSince(last) < 60 { return }
        lastPlanningPromptAt = Date()
        openPlanning(replan: false)
    }

    // MARK: Planning window

    /// Planning happens once a day; a committed plan is not re-planned (change single units instead).
    func openPlanning(replan: Bool = false) {
        guard plan?.committedAt == nil || (plan?.noWork ?? false) else { return }
        planning.begin(replan: false)
        planningOpen = true
        updateState(reason: "planning opened")
        if let planningWindow {
            planningWindow.makeKeyAndOrderFront(nil)
        } else {
            planningWindow = app.makeWindow(title: "Plan today", size: NSSize(width: 900, height: 760), root: PlanningWindowView(day: self, session: planning))
            planningWindow?.delegate = PlanningWindowCloser.shared
            PlanningWindowCloser.shared.onClose = { [weak self] in self?.planningClosed() }
        }
        NSApp.activate(ignoringOtherApps: true)
        app.buddy.say("Five minutes to plan. Good enough beats perfect.", mood: .watching)
    }

    func closePlanningWindow() {
        planningWindow?.close()
        planningClosed()
    }

    private func planningClosed() {
        planningWindow = nil
        planningOpen = false
        planning.end()
        updateState(reason: "planning closed")
    }

    func noWorkToday() {
        var record = plan ?? DailyPlan(localDate: LocalDate.string(Date()), createdAt: Date())
        record.noWork = true
        try? app.store?.save(plan: record)
        plan = record
        closePlanningWindow()
        app.appendLog("No work today: planning prompts stop until tomorrow.")
    }

    /// Commits the edited drafts: schedules them around calendar events, writes unit events, starts the day.
    /// In a re-plan, finished and active units stay; planned ones are replaced.
    func commit(drafts: [DraftUnit], brainDump: String) {
        let now = Date()
        var record = plan ?? DailyPlan(localDate: LocalDate.string(now), createdAt: now)
        if record.endedAt != nil || record.noWork {
            record = DailyPlan(localDate: LocalDate.string(now), createdAt: now)
            units = []
        }
        record.brainDump = brainDump
        record.committedAt = record.committedAt ?? now
        try? app.store?.save(plan: record)
        plan = record

        let kept = units.filter { $0.status != .planned }
        for removed in units where removed.status == .planned && !drafts.contains(where: { $0.id == removed.id }) {
            try? calendarService.deleteEvent(for: removed)
            try? app.store?.deleteUnit(id: removed.id)
        }
        let existing = Dictionary(uniqueKeysWithValues: units.map { ($0.id, $0) })
        let capped = Array(drafts.prefix(max(settings.maxUnitsPerDay - kept.count, 0)))
        var fresh: [WorkUnit] = []
        for (offset, draft) in capped.enumerated() {
            var unit = draft.workUnit(planID: record.id, position: kept.count + offset, start: now, settings: settings)
            unit.calendarEventID = existing[draft.id]?.calendarEventID
            fresh.append(unit)
        }
        let packed = PlanPacker.reflow(kept + fresh, now: earliestStart(now: now), busy: busyIntervals(now: now, refresh: true), dayEnd: dayEndDate(now))
        units = packed
        syncCalendar(units.filter { $0.status == .planned })
        try? app.store?.save(units: units)
        memory = LifecycleMemory()
        closePlanningWindow()
        app.appendLog("Plan committed: \(fresh.count) sessions.")
        if let first = nextUnit {
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            app.buddy.say("Plan locked. Session \(unitNumber(first)) at \(formatter.string(from: first.plannedStart)).", mood: .cheering)
        }
        updateState(reason: "plan committed")
    }

    func earliestStart(now: Date) -> Date {
        let dayStart = Calendar.current.date(bySettingHour: settings.dayStart.hour, minute: settings.dayStart.minute, second: 0, of: now) ?? now
        return max(now, dayStart)
    }

    func dayEndDate(_ now: Date) -> Date? {
        Calendar.current.date(bySettingHour: settings.dayEnd.hour, minute: settings.dayEnd.minute, second: 0, of: now)
    }

    private var busyCache: (day: Date, fetchedAt: Date, intervals: [BusyInterval])?

    /// EventKit queries are synchronous and slow; views call this on every render, so cache for 60 s.
    func busyIntervals(now: Date, refresh: Bool = false) -> [BusyInterval] {
        let dayStart = Calendar.current.startOfDay(for: now)
        if !refresh, let cache = busyCache, cache.day == dayStart, now.timeIntervalSince(cache.fetchedAt) < 60 {
            return cache.intervals
        }
        let end = Calendar.current.date(byAdding: .day, value: 1, to: dayStart) ?? now
        let intervals = calendarService.busyIntervals(from: dayStart, to: end)
        busyCache = (dayStart, now, intervals)
        return intervals
    }

    /// Schedules units into the rest of today; the same packing used at commit.
    func preview(drafts: [DraftUnit]) -> (units: [WorkUnit], overflow: [UUID]) {
        let now = Date()
        let kept = units.filter { $0.status != .planned }
        let planID = plan?.id ?? UUID()
        let fresh = drafts.enumerated().map { $0.element.workUnit(planID: planID, position: kept.count + $0.offset, start: now, settings: settings) }
        let packed = PlanPacker.reflow(kept + fresh, now: earliestStart(now: now), busy: busyIntervals(now: now), dayEnd: nil)
        let end = dayEndDate(now)
        let overflow = packed.filter { unit in unit.status == .planned && end.map { unit.plannedEnd > $0 } == true }.map(\.id)
        return (packed.filter { $0.status == .planned }, overflow)
    }

    // MARK: Calendar

    func requestCalendarAccess() {
        Task {
            _ = await calendarService.requestAccess()
            calendarAccess = calendarService.access
            refreshCalendars()
        }
    }

    func refreshCalendars() {
        calendars = calendarService.calendars().filter(\.writable)
        if calendarID == nil, let first = calendars.first(where: { $0.source.localizedCaseInsensitiveContains("google") }) ?? calendars.first {
            calendarID = first.id
        }
    }

    private func syncCalendar(_ list: [WorkUnit]) {
        guard calendarAccess == .granted, calendarID != nil else { return }
        for unit in list {
            do {
                if let eventID = try calendarService.upsert(unit: unit, calendarID: calendarID),
                   let index = units.firstIndex(where: { $0.id == unit.id }) {
                    units[index].calendarEventID = eventID
                }
            } catch {
                lastError = "Calendar write failed: \(error.localizedDescription)"
                app.appendLog(lastError ?? "")
            }
        }
    }

    // MARK: Unit lifecycle actions (spec §4.3)

    private func save(_ unit: WorkUnit) {
        if let index = units.firstIndex(where: { $0.id == unit.id }) { units[index] = unit } else { units.append(unit) }
        try? app.store?.save(unit: unit)
    }

    private func callUnit(_ id: UUID) {
        guard var unit = unit(id) else { return }
        unit.calledAt = Date()
        save(unit)
        let number = unitNumber(unit)
        let line = "Session \(number): \(unit.title). Starting now."
        app.buddy.call(line)
        Task { await app.notifications?.deliver(identifier: "call-\(id)", title: "Unit \(number): \(unit.title)", body: unit.firstStep ?? unit.goal) }
        if activeBreak == nil, overlayWindows.isEmpty {
            show(.call(id, escalated: false))
        } else {
            showBreakOverlay()
        }
    }

    private func escalate(_ id: UUID) {
        memory.escalated.insert(id)
        if overlayWindows.isEmpty { show(.call(id, escalated: true)) }
        app.buddy.call("Still waiting on session \(unit(id).map(unitNumber) ?? 0). It starts on its own in 3 minutes.")
    }

    func startUnit(_ id: UUID) {
        guard activeUnit == nil, let planned = unit(id), planned.status == .planned else { return }
        now = Date()
        let started = UnitLifecycle.start(planned, now: now)
        save(started)
        syncCalendar([started])
        memory.escalated.remove(id)
        closePanel()
        hideBreakOverlay()
        updateState(reason: "unit started")
        app.buddy.say(started.firstStep.map { "First step: \($0)" } ?? "Go. \(started.title).", mood: .working)
        app.appendLog("Session started: \(started.title).")
    }

    func pushUnit(_ id: UUID) {
        let now = Date()
        units = UnitLifecycle.push(units, id: id, minutes: settings.effective.pushMinutes, now: now, busy: busyIntervals(now: now), dayEnd: dayEndDate(now))
        memory.escalated.remove(id)
        try? app.store?.save(units: units)
        syncCalendar(units.filter { $0.status == .planned })
        closePanel()
        hideBreakOverlay()
        app.buddy.say("Pushed \(settings.effective.pushMinutes) minutes. I'll call again.", mood: .watching)
        updateState(reason: "unit pushed")
    }

    func skipUnit(_ id: UUID, reason: String) {
        guard let planned = unit(id) else { return }
        do {
            let skipped = try UnitLifecycle.skip(planned, reason: reason)
            save(skipped)
            try? calendarService.deleteEvent(for: skipped)
            closePanel()
            hideBreakOverlay()
            reflowRemaining(reason: "unit skipped")
        } catch {
            lastError = "Skipping needs a one-line reason."
        }
    }

    /// Planned length reached: a nudge, not a stop. The session runs until it is ended, and its
    /// calendar event follows the real times.
    private func requestCheckin(_ id: UUID) {
        memory.checkinRequested.insert(id)
        app.buddy.say("Planned time's up. Keep going, or end the session when you're ready.", mood: .watching)
        Task { await app.notifications?.deliver(identifier: "checkin-\(id)", title: "Planned time's up", body: "Keep going, or end the session from the menu bar.") }
    }

    /// Opens the "Did you do it?" card for the running session.
    func endSessionPrompt() {
        guard let active = activeUnit else { return }
        show(.checkin(active.id, endDayAfter: false))
    }

    /// While a session runs past its plan, stretch its calendar event every 5 minutes.
    private var lastOverrunSync = Date.distantPast
    private func syncOverrunningSession(now: Date) {
        guard let active = activeUnit, now >= active.dueEnd, now.timeIntervalSince(lastOverrunSync) >= 300 else { return }
        lastOverrunSync = now
        syncCalendar([active])
    }

    func checkIn(_ result: UnitCheckin, note: String?, endDayAfter: Bool = false) {
        guard let active = activeUnit else { return }
        let finished = UnitLifecycle.checkIn(active, result: result, note: note, now: Date())
        save(finished)
        syncCalendar([finished])
        closePanel()
        app.buddy.say(result == .done ? "Done. That counts." : "Logged. No judgement, next one.", mood: .cheering)
        if endDayAfter {
            endDay(reason: "ended early")
            return
        }
        let record = UnitLifecycle.makeBreak(after: finished, now: Date())
        try? app.store?.save(breakRecord: record)
        activeBreak = record
        updateState(reason: "break started")
        showBreakOverlay()
    }

    /// Blocker "Tired" chip: the unit counts as partly done and its break starts now.
    func tiredBreak() {
        guard activeUnit != nil else { return }
        checkIn(.partly, note: "Tired: took the break early")
    }

    func rewriteActiveUnitGoal(_ goal: String) {
        guard var active = activeUnit else { return }
        active.goal = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        save(active)
        syncCalendar([active])
    }

    func recordStrike() {
        guard var active = activeUnit else { return }
        active.strikes += 1
        save(active)
    }

    func recordOnTaskContext(_ context: WorkContext) {
        guard var active = activeUnit else { return }
        if let saved = active.lastOnTaskContext, now.timeIntervalSince(saved.at) < 20, saved.appBundleID == context.appBundleID { return }
        active.lastOnTaskContext = context
        save(active)
    }

    private func reflowRemaining(reason: String) {
        let now = Date()
        units = PlanPacker.reflow(units, now: now, busy: busyIntervals(now: now), dayEnd: dayEndDate(now))
        try? app.store?.save(units: units)
        syncCalendar(units.filter { $0.status == .planned })
        app.appendLog("Rest of day re-flowed: \(reason).")
        updateState(reason: reason)
    }

    // MARK: Breaks (spec §8)

    func finishBreak(early: Bool) {
        guard var record = activeBreak else { return }
        record.endedAt = Date()
        record.endedEarly = early
        try? app.store?.save(breakRecord: record)
        activeBreak = nil
        dmExceptionUntil = nil
        if nextUnit != nil {
            // The next unit is called now; the overlay turns into the return call.
            reflowRemaining(reason: early ? "break ended early" : "break over")
            if let next = nextUnit { callUnit(next.id) }
        } else {
            hideBreakOverlay()
            app.buddy.say("That was the last session. Day done.", mood: .cheering)
            updateState(reason: "last break over")
        }
    }

    func extendBreak(minutes: Int, reason: String) {
        guard let record = activeBreak else { return }
        do {
            let extended = try UnitLifecycle.extendBreak(record, minutes: minutes, reason: reason)
            try? app.store?.save(breakRecord: extended)
            activeBreak = extended
        } catch {
            lastError = "Extending a break needs a reason."
        }
    }

    func startDMException() {
        guard var record = activeBreak else { return }
        record.dmExceptions += 1
        try? app.store?.save(breakRecord: record)
        activeBreak = record
        dmExceptionUntil = Date().addingTimeInterval(settings.effective.dmExceptionSeconds)
        hideBreakOverlay()
        if let wechat = NSRunningApplication.runningApplications(withBundleIdentifier: messagingBundleIDs.first ?? "").first {
            wechat.activate()
        }
    }

    private func handleActivation(bundleID: String?) {
        guard let bundleID, bundleID != ownBundleID else { return }
        guard activeBreak != nil, overlayWindows.isEmpty else {
            // Keep the overlay above whatever was just activated.
            if activeBreak != nil { overlayWindows.forEach { $0.orderFrontRegardless() } }
            return
        }
        guard let until = dmExceptionUntil, Date() < until else { return }
        let domain = FeedBlockingDefaults.isVivaldi(bundleID) ? app.bridgeService.latestActiveTab?.domain : nil
        if !BreakPolicy.isAllowedDuringDMException(bundleID: bundleID, domain: domain, messagingBundleIDs: messagingBundleIDs, messagingDomains: FeedBlockingDefaults.messagingDomains) {
            dmExceptionUntil = nil
            showBreakOverlay()
        }
    }

    private func showBreakOverlay() {
        guard dmExceptionUntil == nil, !app.meeting.inMeeting else { return }
        if overlayWindows.isEmpty {
            overlayWindows = NSScreen.screens.enumerated().map { index, screen in
                let window = NSWindow(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
                window.level = .floating
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
                window.backgroundColor = .clear
                window.isOpaque = false
                window.isReleasedWhenClosed = false
                window.contentViewController = NSHostingController(rootView: BreakOverlayView(day: self, primary: index == 0))
                window.setFrame(screen.frame, display: true)
                return window
            }
        }
        closePanel()
        overlayWindows.forEach { $0.orderFrontRegardless() }
        overlayWindows.first?.makeKey()
    }

    private func hideBreakOverlay() {
        overlayWindows.forEach { $0.orderOut(nil); $0.close() }
        overlayWindows = []
    }

    var breakSuggestion: String {
        let ideas = ["Stand up and get water.", "Look out a window for a minute.", "Stretch your back and shoulders.", "Walk to another room and back.", "Refill your drink. Leave your phone."]
        let seed = activeBreak.map { Int($0.startedAt.timeIntervalSince1970) / 60 } ?? 0
        return ideas[abs(seed) % ideas.count]
    }

    // MARK: Pause and end day (spec §4.4)

    func startPause(minutes: Int, reason: String) {
        do {
            let pause = try PauseRecord(startedAt: Date(), minutes: minutes, reason: reason)
            try? app.store?.save(pause: pause)
            activePause = pause
            closePanel()
            hideBreakOverlay()
            updateState(reason: "paused: \(pause.reason)")
        } catch {
            lastError = "Pausing needs a reason."
        }
    }

    func endPause() {
        guard var pause = activePause else { return }
        pause.endedAt = min(Date(), pause.plannedEnd)
        try? app.store?.save(pause: pause)
        activePause = nil
        updateState(reason: "pause over")
        if activeBreak != nil { showBreakOverlay() }
    }

    /// End day asks for the active unit's check-in first.
    func requestEndDay() {
        if let active = activeUnit {
            show(.checkin(active.id, endDayAfter: true))
        } else {
            show(.endDay)
        }
    }

    func endDay(reason: String) {
        guard var record = plan else { return }
        if let rest = activeBreak {
            var ended = rest
            ended.endedAt = Date()
            try? app.store?.save(breakRecord: ended)
            activeBreak = nil
        }
        for unit in units where unit.status == .planned {
            var skipped = unit
            skipped.status = .skipped
            skipped.skipReason = "Day ended early"
            save(skipped)
            try? calendarService.deleteEvent(for: skipped)
        }
        record.endedAt = Date()
        record.endReason = reason
        try? app.store?.save(plan: record)
        plan = record
        closePanel()
        hideBreakOverlay()
        app.buddy.say("Day ended. See you tomorrow.", mood: .sleeping)
        updateState(reason: "day ended")
    }

    // MARK: On-demand units

    func showAdHocPrompt() {
        if activeUnit != nil {
            app.buddy.say("A session is already running.", mood: .noticed)
            return
        }
        show(.adHoc)
    }

    func startAdHoc(goal: String) {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, activeUnit == nil else { return }
        let now = Date()
        var record = plan ?? DailyPlan(localDate: LocalDate.string(now), createdAt: now)
        if record.endedAt != nil || record.noWork || record.localDate != LocalDate.string(now) {
            record = DailyPlan(localDate: LocalDate.string(now), createdAt: now)
            units = []
        }
        record.committedAt = record.committedAt ?? now
        try? app.store?.save(plan: record)
        plan = record
        if let rest = activeBreak {
            var ended = rest
            ended.endedAt = now
            ended.endedEarly = true
            try? app.store?.save(breakRecord: ended)
            activeBreak = nil
        }
        let unit = UnitLifecycle.adHocUnit(goal: trimmed, planID: record.id, position: units.count, now: now, settings: settings)
        save(unit)
        syncCalendar([unit])
        closePanel()
        hideBreakOverlay()
        reflowRemaining(reason: "on-demand unit started")
        app.buddy.say("Go. \(unit.title).", mood: .working)
    }

    // MARK: Panel

    /// A call or check-in that came up during a meeting, shown when it ends.
    private var heldForMeeting: CallPanelMode?

    func setMeeting(_ on: Bool) {
        if on {
            callPanel?.orderOut(nil)
            overlayWindows.forEach { $0.orderOut(nil) }
        } else {
            if let held = heldForMeeting { heldForMeeting = nil; show(held) }
            else if panelMode != .none { callPanel?.orderFrontRegardless() }
            if activeBreak != nil { showBreakOverlay() }
        }
    }

    func show(_ mode: CallPanelMode) {
        if app.meeting.inMeeting {
            switch mode {
            case .call, .checkin:
                heldForMeeting = mode
                return
            default: break
            }
        }
        panelMode = mode
        lastError = nil
        let panel = callPanel ?? makePanel()
        callPanel = panel
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        let height: CGFloat = switch mode {
        case .checkin: 330
        case .call(_, let escalated): escalated ? 330 : 290
        default: 250
        }
        if let frame = screen?.visibleFrame {
            panel.setContentSize(NSSize(width: 520, height: height))
            panel.setFrameOrigin(NSPoint(x: frame.midX - 260, y: frame.midY - height / 2 + 120))
        }
        panel.orderFrontRegardless()
        panel.makeKey()
        if case .adHoc = mode { NSApp.activate(ignoringOtherApps: true) }
        if case .pause = mode { NSApp.activate(ignoringOtherApps: true) }
    }

    func closePanel() {
        panelMode = .none
        callPanel?.orderOut(nil)
    }

    private func makePanel() -> ReminderPanel {
        let panel = ReminderPanel(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 290),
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
        panel.onEscape = { [weak self] in
            guard let self else { return }
            // Calls and check-ins cannot be dismissed with Escape; they need an answer.
            switch self.panelMode {
            case .adHoc, .pause, .endDay, .none: self.closePanel()
            case .call, .checkin: break
            }
        }
        panel.contentViewController = NSHostingController(rootView: UnitPanelView(day: self))
        return panel
    }

    // MARK: Metrics (spec §13)

    func refreshMetrics() {
        guard let store = app.store else { return }
        let calendar = Calendar.current
        let now = Date()
        let startOfToday = calendar.startOfDay(for: now)
        let weekStart = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday
        let strikes = (try? store.fetchStrikes(since: weekStart)) ?? []
        let todayStrikes = strikes.filter { $0.at >= startOfToday }
        let previous = strikes.filter { $0.at < startOfToday }
        let intervals = ActivityIntervalBuilder.intervals(from: app.snapshot.activityEvents.filter { $0.observedAt >= startOfToday })
        let pauses = (try? store.fetchPauses(since: startOfToday)) ?? []
        let today = LocalDate.string(now)
        let todayUnits = plan?.localDate == today ? units : []
        todayV2 = V2Metrics.daily(localDate: today, units: todayUnits, strikes: todayStrikes, intervals: intervals, pauses: pauses, displayName: Self.displayName)
        returnTrend = V2Metrics.returnTrend(today: todayStrikes, previousSevenDays: previous)
        let weekUnits = (try? store.fetchUnits(since: weekStart)) ?? []
        let days = (0...6).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: startOfToday) }.map { LocalDate.string($0) }
        weekRows = V2Week.rows(days: days, units: weekUnits, strikes: strikes)
        weekTopSites = V2Week.topSites(strikes, displayName: Self.displayName)
        weekMultipliers = estimateMultipliers
    }

    /// Bundle IDs become app names; domains stay as they are.
    static func displayName(_ target: String) -> String {
        guard target.contains("."), !target.contains("/"),
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) else { return target }
        return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
    }

    // MARK: Status

    var menuBarText: String? {
        switch state {
        case .unit:
            guard let active = activeUnit else { return nil }
            let left = active.dueEnd.timeIntervalSince(now)
            // Past the plan the clock counts up instead of stopping at zero.
            return left >= 0 ? Self.clock(left) : "+" + Self.clock(-left)
        case .breakTime:
            guard let rest = activeBreak else { return nil }
            return "☕ " + Self.clock(rest.plannedEnd.timeIntervalSince(now))
        case .paused:
            guard let pause = activePause else { return nil }
            return "⏸ " + Self.clock(pause.plannedEnd.timeIntervalSince(now))
        default:
            return nil
        }
    }

    var statusLine: String {
        switch state {
        case .off: plan?.noWork == true ? "No work today" : (plan?.endedAt != nil ? "Day ended" : "No plan")
        case .planning: "Planning"
        case .unit: activeUnit.map { "Session \(unitNumber($0)): \($0.title)" } ?? "Session"
        case .breakTime: "Break"
        case .gap: nextUnit.map { "Next: session \(unitNumber($0)) at \(Self.time($0.plannedStart))" } ?? "Gap"
        case .paused: "Paused: \(activePause?.reason ?? "")"
        }
    }

    static func clock(_ seconds: TimeInterval) -> String {
        // Round down: `now` ticks once a second, so a fresh unit is up to 1 s longer than 50:00 against it.
        let total = min(max(Int(seconds.rounded(.down)), 0), 24 * 3600)
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    var estimateMultipliers: [UnitKind: EstimateMultiplier] {
        let since = Calendar.current.date(byAdding: .day, value: -60, to: Date()) ?? Date()
        return EstimateCalibrator.multipliers((try? app.store?.fetchUnits(since: since)) ?? [])
    }
}

@MainActor
final class PlanningWindowCloser: NSObject, NSWindowDelegate {
    static let shared = PlanningWindowCloser()
    var onClose: (@MainActor () -> Void)?

    func windowWillClose(_ notification: Notification) {
        let action = onClose
        onClose = nil
        action?()
    }
}

// MARK: - Global hotkey (Carbon; needs no Accessibility permission)

final class GlobalHotKey: @unchecked Sendable {
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    fileprivate let action: @Sendable () -> Void

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping @Sendable () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let context = Unmanaged.passUnretained(self).toOpaque()
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &spec, context, &handlerRef)
        guard installed == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x4244_5531), id: 1)
        let status = RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKeyRef)
        guard status == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            return nil
        }
    }

    deinit {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}
