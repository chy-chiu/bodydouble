import Foundation
import Testing
@testable import BodyDoubleCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func minutes(_ m: Double) -> TimeInterval { m * 60 }

private func tempDB() -> URL {
    URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-plan-\(UUID().uuidString).sqlite")
}

private func unit(_ position: Int, plan: UUID, start: Date = t0, minutes: Int = 50, breakMinutes: Int = 10, kind: UnitKind = .deep, status: UnitStatus = .planned) -> WorkUnit {
    WorkUnit(planID: plan, position: position, title: "Unit \(position)", goal: "Goal \(position)", kind: kind,
             plannedStart: start, plannedMinutes: minutes, breakMinutes: breakMinutes, status: status)
}

private func committedPlan() -> DailyPlan {
    DailyPlan(localDate: "2027-01-15", createdAt: t0, committedAt: t0)
}

// MARK: - Packing

@Test func packerPlacesUnitsBackToBackWithBreaks() {
    let plan = UUID()
    let result = PlanPacker.pack([unit(0, plan: plan), unit(1, plan: plan)], from: t0, busy: [], dayEnd: nil)
    #expect(result.units[0].plannedStart == t0)
    #expect(result.units[1].plannedStart == t0 + minutes(60))
    #expect(result.overflow.isEmpty)
}

@Test func packerMovesUnitsPastCalendarEvents() {
    let plan = UUID()
    let meeting = BusyInterval(start: t0 + minutes(30), end: t0 + minutes(90), title: "Standup")
    let result = PlanPacker.pack([unit(0, plan: plan), unit(1, plan: plan, minutes: 25, breakMinutes: 5)], from: t0, busy: [meeting], dayEnd: nil)
    #expect(result.units[0].plannedStart == t0 + minutes(90))
    #expect(result.units[1].plannedStart == t0 + minutes(150))
}

@Test func packerFitsShortUnitBeforeMeetingAndReportsOverflow() {
    let plan = UUID()
    let meeting = BusyInterval(start: t0 + minutes(30), end: t0 + minutes(60))
    let result = PlanPacker.pack(
        [unit(0, plan: plan, minutes: 25, breakMinutes: 5), unit(1, plan: plan)],
        from: t0, busy: [meeting], dayEnd: t0 + minutes(100)
    )
    #expect(result.units[0].plannedStart == t0)
    #expect(result.units[1].plannedStart == t0 + minutes(60))
    #expect(result.overflow == [result.units[1].id])
}

@Test func reflowKeepsFinishedUnitsAndRepacksTheRest() {
    let plan = UUID()
    var done = unit(0, plan: plan, status: .done)
    done.actualStart = t0
    done.actualEnd = t0 + minutes(50)
    let later = unit(1, plan: plan, start: t0 + minutes(60))
    let result = PlanPacker.reflow([done, later], now: t0 + minutes(200), busy: [], dayEnd: nil)
    #expect(result[0].status == .done)
    #expect(result[0].plannedStart == t0)
    #expect(result[1].plannedStart == t0 + minutes(200))
    #expect(result[1].position == 1)
}

// MARK: - Day-state machine

@Test func dayStateFollowsPlanUnitsBreaksAndPauses() throws {
    let plan = committedPlan()
    let first = unit(0, plan: plan.id, start: t0 + minutes(10))
    var snapshot = DaySnapshot(plan: plan, units: [first])
    #expect(DayStateMachine.state(snapshot, now: t0 + minutes(5)) == .gap)
    #expect(DayStateMachine.state(snapshot, now: t0 + minutes(200)) == .off)

    snapshot.units[0] = UnitLifecycle.start(first, now: t0 + minutes(10))
    #expect(DayStateMachine.state(snapshot, now: t0 + minutes(20)) == .unit)

    snapshot.units[0] = UnitLifecycle.checkIn(snapshot.units[0], result: .done, note: nil, now: t0 + minutes(60))
    snapshot.activeBreak = UnitLifecycle.makeBreak(after: snapshot.units[0], now: t0 + minutes(60))
    #expect(DayStateMachine.state(snapshot, now: t0 + minutes(65)) == .breakTime)

    snapshot.activePause = try PauseRecord(startedAt: t0 + minutes(66), minutes: 10, reason: "doctor call")
    #expect(DayStateMachine.state(snapshot, now: t0 + minutes(67)) == .paused)
}

