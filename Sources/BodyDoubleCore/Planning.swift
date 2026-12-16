import Foundation

// R2: daily plans, work units, breaks, pauses and the day-state machine (spec §4, §6, §8).
// Everything here is deterministic and takes `now` explicitly so it can be tested with fixed clocks.

// MARK: - Models

public enum UnitKind: String, Codable, CaseIterable, Sendable {
    case deep
    case shallow
}

public enum UnitStatus: String, Codable, CaseIterable, Sendable {
    case planned
    case active
    case done
    case partial
    case notDone = "not_done"
    case skipped
    case missed

    public var isFinished: Bool {
        switch self {
        case .done, .partial, .notDone, .skipped, .missed: true
        case .planned, .active: false
        }
    }
}

public enum UnitCheckin: String, Codable, CaseIterable, Sendable {
    case done
    case partly
    case not

    public var status: UnitStatus {
        switch self {
        case .done: .done
        case .partly: .partial
        case .not: .notDone
        }
    }
}

public struct WorkUnit: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var planID: UUID
    public var position: Int
    public var title: String
    public var goal: String
    public var firstStep: String?
    public var kind: UnitKind
    public var plannedStart: Date
    public var plannedMinutes: Int
    public var breakMinutes: Int
    public var estimatedUnits: Double
    public var allowedApps: [String]
    public var status: UnitStatus
    public var calledAt: Date?
    public var actualStart: Date?
    public var actualEnd: Date?
    public var checkin: UnitCheckin?
    public var checkinNote: String?
    public var skipReason: String?
    public var extensionsUsed: Int
    public var calendarEventID: String?
    public var lastOnTaskContext: WorkContext?
    public var strikes: Int
    /// True for units started from the on-demand hotkey.
    public var adHoc: Bool

    public init(
        id: UUID = UUID(),
        planID: UUID,
        position: Int,
        title: String,
        goal: String,
        firstStep: String? = nil,
        kind: UnitKind = .deep,
        plannedStart: Date,
        plannedMinutes: Int,
        breakMinutes: Int,
        estimatedUnits: Double = 1,
        allowedApps: [String] = [],
        status: UnitStatus = .planned,
        calledAt: Date? = nil,
        actualStart: Date? = nil,
        actualEnd: Date? = nil,
        checkin: UnitCheckin? = nil,
        checkinNote: String? = nil,
        skipReason: String? = nil,
        extensionsUsed: Int = 0,
        calendarEventID: String? = nil,
        lastOnTaskContext: WorkContext? = nil,
        strikes: Int = 0,
        adHoc: Bool = false
    ) {
        self.id = id
        self.planID = planID
        self.position = position
        self.title = title
        self.goal = goal
        self.firstStep = firstStep
        self.kind = kind
        self.plannedStart = plannedStart
        self.plannedMinutes = plannedMinutes
        self.breakMinutes = breakMinutes
        self.estimatedUnits = estimatedUnits
        self.allowedApps = allowedApps
        self.status = status
        self.calledAt = calledAt
        self.actualStart = actualStart
        self.actualEnd = actualEnd
        self.checkin = checkin
        self.checkinNote = checkinNote
        self.skipReason = skipReason
        self.extensionsUsed = extensionsUsed
        self.calendarEventID = calendarEventID
        self.lastOnTaskContext = lastOnTaskContext
        self.strikes = strikes
        self.adHoc = adHoc
    }

    public var plannedEnd: Date { plannedStart.addingTimeInterval(TimeInterval(plannedMinutes * 60)) }

    /// When the active unit should end: actual start plus planned length (extensions included).
    public var dueEnd: Date {
        (actualStart ?? plannedStart).addingTimeInterval(TimeInterval(plannedMinutes * 60))
    }

    public var goalContext: GoalContext? {
        try? GoalContext(
            id: id,
            localDate: "",
            primaryGoal: goal.isEmpty ? title : goal,
            secondaryGoals: firstStep.map { [$0] } ?? []
        )
    }
}

