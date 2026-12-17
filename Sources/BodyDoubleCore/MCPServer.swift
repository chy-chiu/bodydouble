import Foundation

// Read-only MCP server (Model Context Protocol, JSON-RPC 2.0 over stdio) so other agents can look at
// BodyDouble's data: today's plan, where time went, screen time, strikes and timelapse files.
// Nothing here writes to the database or changes app state.

public final class BodyDoubleMCPServer {
    public static let serverName = "bodydouble"
    public static let serverVersion = "0.1.0"
    public static let defaultProtocolVersion = "2025-06-18"

    private let store: SQLiteStore
    private let timelapseRoot: URL
    private let now: () -> Date
    private let calendar: Calendar

    public init(store: SQLiteStore, timelapseRoot: URL = TimelapsePaths.root(), calendar: Calendar = .current, now: @escaping () -> Date = Date.init) {
        self.store = store
        self.timelapseRoot = timelapseRoot
        self.calendar = calendar
        self.now = now
    }

    // MARK: JSON-RPC

    /// Handles one JSON-RPC message. Returns the response object, or nil for notifications.
    public func handle(_ message: [String: Any]) -> [String: Any]? {
        let id = message["id"]
        let method = message["method"] as? String ?? ""
        let params = message["params"] as? [String: Any] ?? [:]
        guard id != nil else { return nil } // notifications (initialized, cancelled, …) need no reply

        switch method {
        case "initialize":
            let requested = params["protocolVersion"] as? String
            return result(id, [
                "protocolVersion": requested ?? Self.defaultProtocolVersion,
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": Self.serverName, "version": Self.serverVersion],
                "instructions": "Read-only view of the user's BodyDouble focus app: today's plan and work sessions (called units in the data), where their time went (per site or app, per session), daily screen time, strikes (blocked distractions) and timelapse recordings. Times are local. Nothing can be changed through this server."
            ])
        case "ping":
            return result(id, [:])
        case "tools/list":
            return result(id, ["tools": Self.tools])
        case "tools/call":
            let name = params["name"] as? String ?? ""
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            do {
                let value = try call(name, arguments)
                let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
                return result(id, ["content": [["type": "text", "text": String(decoding: data, as: UTF8.self)]], "isError": false])
            } catch {
                return result(id, ["content": [["type": "text", "text": "Error: \(error.localizedDescription)"]], "isError": true])
            }
        default:
            return ["jsonrpc": "2.0", "id": id as Any, "error": ["code": -32601, "message": "Method not found: \(method)"]]
        }
    }