@Test func noPlanOrNoWorkMeansOff() {
    #expect(DayStateMachine.state(DaySnapshot(plan: nil, units: []), now: t0) == .off)
    var plan = committedPlan()
    plan.noWork = true
    #expect(DayStateMachine.state(DaySnapshot(plan: plan, units: [unit(0, plan: plan.id)]), now: t0) == .off)
    #expect(DayStateMachine.state(DaySnapshot(plan: nil, units: [], planningOpen: true), now: t0) == .planning)
}

@Test func endedDayIsOffEvenWithUnitsLeft() {
    var plan = committedPlan()
    plan.endedAt = t0 + minutes(1)
    #expect(DayStateMachine.state(DaySnapshot(plan: plan, units: [unit(0, plan: plan.id, start: t0 + minutes(5))]), now: t0 + minutes(10)) == .off)
}

@Test func pauseRequiresReasonAndIsCappedAt30Minutes() throws {
    #expect(throws: PlanningError.pauseNeedsReason) { try PauseRecord(startedAt: t0, minutes: 10, reason: "  ") }
    let pause = try PauseRecord(startedAt: t0, minutes: 90, reason: "call")
    #expect(pause.plannedEnd == t0 + minutes(30))
    #expect(pause.isActive(at: t0 + minutes(29)))
    #expect(!pause.isActive(at: t0 + minutes(30)))
}

// MARK: - Lifecycle

@Test func lifecycleCallsEscalatesThenAutoStarts() {
    let plan = committedPlan()
    var first = unit(0, plan: plan.id, start: t0)
    let settings = PlanningSettings()
    var snapshot = DaySnapshot(plan: plan, units: [first])
    #expect(UnitLifecycle.events(snapshot, now: t0 - 1, settings: settings, memory: LifecycleMemory()).isEmpty)
    #expect(UnitLifecycle.events(snapshot, now: t0 + 1, settings: settings, memory: LifecycleMemory()) == [.call(first.id)])

    first.calledAt = t0
    snapshot.units = [first]
    #expect(UnitLifecycle.events(snapshot, now: t0 + 60, settings: settings, memory: LifecycleMemory()).isEmpty)
    #expect(UnitLifecycle.events(snapshot, now: t0 + 121, settings: settings, memory: LifecycleMemory()) == [.escalateCall(first.id)])
    var memory = LifecycleMemory()
    memory.escalated.insert(first.id)
    #expect(UnitLifecycle.events(snapshot, now: t0 + 200, settings: settings, memory: memory).isEmpty)
    #expect(UnitLifecycle.events(snapshot, now: t0 + 301, settings: settings, memory: memory) == [.autoStart(first.id)])
}

@Test func lifecycleRequestsCheckinOnceAtUnitEnd() {
    let plan = committedPlan()
    let active = UnitLifecycle.start(unit(0, plan: plan.id), now: t0)
    let snapshot = DaySnapshot(plan: plan, units: [active])
    let settings = PlanningSettings()
    #expect(UnitLifecycle.events(snapshot, now: t0 + minutes(49), settings: settings, memory: LifecycleMemory()).isEmpty)
    #expect(UnitLifecycle.events(snapshot, now: t0 + minutes(50), settings: settings, memory: LifecycleMemory()) == [.requestCheckin(active.id)])
    var memory = LifecycleMemory()
    memory.checkinRequested.insert(active.id)
    #expect(UnitLifecycle.events(snapshot, now: t0 + minutes(51), settings: settings, memory: memory).isEmpty)
}