public struct DailyPlan: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var localDate: String
    public var brainDump: String
    public var createdAt: Date
    public var committedAt: Date?
    public var endedAt: Date?
    public var endReason: String?
    /// "No work today": the planning prompt stops asking.
    public var noWork: Bool

    public init(
        id: UUID = UUID(),
        localDate: String,
        brainDump: String = "",
        createdAt: Date,
        committedAt: Date? = nil,
        endedAt: Date? = nil,
        endReason: String? = nil,
        noWork: Bool = false
    ) {
        self.id = id
        self.localDate = localDate
        self.brainDump = brainDump
        self.createdAt = createdAt
        self.committedAt = committedAt
        self.endedAt = endedAt
        self.endReason = endReason
        self.noWork = noWork
    }
}

public struct BreakRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var unitID: UUID
    public var startedAt: Date
    public var plannedEnd: Date
    public var endedAt: Date?
    public var endedEarly: Bool
    public var dmExceptions: Int
    public var extensionReason: String?

    public init(
        id: UUID = UUID(),
        unitID: UUID,
        startedAt: Date,
        plannedEnd: Date,
        endedAt: Date? = nil,
        endedEarly: Bool = false,
        dmExceptions: Int = 0,
        extensionReason: String? = nil
    ) {
        self.id = id
        self.unitID = unitID
        self.startedAt = startedAt
        self.plannedEnd = plannedEnd
        self.endedAt = endedAt
        self.endedEarly = endedEarly
        self.dmExceptions = dmExceptions
        self.extensionReason = extensionReason
    }

    public func isOpen(at now: Date) -> Bool { endedAt == nil && startedAt <= now }
}

public struct PauseRecord: Codable, Equatable, Sendable, Identifiable {
    public static let maximumMinutes = 30

    public var id: UUID
    public var startedAt: Date
    public var plannedEnd: Date
    public var endedAt: Date?
    public var reason: String

    public init(id: UUID = UUID(), startedAt: Date, minutes: Int, reason: String, endedAt: Date? = nil) throws {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PlanningError.pauseNeedsReason }
        self.id = id
        self.startedAt = startedAt
        self.plannedEnd = startedAt.addingTimeInterval(TimeInterval(min(max(minutes, 1), Self.maximumMinutes) * 60))
        self.endedAt = endedAt
        self.reason = String(trimmed.prefix(200))
    }

    public func isActive(at now: Date) -> Bool { endedAt == nil && now >= startedAt && now < plannedEnd }
}

public struct DayStateLogEntry: Codable, Equatable, Sendable {
    public var id: UUID
    public var at: Date
    public var state: DayState
    public var reason: String

    public init(id: UUID = UUID(), at: Date, state: DayState, reason: String) {
        self.id = id
        self.at = at
        self.state = state
        self.reason = reason
    }
}

public enum PlanningError: Error, Equatable, Sendable {
    case pauseNeedsReason
    case skipNeedsReason
    case dailyCapReached(Int)
    case extensionLimitReached
    case breakExtensionNeedsReason
}

// MARK: - Settings

public struct PlanningSettings: Codable, Equatable, Sendable {
    public var deepMinutes: Int
    public var deepBreakMinutes: Int
    public var shallowMinutes: Int
    public var shallowBreakMinutes: Int
    /// Not a user setting any more: only a bound on how many sessions a plan can hold.
    public static let sessionLimit = 24
    public var maxUnitsPerDay: Int
    public var dayStart: TimeOfDay
    public var dayEnd: TimeOfDay
    public var callEscalationSeconds: TimeInterval
    public var callAutoStartSeconds: TimeInterval
    public var extendMinutes: Int
    public var pushMinutes: Int
    public var dmExceptionSeconds: TimeInterval
    public var planningTimerSeconds: TimeInterval
    public var planningRepromptSeconds: TimeInterval
    /// Developer mode: 2-minute units and 1-minute breaks for end-to-end testing (spec §19).
    public var shortenedForTesting: Bool

