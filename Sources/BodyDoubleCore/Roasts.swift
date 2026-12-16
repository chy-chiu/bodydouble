import Foundation

// Roasts and blocker responses (spec §7.6, §12.2, §12.3). Every model-written line passes
// RoastValidator; anything that fails falls back to the deterministic banks below.

public struct RoastContext: Codable, Equatable, Sendable {
    public var unitGoal: String
    public var firstStep: String?
    public var minutesIntoUnit: Int
    public var minutesLeft: Int?
    public var strikeNumber: Int?
    public var attempted: String?
    public var timeOfDay: String
    public var unitsDoneToday: Int?
    public var unitsPlannedToday: Int?
    public var agentsWaiting: Int?
    public var roastIntensity: Int
    public var coachingPrompt: String
    public var recentLinesToAvoid: [String]

    public init(
        unitGoal: String,
        firstStep: String? = nil,
        minutesIntoUnit: Int,
        minutesLeft: Int? = nil,
        strikeNumber: Int? = nil,
        attempted: String? = nil,
        timeOfDay: String,
        unitsDoneToday: Int? = nil,
        unitsPlannedToday: Int? = nil,
        agentsWaiting: Int? = nil,
        roastIntensity: Int,
        coachingPrompt: String,
        recentLinesToAvoid: [String] = []
    ) {
        self.unitGoal = unitGoal
        self.firstStep = firstStep
        self.minutesIntoUnit = max(0, minutesIntoUnit)
        self.minutesLeft = minutesLeft
        self.strikeNumber = strikeNumber
        self.attempted = attempted
        self.timeOfDay = timeOfDay
        self.unitsDoneToday = unitsDoneToday
        self.unitsPlannedToday = unitsPlannedToday
        self.agentsWaiting = agentsWaiting
        self.roastIntensity = min(max(roastIntensity, 1), 3)
        self.coachingPrompt = coachingPrompt
        self.recentLinesToAvoid = Array(recentLinesToAvoid.suffix(20))
    }

    enum CodingKeys: String, CodingKey {
        case unitGoal = "unit_goal"
        case firstStep = "first_step"
        case minutesIntoUnit = "minutes_into_unit"
        case minutesLeft = "minutes_left"
        case strikeNumber = "strike_number"
        case attempted
        case timeOfDay = "time_of_day"
        case unitsDoneToday = "units_done_today"
        case unitsPlannedToday = "units_planned_today"
        case agentsWaiting = "agents_waiting"
        case roastIntensity = "roast_intensity"
        case coachingPrompt = "coaching_prompt"
        case recentLinesToAvoid = "recent_lines_to_avoid"
    }
}

/// Model output for one roast; same fields as v1 `InterventionMessage`.
public struct RoastLine: Codable, Equatable, Sendable {
    public var title: String
    public var message: String
    public var suggestedNextAction: String?

    public init(title: String, message: String, suggestedNextAction: String? = nil) {
        self.title = title
        self.message = message
        self.suggestedNextAction = suggestedNextAction
    }

    enum CodingKeys: String, CodingKey {
        case title, message
        case suggestedNextAction = "suggested_next_action"
    }

    public var interventionMessage: InterventionMessage {
        InterventionMessage(title: title, message: message, suggestedNextAction: suggestedNextAction)
    }
}

public struct RoastBatch: Codable, Equatable, Sendable {
    public var roasts: [RoastLine]
}

public enum RoastValidator {
    public static func isValid(_ line: RoastLine) -> Bool {
        let title = line.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let message = line.message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 60, !message.isEmpty, message.count <= 200 else { return false }
        if let next = line.suggestedNextAction, next.count > 160 { return false }
        let all = [title, message, line.suggestedNextAction ?? ""].joined(separator: " ").lowercased()
        let banned = ["http://", "https://", "www.", "```", "**", "](", "# "]
        return !banned.contains(where: { all.contains($0) })
    }
}

// MARK: - Template fallback bank (spec §12.2: at least 20, slotted)

public struct RoastTemplate: Sendable {
    public var minIntensity: Int
    public var title: String
    public var message: String
}