@Test func lifecycleEndsBreaksAndPauses() throws {
    let plan = committedPlan()
    let done = UnitLifecycle.checkIn(UnitLifecycle.start(unit(0, plan: plan.id), now: t0), result: .partly, note: " ", now: t0 + minutes(50))
    #expect(done.status == .partial)
    #expect(done.checkinNote == nil)
    let rest = UnitLifecycle.makeBreak(after: done, now: t0 + minutes(50))
    let snapshot = DaySnapshot(plan: plan, units: [done], activeBreak: rest)
    #expect(UnitLifecycle.events(snapshot, now: t0 + minutes(60), settings: PlanningSettings(), memory: LifecycleMemory()) == [.breakOver(rest.id)])

    let pause = try PauseRecord(startedAt: t0, minutes: 5, reason: "x")
    let paused = DaySnapshot(plan: plan, units: [], activePause: pause)
    #expect(UnitLifecycle.events(paused, now: t0 + minutes(5), settings: PlanningSettings(), memory: LifecycleMemory()) == [.pauseOver(pause.id)])
}

@Test func lifecycleReportsMissedUnitsFromAnEarlierSession() {
    let plan = committedPlan()
    let old = unit(0, plan: plan.id, start: t0)
    let next = unit(1, plan: plan.id, start: t0 + minutes(60))
    let events = UnitLifecycle.events(DaySnapshot(plan: plan, units: [old, next]), now: t0 + minutes(70), settings: PlanningSettings(), memory: LifecycleMemory())
    #expect(events == [.missed(old.id), .call(next.id)])
}

@Test func extendSkipAndBreakExtensionRules() throws {
    let settings = PlanningSettings()
    var active = UnitLifecycle.start(unit(0, plan: UUID()), now: t0)
    active = try UnitLifecycle.extend(active, settings: settings)
    active = try UnitLifecycle.extend(active, settings: settings)
    #expect(active.plannedMinutes == 70)
    #expect(throws: PlanningError.extensionLimitReached) { try UnitLifecycle.extend(active, settings: settings) }

    #expect(throws: PlanningError.skipNeedsReason) { try UnitLifecycle.skip(unit(1, plan: UUID()), reason: "") }
    #expect(try UnitLifecycle.skip(unit(1, plan: UUID()), reason: "sick").status == .skipped)

    let rest = UnitLifecycle.makeBreak(after: active, now: t0)
    #expect(throws: PlanningError.breakExtensionNeedsReason) { try UnitLifecycle.extendBreak(rest, minutes: 5, reason: "") }
    #expect(try UnitLifecycle.extendBreak(rest, minutes: 5, reason: "kettle").plannedEnd == rest.plannedEnd + minutes(5))
}

@Test func pushMovesUnitAndFollowersLater() {
    let plan = UUID()
    var first = unit(0, plan: plan, start: t0)
    first.calledAt = t0
    let second = unit(1, plan: plan, start: t0 + minutes(60))
    let pushed = UnitLifecycle.push([first, second], id: first.id, minutes: 15, now: t0 + 30, busy: [], dayEnd: nil)
    #expect(pushed[0].plannedStart == t0 + 30 + minutes(15))
    #expect(pushed[0].calledAt == nil)
    #expect(pushed[1].plannedStart == pushed[0].plannedStart + minutes(60))
}

@Test func adHocUnitStartsImmediatelyWithDeepDefaults() {
    let adHoc = UnitLifecycle.adHocUnit(goal: "  Fix the login bug ", planID: UUID(), position: 0, now: t0, settings: PlanningSettings())
    #expect(adHoc.status == .active)
    #expect(adHoc.goal == "Fix the login bug")
    #expect(adHoc.plannedMinutes == 50)
    #expect(adHoc.adHoc)
}

@Test func developerModeShortensDurations() {
    var settings = PlanningSettings()
    settings.shortenedForTesting = true
    #expect(settings.minutes(for: .deep) == 2)
    #expect(settings.breakMinutes(for: .deep) == 1)
    #expect(settings.effective.callAutoStartSeconds == 40)
}

// MARK: - Breaks