    public init(
        deepMinutes: Int = 50,
        deepBreakMinutes: Int = 10,
        shallowMinutes: Int = 25,
        shallowBreakMinutes: Int = 5,
        maxUnitsPerDay: Int = PlanningSettings.sessionLimit,
        dayStart: TimeOfDay = TimeOfDay(hour: 6, minute: 0),
        dayEnd: TimeOfDay = TimeOfDay(hour: 22, minute: 0),
        callEscalationSeconds: TimeInterval = 120,
        callAutoStartSeconds: TimeInterval = 300,
        extendMinutes: Int = 10,
        pushMinutes: Int = 15,
        dmExceptionSeconds: TimeInterval = 120,
        planningTimerSeconds: TimeInterval = 300,
        planningRepromptSeconds: TimeInterval = 20 * 60,
        shortenedForTesting: Bool = false
    ) {
        self.deepMinutes = deepMinutes
        self.deepBreakMinutes = deepBreakMinutes
        self.shallowMinutes = shallowMinutes
        self.shallowBreakMinutes = shallowBreakMinutes
        self.maxUnitsPerDay = maxUnitsPerDay
        self.dayStart = dayStart
        self.dayEnd = dayEnd
        self.callEscalationSeconds = callEscalationSeconds
        self.callAutoStartSeconds = callAutoStartSeconds
        self.extendMinutes = extendMinutes
        self.pushMinutes = pushMinutes
        self.dmExceptionSeconds = dmExceptionSeconds
        self.planningTimerSeconds = planningTimerSeconds
        self.planningRepromptSeconds = planningRepromptSeconds
        self.shortenedForTesting = shortenedForTesting
    }

    /// The settings actually in force: developer mode shrinks every duration.
    public var effective: PlanningSettings {
        guard shortenedForTesting else { return self }
        var copy = self
        copy.deepMinutes = 2
        copy.deepBreakMinutes = 1
        copy.shallowMinutes = 1
        copy.shallowBreakMinutes = 1
        copy.callEscalationSeconds = 20
        copy.callAutoStartSeconds = 40
        copy.extendMinutes = 1
        copy.pushMinutes = 1
        copy.dmExceptionSeconds = 20
        return copy
    }

    public func minutes(for kind: UnitKind) -> Int {
        let e = effective
        return kind == .deep ? e.deepMinutes : e.shallowMinutes
    }

    public func breakMinutes(for kind: UnitKind) -> Int {
        let e = effective
        return kind == .deep ? e.deepBreakMinutes : e.shallowBreakMinutes
    }
}

// MARK: - Plan packing (spec §6.2 step 5)

public struct BusyInterval: Codable, Equatable, Sendable {
    public var start: Date
    public var end: Date
    public var title: String

    public init(start: Date, end: Date, title: String = "") {
        self.start = start
        self.end = end
        self.title = title
    }
}

public struct PackResult: Equatable, Sendable {
    public var units: [WorkUnit]
    /// Units that did not fit before the end of the day; they keep their order and are scheduled after it.
    public var overflow: [UUID]
}

public enum PlanPacker {
    /// Assigns `plannedStart` to each unit in order, starting at `from`, so that a unit and its
    /// break never overlap a busy interval. Units that run past `dayEnd` are listed in `overflow`.
    public static func pack(_ units: [WorkUnit], from: Date, busy: [BusyInterval], dayEnd: Date?) -> PackResult {
        let busy = busy.filter { $0.end > from }.sorted { $0.start < $1.start }
        var cursor = from
        var packed: [WorkUnit] = []
        var overflow: [UUID] = []
        for (offset, original) in units.enumerated() {
            var unit = original
            unit.position = offset
            let length = TimeInterval((unit.plannedMinutes + unit.breakMinutes) * 60)
            var moved = true
            while moved {
                moved = false
                for interval in busy where interval.start < cursor.addingTimeInterval(length) && interval.end > cursor {
                    cursor = interval.end
                    moved = true
                }
            }
            unit.plannedStart = cursor
            if let dayEnd, unit.plannedEnd > dayEnd { overflow.append(unit.id) }
            cursor = cursor.addingTimeInterval(length)
            packed.append(unit)
        }
        return PackResult(units: packed, overflow: overflow)
    }

    /// Re-flows the remaining planned units from `now`, keeping finished and active units in place.
    public static func reflow(_ units: [WorkUnit], now: Date, busy: [BusyInterval], dayEnd: Date?) -> [WorkUnit] {
        let ordered = units.sorted { $0.position < $1.position }
        let fixed = ordered.filter { $0.status != .planned }
        let active = fixed.first { $0.status == .active }
        let activeEnd = active.map { $0.dueEnd.addingTimeInterval(TimeInterval($0.breakMinutes * 60)) }
        let start = max(now, activeEnd ?? now)
        let remaining = ordered.filter { $0.status == .planned }
        var packed = pack(remaining, from: start, busy: busy, dayEnd: dayEnd).units
        let base = fixed.count
        for index in packed.indices { packed[index].position = base + index }
        var result = fixed
        for (index, var unit) in result.enumerated() { unit.position = index; result[index] = unit }
        return result + packed
    }
}