public enum RoastTemplates {
    /// Slots: {goal} {site} {minutes} {strike} {left}
    public static let all: [RoastTemplate] = [
        RoastTemplate(minIntensity: 1, title: "Back to it", message: "{site} isn't on the plan. {goal} is. Pick up where you left off."),
        RoastTemplate(minIntensity: 1, title: "Your agents are waiting", message: "{agents} waiting on your review, and you're on {site}. Go unblock them."),
        RoastTemplate(minIntensity: 2, title: "Outworked by software", message: "{agents} waiting on you while you check {site}. The robots are more focused than you right now."),
        RoastTemplate(minIntensity: 1, title: "That tab's gone", message: "{minutes} minutes into this session. The hard part is right here, not on {site}."),
        RoastTemplate(minIntensity: 1, title: "Short break, long scroll", message: "The 'short break' on {site} never ends. {goal} does. Go finish it."),
        RoastTemplate(minIntensity: 1, title: "Not now", message: "{site} will still be there tonight. {goal} won't write itself."),
        RoastTemplate(minIntensity: 1, title: "Strike {strike}", message: "Strike {strike}. Smallest possible next step on {goal}, then breathe."),
        RoastTemplate(minIntensity: 1, title: "Feeds can wait", message: "Stuck is normal. Scrolling won't unstick it. Write one ugly sentence for {goal}."),
        RoastTemplate(minIntensity: 1, title: "{left} minutes left", message: "{left} minutes left in this session. Spend them on {goal}, not {site}."),
        RoastTemplate(minIntensity: 2, title: "Nice try", message: "Typing {site} from muscle memory again. Your hands know the way out; send them back to {goal}."),
        RoastTemplate(minIntensity: 2, title: "Caught you", message: "{minutes} minutes in and you already miss {site}? {goal} is lonelier than you think."),
        RoastTemplate(minIntensity: 2, title: "Strike {strike}, champ", message: "Strike {strike}. Nobody on {site} is going to do {goal} for you."),
        RoastTemplate(minIntensity: 2, title: "The feed is not research", message: "No, {site} doesn't count as research for {goal}. Back to it."),
        RoastTemplate(minIntensity: 2, title: "Again?", message: "That's {site}, strike {strike}. The work got hard, didn't it? Shrink it, don't flee it."),
        RoastTemplate(minIntensity: 2, title: "Closed. You're welcome.", message: "Saved you from {site}. Pay it back with ten honest minutes on {goal}."),
        RoastTemplate(minIntensity: 2, title: "Refresh harder", message: "Refreshing {site} won't refresh your brain. {goal} might."),
        RoastTemplate(minIntensity: 2, title: "Dopamine denied", message: "Cheap dopamine on {site} declined. The expensive kind is in {goal}. Go earn it."),
        RoastTemplate(minIntensity: 2, title: "Who's watching?", message: "I am. {minutes} minutes in, strike {strike}. Back to {goal}."),
        RoastTemplate(minIntensity: 3, title: "Founder energy: low", message: "This is why you're not a billionaire founder yet. {site} at minute {minutes}. Back to {goal}."),
        RoastTemplate(minIntensity: 3, title: "Bold strategy", message: "Bold plan: win by reading {site}. Billionaires famously ship {goal} instead."),
        RoastTemplate(minIntensity: 3, title: "Strike {strike}. Seriously?", message: "Strike {strike}. Future you is watching this timelapse and cringing. Back to {goal}."),
        RoastTemplate(minIntensity: 3, title: "Hot take", message: "The comment section on {site} is not your co-founder. {goal} is waiting."),
        RoastTemplate(minIntensity: 3, title: "Speedrun failed", message: "Speedrunning distraction: {site} in {minutes} minutes. Now speedrun {goal}."),
        RoastTemplate(minIntensity: 3, title: "Investor update", message: "Dear investors, this week I read {site}. That's the update unless you go do {goal}."),
        RoastTemplate(minIntensity: 3, title: "Main character move", message: "Main characters don't doomscroll {site} at minute {minutes}. They do {goal}."),
        RoastTemplate(minIntensity: 3, title: "Rejected", message: "{site} rejected. Like your Series A will be if {goal} doesn't move. Go."),
    ]