@Test func dmExceptionAllowsOnlyMessaging() {
    let ids = BreakPolicy.defaultMessagingBundleIDs
    #expect(BreakPolicy.isAllowedDuringDMException(bundleID: "com.tencent.xinWeChat", domain: nil, messagingBundleIDs: ids, messagingDomains: ["messenger.com"]))
    #expect(BreakPolicy.isAllowedDuringDMException(bundleID: "com.vivaldi.Vivaldi", domain: "www.messenger.com", messagingBundleIDs: ids, messagingDomains: ["messenger.com"]))
    #expect(!BreakPolicy.isAllowedDuringDMException(bundleID: "com.vivaldi.Vivaldi", domain: "reddit.com", messagingBundleIDs: ids, messagingDomains: ["messenger.com"]))
    #expect(!BreakPolicy.isAllowedDuringDMException(bundleID: "com.apple.Terminal", domain: nil, messagingBundleIDs: ids, messagingDomains: ["messenger.com"]))
}

// MARK: - Calibration and trigger

@Test func calibrationNeedsTenUnitsAndScalesForUnfinishedWork() {
    let plan = UUID()
    var units: [WorkUnit] = []
    for index in 0..<10 {
        var u = UnitLifecycle.start(unit(index, plan: plan), now: t0)
        u = UnitLifecycle.checkIn(u, result: index < 6 ? .done : .partly, note: nil, now: t0 + minutes(50))
        units.append(u)
    }
    let result = EstimateCalibrator.multipliers(units)
    #expect(result[.deep]?.sampleCount == 10)
    #expect(result[.deep]?.isReady == true)
    #expect(result[.deep]?.multiplier == 1.2)
    #expect(result[.shallow]?.isReady == false)
}

@Test func planningTriggerRespectsDayStartAndReprompt() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let morning = calendar.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 7))!
    let early = calendar.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 5))!
    let dayStart = TimeOfDay(hour: 6, minute: 0)
    #expect(!PlanningTrigger.shouldPrompt(now: early, todayPlan: nil, dayStart: dayStart, lastPromptAt: nil, repromptSeconds: 1200, calendar: calendar))
    #expect(PlanningTrigger.shouldPrompt(now: morning, todayPlan: nil, dayStart: dayStart, lastPromptAt: nil, repromptSeconds: 1200, calendar: calendar))
    #expect(!PlanningTrigger.shouldPrompt(now: morning, todayPlan: nil, dayStart: dayStart, lastPromptAt: morning - 600, repromptSeconds: 1200, calendar: calendar))
    #expect(PlanningTrigger.shouldPrompt(now: morning, todayPlan: nil, dayStart: dayStart, lastPromptAt: morning - 1300, repromptSeconds: 1200, calendar: calendar))
    let noWork = DailyPlan(localDate: "2027-01-15", createdAt: morning, noWork: true)
    #expect(!PlanningTrigger.shouldPrompt(now: morning, todayPlan: noWork, dayStart: dayStart, lastPromptAt: nil, repromptSeconds: 1200, calendar: calendar))
}

// MARK: - Store

@Test func storeRoundTripsDayModel() throws {
    let store = try SQLiteStore(url: tempDB())
    let plan = DailyPlan(localDate: "2027-01-15", brainDump: "paper, email", createdAt: t0, committedAt: t0)
    try store.save(plan: plan)
    var first = unit(0, plan: plan.id, start: t0)
    first.allowedApps = ["com.google.Chrome"]
    first.lastOnTaskContext = WorkContext(appBundleID: "com.apple.dt.Xcode", appName: "Xcode", processID: 1, at: t0, onTask: true)
    try store.save(units: [first, unit(1, plan: plan.id, start: t0 + minutes(60))])
    #expect(try store.fetchPlan(localDate: "2027-01-15") == plan)
    #expect(try store.fetchUnits(planID: plan.id).count == 2)
    #expect(try store.fetchUnit(id: first.id) == first)

    first.status = .active
    try store.save(unit: first)
    #expect(try store.fetchUnit(id: first.id)?.status == .active)
    try store.deleteUnit(id: first.id)
    #expect(try store.fetchUnits(planID: plan.id).count == 1)

    let rest = BreakRecord(unitID: first.id, startedAt: t0, plannedEnd: t0 + minutes(10))
    try store.save(breakRecord: rest)
    #expect(try store.fetchBreaks(since: t0 - 1) == [rest])

    let pause = try PauseRecord(startedAt: t0, minutes: 10, reason: "call")
    try store.save(pause: pause)
    #expect(try store.fetchPauses(since: t0 - 1).first?.plannedEnd == pause.plannedEnd)
    #expect(try store.fetchPauses(since: t0 - 1).first?.reason == "call")

    try store.append(dayStateLog: DayStateLogEntry(at: t0, state: .breakTime, reason: "check-in"))
    #expect(try store.fetchDayStateLog(since: t0 - 1).map(\.state) == [.breakTime])

    try store.deleteAllUserData()
    #expect(try store.fetchPlan(localDate: "2027-01-15") == nil)
}

