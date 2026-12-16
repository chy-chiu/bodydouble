import Foundation

public struct DatabaseMigration: Sendable {
    public var identifier: String
    public var sql: String

    public init(identifier: String, sql: String) {
        self.identifier = identifier
        self.sql = sql
    }
}

public enum DatabaseMigrations {
    public static let all: [DatabaseMigration] = [
        DatabaseMigration(identifier: "001_initial_schema", sql: initialSchema),
        DatabaseMigration(identifier: "002_feed_blocking", sql: feedBlockingSchema),
        DatabaseMigration(identifier: "003_day_model", sql: dayModelSchema)
    ]

    /// v2 R2: daily plans, work units, breaks, pauses and the day-state log.
    /// Each row keeps the queried fields as columns and the full record as JSON in `payload`.
    public static let dayModelSchema = """
    CREATE TABLE daily_plans (
        id TEXT PRIMARY KEY,
        local_date TEXT NOT NULL,
        created_at TIMESTAMP NOT NULL,
        committed_at TIMESTAMP NULL,
        ended_at TIMESTAMP NULL,
        payload TEXT NOT NULL
    );
    CREATE INDEX daily_plans_local_date ON daily_plans(local_date);

    CREATE TABLE work_units (
        id TEXT PRIMARY KEY,
        plan_id TEXT NOT NULL REFERENCES daily_plans(id) ON DELETE CASCADE,
        position INTEGER NOT NULL,
        kind TEXT NOT NULL,
        status TEXT NOT NULL,
        planned_start TIMESTAMP NOT NULL,
        actual_start TIMESTAMP NULL,
        actual_end TIMESTAMP NULL,
        checkin TEXT NULL,
        calendar_event_id TEXT NULL,
        payload TEXT NOT NULL
    );
    CREATE INDEX work_units_plan ON work_units(plan_id, position);
    CREATE INDEX work_units_start ON work_units(planned_start);

    CREATE TABLE breaks (
        id TEXT PRIMARY KEY,
        unit_id TEXT NOT NULL,
        started_at TIMESTAMP NOT NULL,
        planned_end TIMESTAMP NOT NULL,
        ended_at TIMESTAMP NULL,
        payload TEXT NOT NULL
    );
    CREATE INDEX breaks_started ON breaks(started_at);

    CREATE TABLE pauses (
        id TEXT PRIMARY KEY,
        started_at TIMESTAMP NOT NULL,
        planned_end TIMESTAMP NOT NULL,
        ended_at TIMESTAMP NULL,
        reason TEXT NOT NULL
    );
    CREATE INDEX pauses_started ON pauses(started_at);

    CREATE TABLE day_state_log (
        id TEXT PRIMARY KEY,
        at TIMESTAMP NOT NULL,
        state TEXT NOT NULL,
        reason TEXT NOT NULL
    );
    CREATE INDEX day_state_log_at ON day_state_log(at);
    """

    /// v2 R1: feed rules, strikes, blocker responses, read-after list.
    /// `interventions` is rebuilt so card interventions (which have no distraction episode)
    /// can reference a strike instead; `episode_id` keeps its column but loses the foreign key.
    public static let feedBlockingSchema = """
    ALTER TABLE rules ADD COLUMN instant_block BOOLEAN NOT NULL DEFAULT 0;

    ALTER TABLE activity_events ADD COLUMN unit_id TEXT NULL;
    ALTER TABLE activity_events ADD COLUMN day_state TEXT NULL;

    CREATE TABLE interventions_v2 (
        id TEXT PRIMARY KEY,
        episode_id TEXT NOT NULL,
        created_at TIMESTAMP NOT NULL,
        stage INTEGER NOT NULL,
        surface TEXT NOT NULL,
        title TEXT NOT NULL,
        message TEXT NOT NULL,
        suggested_next_action TEXT NULL,
        model_id TEXT NULL,
        delivery_success BOOLEAN NOT NULL,
        user_action TEXT NULL,
        unit_id TEXT NULL,
        strike_id TEXT NULL
    );
    INSERT INTO interventions_v2
        (id, episode_id, created_at, stage, surface, title, message, suggested_next_action, model_id, delivery_success, user_action)
        SELECT id, episode_id, created_at, stage, surface, title, message, suggested_next_action, model_id, delivery_success, user_action
        FROM interventions;
    DROP TABLE interventions;
    ALTER TABLE interventions_v2 RENAME TO interventions;

    CREATE TABLE IF NOT EXISTS strikes (
        id TEXT PRIMARY KEY,
        unit_id TEXT NOT NULL,
        at TIMESTAMP NOT NULL,
        source TEXT NOT NULL,
        target TEXT NOT NULL,
        rule_id TEXT NULL,
        strike_number INTEGER NOT NULL,
        card_shown_at TIMESTAMP NULL,
        returned_at TIMESTAMP NULL,
        time_to_return_seconds REAL NULL,
        outcome TEXT NULL
    );
    CREATE INDEX IF NOT EXISTS strikes_unit_at ON strikes(unit_id, at);

    CREATE TABLE IF NOT EXISTS blocker_responses (
        id TEXT PRIMARY KEY,
        strike_id TEXT NOT NULL,
        created_at TIMESTAMP NOT NULL,
        chip TEXT NULL,
        text TEXT NULL,
        next_step TEXT NOT NULL,
        encouragement TEXT NOT NULL,
        proposed_goal_rewrite TEXT NULL,
        accepted BOOLEAN NULL,
        model_id TEXT NULL
    );

    CREATE TABLE IF NOT EXISTS read_after (
        id TEXT PRIMARY KEY,
        url TEXT NOT NULL UNIQUE,
        title TEXT NULL,
        domain TEXT NOT NULL,
        saved_at TIMESTAMP NOT NULL,
        opened_at TIMESTAMP NULL
    );
    """