// MARK: - Day-state machine (spec §4.1)

public struct DaySnapshot: Equatable, Sendable {
    public var plan: DailyPlan?
    public var units: [WorkUnit]
    public var activeBreak: BreakRecord?
    public var activePause: PauseRecord?
    public var planningOpen: Bool

    public init(plan: DailyPlan?, units: [WorkUnit], activeBreak: BreakRecord? = nil, activePause: PauseRecord? = nil, planningOpen: Bool = false) {
        self.plan = plan
        self.units = units
        self.activeBreak = activeBreak
        self.activePause = activePause
        self.planningOpen = planningOpen
    }

    public var activeUnit: WorkUnit? { units.first { $0.status == .active } }

    public var nextPlannedUnit: WorkUnit? {
        units.filter { $0.status == .planned }.min { $0.plannedStart < $1.plannedStart }
    }

    /// The working day runs from the first unit's start (or commit, if earlier) to the end of the
    /// last unit's break, unless the plan ended early.
    public func workingDay() -> DateInterval? {
        guard let plan, let committedAt = plan.committedAt, plan.endedAt == nil, !plan.noWork else { return nil }
        let counted = units.filter { $0.status != .skipped && $0.status != .missed }
        guard let firstStart = counted.map({ $0.actualStart ?? $0.plannedStart }).min() else { return nil }
        let start = min(firstStart, committedAt)
        let ends = counted.map { unit -> Date in
            let end = unit.status == .active ? unit.dueEnd : (unit.actualEnd ?? unit.plannedEnd)
            return end.addingTimeInterval(TimeInterval(unit.breakMinutes * 60))
        }
        guard let end = ends.max(), end > start else { return nil }
        return DateInterval(start: start, end: end)
    }
}

public enum DayStateMachine {
    public static func state(_ snapshot: DaySnapshot, now: Date) -> DayState {
        if let pause = snapshot.activePause, pause.isActive(at: now) { return .paused }
        if snapshot.activeUnit != nil { return .unit }
        if let activeBreak = snapshot.activeBreak, activeBreak.isOpen(at: now) { return .breakTime }
        if snapshot.planningOpen { return .planning }
        if let day = snapshot.workingDay(), day.contains(now) { return .gap }
        return .off
    }

    public static func workingDayEnd(_ snapshot: DaySnapshot) -> Date? {
        snapshot.workingDay()?.end
    }
}

// MARK: - Unit lifecycle (spec §4.3)

public enum LifecycleEvent: Equatable, Sendable {
    /// The unit's start time has arrived: the buddy calls it.
    case call(UUID)
    /// Called, ignored for the escalation delay: show a persistent card.
    case escalateCall(UUID)
    /// Called and ignored until the auto-start delay: start it.
    case autoStart(UUID)
    /// The active session reached its planned length: nudge once. It keeps going until ended.
    case requestCheckin(UUID)
    /// The break reached its planned end: call the next unit.
    case breakOver(UUID)
    case pauseOver(UUID)
    /// The unit's whole slot passed without being called (app was off): reschedule it.
    case missed(UUID)
}

public struct LifecycleMemory: Equatable, Sendable {
    public var escalated: Set<UUID> = []
    public var checkinRequested: Set<UUID> = []
    public init() {}
}