    private func result(_ id: Any?, _ value: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id as Any, "result": value]
    }

    // MARK: Tools

    static var dateProperty: [String: Any] { ["type": "string", "description": "Local date as YYYY-MM-DD. Defaults to today."] }

    public static var tools: [[String: Any]] {
        [
            tool("get_today", "Today's plan and units (title, goal, planned and actual times, status, check-in, strikes), plus totals: screen time, off-task time, strikes and the top sites/apps.",
                 ["date": dateProperty]),
            tool("get_time_breakdown", "Where time went on a day, or during one unit: minutes per site (browser) or app, with off-task minutes. Away time is excluded. Set include_segments for the ordered timeline.",
                 ["date": dateProperty,
                  "unit_id": ["type": "string", "description": "Limit to one unit's start–end (from get_today)."],
                  "include_segments": ["type": "boolean", "description": "Also return the merged timeline segments (start, end, context, state)."]]),
            tool("get_screen_time", "Screen time per day for the last N days (default 7, max 31): active minutes, off-task minutes and top sites/apps, plus totals across the range.",
                 ["days": ["type": "integer", "minimum": 1, "maximum": 31]]),
            tool("get_strikes", "Strikes on a day: each time a blocked feed, off-limits app or title rule fired during a unit, with time to return to work.",
                 ["date": dateProperty]),
            tool("list_timelapses", "Timelapse recordings for a day (one per unit, plus 'Between units' segments): title, frame count, video length, first/last frame time and the .mp4 file paths.",
                 ["date": dateProperty]),
            tool("get_activity_samples", "Raw 10-second activity samples between two times (default: the last hour, at most 500): app, site, window or page title, state and the classifier's reason.",
                 ["from": ["type": "string", "description": "ISO 8601 start time."],
                  "to": ["type": "string", "description": "ISO 8601 end time."],
                  "limit": ["type": "integer", "minimum": 1, "maximum": 500]])
        ]
    }

    private static func tool(_ name: String, _ description: String, _ properties: [String: Any]) -> [String: Any] {
        [
            "name": name,
            "description": description,
            "inputSchema": ["type": "object", "properties": properties, "additionalProperties": false],
            "annotations": ["readOnlyHint": true, "openWorldHint": false]
        ]
    }

    public func call(_ name: String, _ arguments: [String: Any]) throws -> [String: Any] {
        switch name {
        case "get_today": return try today(day: try day(arguments["date"]))
        case "get_time_breakdown":
            return try breakdown(day: try day(arguments["date"]), unitID: arguments["unit_id"] as? String,
                                 includeSegments: arguments["include_segments"] as? Bool ?? false)
        case "get_screen_time": return try screenTime(days: min(max(arguments["days"] as? Int ?? 7, 1), 31))
        case "get_strikes": return try strikes(day: try day(arguments["date"]))
        case "list_timelapses": return timelapses(day: try day(arguments["date"]))
        case "get_activity_samples":
            return try samples(from: try time(arguments["from"]) ?? now().addingTimeInterval(-3600),
                               to: try time(arguments["to"]) ?? now(),
                               limit: min(max(arguments["limit"] as? Int ?? 200, 1), 500))
        default: throw MCPError("Unknown tool \(name)")
        }
    }

    // MARK: Tool bodies

    private func today(day: Date) throws -> [String: Any] {
        let localDate = LocalDate.string(day)
        let plan = try store.fetchPlan(localDate: localDate)
        let units = try plan.map { try store.fetchUnits(planID: $0.id) } ?? []
        let usage = try dayUsage(day)
        let strikes = try dayStrikes(day)
        return [
            "date": localDate,
            "plan": plan.map { plan -> [String: Any] in
                ["committed": plan.committedAt.map(iso) as Any, "ended": plan.endedAt.map(iso) as Any, "no_work_day": plan.noWork]
            } as Any,
            "units": units.sorted { $0.position < $1.position }.map(unitJSON),
            "screen_time_minutes": minutes(usage.activeSeconds),
            "off_task_minutes": minutes(usage.distractedSeconds),
            "strike_count": strikes.count,
            "top": usage.totals.prefix(8).map(totalJSON)
        ]
    }

    private func breakdown(day: Date, unitID: String?, includeSegments: Bool) throws -> [String: Any] {
        var from = calendar.startOfDay(for: day)
        var to = min(calendar.date(byAdding: .day, value: 1, to: from) ?? from, now())
        var unitTitle: String?
        if let unitID {
            guard let id = UUID(uuidString: unitID), let unit = try store.fetchUnit(id: id) else { throw MCPError("No unit \(unitID)") }
            guard let start = unit.actualStart else { throw MCPError("Unit “\(unit.title)” has not started") }
            from = start
            to = unit.actualEnd ?? min(now(), unit.dueEnd)
            unitTitle = unit.title
        }
        let events = try store.fetchActivityEvents(since: from.addingTimeInterval(-ActivityTimeline.maxSampleSeconds)).filter { $0.observedAt < to }
        let segments = ActivityTimeline.segments(events: events, from: from, to: to).filter { $0.context != ActivityTimeline.awayContext }
        var value: [String: Any] = [
            "from": iso(from), "to": iso(to),
            "active_minutes": minutes(segments.reduce(0) { $0 + $1.seconds }),
            "totals": ActivityTimeline.totals(segments).map(totalJSON)
        ]
        if let unitTitle { value["unit"] = unitTitle }
        if includeSegments {
            value["segments"] = segments.map {
                ["start": iso($0.start), "end": iso($0.end), "context": $0.context, "state": $0.state.rawValue, "seconds": Int($0.seconds)] as [String: Any]
            }
        }
        return value
    }

    private func screenTime(days count: Int) throws -> [String: Any] {
        let today = calendar.startOfDay(for: now())
        let days = (0..<count).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        let events = try store.fetchActivityEvents(since: days.first ?? today)
        let usage = ActivityTimeline.dailyUsage(events: events, days: days, now: now(), calendar: calendar)
        let recorded = usage.filter { $0.activeSeconds > 0 }
        return [
            "days": usage.map { day -> [String: Any] in
                ["date": LocalDate.string(day.day), "active_minutes": minutes(day.activeSeconds),
                 "off_task_minutes": minutes(day.distractedSeconds), "top": day.totals.prefix(5).map(totalJSON)]
            },
            "daily_average_minutes": recorded.isEmpty ? 0 : minutes(recorded.reduce(0) { $0 + $1.activeSeconds } / Double(recorded.count)),
            "total_minutes": minutes(usage.reduce(0) { $0 + $1.activeSeconds }),
            "top": ActivityTimeline.combine(usage).prefix(10).map(totalJSON)
        ]
    }

    private func strikes(day: Date) throws -> [String: Any] {
        let list = try dayStrikes(day)
        return [
            "date": LocalDate.string(day),
            "strikes": list.map { strike -> [String: Any] in
                ["at": iso(strike.at), "source": strike.source.rawValue, "target": strike.target, "number_in_unit": strike.strikeNumber,
                 "unit_id": strike.unitID.uuidString, "outcome": strike.outcome?.rawValue as Any,
                 "seconds_to_return": strike.timeToReturnSeconds.map { Int($0) } as Any]
            }
        ]
    }

    private func timelapses(day: Date) -> [String: Any] {
        let localDate = LocalDate.string(day)
        let folder = TimelapsePaths.directory(localDate: localDate, root: timelapseRoot)
        return [
            "date": localDate,
            "folder": folder.path,
            "recordings": TimelapsePaths.loadRecordings(localDate: localDate, root: timelapseRoot).map { recording -> [String: Any] in
                [
                    "title": recording.unitTitle,
                    "kind": recording.isUnit ? "unit" : "between_units",
                    "unit_id": recording.isUnit ? recording.unitID.uuidString : NSNull(),
                    "frames": recording.frameTimes.count,
                    "video_seconds": NSDecimalNumber(string: String(format: "%.1f", recording.playbackSeconds)),
                    "first_frame": recording.frameTimes.first.map(iso) as Any,
                    "last_frame": recording.frameTimes.last.map(iso) as Any,
                    "files": recording.allFiles.map { folder.appendingPathComponent($0).path }
                        .filter { FileManager.default.fileExists(atPath: $0) },
                    "markers": recording.markers.map { ["kind": $0.kind.rawValue, "at": iso($0.at)] }
                ]
            }
        ]
    }

    private func samples(from: Date, to: Date, limit: Int) throws -> [String: Any] {
        let events = try store.fetchActivityEvents(since: from).filter { $0.observedAt <= to }.suffix(limit)
        return [
            "from": iso(from), "to": iso(to), "count": events.count,
            "samples": events.map { event -> [String: Any] in
                ["at": iso(event.observedAt), "app": event.appName, "bundle_id": event.appBundleID,
                 "domain": event.domain as Any? ?? NSNull(), "title": (event.pageTitle ?? event.windowTitle) as Any? ?? NSNull(),
                 "state": event.state.rawValue, "category": event.category.rawValue,
                 "source": event.classificationSource.rawValue, "reason": event.reason]
            }
        ]
    }

    // MARK: Helpers

    private func dayUsage(_ day: Date) throws -> DayUsage {
        let start = calendar.startOfDay(for: day)
        let events = try store.fetchActivityEvents(since: start.addingTimeInterval(-ActivityTimeline.maxSampleSeconds))
        return ActivityTimeline.dailyUsage(events: events, days: [start], now: now(), calendar: calendar)[0]
    }

    private func dayStrikes(_ day: Date) throws -> [Strike] {
        let start = calendar.startOfDay(for: day)
        let end = calendar.date(byAdding: .day, value: 1, to: start) ?? start
        return try store.fetchStrikes(since: start).filter { $0.at < end }
    }

    private func unitJSON(_ unit: WorkUnit) -> [String: Any] {
        [
            "id": unit.id.uuidString, "title": unit.title, "goal": unit.goal, "kind": unit.kind.rawValue,
            "planned_start": iso(unit.plannedStart), "planned_minutes": unit.plannedMinutes,
            "actual_start": unit.actualStart.map(iso) as Any, "actual_end": unit.actualEnd.map(iso) as Any,
            "status": unit.status.rawValue, "checkin": unit.checkin?.rawValue as Any,
            "note": (unit.checkinNote ?? unit.skipReason) as Any? ?? NSNull(), "strikes": unit.strikes
        ]
    }

    private func totalJSON(_ total: ContextTotal) -> [String: Any] {
        ["name": total.context, "minutes": minutes(total.seconds), "off_task_minutes": minutes(total.distractedSeconds)]
    }

    /// Minutes to one decimal, as a decimal number so JSON shows 3.1 rather than 3.1000000000000001.
    private func minutes(_ seconds: TimeInterval) -> NSDecimalNumber {
        NSDecimalNumber(string: String(format: "%.1f", seconds / 60))
    }

    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = calendar.timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }

    private func day(_ value: Any?) throws -> Date {
        guard let text = value as? String, !text.isEmpty else { return now() }
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
            throw MCPError("Dates look like 2026-12-16")
        }
        return date
    }

    private func time(_ value: Any?) throws -> Date? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        let full = ISO8601DateFormatter()
        full.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let plain = ISO8601DateFormatter()
        guard let date = full.date(from: text) ?? plain.date(from: text) else { throw MCPError("Times look like 2026-12-16T09:30:00Z") }
        return date
    }
}

public struct MCPError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
