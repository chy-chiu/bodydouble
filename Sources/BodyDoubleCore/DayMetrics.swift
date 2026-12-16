import Foundation

// Spec §13: v2 dashboard metrics. Time to return is the headline. Language stays non-causal.

public struct UnitCounts: Codable, Equatable, Sendable {
    public var planned = 0
    public var done = 0
    public var partly = 0
    public var notDone = 0
    public var skipped = 0
    public var missed = 0

    public init() {}

    public init(_ units: [WorkUnit]) {
        planned = units.count
        for unit in units {
            switch unit.status {
            case .done: done += 1
            case .partial: partly += 1
            case .notDone: notDone += 1
            case .skipped: skipped += 1
            case .missed: missed += 1
            case .planned, .active: break
            }
        }
    }
}

public struct NamedCount: Codable, Equatable, Sendable {
    public var name: String
    public var count: Int

    public init(name: String, count: Int) {
        self.name = name
        self.count = count
    }
}

public struct V2DailyMetrics: Codable, Equatable, Sendable {
    public var localDate: String
    public var units: UnitCounts
    public var focusedMinutesInUnits: Double
    public var medianTimeToReturnSeconds: Double?
    public var strikeCount: Int
    public var returnedWithin60: Int
    public var strikesBySite: [NamedCount]
    public var strikesByHour: [Int: Int]
    public var pausedMinutes: Double
    public var pauseReasons: [String]

    /// "Cards were followed by a return within 60 s in 9 of 12 strikes."
    public var returnSentence: String? {
        guard strikeCount > 0 else { return nil }
        return "Cards were followed by a return within 60 s in \(returnedWithin60) of \(strikeCount) strike\(strikeCount == 1 ? "" : "s")."
    }
}

public struct ReturnTrend: Equatable, Sendable {
    public var todaySeconds: Double?
    public var previousSevenDaySeconds: Double?

    public init(todaySeconds: Double?, previousSevenDaySeconds: Double?) {
        self.todaySeconds = todaySeconds
        self.previousSevenDaySeconds = previousSevenDaySeconds
    }

    /// Negative means faster returns today than the last 7 days.
    public var deltaSeconds: Double? {
        guard let todaySeconds, let previousSevenDaySeconds else { return nil }
        return todaySeconds - previousSevenDaySeconds
    }

    public var sentence: String? {
        guard let delta = deltaSeconds else { return nil }
        if abs(delta) < 5 { return "About the same as the last 7 days." }
        return String(format: "%.0f s %@ than the last 7 days.", abs(delta), delta < 0 ? "faster" : "slower")
    }
}

public enum V2Metrics {
    public static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 0 ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    /// Strike targets are domains or bundle IDs; this maps bundle IDs to readable names when given.
    public static func daily(
        localDate: String,
        units: [WorkUnit],
        strikes: [Strike],
        intervals: [ActivityInterval],
        pauses: [PauseRecord] = [],
        displayName: (String) -> String = { $0 },
        calendar: Calendar = .current
    ) -> V2DailyMetrics {
        let ttr = strikes.compactMap(\.timeToReturnSeconds)
        var byHour: [Int: Int] = [:]
        for strike in strikes {
            byHour[calendar.component(.hour, from: strike.at), default: 0] += 1
        }
        let unitWindows = units.compactMap { unit -> DateInterval? in
            guard let start = unit.actualStart else { return nil }
            let end = unit.actualEnd ?? unit.dueEnd
            return end > start ? DateInterval(start: start, end: end) : nil
        }
        var focused = 0.0
        for interval in intervals where interval.state == .onTask {
            let span = DateInterval(start: interval.startedAt, end: max(interval.endedAt, interval.startedAt))
            for window in unitWindows {
                if let overlap = span.intersection(with: window) { focused += overlap.duration }
            }
        }
        let paused = pauses.reduce(0.0) { $0 + (($1.endedAt ?? $1.plannedEnd).timeIntervalSince($1.startedAt)) }
        return V2DailyMetrics(
            localDate: localDate,
            units: UnitCounts(units),
            focusedMinutesInUnits: focused / 60,
            medianTimeToReturnSeconds: median(ttr),
            strikeCount: strikes.count,
            returnedWithin60: ttr.filter { $0 <= 60 }.count,
            strikesBySite: V2Week.topSites(strikes, limit: 50, displayName: displayName),
            strikesByHour: byHour,
            pausedMinutes: max(paused, 0) / 60,
            pauseReasons: pauses.map(\.reason)
        )
    }

    /// Today's median vs the median of all returns over the previous 7 days.
    public static func returnTrend(today: [Strike], previousSevenDays: [Strike]) -> ReturnTrend {
        ReturnTrend(
            todaySeconds: median(today.compactMap(\.timeToReturnSeconds)),
            previousSevenDaySeconds: median(previousSevenDays.compactMap(\.timeToReturnSeconds))
        )
    }

    /// Splits records into local days (yyyy-MM-dd).
    public static func groupByDay<T>(_ items: [T], date: (T) -> Date, calendar: Calendar = .current) -> [String: [T]] {
        Dictionary(grouping: items) { LocalDate.string(date($0), calendar: calendar) }
    }
}

public struct V2WeekRow: Equatable, Sendable {
    public var localDate: String
    public var unitsDone: Int
    public var unitsPlanned: Int
    public var medianTimeToReturnSeconds: Double?
    public var strikes: Int
}

public enum V2Week {
    public static func rows(days: [String], units: [WorkUnit], strikes: [Strike], calendar: Calendar = .current) -> [V2WeekRow] {
        let unitsByDay = V2Metrics.groupByDay(units, date: { $0.plannedStart }, calendar: calendar)
        let strikesByDay = V2Metrics.groupByDay(strikes, date: { $0.at }, calendar: calendar)
        return days.map { day in
            let dayUnits = unitsByDay[day] ?? []
            let dayStrikes = strikesByDay[day] ?? []
            return V2WeekRow(
                localDate: day,
                unitsDone: dayUnits.filter { $0.status == .done || $0.status == .partial }.count,
                unitsPlanned: dayUnits.filter { $0.status != .skipped }.count,
                medianTimeToReturnSeconds: V2Metrics.median(dayStrikes.compactMap(\.timeToReturnSeconds)),
                strikes: dayStrikes.count
            )
        }
    }

    public static func topSites(_ strikes: [Strike], limit: Int = 5, displayName: (String) -> String = { $0 }) -> [NamedCount] {
        var counts: [String: Int] = [:]
        for strike in strikes { counts[displayName(strike.target), default: 0] += 1 }
        let named: [NamedCount] = counts.map { NamedCount(name: $0.key, count: $0.value) }
        let sorted = named.sorted { lhs, rhs in lhs.count == rhs.count ? lhs.name < rhs.name : lhs.count > rhs.count }
        return Array(sorted.prefix(limit))
    }
}