public enum UnitLifecycle {
    /// Events due at `now`. `memory` stops repeated escalation and check-in prompts.
    public static func events(_ snapshot: DaySnapshot, now: Date, settings: PlanningSettings, memory: LifecycleMemory) -> [LifecycleEvent] {
        let s = settings.effective
        var events: [LifecycleEvent] = []
        if let pause = snapshot.activePause, pause.endedAt == nil, now >= pause.plannedEnd {
            events.append(.pauseOver(pause.id))
        }
        if let pause = snapshot.activePause, pause.isActive(at: now) { return events }

        if let active = snapshot.activeUnit {
            if now >= active.dueEnd, !memory.checkinRequested.contains(active.id) {
                events.append(.requestCheckin(active.id))
            }
            return events
        }
        if let activeBreak = snapshot.activeBreak, activeBreak.endedAt == nil {
            if now >= activeBreak.plannedEnd { events.append(.breakOver(activeBreak.id)) }
            return events
        }
        guard snapshot.plan?.committedAt != nil, snapshot.plan?.endedAt == nil else { return events }

        for unit in snapshot.units.sorted(by: { $0.plannedStart < $1.plannedStart }) where unit.status == .planned {
            if let called = unit.calledAt {
                let waited = now.timeIntervalSince(called)
                if waited >= s.callAutoStartSeconds {
                    events.append(.autoStart(unit.id))
                } else if waited >= s.callEscalationSeconds, !memory.escalated.contains(unit.id) {
                    events.append(.escalateCall(unit.id))
                }
                break
            }
            if now >= unit.plannedEnd {
                events.append(.missed(unit.id))
                continue
            }
            if now >= unit.plannedStart {
                events.append(.call(unit.id))
            }
            break
        }
        return events
    }

    public static func start(_ unit: WorkUnit, now: Date) -> WorkUnit {
        var unit = unit
        unit.status = .active
        unit.actualStart = now
        unit.calledAt = unit.calledAt ?? now
        return unit
    }

    public static func checkIn(_ unit: WorkUnit, result: UnitCheckin, note: String?, now: Date) -> WorkUnit {
        var unit = unit
        unit.checkin = result
        unit.status = result.status
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        unit.checkinNote = trimmed?.isEmpty == false ? String(trimmed!.prefix(300)) : nil
        unit.actualEnd = now
        return unit
    }

    public static func extend(_ unit: WorkUnit, settings: PlanningSettings) throws -> WorkUnit {
        guard unit.extensionsUsed < 2 else { throw PlanningError.extensionLimitReached }
        var unit = unit
        unit.extensionsUsed += 1
        unit.plannedMinutes += settings.effective.extendMinutes
        return unit
    }

    public static func skip(_ unit: WorkUnit, reason: String) throws -> WorkUnit {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PlanningError.skipNeedsReason }
        var unit = unit
        unit.status = .skipped
        unit.skipReason = String(trimmed.prefix(200))
        return unit
    }

    /// Push moves this unit (and anything after it) later.
    public static func push(_ units: [WorkUnit], id: UUID, minutes: Int, now: Date, busy: [BusyInterval], dayEnd: Date?) -> [WorkUnit] {
        guard let target = units.first(where: { $0.id == id }) else { return units }
        let pushedStart = max(target.plannedStart, now).addingTimeInterval(TimeInterval(minutes * 60))
        let ordered = units.sorted { $0.position < $1.position }
        let before = ordered.filter { $0.position < target.position || $0.status != .planned }
        var after = ordered.filter { $0.position >= target.position && $0.status == .planned }
        if let index = after.firstIndex(where: { $0.id == id }) { after[index].calledAt = nil }
        let packed = PlanPacker.pack(after, from: pushedStart, busy: busy, dayEnd: dayEnd).units
        var result = before
        for (index, var unit) in packed.enumerated() {
            unit.position = before.count + index
            result.append(unit)
        }
        return result
    }

    public static func makeBreak(after unit: WorkUnit, now: Date) -> BreakRecord {
        BreakRecord(unitID: unit.id, startedAt: now, plannedEnd: now.addingTimeInterval(TimeInterval(max(unit.breakMinutes, 1) * 60)))
    }

    /// Breaks may end early freely but are extended only with a typed reason (spec §8).
    public static func extendBreak(_ record: BreakRecord, minutes: Int, reason: String) throws -> BreakRecord {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw PlanningError.breakExtensionNeedsReason }
        var record = record
        record.plannedEnd = record.plannedEnd.addingTimeInterval(TimeInterval(minutes * 60))
        record.extensionReason = String(trimmed.prefix(200))
        return record
    }

    public static func adHocUnit(goal: String, planID: UUID, position: Int, now: Date, settings: PlanningSettings) -> WorkUnit {
        let trimmed = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        var unit = WorkUnit(
            planID: planID,
            position: position,
            title: String(trimmed.prefix(60)),
            goal: trimmed,
            kind: .deep,
            plannedStart: now,
            plannedMinutes: settings.minutes(for: .deep),
            breakMinutes: settings.breakMinutes(for: .deep),
            adHoc: true
        )
        unit = start(unit, now: now)
        return unit
    }
}