    public static let initialSchema = """
    CREATE TABLE IF NOT EXISTS settings (
        key TEXT PRIMARY KEY,
        value_json TEXT NOT NULL,
        updated_at TIMESTAMP NOT NULL
    );

    CREATE TABLE IF NOT EXISTS schedules (
        id TEXT PRIMARY KEY,
        weekday INTEGER NOT NULL,
        start_time TEXT NOT NULL,
        end_time TEXT NOT NULL,
        enabled BOOLEAN NOT NULL
    );

    CREATE TABLE IF NOT EXISTS goals (
        id TEXT PRIMARY KEY,
        local_date TEXT NOT NULL,
        primary_goal TEXT NOT NULL,
        completion_percentage REAL NOT NULL DEFAULT 0,
        is_complete BOOLEAN NOT NULL DEFAULT 0,
        created_at TIMESTAMP NOT NULL,
        updated_at TIMESTAMP NOT NULL
    );

    CREATE TABLE IF NOT EXISTS goal_supporting_activities (
        id TEXT PRIMARY KEY,
        goal_id TEXT NOT NULL REFERENCES goals(id),
        kind TEXT NOT NULL,
        text TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS activity_events (
        id TEXT PRIMARY KEY,
        observed_at TIMESTAMP NOT NULL,
        app_name TEXT NOT NULL,
        app_bundle_id TEXT NOT NULL,
        process_id INTEGER NOT NULL,
        window_title TEXT NULL,
        browser_tab_id INTEGER NULL,
        url TEXT NULL,
        domain TEXT NULL,
        page_title TEXT NULL,
        idle_seconds REAL NOT NULL,
        state TEXT NOT NULL,
        category TEXT NOT NULL,
        confidence REAL NOT NULL,
        goal_relevance REAL NOT NULL,
        classification_source TEXT NOT NULL,
        reason TEXT NOT NULL,
        goal_id TEXT NULL,
        episode_id TEXT NULL,
        was_corrected BOOLEAN NOT NULL DEFAULT 0,
        created_at TIMESTAMP NOT NULL
    );

    CREATE TABLE IF NOT EXISTS activity_intervals (
        id TEXT PRIMARY KEY,
        started_at TIMESTAMP NOT NULL,
        ended_at TIMESTAMP NOT NULL,
        state TEXT NOT NULL,
        category TEXT NOT NULL,
        goal_id TEXT NULL,
        episode_id TEXT NULL
    );

    CREATE TABLE IF NOT EXISTS classification_corrections (
        id TEXT PRIMARY KEY,
        activity_event_id TEXT NOT NULL REFERENCES activity_events(id),
        original_state TEXT NOT NULL,
        original_category TEXT NOT NULL,
        corrected_state TEXT NOT NULL,
        corrected_category TEXT NOT NULL,
        note TEXT NULL,
        created_at TIMESTAMP NOT NULL
    );

    CREATE TABLE IF NOT EXISTS rules (
        id TEXT PRIMARY KEY,
        type TEXT NOT NULL,
        pattern TEXT NOT NULL,
        match_mode TEXT NOT NULL,
        category TEXT NOT NULL,
        enabled BOOLEAN NOT NULL,
        auto_close BOOLEAN NOT NULL,
        allow_forced_termination BOOLEAN NOT NULL DEFAULT 0,
        created_at TIMESTAMP NOT NULL
    );

    CREATE TABLE IF NOT EXISTS distraction_episodes (
        id TEXT PRIMARY KEY,
        started_at TIMESTAMP NOT NULL,
        confirmed_at TIMESTAMP NOT NULL,
        ended_at TIMESTAMP NULL,
        state TEXT NOT NULL,
        category TEXT NOT NULL,
        trigger_source TEXT NOT NULL,
        app_bundle_id TEXT NULL,
        browser_tab_id INTEGER NULL,
        domain TEXT NULL,
        highest_intervention_stage INTEGER NOT NULL,
        time_to_return_seconds REAL NULL,
        verified_return_at TIMESTAMP NULL,
        subsequent_focus_duration_seconds REAL NULL,
        return_confidence REAL NULL,
        outcome TEXT NULL
    );

    CREATE TABLE IF NOT EXISTS interventions (
        id TEXT PRIMARY KEY,
        episode_id TEXT NOT NULL REFERENCES distraction_episodes(id),
        created_at TIMESTAMP NOT NULL,
        stage INTEGER NOT NULL,
        surface TEXT NOT NULL,
        title TEXT NOT NULL,
        message TEXT NOT NULL,
        suggested_next_action TEXT NULL,
        model_id TEXT NULL,
        delivery_success BOOLEAN NOT NULL,
        user_action TEXT NULL
    );

    CREATE TABLE IF NOT EXISTS return_observations (
        id TEXT PRIMARY KEY,
        episode_id TEXT NOT NULL REFERENCES distraction_episodes(id),
        observed_at TIMESTAMP NOT NULL,
        state TEXT NOT NULL,
        category TEXT NOT NULL
    );

    CREATE TABLE IF NOT EXISTS chat_sessions (
        id TEXT PRIMARY KEY,
        title TEXT NULL,
        created_at TIMESTAMP NOT NULL,
        updated_at TIMESTAMP NOT NULL
    );

    CREATE TABLE IF NOT EXISTS chat_messages (
        id TEXT PRIMARY KEY,
        session_id TEXT NOT NULL REFERENCES chat_sessions(id),
        created_at TIMESTAMP NOT NULL,
        role TEXT NOT NULL,
        text TEXT NOT NULL,
        related_episode_id TEXT NULL,
        related_goal_id TEXT NULL,
        tool_calls_json TEXT NULL,
        tool_results_json TEXT NULL,
        model_identifier TEXT NULL
    );

    CREATE TABLE IF NOT EXISTS daily_summaries (
        local_date TEXT PRIMARY KEY,
        base_score REAL NULL,
        score_adjustment REAL NULL,
        final_score REAL NULL,
        adjustment_reason TEXT NULL,
        model_identifier TEXT NULL,
        summary TEXT NULL,
        generated_at TIMESTAMP NOT NULL
    );

    CREATE TABLE IF NOT EXISTS weekly_summaries (
        week_start_date TEXT PRIMARY KEY,
        summary TEXT NOT NULL,
        model_identifier TEXT NULL,
        generated_at TIMESTAMP NOT NULL
    );

    CREATE TABLE IF NOT EXISTS heartbeats (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        timestamp TIMESTAMP NOT NULL,
        monitoring_state TEXT NOT NULL,
        schedule_active BOOLEAN NOT NULL
    );

    CREATE TABLE IF NOT EXISTS model_registry (
        id TEXT PRIMARY KEY,
        kind TEXT NOT NULL,
        local_path TEXT NULL,
        offline_ready BOOLEAN NOT NULL,
        metadata_json TEXT NULL,
        updated_at TIMESTAMP NOT NULL
    );

    CREATE TABLE IF NOT EXISTS model_runs (
        id TEXT PRIMARY KEY,
        model_id TEXT NOT NULL,
        operation TEXT NOT NULL,
        started_at TIMESTAMP NOT NULL,
        ended_at TIMESTAMP NULL,
        success BOOLEAN NOT NULL,
        latency_ms REAL NULL,
        schema_valid BOOLEAN NULL,
        error TEXT NULL
    );
    """
}