    public static func render(_ template: RoastTemplate, context: RoastContext) -> RoastLine {
        let goal = Self.shorten(context.unitGoal, to: 70)
        let site = context.attempted.map { Self.shorten($0, to: 40) } ?? "that feed"
        let left = context.minutesLeft.map(String.init) ?? "Some"
        let agents = context.agentsWaiting.map { $0 == 1 ? "1 agent is" : "\($0) agents are" } ?? "Your agents are"
        func fill(_ text: String) -> String {
            text.replacingOccurrences(of: "{goal}", with: goal)
                .replacingOccurrences(of: "{site}", with: site)
                .replacingOccurrences(of: "{minutes}", with: String(context.minutesIntoUnit))
                .replacingOccurrences(of: "{strike}", with: String(context.strikeNumber ?? 1))
                .replacingOccurrences(of: "{left}", with: left)
                .replacingOccurrences(of: "{agents}", with: agents)
        }
        return RoastLine(
            title: String(fill(template.title).prefix(60)),
            message: String(fill(template.message).prefix(200)),
            suggestedNextAction: context.firstStep.map { String($0.prefix(160)) }
        )
    }

    /// Picks a template allowed at this intensity that does not repeat recent lines.
    /// `seed` keeps it deterministic in tests.
    public static func fallback(context: RoastContext, seed: Int) -> RoastLine {
        var candidates = all.filter { $0.minIntensity <= context.roastIntensity }
        if context.minutesLeft == nil { candidates.removeAll { $0.title.contains("{left}") || $0.message.contains("{left}") } }
        if (context.agentsWaiting ?? 0) == 0 { candidates.removeAll { $0.title.contains("{agents}") || $0.message.contains("{agents}") } }
        let rendered = candidates.map { render($0, context: context) }
        let fresh = rendered.filter { !context.recentLinesToAvoid.contains($0.message) }
        let pool = fresh.isEmpty ? rendered : fresh
        return pool[abs(seed) % pool.count]
    }

    static func shorten(_ text: String, to length: Int) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > length else { return trimmed }
        return String(trimmed.prefix(length - 1)) + "…"
    }
}

// MARK: - Prompts and schemas

public enum RoastPrompts {
    public static let system = """
    You write one-line roasts for BodyDouble, a virtual body double for one adult with ADHD who \
    asked to be roasted. A feed site (reddit, Hacker News, X) was just closed during a work session. \
    Your line appears on a reminder card next to a "Back to it" button.

    Rules:
    - Be funny, specific and short. Use the facts given: the session goal, the site, the minute, the strike number, agents waiting.
    - roast_intensity 1 is dry and kind; 2 is cheeky; 3 allows founder-ego jabs such as "this is why you're not a billionaire founder yet".
    - Never mock the person's worth, body, diagnosis or mental health. Mock the behaviour.
    - suggested_next_action is one concrete, small step toward the session goal (use first_step if given).
    - Do not repeat or closely paraphrase anything in recent_lines_to_avoid.
    - Plain text only: no URLs, no markdown, no emoji.
    - title at most 60 characters, message at most 200, suggested_next_action at most 160.
    """

    public static let batchSchema = """
    {"type":"object","additionalProperties":false,"required":["roasts"],"properties":{"roasts":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["title","message","suggested_next_action"],"properties":{"title":{"type":"string"},"message":{"type":"string"},"suggested_next_action":{"type":"string"}}}}}}
    """

    public static func batchUserMessage(context: RoastContext, count: Int) -> String {
        """
        Write \(count) different roasts for upcoming strikes in this unit. The site and strike number are \
        not known yet, so do not name a specific site or strike number; refer to "the feed" instead.
        Context JSON:
        \(encode(context))
        """
    }

    public static func singleUserMessage(context: RoastContext) -> String {
        """
        Write 1 roast for this strike.
        Context JSON:
        \(encode(context))
        """
    }

    public static let blockerSystem = """
    You help one adult with ADHD who keeps drifting to feed sites during a work session. They just said \
    what is blocking them. Reply warm and practical, never roasting or lecturing.

    - next_step: one concrete action that takes under 5 minutes and moves the session goal forward. Start with a verb. At most 160 characters.
    - encouragement: one short honest sentence, not cheesy. At most 160 characters.
    - proposed_goal_rewrite: only if the goal is too big or vague, a smaller concrete rewrite of the session goal; otherwise an empty string.
    - Plain text only: no URLs, no markdown.
    """

    public static let blockerSchema = """
    {"type":"object","additionalProperties":false,"required":["next_step","encouragement","proposed_goal_rewrite"],"properties":{"next_step":{"type":"string"},"encouragement":{"type":"string"},"proposed_goal_rewrite":{"type":"string"}}}
    """