// MARK: - Break DM exception (spec §8)

public enum BreakPolicy {
    public static let defaultMessagingBundleIDs = ["com.tencent.xinWeChat", "com.facebook.archon", "com.facebook.Messenger"]

    /// During a break, outside the DM exception, every foreground app brings the overlay back.
    /// Inside the exception only messaging apps (and Vivaldi on a messaging domain) are allowed.
    public static func isAllowedDuringDMException(bundleID: String, domain: String?, messagingBundleIDs: [String], messagingDomains: [String]) -> Bool {
        let id = bundleID.lowercased()
        if messagingBundleIDs.contains(where: { $0.lowercased() == id }) { return true }
        if FeedBlockingDefaults.isVivaldi(id), let domain = domain?.lowercased() {
            return messagingDomains.contains { domain == $0.lowercased() || domain.hasSuffix("." + $0.lowercased()) }
                || domain == "facebook.com" || domain.hasSuffix(".facebook.com")
        }
        return false
    }
}

// MARK: - Estimate calibration (spec §6.3)

public struct EstimateMultiplier: Equatable, Sendable {
    public var kind: UnitKind
    public var multiplier: Double
    public var sampleCount: Int

    public var isReady: Bool { sampleCount >= EstimateCalibrator.minimumSamples }
}

public enum EstimateCalibrator {
    public static let minimumSamples = 10

    /// Actual effort per unit = consumed units (actual length / planned length) scaled up for
    /// work that was not finished: done × 1, partly × 1.5, not × 2.
    public static func multipliers(_ units: [WorkUnit]) -> [UnitKind: EstimateMultiplier] {
        var result: [UnitKind: EstimateMultiplier] = [:]
        for kind in UnitKind.allCases {
            let finished = units.filter { $0.kind == kind && $0.checkin != nil && $0.actualStart != nil && $0.actualEnd != nil && !$0.adHoc }
            var estimated = 0.0
            var actual = 0.0
            for unit in finished {
                let base = Double(unit.plannedMinutes - unit.extensionsUsed * 10)
                let length = max(base, 1)
                let consumed = unit.actualEnd!.timeIntervalSince(unit.actualStart!) / 60 / length
                let factor: Double = switch unit.checkin! { case .done: 1; case .partly: 1.5; case .not: 2 }
                estimated += unit.estimatedUnits
                actual += max(consumed, 0.25) * factor * unit.estimatedUnits
            }
            let multiplier = estimated > 0 ? actual / estimated : 1
            result[kind] = EstimateMultiplier(kind: kind, multiplier: (multiplier * 100).rounded() / 100, sampleCount: finished.count)
        }
        return result
    }
}

// MARK: - Planning trigger (spec §6.1)

public enum PlanningTrigger {
    /// Opens planning on the first unlock/wake after `dayStart` when today has no plan,
    /// and re-asks every `repromptSeconds` after a dismissal.
    public static func shouldPrompt(
        now: Date,
        todayPlan: DailyPlan?,
        dayStart: TimeOfDay,
        lastPromptAt: Date?,
        repromptSeconds: TimeInterval,
        calendar: Calendar = .current
    ) -> Bool {
        if let plan = todayPlan, plan.committedAt != nil || plan.noWork { return false }
        let components = calendar.dateComponents([.hour, .minute], from: now)
        let minutes = (components.hour ?? 0) * 60 + (components.minute ?? 0)
        guard minutes >= dayStart.hour * 60 + dayStart.minute else { return false }
        guard let lastPromptAt, calendar.isDate(lastPromptAt, inSameDayAs: now) else { return true }
        return now.timeIntervalSince(lastPromptAt) >= repromptSeconds
    }
}

public enum LocalDate {
    public static func string(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

// MARK: - Buddy states (spec §9.1)

public enum BuddyMood: String, Codable, CaseIterable, Sendable {
    case working
    case watching
    case noticed
    case cheering
    case onBreak = "break"
    case calling
    case sleeping
}

// MARK: - Timelapse markers (spec §11)

public enum TimelapseMarkerKind: String, Codable, Sendable {
    case strike
    case returned = "return"
}
