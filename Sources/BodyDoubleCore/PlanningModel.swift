import Foundation

// Spec §6.2 step 3, §6.5 and §12.4: the planning model proposes units; the user edits and commits.
// Model output is a proposal only. Nothing is scheduled or written until the user commits.

public struct PlanningCalendarEvent: Codable, Equatable, Sendable {
    public var title: String
    public var start: String
    public var end: String

    public init(title: String, start: String, end: String) {
        self.title = title
        self.start = start
        self.end = end
    }
}

public struct PlanningRemainingUnit: Codable, Equatable, Sendable {
    public var title: String
    public var goal: String
    public var firstStep: String?
    public var kind: UnitKind
    public var estimatedUnits: Double
    public var status: UnitStatus
    public var checkin: UnitCheckin?
    public var checkinNote: String?

    public init(_ unit: WorkUnit) {
        title = unit.title
        goal = unit.goal
        firstStep = unit.firstStep
        kind = unit.kind
        estimatedUnits = unit.estimatedUnits
        status = unit.status
        checkin = unit.checkin
        checkinNote = unit.checkinNote
    }

    enum CodingKeys: String, CodingKey {
        case title, goal, kind, status, checkin
        case firstStep = "first_step"
        case estimatedUnits = "estimated_units"
        case checkinNote = "checkin_note"
    }
}

public struct PlanningRequest: Codable, Equatable, Sendable {
    public var brainDump: String
    public var calendarEvents: [PlanningCalendarEvent]
    public var currentTime: String
    public var dayStart: String
    public var dayEnd: String
    public var maxUnits: Int
    public var deepMinutes: Int
    public var shallowMinutes: Int
    public var estimateMultipliers: [String: Double]
    /// Re-planning only: units already in today's plan, finished ones included.
    public var existingUnits: [PlanningRemainingUnit]?

    public init(
        brainDump: String,
        calendarEvents: [PlanningCalendarEvent],
        currentTime: String,
        dayStart: String,
        dayEnd: String,
        maxUnits: Int,
        deepMinutes: Int,
        shallowMinutes: Int,
        estimateMultipliers: [String: Double],
        existingUnits: [PlanningRemainingUnit]? = nil
    ) {
        self.brainDump = brainDump
        self.calendarEvents = calendarEvents
        self.currentTime = currentTime
        self.dayStart = dayStart
        self.dayEnd = dayEnd
        self.maxUnits = maxUnits
        self.deepMinutes = deepMinutes
        self.shallowMinutes = shallowMinutes
        self.estimateMultipliers = estimateMultipliers
        self.existingUnits = existingUnits
    }

    enum CodingKeys: String, CodingKey {
        case brainDump = "brain_dump"
        case calendarEvents = "calendar_events"
        case currentTime = "current_time"
        case dayStart = "day_start"
        case dayEnd = "day_end"
        case maxUnits = "max_units"
        case deepMinutes = "deep_unit_minutes"
        case shallowMinutes = "shallow_unit_minutes"
        case estimateMultipliers = "estimate_multipliers"
        case existingUnits = "existing_units"
    }
}

public struct ProposedUnit: Codable, Equatable, Sendable {
    public var title: String
    public var goal: String
    public var firstStep: String
    public var kind: String
    public var estimatedUnits: Double

    public init(title: String, goal: String, firstStep: String, kind: String, estimatedUnits: Double) {
        self.title = title
        self.goal = goal
        self.firstStep = firstStep
        self.kind = kind
        self.estimatedUnits = estimatedUnits
    }

    enum CodingKeys: String, CodingKey {
        case title, goal, kind
        case firstStep = "first_step"
        case estimatedUnits = "estimated_units"
    }
}

public struct PlanningProposal: Codable, Equatable, Sendable {
    public var units: [ProposedUnit]
    public var questions: [String]

    public init(units: [ProposedUnit], questions: [String] = []) {
        self.units = units
        self.questions = questions
    }
}

/// An editable unit in the planning window before commit.
public struct DraftUnit: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var goal: String
    public var firstStep: String
    public var kind: UnitKind
    public var minutes: Int
    public var estimatedUnits: Double
    public var allowedApps: String

    public init(id: UUID = UUID(), title: String, goal: String, firstStep: String = "", kind: UnitKind = .deep, minutes: Int, estimatedUnits: Double = 1, allowedApps: String = "") {
        self.id = id
        self.title = title
        self.goal = goal
        self.firstStep = firstStep
        self.kind = kind
        self.minutes = minutes
        self.estimatedUnits = estimatedUnits
        self.allowedApps = allowedApps
    }

    public var allowedAppList: [String] {
        allowedApps.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    public func workUnit(planID: UUID, position: Int, start: Date, settings: PlanningSettings) -> WorkUnit {
        let trimmedFirst = firstStep.trimmingCharacters(in: .whitespacesAndNewlines)
        return WorkUnit(
            id: id,
            planID: planID,
            position: position,
            title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
            firstStep: trimmedFirst.isEmpty ? nil : trimmedFirst,
            kind: kind,
            plannedStart: start,
            plannedMinutes: settings.shortenedForTesting ? settings.minutes(for: kind) : max(minutes, 5),
            breakMinutes: settings.breakMinutes(for: kind),
            estimatedUnits: estimatedUnits,
            allowedApps: allowedAppList
        )
    }

    public init(_ unit: WorkUnit) {
        self.init(
            id: unit.id,
            title: unit.title,
            goal: unit.goal,
            firstStep: unit.firstStep ?? "",
            kind: unit.kind,
            minutes: unit.plannedMinutes,
            estimatedUnits: unit.estimatedUnits,
            allowedApps: unit.allowedApps.joined(separator: ", ")
        )
    }
}