    public static func blockerUserMessage(_ request: BlockerRequest) -> String {
        "Context JSON:\n\(encode(request))"
    }

    static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return (try? encoder.encode(value)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}

// MARK: - Blocker requests and fallbacks (spec §12.3)

public struct BlockerRequest: Codable, Equatable, Sendable {
    public var unitGoal: String
    public var firstStep: String?
    public var chip: String?
    public var text: String?
    public var minutesIntoUnit: Int
    public var strikes: Int
    public var lastOnTaskContext: String?

    public init(unitGoal: String, firstStep: String?, chip: BlockerChip?, text: String?, minutesIntoUnit: Int, strikes: Int, lastOnTaskContext: String?) {
        self.unitGoal = unitGoal
        self.firstStep = firstStep
        self.chip = chip?.rawValue
        let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.text = trimmed?.isEmpty == false ? String(trimmed!.prefix(300)) : nil
        self.minutesIntoUnit = minutesIntoUnit
        self.strikes = strikes
        self.lastOnTaskContext = lastOnTaskContext
    }

    enum CodingKeys: String, CodingKey {
        case chip, text, strikes
        case unitGoal = "unit_goal"
        case firstStep = "first_step"
        case minutesIntoUnit = "minutes_into_unit"
        case lastOnTaskContext = "last_on_task_context"
    }
}

public struct BlockerModelOutput: Codable, Equatable, Sendable {
    public var nextStep: String
    public var encouragement: String
    public var proposedGoalRewrite: String

    enum CodingKeys: String, CodingKey {
        case encouragement
        case nextStep = "next_step"
        case proposedGoalRewrite = "proposed_goal_rewrite"
    }

    public var isValid: Bool {
        let all = [nextStep, encouragement, proposedGoalRewrite].joined(separator: " ").lowercased()
        return !nextStep.isEmpty && nextStep.count <= 160
            && !encouragement.isEmpty && encouragement.count <= 160
            && proposedGoalRewrite.count <= 200
            && !all.contains("http://") && !all.contains("https://") && !all.contains("```")
    }
}

public enum BlockerFallbacks {
    public static func response(chip: BlockerChip?, goal: String) -> (nextStep: String, encouragement: String) {
        let goal = RoastTemplates.shorten(goal, to: 80)
        switch chip {
        case .unclear:
            return ("Write one sentence: \"The next thing I need for \(goal) is…\" and finish it.", "Unclear is a planning problem, not a you problem. One sentence fixes it.")
        case .tooBig:
            return ("Shrink it: name the smallest piece of \(goal) you could finish in 10 minutes, then start only that.", "Big things get done in small pieces. Pick one.")
        case .boring:
            return ("Set a 10-minute timer and do the dullest part of \(goal) badly on purpose.", "Boring is survivable for 10 minutes. You've done harder.")
        case .anxious:
            return ("Open the work and write the worst possible first draft of one line. Nobody will see it.", "Anxiety shrinks once you're moving. Start ugly.")
        case .tired:
            return ("Stand up, drink water, then come back for one 10-minute push on \(goal) — or take a real break.", "Tired is real. A proper break beats a fake one on a feed.")
        case nil:
            return ("Do the next tiny visible step on \(goal): open the file and type one line.", "You noticed you're stuck. That's the hard part done.")
        }
    }
}

// MARK: - Pre-generated roast pool (spec §12.2)

/// Model-written lines prepared at unit start so a strike shows one instantly.
public struct RoastPool: Sendable {
    public private(set) var unitID: UUID?
    public private(set) var lines: [RoastLine] = []
    public static let targetSize = 3

    public init() {}

    public mutating func reset(unitID: UUID) {
        guard self.unitID != unitID else { return }
        self.unitID = unitID
        lines = []
    }

    public mutating func add(_ newLines: [RoastLine], unitID: UUID) {
        guard self.unitID == unitID else { return }
        lines.append(contentsOf: newLines.filter(RoastValidator.isValid))
    }

    public mutating func take(unitID: UUID) -> RoastLine? {
        guard self.unitID == unitID, !lines.isEmpty else { return nil }
        return lines.removeFirst()
    }

    public var needsRefill: Bool { lines.count < 2 }
}
