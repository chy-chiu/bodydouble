import Foundation
import SQLite3

public enum SQLiteStoreError: Error, Equatable, Sendable {
    case openFailed(String)
    case executeFailed(String)
    case prepareFailed(String)
    case stepFailed(String)
    case decodeFailed(String)
}

public final class SQLiteStore: @unchecked Sendable {
    public let url: URL
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "BodyDouble.SQLiteStore")
    private let iso8601: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    /// - Parameter readOnly: open an existing database without creating, migrating or writing
    ///   (used by the MCP server, which must never change the app's data).
    public init(url: URL, readOnly: Bool = false) throws {
        self.url = url
        if !readOnly {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }

        var handle: OpaquePointer?
        let flags = readOnly ? SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX : SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK,
              let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
            throw SQLiteStoreError.openFailed(message)
        }
        self.db = handle
        if readOnly {
            sqlite3_busy_timeout(handle, 2000)
            return
        }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        try configure()
        try migrate()
    }

    deinit {
        if let db {
            sqlite3_close(db)
        }
    }

    public static func defaultURL(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base.appendingPathComponent("BodyDouble", isDirectory: true)
            .appendingPathComponent("bodydouble.sqlite")
    }

    public func save(goal: GoalContext) throws {
        try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO goals
                (id, local_date, primary_goal, completion_percentage, is_complete, created_at, updated_at)
                VALUES (?, ?, ?, ?, ?, COALESCE((SELECT created_at FROM goals WHERE id = ?), ?), ?)
                """,
                [
                    goal.id.uuidString,
                    goal.localDate,
                    goal.primaryGoal,
                    goal.completionPercentage,
                    goal.isComplete ? 1 : 0,
                    goal.id.uuidString,
                    iso8601.string(from: Date()),
                    iso8601.string(from: Date())
                ]
            )

            try execute("DELETE FROM goal_supporting_activities WHERE goal_id = ?", [goal.id.uuidString])
            for text in goal.secondaryGoals {
                try execute(
                    "INSERT INTO goal_supporting_activities (id, goal_id, kind, text) VALUES (?, ?, ?, ?)",
                    [UUID().uuidString, goal.id.uuidString, "secondary", text]
                )
            }
            for text in goal.acceptableSupportingActivities {
                try execute(
                    "INSERT INTO goal_supporting_activities (id, goal_id, kind, text) VALUES (?, ?, ?, ?)",
                    [UUID().uuidString, goal.id.uuidString, "supporting", text]
                )
            }
        }
    }

    public func fetchGoals(localDate: String? = nil) throws -> [GoalContext] {
        try queue.sync {
            let rows = try query(
                localDate == nil
                    ? "SELECT id, local_date, primary_goal, completion_percentage, is_complete FROM goals ORDER BY local_date, created_at"
                    : "SELECT id, local_date, primary_goal, completion_percentage, is_complete FROM goals WHERE local_date = ? ORDER BY created_at",
                localDate.map { [$0] } ?? []
            )
            return try rows.map { row in
                guard let id = UUID(uuidString: row[0] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid goal UUID.")
                }
                let activities = try fetchGoalActivities(goalID: id.uuidString)
                return try GoalContext(
                    id: id,
                    localDate: row[1] ?? "",
                    primaryGoal: row[2] ?? "",
                    secondaryGoals: activities.secondary,
                    acceptableSupportingActivities: activities.supporting,
                    completionPercentage: Double(row[3] ?? "0") ?? 0,
                    isComplete: (Int(row[4] ?? "0") ?? 0) != 0
                )
            }
        }
    }

    public func save(rule: Rule) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO rules
                (id, type, pattern, match_mode, category, enabled, auto_close, allow_forced_termination, created_at, instant_block)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    rule.id.uuidString,
                    rule.type.rawValue,
                    rule.pattern,
                    rule.matchMode.rawValue,
                    rule.category.rawValue,
                    rule.enabled ? 1 : 0,
                    rule.autoClose ? 1 : 0,
                    rule.allowForcedTermination ? 1 : 0,
                    iso8601.string(from: rule.createdAt),
                    rule.instantBlock ? 1 : 0
                ]
            )
        }
    }

    public func fetchRules() throws -> [Rule] {
        try queue.sync {
            let rows = try query(
                """
                SELECT id, type, pattern, match_mode, category, enabled, auto_close, allow_forced_termination, created_at, instant_block
                FROM rules
                ORDER BY created_at
                """
            )
            return try rows.map { row in
                guard let id = UUID(uuidString: row[0] ?? ""),
                      let type = RuleType(rawValue: row[1] ?? ""),
                      let matchMode = MatchMode(rawValue: row[3] ?? ""),
                      let category = ActivityCategory(rawValue: row[4] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid rule row.")
                }
                return try Rule(
                    id: id,
                    type: type,
                    pattern: row[2] ?? "",
                    matchMode: matchMode,
                    category: category,
                    enabled: (Int(row[5] ?? "0") ?? 0) != 0,
                    autoClose: (Int(row[6] ?? "0") ?? 0) != 0,
                    allowForcedTermination: (Int(row[7] ?? "0") ?? 0) != 0,
                    instantBlock: (Int(row[9] ?? "0") ?? 0) != 0,
                    createdAt: iso8601.date(from: row[8] ?? "") ?? Date(timeIntervalSince1970: 0)
                )
            }
        }
    }

    public func deleteRule(id: UUID) throws {
        _ = try queue.sync {
            try execute("DELETE FROM rules WHERE id = ?", [id.uuidString])
        }
    }

    public func deleteAllUserData() throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE TRANSACTION")
            do {
                for table in [
                    "day_state_log",
                    "pauses",
                    "breaks",
                    "work_units",
                    "daily_plans",
                    "blocker_responses",
                    "strikes",
                    "read_after",
                    "return_observations",
                    "interventions",
                    "classification_corrections",
                    "chat_messages",
                    "activity_intervals",
                    "activity_events",
                    "distraction_episodes",
                    "chat_sessions",
                    "daily_summaries",
                    "weekly_summaries",
                    "heartbeats",
                    "goal_supporting_activities",
                    "goals",
                    "rules",
                    "schedules",
                    "model_runs",
                    "model_registry",
                    "settings"
                ] {
                    try execute("DELETE FROM \(table)")
                }
                try execute("COMMIT")
            } catch {
                _ = try? execute("ROLLBACK")
                throw error
            }
        }
    }

    public func save(activityEvent event: ActivityEvent) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO activity_events
                (id, observed_at, app_name, app_bundle_id, process_id, window_title, browser_tab_id, url, domain, page_title,
                 idle_seconds, state, category, confidence, goal_relevance, classification_source, reason, goal_id, episode_id,
                 was_corrected, created_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    event.id.uuidString,
                    iso8601.string(from: event.observedAt),
                    event.appName,
                    event.appBundleID,
                    Int(event.processID),
                    event.windowTitle as Any,
                    event.browserTabID as Any,
                    event.url as Any,
                    event.domain as Any,
                    event.pageTitle as Any,
                    event.idleSeconds,
                    event.state.rawValue,
                    event.category.rawValue,
                    event.confidence,
                    event.goalRelevance,
                    event.classificationSource.rawValue,
                    event.reason,
                    event.goalID?.uuidString as Any,
                    event.episodeID?.uuidString as Any,
                    event.wasCorrected ? 1 : 0,
                    iso8601.string(from: event.createdAt)
                ]
            )
        }
    }

    public func countActivityEvents() throws -> Int {
        try queue.sync { Int(try query("SELECT COUNT(*) FROM activity_events").first?[0] ?? "0") ?? 0 }
    }

    public func fetchActivityEvents(limit: Int? = nil, since: Date? = nil) throws -> [ActivityEvent] {
        try queue.sync {
            let sql = """
            SELECT id, observed_at, app_name, app_bundle_id, process_id, window_title, browser_tab_id, url, domain, page_title,
                   idle_seconds, state, category, confidence, goal_relevance, classification_source, reason, goal_id, episode_id,
                   was_corrected, created_at
            FROM activity_events
            \(since == nil ? "" : "WHERE observed_at >= ?")
            ORDER BY observed_at
            \(limit.map { "LIMIT \($0)" } ?? "")
            """
            let rows = try query(sql, since.map { [iso8601.string(from: $0)] } ?? [])
            return try rows.map(decodeActivityEvent)
        }
    }

    public func save(correction: ClassificationCorrection) throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE TRANSACTION")
            do {
                try execute(
                    """
                    INSERT OR REPLACE INTO classification_corrections
                    (id, activity_event_id, original_state, original_category, corrected_state, corrected_category, note, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [
                        correction.id.uuidString,
                        correction.activityEventID.uuidString,
                        correction.originalState.rawValue,
                        correction.originalCategory.rawValue,
                        correction.correctedState.rawValue,
                        correction.correctedCategory.rawValue,
                        correction.note as Any,
                        iso8601.string(from: correction.createdAt)
                    ]
                )
                try execute(
                    "UPDATE activity_events SET state = ?, category = ?, was_corrected = 1 WHERE id = ?",
                    [correction.correctedState.rawValue, correction.correctedCategory.rawValue, correction.activityEventID.uuidString]
                )
                try execute("COMMIT")
            } catch {
                _ = try? execute("ROLLBACK")
                throw error
            }
        }
    }

    public func fetchCorrections(activityEventID: UUID? = nil) throws -> [ClassificationCorrection] {
        try queue.sync {
            let rows = try query(
                """
                SELECT id, activity_event_id, original_state, original_category, corrected_state, corrected_category, note, created_at
                FROM classification_corrections
                \(activityEventID == nil ? "" : "WHERE activity_event_id = ?")
                ORDER BY created_at
                """,
                activityEventID.map { [$0.uuidString] } ?? []
            )
            return try rows.map { row in
                guard let id = UUID(uuidString: row[0] ?? ""),
                      let eventID = UUID(uuidString: row[1] ?? ""),
                      let originalState = ActivityState(rawValue: row[2] ?? ""),
                      let originalCategory = ActivityCategory(rawValue: row[3] ?? ""),
                      let correctedState = ActivityState(rawValue: row[4] ?? ""),
                      let correctedCategory = ActivityCategory(rawValue: row[5] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid classification correction row.")
                }
                return ClassificationCorrection(
                    id: id,
                    activityEventID: eventID,
                    originalState: originalState,
                    originalCategory: originalCategory,
                    correctedState: correctedState,
                    correctedCategory: correctedCategory,
                    note: row[6] ?? nil,
                    createdAt: iso8601.date(from: row[7] ?? "") ?? Date(timeIntervalSince1970: 0)
                )
            }
        }
    }

    public func save(episode: DistractionEpisode) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO distraction_episodes
                (id, started_at, confirmed_at, ended_at, state, category, trigger_source, app_bundle_id, browser_tab_id,
                 domain, highest_intervention_stage, time_to_return_seconds, verified_return_at,
                 subsequent_focus_duration_seconds, return_confidence, outcome)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    episode.id.uuidString,
                    iso8601.string(from: episode.startedAt),
                    iso8601.string(from: episode.confirmedAt),
                    episode.endedAt.map(iso8601.string) as Any,
                    episode.endedAt == nil ? "active" : "ended",
                    episode.category.rawValue,
                    episode.triggerSource.rawValue,
                    episode.appBundleID as Any,
                    episode.browserTabID as Any,
                    episode.domain as Any,
                    episode.highestInterventionStage,
                    episode.timeToReturnSeconds as Any,
                    episode.verifiedReturnAt.map(iso8601.string) as Any,
                    episode.subsequentFocusDurationSeconds as Any,
                    episode.returnConfidence as Any,
                    episode.outcome?.rawValue as Any
                ]
            )
        }
    }

    public func save(intervention: StoredIntervention) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO interventions
                (id, episode_id, created_at, stage, surface, title, message, suggested_next_action, model_id, delivery_success, user_action,
                 unit_id, strike_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    intervention.id.uuidString,
                    intervention.episodeID.uuidString,
                    iso8601.string(from: intervention.createdAt),
                    intervention.stage,
                    intervention.surface.rawValue,
                    intervention.title,
                    intervention.message,
                    intervention.suggestedNextAction as Any,
                    intervention.modelID as Any,
                    intervention.deliverySuccess ? 1 : 0,
                    intervention.userAction as Any,
                    intervention.unitID?.uuidString as Any,
                    intervention.strikeID?.uuidString as Any
                ]
            )
        }
    }

    public func fetchEpisodes(since: Date? = nil) throws -> [DistractionEpisode] {
        try queue.sync {
            let rows = try query(
                """
                SELECT id, started_at, confirmed_at, ended_at, category, trigger_source, app_bundle_id, browser_tab_id,
                       domain, highest_intervention_stage, time_to_return_seconds, verified_return_at,
                       subsequent_focus_duration_seconds, return_confidence, outcome
                FROM distraction_episodes
                \(since == nil ? "" : "WHERE started_at >= ? OR ended_at IS NULL")
                ORDER BY started_at
                """,
                since.map { [iso8601.string(from: $0)] } ?? []
            )
            return try rows.map { row in
                guard let id = UUID(uuidString: row[0] ?? ""),
                      let category = ActivityCategory(rawValue: row[4] ?? ""),
                      let source = ClassificationSource(rawValue: row[5] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid distraction episode row.")
                }
                var episode = DistractionEpisode(
                    id: id,
                    startedAt: iso8601.date(from: row[1] ?? "") ?? Date(timeIntervalSince1970: 0),
                    confirmedAt: iso8601.date(from: row[2] ?? "") ?? Date(timeIntervalSince1970: 0),
                    category: category,
                    triggerSource: source,
                    appBundleID: row[6] ?? nil,
                    browserTabID: row[7].flatMap(Int.init),
                    domain: row[8] ?? nil,
                    highestInterventionStage: Int(row[9] ?? "0") ?? 0,
                    timeToReturnSeconds: row[10].flatMap(Double.init),
                    verifiedReturnAt: row[11].flatMap(iso8601.date(from:)),
                    subsequentFocusDurationSeconds: row[12].flatMap(Double.init),
                    returnConfidence: row[13].flatMap(Double.init),
                    outcome: row[14].flatMap(EpisodeOutcome.init(rawValue:))
                )
                episode.endedAt = row[3].flatMap(iso8601.date(from:))
                return episode
            }
        }
    }

    public func save(returnObservation: ReturnObservation, episodeID: UUID, id: UUID = UUID()) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO return_observations
                (id, episode_id, observed_at, state, category)
                VALUES (?, ?, ?, ?, ?)
                """,
                [
                    id.uuidString,
                    episodeID.uuidString,
                    iso8601.string(from: returnObservation.observedAt),
                    returnObservation.state.rawValue,
                    returnObservation.category.rawValue
                ]
            )
        }
    }

    public func fetchReturnObservations(episodeID: UUID) throws -> [ReturnObservation] {
        try queue.sync {
            let rows = try query(
                """
                SELECT observed_at, state, category
                FROM return_observations
                WHERE episode_id = ?
                ORDER BY observed_at
                """,
                [episodeID.uuidString]
            )
            return try rows.map { row in
                guard let state = ActivityState(rawValue: row[1] ?? ""),
                      let category = ActivityCategory(rawValue: row[2] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid return observation row.")
                }
                return ReturnObservation(
                    observedAt: iso8601.date(from: row[0] ?? "") ?? Date(timeIntervalSince1970: 0),
                    state: state,
                    category: category
                )
            }
        }
    }

    public func fetchInterventions(since: Date? = nil) throws -> [StoredIntervention] {
        try queue.sync {
            let rows = try query(
                """
                SELECT id, episode_id, created_at, stage, surface, title, message, suggested_next_action,
                       model_id, delivery_success, user_action, unit_id, strike_id
                FROM interventions
                \(since == nil ? "" : "WHERE created_at >= ?")
                ORDER BY created_at
                """,
                since.map { [iso8601.string(from: $0)] } ?? []
            )
            return try rows.map { row in
                guard let id = UUID(uuidString: row[0] ?? ""),
                      let episodeID = UUID(uuidString: row[1] ?? ""),
                      let surface = InterventionSurface(rawValue: row[4] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid intervention row.")
                }
                let action = InterventionAction(stage: Int(row[3] ?? "0") ?? 0, surface: surface)
                var intervention = StoredIntervention(
                    id: id,
                    episodeID: episodeID,
                    createdAt: iso8601.date(from: row[2] ?? "") ?? Date(timeIntervalSince1970: 0),
                    action: action,
                    message: InterventionMessage(title: row[5] ?? "", message: row[6] ?? "", suggestedNextAction: row[7] ?? nil),
                    modelID: row[8] ?? nil,
                    deliverySuccess: (Int(row[9] ?? "0") ?? 0) != 0,
                    userAction: row[10] ?? nil,
                    unitID: row[11].flatMap(UUID.init(uuidString:)),
                    strikeID: row[12].flatMap(UUID.init(uuidString:))
                )
                intervention.surface = surface
                return intervention
            }
        }
    }

    public func save(schedule: Schedule) throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE TRANSACTION")
            do {
                try execute("DELETE FROM schedules")
                for window in schedule.windows {
                    for weekday in window.weekdays {
                        try execute(
                            "INSERT INTO schedules (id, weekday, start_time, end_time, enabled) VALUES (?, ?, ?, ?, ?)",
                            [UUID().uuidString, weekday.rawValue, encodeTime(window.start), encodeTime(window.end), window.enabled ? 1 : 0]
                        )
                    }
                }
                try execute("COMMIT")
            } catch {
                _ = try? execute("ROLLBACK")
                throw error
            }
        }
    }

    public func fetchSchedule() throws -> Schedule {
        try queue.sync {
            let rows = try query("SELECT weekday, start_time, end_time, enabled FROM schedules ORDER BY weekday, start_time")
            let windows = rows.compactMap { row -> WorkWindow? in
                guard let weekdayRaw = Int(row[0] ?? ""),
                      let weekday = Weekday(rawValue: weekdayRaw),
                      let start = decodeTime(row[1] ?? ""),
                      let end = decodeTime(row[2] ?? "") else { return nil }
                return WorkWindow(
                    weekdays: [weekday],
                    start: start,
                    end: end,
                    enabled: (Int(row[3] ?? "0") ?? 0) != 0
                )
            }
            return Schedule(windows: windows)
        }
    }

    public func saveSetting<T: Encodable>(key: String, value: T) throws {
        let data = try JSONEncoder().encode(value)
        guard let json = String(data: data, encoding: .utf8) else {
            throw SQLiteStoreError.decodeFailed("Could not encode setting \(key).")
        }
        _ = try queue.sync {
            try execute(
                "INSERT OR REPLACE INTO settings (key, value_json, updated_at) VALUES (?, ?, ?)",
                [key, json, iso8601.string(from: Date())]
            )
        }
    }

    public func fetchSetting<T: Decodable>(key: String, as type: T.Type = T.self) throws -> T? {
        try queue.sync {
            guard let json = try query("SELECT value_json FROM settings WHERE key = ?", [key]).first?[0],
                  let data = json.data(using: .utf8) else { return nil }
            return try JSONDecoder().decode(type, from: data)
        }
    }

    public func save(chatSession: ChatSession) throws {
        _ = try queue.sync {
            try execute(
                "INSERT OR REPLACE INTO chat_sessions (id, title, created_at, updated_at) VALUES (?, ?, ?, ?)",
                [chatSession.id.uuidString, chatSession.title as Any, iso8601.string(from: chatSession.createdAt), iso8601.string(from: chatSession.updatedAt)]
            )
        }
    }

    public func fetchChatSessions() throws -> [ChatSession] {
        try queue.sync {
            try query("SELECT id, title, created_at, updated_at FROM chat_sessions ORDER BY updated_at DESC").map { row in
                guard let id = UUID(uuidString: row[0] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid chat session row.")
                }
                return ChatSession(
                    id: id,
                    title: row[1] ?? nil,
                    createdAt: iso8601.date(from: row[2] ?? "") ?? Date(timeIntervalSince1970: 0),
                    updatedAt: iso8601.date(from: row[3] ?? "") ?? Date(timeIntervalSince1970: 0)
                )
            }
        }
    }

    public func save(chatMessage: ChatMessage) throws {
        try queue.sync {
            try execute("BEGIN IMMEDIATE TRANSACTION")
            do {
                try execute(
                    """
                    INSERT OR REPLACE INTO chat_messages
                    (id, session_id, created_at, role, text, related_episode_id, related_goal_id, tool_calls_json,
                     tool_results_json, model_identifier)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    [
                        chatMessage.id.uuidString, chatMessage.sessionID.uuidString, iso8601.string(from: chatMessage.createdAt),
                        chatMessage.role.rawValue, chatMessage.text, chatMessage.relatedEpisodeID?.uuidString as Any,
                        chatMessage.relatedGoalID?.uuidString as Any, chatMessage.toolCallsJSON as Any,
                        chatMessage.toolResultsJSON as Any, chatMessage.modelIdentifier as Any
                    ]
                )
                try execute("UPDATE chat_sessions SET updated_at = ? WHERE id = ?", [iso8601.string(from: chatMessage.createdAt), chatMessage.sessionID.uuidString])
                try execute("COMMIT")
            } catch {
                _ = try? execute("ROLLBACK")
                throw error
            }
        }
    }

    public func fetchChatMessages(sessionID: UUID) throws -> [ChatMessage] {
        try queue.sync {
            let rows = try query(
                """
                SELECT id, session_id, created_at, role, text, related_episode_id, related_goal_id, tool_calls_json,
                       tool_results_json, model_identifier
                FROM chat_messages WHERE session_id = ? ORDER BY created_at
                """,
                [sessionID.uuidString]
            )
            return try rows.map { row in
                guard let id = UUID(uuidString: row[0] ?? ""),
                      let storedSessionID = UUID(uuidString: row[1] ?? ""),
                      let role = ChatRole(rawValue: row[3] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid chat message row.")
                }
                return ChatMessage(
                    id: id,
                    sessionID: storedSessionID,
                    createdAt: iso8601.date(from: row[2] ?? "") ?? Date(timeIntervalSince1970: 0),
                    role: role,
                    text: row[4] ?? "",
                    relatedEpisodeID: row[5].flatMap(UUID.init(uuidString:)),
                    relatedGoalID: row[6].flatMap(UUID.init(uuidString:)),
                    toolCallsJSON: row[7] ?? nil,
                    toolResultsJSON: row[8] ?? nil,
                    modelIdentifier: row[9] ?? nil
                )
            }
        }
    }

    public func save(dailySummary: DailySummary) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO daily_summaries
                (local_date, base_score, score_adjustment, final_score, adjustment_reason, model_identifier, summary, generated_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    dailySummary.localDate, dailySummary.baseScore as Any, dailySummary.scoreAdjustment as Any,
                    dailySummary.finalScore as Any, dailySummary.adjustmentReason as Any,
                    dailySummary.modelIdentifier as Any, dailySummary.summary as Any,
                    iso8601.string(from: dailySummary.generatedAt)
                ]
            )
        }
    }

    public func fetchDailySummary(localDate: String) throws -> DailySummary? {
        try queue.sync {
            guard let row = try query(
                """
                SELECT local_date, base_score, score_adjustment, final_score, adjustment_reason, model_identifier, summary, generated_at
                FROM daily_summaries WHERE local_date = ?
                """,
                [localDate]
            ).first else { return nil }
            return DailySummary(
                localDate: row[0] ?? localDate,
                baseScore: row[1].flatMap(Double.init),
                scoreAdjustment: row[2].flatMap(Double.init),
                finalScore: row[3].flatMap(Double.init),
                adjustmentReason: row[4] ?? nil,
                modelIdentifier: row[5] ?? nil,
                summary: row[6] ?? nil,
                generatedAt: iso8601.date(from: row[7] ?? "") ?? Date(timeIntervalSince1970: 0)
            )
        }
    }

    public func save(weeklySummary: WeeklySummary) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO weekly_summaries (week_start_date, summary, model_identifier, generated_at)
                VALUES (?, ?, ?, ?)
                """,
                [weeklySummary.weekStartDate, weeklySummary.summary, weeklySummary.modelIdentifier as Any, iso8601.string(from: weeklySummary.generatedAt)]
            )
        }
    }

    public func fetchWeeklySummary(weekStartDate: String) throws -> WeeklySummary? {
        try queue.sync {
            guard let row = try query(
                "SELECT week_start_date, summary, model_identifier, generated_at FROM weekly_summaries WHERE week_start_date = ?",
                [weekStartDate]
            ).first else { return nil }
            return WeeklySummary(
                weekStartDate: row[0] ?? weekStartDate,
                summary: row[1] ?? "",
                modelIdentifier: row[2] ?? nil,
                generatedAt: iso8601.date(from: row[3] ?? "") ?? Date(timeIntervalSince1970: 0)
            )
        }
    }

    public func save(heartbeat: Heartbeat) throws {
        _ = try queue.sync {
            try execute(
                "INSERT INTO heartbeats (timestamp, monitoring_state, schedule_active) VALUES (?, ?, ?)",
                [iso8601.string(from: heartbeat.timestamp), heartbeat.monitoringState, heartbeat.scheduleActive ? 1 : 0]
            )
        }
    }

    public func fetchHeartbeats(since: Date? = nil) throws -> [Heartbeat] {
        try queue.sync {
            let rows = try query(
                "SELECT timestamp, monitoring_state, schedule_active FROM heartbeats \(since == nil ? "" : "WHERE timestamp >= ?") ORDER BY timestamp",
                since.map { [iso8601.string(from: $0)] } ?? []
            )
            return rows.map {
                Heartbeat(
                    timestamp: iso8601.date(from: $0[0] ?? "") ?? Date(timeIntervalSince1970: 0),
                    monitoringState: $0[1] ?? "",
                    scheduleActive: (Int($0[2] ?? "0") ?? 0) != 0
                )
            }
        }
    }

    /// `since` limits the time-series tables; the live UI only needs the last week.
    public func snapshot(since: Date? = nil) throws -> BodyDoubleSnapshot {
        BodyDoubleSnapshot(
            goals: try fetchGoals(),
            rules: try fetchRules(),
            activityEvents: try fetchActivityEvents(since: since),
            episodes: try fetchEpisodes(since: since),
            interventions: try fetchInterventions(since: since),
            heartbeats: try fetchHeartbeats(since: since)
        )
    }

    private func configure() throws {
        try execute("PRAGMA foreign_keys = ON")
        try execute("PRAGMA journal_mode = WAL")
        try execute("PRAGMA synchronous = NORMAL")
    }

    private func migrate() throws {
        try execute(
            """
            CREATE TABLE IF NOT EXISTS schema_migrations (
                identifier TEXT PRIMARY KEY,
                applied_at TIMESTAMP NOT NULL
            )
            """
        )
        for migration in DatabaseMigrations.all {
            let exists = try query("SELECT identifier FROM schema_migrations WHERE identifier = ?", [migration.identifier]).isEmpty == false
            guard !exists else { continue }
            try execute("BEGIN IMMEDIATE TRANSACTION")
            do {
                try executeScript(migration.sql)
                try execute(
                    "INSERT INTO schema_migrations (identifier, applied_at) VALUES (?, ?)",
                    [migration.identifier, iso8601.string(from: Date())]
                )
                try execute("COMMIT")
            } catch {
                _ = try? execute("ROLLBACK")
                throw error
            }
        }
    }

    private func fetchGoalActivities(goalID: String) throws -> (secondary: [String], supporting: [String]) {
        let rows = try query("SELECT kind, text FROM goal_supporting_activities WHERE goal_id = ? ORDER BY rowid", [goalID])
        return (
            secondary: rows.filter { $0[0] == "secondary" }.compactMap { $0[1] },
            supporting: rows.filter { $0[0] == "supporting" }.compactMap { $0[1] }
        )
    }

    private func encodeTime(_ time: TimeOfDay) -> String {
        String(format: "%02d:%02d", time.hour, time.minute)
    }

    private func decodeTime(_ value: String) -> TimeOfDay? {
        let components = value.split(separator: ":").compactMap { Int($0) }
        guard components.count == 2 else { return nil }
        return TimeOfDay(hour: components[0], minute: components[1])
    }

    private func decodeActivityEvent(row: [String?]) throws -> ActivityEvent {
        guard let id = UUID(uuidString: row[0] ?? ""),
              let state = ActivityState(rawValue: row[11] ?? ""),
              let category = ActivityCategory(rawValue: row[12] ?? ""),
              let source = ClassificationSource(rawValue: row[15] ?? "") else {
            throw SQLiteStoreError.decodeFailed("Invalid activity event row.")
        }
        let observation = ObservationMetadata(
            id: id,
            observedAt: iso8601.date(from: row[1] ?? "") ?? Date(timeIntervalSince1970: 0),
            appName: row[2] ?? "",
            appBundleID: row[3] ?? "",
            processID: Int32(row[4] ?? "0") ?? 0,
            windowTitle: row[5] ?? nil,
            browserTabID: row[6].flatMap(Int.init),
            url: row[7] ?? nil,
            domain: row[8] ?? nil,
            pageTitle: row[9] ?? nil,
            idleSeconds: Double(row[10] ?? "0") ?? 0
        )
        let classification = ClassificationResult(
            state: state,
            category: category,
            confidence: Double(row[13] ?? "0") ?? 0,
            goalRelevance: Double(row[14] ?? "0") ?? 0,
            source: source,
            reason: row[16] ?? ""
        )
        var event = ActivityEvent(
            id: id,
            observation: observation,
            classification: classification,
            goalID: row[17].flatMap(UUID.init(uuidString:)),
            episodeID: row[18].flatMap(UUID.init(uuidString:)),
            createdAt: iso8601.date(from: row[20] ?? "") ?? Date(timeIntervalSince1970: 0)
        )
        event.wasCorrected = (Int(row[19] ?? "0") ?? 0) != 0
        return event
    }

    @discardableResult
    private func execute(_ sql: String, _ arguments: [Any] = []) throws -> Int32 {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(errorMessage)
        }
        defer { sqlite3_finalize(statement) }
        try bind(arguments, to: statement)
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE || result == SQLITE_ROW else {
            throw SQLiteStoreError.stepFailed(errorMessage)
        }
        return result
    }

    private func query(_ sql: String, _ arguments: [Any] = []) throws -> [[String?]] {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
            throw SQLiteStoreError.prepareFailed(errorMessage)
        }
        defer { sqlite3_finalize(statement) }
        try bind(arguments, to: statement)

        var rows: [[String?]] = []
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { break }
            guard result == SQLITE_ROW else {
                throw SQLiteStoreError.stepFailed(errorMessage)
            }
            let count = sqlite3_column_count(statement)
            var row: [String?] = []
            for index in 0..<count {
                if sqlite3_column_type(statement, index) == SQLITE_NULL {
                    row.append(nil)
                } else if let text = sqlite3_column_text(statement, index) {
                    row.append(String(cString: text))
                } else {
                    row.append(nil)
                }
            }
            rows.append(row)
        }
        return rows
    }

    private func executeScript(_ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(db, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? errorMessage
            if let error {
                sqlite3_free(error)
            }
            throw SQLiteStoreError.executeFailed(message)
        }
    }

    private func bind(_ arguments: [Any], to statement: OpaquePointer?) throws {
        for (offset, argument) in arguments.enumerated() {
            try bindValue(argument, to: statement, index: Int32(offset + 1))
        }
    }

    private func bindValue(_ argument: Any, to statement: OpaquePointer?, index: Int32) throws {
        let mirror = Mirror(reflecting: argument)
        if mirror.displayStyle == .optional {
            guard let child = mirror.children.first else {
                sqlite3_bind_null(statement, index)
                return
            }
            try bindValue(child.value, to: statement, index: index)
            return
        }

        switch argument {
        case _ as NSNull:
            sqlite3_bind_null(statement, index)
        case let value as String:
            sqlite3_bind_text(statement, index, value, -1, SQLITE_TRANSIENT)
        case let value as Int:
            sqlite3_bind_int64(statement, index, sqlite3_int64(value))
        case let value as Int32:
            sqlite3_bind_int64(statement, index, sqlite3_int64(value))
        case let value as Double:
            sqlite3_bind_double(statement, index, value)
        case let value as Bool:
            sqlite3_bind_int(statement, index, value ? 1 : 0)
        case let value as UUID:
            sqlite3_bind_text(statement, index, value.uuidString, -1, SQLITE_TRANSIENT)
        case let value as Date:
            sqlite3_bind_text(statement, index, iso8601.string(from: value), -1, SQLITE_TRANSIENT)
        default:
            throw SQLiteStoreError.executeFailed("Unsupported SQLite argument: \(type(of: argument))")
        }
    }

    private var errorMessage: String {
        guard let db else { return "database closed" }
        return String(cString: sqlite3_errmsg(db))
    }
}

// MARK: - v2 feed blocking (spec §15)

extension SQLiteStore {
    /// Inserts the default feed rules once. A user who later deletes one does not get it back.
    @discardableResult
    public func seedDefaultFeedRulesIfNeeded(now: Date = Date()) throws -> Bool {
        if (try fetchSetting(key: "feed_rules_seeded", as: Bool.self)) == true { return false }
        let existing = try fetchRules()
        for rule in FeedBlockingDefaults.feedRules(createdAt: now)
        where !existing.contains(where: { $0.pattern.lowercased() == rule.pattern && $0.type == rule.type }) {
            try save(rule: rule)
        }
        try saveSetting(key: "feed_rules_seeded", value: true)
        return true
    }

    public func save(strike: Strike) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO strikes
                (id, unit_id, at, source, target, rule_id, strike_number, card_shown_at, returned_at, time_to_return_seconds, outcome)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    strike.id.uuidString,
                    strike.unitID.uuidString,
                    iso8601.string(from: strike.at),
                    strike.source.rawValue,
                    strike.target,
                    strike.ruleID?.uuidString as Any,
                    strike.strikeNumber,
                    strike.cardShownAt.map(iso8601.string) as Any,
                    strike.returnedAt.map(iso8601.string) as Any,
                    strike.timeToReturnSeconds as Any,
                    strike.outcome?.rawValue as Any
                ]
            )
        }
    }

    public func fetchStrikes(since: Date? = nil) throws -> [Strike] {
        try queue.sync {
            let rows = try query(
                """
                SELECT id, unit_id, at, source, target, rule_id, strike_number, card_shown_at, returned_at,
                       time_to_return_seconds, outcome
                FROM strikes
                WHERE at >= ?
                ORDER BY at
                """,
                [iso8601.string(from: since ?? Date(timeIntervalSince1970: 0))]
            )
            return try rows.map { row in
                guard let id = UUID(uuidString: row[0] ?? ""),
                      let unitID = UUID(uuidString: row[1] ?? ""),
                      let at = iso8601.date(from: row[2] ?? ""),
                      let source = StrikeSource(rawValue: row[3] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid strike row.")
                }
                return Strike(
                    id: id,
                    unitID: unitID,
                    at: at,
                    source: source,
                    target: row[4] ?? "",
                    ruleID: row[5].flatMap(UUID.init(uuidString:)),
                    strikeNumber: Int(row[6] ?? "1") ?? 1,
                    cardShownAt: row[7].flatMap { iso8601.date(from: $0) },
                    returnedAt: row[8].flatMap { iso8601.date(from: $0) },
                    timeToReturnSeconds: row[9].flatMap(Double.init),
                    outcome: row[10].flatMap(StrikeOutcome.init(rawValue:))
                )
            }
        }
    }

    public func save(blockerResponse response: BlockerResponse) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO blocker_responses
                (id, strike_id, created_at, chip, text, next_step, encouragement, proposed_goal_rewrite, accepted, model_id)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [
                    response.id.uuidString,
                    response.strikeID.uuidString,
                    iso8601.string(from: response.createdAt),
                    response.chip?.rawValue as Any,
                    response.text as Any,
                    response.nextStep,
                    response.encouragement,
                    response.proposedGoalRewrite as Any,
                    response.accepted as Any,
                    response.modelID as Any
                ]
            )
        }
    }

    public func fetchBlockerResponses() throws -> [BlockerResponse] {
        try queue.sync {
            let rows = try query(
                """
                SELECT id, strike_id, created_at, chip, text, next_step, encouragement, proposed_goal_rewrite, accepted, model_id
                FROM blocker_responses ORDER BY created_at
                """
            )
            return try rows.map { row in
                guard let id = UUID(uuidString: row[0] ?? ""),
                      let strikeID = UUID(uuidString: row[1] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid blocker response row.")
                }
                return BlockerResponse(
                    id: id,
                    strikeID: strikeID,
                    createdAt: iso8601.date(from: row[2] ?? "") ?? Date(timeIntervalSince1970: 0),
                    chip: row[3].flatMap(BlockerChip.init(rawValue:)),
                    text: row[4] ?? nil,
                    nextStep: row[5] ?? "",
                    encouragement: row[6] ?? "",
                    proposedGoalRewrite: row[7] ?? nil,
                    accepted: row[8].flatMap(Int.init).map { $0 != 0 },
                    modelID: row[9] ?? nil
                )
            }
        }
    }

    /// Saves a read-after URL once; a repeat save keeps the original entry.
    public func save(readAfter item: ReadAfterItem) throws {
        _ = try queue.sync {
            try execute(
                """
                INSERT OR IGNORE INTO read_after (id, url, title, domain, saved_at, opened_at)
                VALUES (?, ?, ?, ?, ?, ?)
                """,
                [
                    item.id.uuidString,
                    item.url,
                    item.title as Any,
                    item.domain,
                    iso8601.string(from: item.savedAt),
                    item.openedAt.map(iso8601.string) as Any
                ]
            )
        }
    }

    public func markReadAfterOpened(id: UUID, at date: Date = Date()) throws {
        _ = try queue.sync {
            try execute("UPDATE read_after SET opened_at = ? WHERE id = ?", [iso8601.string(from: date), id.uuidString])
        }
    }

    public func fetchReadAfter(includeOpened: Bool = false) throws -> [ReadAfterItem] {
        try queue.sync {
            let rows = try query(
                """
                SELECT id, url, title, domain, saved_at, opened_at FROM read_after
                \(includeOpened ? "" : "WHERE opened_at IS NULL")
                ORDER BY saved_at DESC
                """
            )
            return rows.compactMap { row in
                guard let id = UUID(uuidString: row[0] ?? ""), let url = row[1] else { return nil }
                return ReadAfterItem(
                    id: id,
                    url: url,
                    title: row[2] ?? nil,
                    domain: row[3] ?? "",
                    savedAt: iso8601.date(from: row[4] ?? "") ?? Date(timeIntervalSince1970: 0),
                    openedAt: row[5].flatMap { iso8601.date(from: $0) }
                )
            }
        }
    }
}

// MARK: - R2 day model

extension SQLiteStore {
    private static let payloadEncoder = JSONEncoder()
    private static let payloadDecoder = JSONDecoder()

    private func payload<T: Encodable>(_ value: T) throws -> String {
        guard let json = String(data: try Self.payloadEncoder.encode(value), encoding: .utf8) else {
            throw SQLiteStoreError.decodeFailed("Could not encode payload.")
        }
        return json
    }

    private func decodePayload<T: Decodable>(_ json: String?, as type: T.Type) throws -> T {
        guard let data = json?.data(using: .utf8) else { throw SQLiteStoreError.decodeFailed("Missing payload.") }
        return try Self.payloadDecoder.decode(type, from: data)
    }

    public func save(plan: DailyPlan) throws {
        let json = try payload(plan)
        _ = try queue.sync {
            try execute(
                "INSERT OR REPLACE INTO daily_plans (id, local_date, created_at, committed_at, ended_at, payload) VALUES (?, ?, ?, ?, ?, ?)",
                [plan.id.uuidString, plan.localDate, iso8601.string(from: plan.createdAt),
                 plan.committedAt.map(iso8601.string) as Any, plan.endedAt.map(iso8601.string) as Any, json]
            )
        }
    }

    /// The most recent plan for a local date ("yyyy-MM-dd").
    public func fetchPlan(localDate: String) throws -> DailyPlan? {
        try queue.sync {
            let rows = try query("SELECT payload FROM daily_plans WHERE local_date = ? ORDER BY created_at DESC LIMIT 1", [localDate])
            return try rows.first.map { try decodePayload($0[0], as: DailyPlan.self) }
        }
    }

    public func fetchPlans(since: Date) throws -> [DailyPlan] {
        try queue.sync {
            try query("SELECT payload FROM daily_plans WHERE created_at >= ? ORDER BY created_at", [iso8601.string(from: since)])
                .map { try decodePayload($0[0], as: DailyPlan.self) }
        }
    }

    public func save(unit: WorkUnit) throws {
        let json = try payload(unit)
        _ = try queue.sync {
            try execute(
                """
                INSERT OR REPLACE INTO work_units
                (id, plan_id, position, kind, status, planned_start, actual_start, actual_end, checkin, calendar_event_id, payload)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                [unit.id.uuidString, unit.planID.uuidString, unit.position, unit.kind.rawValue, unit.status.rawValue,
                 iso8601.string(from: unit.plannedStart), unit.actualStart.map(iso8601.string) as Any,
                 unit.actualEnd.map(iso8601.string) as Any, unit.checkin?.rawValue as Any,
                 unit.calendarEventID as Any, json]
            )
        }
    }

    public func save(units: [WorkUnit]) throws {
        for unit in units { try save(unit: unit) }
    }

    public func deleteUnit(id: UUID) throws {
        _ = try queue.sync { try execute("DELETE FROM work_units WHERE id = ?", [id.uuidString]) }
    }

    public func fetchUnits(planID: UUID) throws -> [WorkUnit] {
        try queue.sync {
            try query("SELECT payload FROM work_units WHERE plan_id = ? ORDER BY position", [planID.uuidString])
                .map { try decodePayload($0[0], as: WorkUnit.self) }
        }
    }

    public func fetchUnits(since: Date) throws -> [WorkUnit] {
        try queue.sync {
            try query("SELECT payload FROM work_units WHERE planned_start >= ? ORDER BY planned_start", [iso8601.string(from: since)])
                .map { try decodePayload($0[0], as: WorkUnit.self) }
        }
    }

    public func fetchUnit(id: UUID) throws -> WorkUnit? {
        try queue.sync {
            try query("SELECT payload FROM work_units WHERE id = ?", [id.uuidString]).first
                .map { try decodePayload($0[0], as: WorkUnit.self) }
        }
    }

    public func save(breakRecord: BreakRecord) throws {
        let json = try payload(breakRecord)
        _ = try queue.sync {
            try execute(
                "INSERT OR REPLACE INTO breaks (id, unit_id, started_at, planned_end, ended_at, payload) VALUES (?, ?, ?, ?, ?, ?)",
                [breakRecord.id.uuidString, breakRecord.unitID.uuidString, iso8601.string(from: breakRecord.startedAt),
                 iso8601.string(from: breakRecord.plannedEnd), breakRecord.endedAt.map(iso8601.string) as Any, json]
            )
        }
    }

    public func fetchBreaks(since: Date) throws -> [BreakRecord] {
        try queue.sync {
            try query("SELECT payload FROM breaks WHERE started_at >= ? ORDER BY started_at", [iso8601.string(from: since)])
                .map { try decodePayload($0[0], as: BreakRecord.self) }
        }
    }

    public func save(pause: PauseRecord) throws {
        _ = try queue.sync {
            try execute(
                "INSERT OR REPLACE INTO pauses (id, started_at, planned_end, ended_at, reason) VALUES (?, ?, ?, ?, ?)",
                [pause.id.uuidString, iso8601.string(from: pause.startedAt), iso8601.string(from: pause.plannedEnd),
                 pause.endedAt.map(iso8601.string) as Any, pause.reason]
            )
        }
    }

    public func fetchPauses(since: Date) throws -> [PauseRecord] {
        try queue.sync {
            let rows = try query(
                "SELECT id, started_at, planned_end, ended_at, reason FROM pauses WHERE started_at >= ? ORDER BY started_at",
                [iso8601.string(from: since)]
            )
            return try rows.map { row in
                guard let id = UUID(uuidString: row[0] ?? ""),
                      let start = iso8601.date(from: row[1] ?? ""),
                      let end = iso8601.date(from: row[2] ?? "") else {
                    throw SQLiteStoreError.decodeFailed("Invalid pause row.")
                }
                var pause = try PauseRecord(id: id, startedAt: start, minutes: PauseRecord.maximumMinutes, reason: row[4] ?? "pause",
                                            endedAt: row[3].flatMap { iso8601.date(from: $0) })
                pause.plannedEnd = end
                return pause
            }
        }
    }

    public func append(dayStateLog entry: DayStateLogEntry) throws {
        _ = try queue.sync {
            try execute(
                "INSERT INTO day_state_log (id, at, state, reason) VALUES (?, ?, ?, ?)",
                [entry.id.uuidString, iso8601.string(from: entry.at), entry.state.rawValue, entry.reason]
            )
        }
    }

    public func fetchDayStateLog(since: Date) throws -> [DayStateLogEntry] {
        try queue.sync {
            try query("SELECT id, at, state, reason FROM day_state_log WHERE at >= ? ORDER BY at", [iso8601.string(from: since)])
                .compactMap { row in
                    guard let id = UUID(uuidString: row[0] ?? ""), let at = iso8601.date(from: row[1] ?? ""),
                          let state = DayState(rawValue: row[2] ?? "") else { return nil }
                    return DayStateLogEntry(id: id, at: at, state: state, reason: row[3] ?? "")
                }
        }
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