public enum PlanningPrompts {
    public static let system = """
    You plan one working day for a single person who loses hours to feed-scrolling when work gets hard. \
    Turn their brain dump into an ordered list of work units. Each unit is one focused block \
    (deep: about 50 minutes, shallow: about 25 minutes, unless the request says otherwise).

    Rules:
    - Make every goal concrete and checkable. Rewrite vague items: "work on paper" becomes \
    "Draft Methods 2.1: data collection, 3 paragraphs". A unit goal should be finishable in that one block.
    - first_step is the tiny physical action that starts the unit: which file or app to open and the first \
    sentence, line or command. Under 140 characters.
    - Split work bigger than one block into several units. estimated_units is how many blocks the whole \
    item needs (usually 1). Apply estimate_multipliers when present.
    - Order: hardest deep work early unless calendar events or the text say otherwise. Shallow work \
    (email, admin) goes in shallow units, batched.
    - Never return more than max_units units. Leave out what does not fit and say so in questions.
    - Calendar events are fixed; do not schedule over them and do not turn them into units.
    - If existing_units is present this is a re-plan: return only the units still to do for the rest of \
    today, in order, keeping finished work out and reusing wording where it is still right.
    - questions: at most 2 short questions, only when an item is too vague to make concrete. \
    Otherwise an empty list.
    - title is under 60 characters. No markdown, no emoji, no links.
    """

    public static let schema = """
    {"type":"object","additionalProperties":false,"required":["units","questions"],"properties":{"units":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["title","goal","first_step","kind","estimated_units"],"properties":{"title":{"type":"string"},"goal":{"type":"string"},"first_step":{"type":"string"},"kind":{"type":"string","enum":["deep","shallow"]},"estimated_units":{"type":"number"}}}},"questions":{"type":"array","items":{"type":"string"}}}}
    """

    public static func userMessage(_ request: PlanningRequest) -> String {
        "Planning request JSON:\n\(RoastPrompts.encode(request))"
    }
}

public enum PlanningValidator {
    /// Cleans a model proposal: trims and caps text, drops empty units, caps the count and the questions.
    public static func drafts(from proposal: PlanningProposal, settings: PlanningSettings) -> (units: [DraftUnit], questions: [String]) {
        var drafts: [DraftUnit] = []
        for proposed in proposal.units {
            let goal = clean(proposed.goal, limit: 200)
            let title = clean(proposed.title, limit: 60)
            guard !goal.isEmpty || !title.isEmpty else { continue }
            let kind = UnitKind(rawValue: proposed.kind.lowercased()) ?? .deep
            drafts.append(DraftUnit(
                title: title.isEmpty ? String(goal.prefix(60)) : title,
                goal: goal.isEmpty ? title : goal,
                firstStep: clean(proposed.firstStep, limit: 200),
                kind: kind,
                minutes: settings.minutes(for: kind),
                estimatedUnits: min(max(proposed.estimatedUnits.isFinite ? proposed.estimatedUnits : 1, 0.5), 8)
            ))
            if drafts.count == settings.maxUnitsPerDay { break }
        }
        let questions = proposal.questions.map { clean($0, limit: 200) }.filter { !$0.isEmpty }.prefix(2)
        return (drafts, Array(questions))
    }

    /// Without a model: one unit per non-empty line (or comma-separated item), unchanged.
    public static func fallbackDrafts(brainDump: String, settings: PlanningSettings) -> [DraftUnit] {
        let separators = brainDump.contains("\n") ? CharacterSet.newlines : CharacterSet(charactersIn: ",;")
        return brainDump.components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "-*•0123456789.)"))) }
            .filter { !$0.isEmpty }
            .prefix(settings.maxUnitsPerDay)
            .map { line in
                let kind: UnitKind = line.lowercased().contains("email") || line.lowercased().contains("admin") ? .shallow : .deep
                return DraftUnit(title: String(line.prefix(60)), goal: String(line.prefix(200)), kind: kind, minutes: settings.minutes(for: kind))
            }
    }

    static func clean(_ text: String, limit: Int) -> String {
        var value = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        for marker in ["**", "__", "`", "# "] { value = value.replacingOccurrences(of: marker, with: "") }
        return String(value.prefix(limit))
    }
}