// MARK: - Planning model

@Test func planningValidatorCleansCapsAndFallsBack() {
    var settings = PlanningSettings()
    settings.maxUnitsPerDay = 2
    let proposal = PlanningProposal(
        units: [
            ProposedUnit(title: "**Methods** 2.1", goal: "Draft Methods 2.1: data collection, 3 paragraphs", firstStep: "Open paper.tex", kind: "deep", estimatedUnits: 1),
            ProposedUnit(title: "", goal: "", firstStep: "", kind: "deep", estimatedUnits: 1),
            ProposedUnit(title: "Email", goal: "Answer 5 emails", firstStep: "Open Mail", kind: "SHALLOW", estimatedUnits: 40),
            ProposedUnit(title: "Extra", goal: "Over the cap", firstStep: "", kind: "deep", estimatedUnits: 1)
        ],
        questions: ["a", "b", "c"]
    )
    let result = PlanningValidator.drafts(from: proposal, settings: settings)
    #expect(result.units.count == 2)
    #expect(result.units[0].title == "Methods 2.1")
    #expect(result.units[1].kind == .shallow)
    #expect(result.units[1].minutes == 25)
    #expect(result.units[1].estimatedUnits == 8)
    #expect(result.questions == ["a", "b"])

    let fallback = PlanningValidator.fallbackDrafts(brainDump: "- write intro\n2. answer email\n\n", settings: PlanningSettings())
    #expect(fallback.map(\.goal) == ["write intro", "answer email"])
    #expect(fallback[1].kind == .shallow)
}

@Test func draftBecomesUnitWithDefaultsAndAllowedApps() {
    let draft = DraftUnit(title: " Intro ", goal: " Write intro ", firstStep: "  ", kind: .shallow, minutes: 30, allowedApps: "com.google.Chrome, org.mozilla.firefox")
    let unit = draft.workUnit(planID: UUID(), position: 3, start: t0, settings: PlanningSettings())
    #expect(unit.title == "Intro")
    #expect(unit.firstStep == nil)
    #expect(unit.plannedMinutes == 30)
    #expect(unit.breakMinutes == 5)
    #expect(unit.allowedApps == ["com.google.Chrome", "org.mozilla.firefox"])
    #expect(DraftUnit(unit).allowedAppList == unit.allowedApps)
}

@Test func planningRequestUsesSnakeCaseKeys() throws {
    let request = PlanningRequest(brainDump: "x", calendarEvents: [], currentTime: "now", dayStart: "06:00", dayEnd: "22:00",
                                  maxUnits: 8, deepMinutes: 50, shallowMinutes: 25, estimateMultipliers: ["deep": 1.4])
    let json = PlanningPrompts.userMessage(request)
    #expect(json.contains("\"brain_dump\""))
    #expect(json.contains("\"estimate_multipliers\""))
    let schema = try JSONSerialization.jsonObject(with: Data(PlanningPrompts.schema.utf8)) as? [String: Any]
    #expect(schema?["required"] as? [String] == ["units", "questions"])
}

@Test func unitEventsAreRecognisedByURL() {
    let u = unit(0, plan: UUID())
    let url = UnitEventFormat.url(unitID: u.id)
    #expect(UnitEventFormat.unitID(from: url) == u.id)
    #expect(UnitEventFormat.unitID(from: URL(string: "https://example.com/unit/\(u.id)")) == nil)
    #expect(UnitEventFormat.title(u) == "🎯 Unit 0")
    #expect(UnitEventFormat.notes(u).contains("Goal: Goal 0"))
}
