import Foundation

public enum Weekday: Int, Codable, CaseIterable, Sendable {
    case sunday = 1
    case monday = 2
    case tuesday = 3
    case wednesday = 4
    case thursday = 5
    case friday = 6
    case saturday = 7
}

public struct TimeOfDay: Codable, Equatable, Comparable, Sendable {
    public var hour: Int
    public var minute: Int

    public init(hour: Int, minute: Int) {
        self.hour = min(max(hour, 0), 23)
        self.minute = min(max(minute, 0), 59)
    }

    public static func < (lhs: TimeOfDay, rhs: TimeOfDay) -> Bool {
        (lhs.hour, lhs.minute) < (rhs.hour, rhs.minute)
    }
}

public struct WorkWindow: Codable, Equatable, Sendable {
    public var weekdays: Set<Weekday>
    public var start: TimeOfDay
    public var end: TimeOfDay
    public var enabled: Bool

    public init(weekdays: Set<Weekday>, start: TimeOfDay, end: TimeOfDay, enabled: Bool = true) {
        self.weekdays = weekdays
        self.start = start
        self.end = end
        self.enabled = enabled
    }

    public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
        guard enabled else { return false }
        guard let weekday = Weekday(rawValue: calendar.component(.weekday, from: date)) else { return false }
        let current = TimeOfDay(hour: calendar.component(.hour, from: date), minute: calendar.component(.minute, from: date))
        if start < end {
            return weekdays.contains(weekday) && current >= start && current < end
        }
        if current >= start {
            return weekdays.contains(weekday)
        }
        guard current < end,
              let previousDate = calendar.date(byAdding: .day, value: -1, to: date),
              let previousWeekday = Weekday(rawValue: calendar.component(.weekday, from: previousDate)) else {
            return false
        }
        return weekdays.contains(previousWeekday)
    }
}

public struct Schedule: Codable, Equatable, Sendable {
    public var windows: [WorkWindow]

    public init(windows: [WorkWindow]) {
        self.windows = windows
    }

    public func activeWindow(at date: Date, calendar: Calendar = .current) -> WorkWindow? {
        windows.first { $0.contains(date, calendar: calendar) }
    }
}

public struct Heartbeat: Codable, Equatable, Sendable {
    public var timestamp: Date
    public var monitoringState: String
    public var scheduleActive: Bool

    public init(timestamp: Date, monitoringState: String, scheduleActive: Bool) {
        self.timestamp = timestamp
        self.monitoringState = monitoringState
        self.scheduleActive = scheduleActive
    }
}

public struct MonitoringGap: Codable, Equatable, Sendable {
    public var startedAt: Date
    public var endedAt: Date
    public var duration: TimeInterval
}

public enum HeartbeatAnalyzer {
    public static func gaps(in heartbeats: [Heartbeat], expectedInterval: TimeInterval = 30, tolerance: TimeInterval = 10) -> [MonitoringGap] {
        let sorted = heartbeats.sorted { $0.timestamp < $1.timestamp }
        return zip(sorted, sorted.dropFirst()).compactMap { previous, next in
            let delta = next.timestamp.timeIntervalSince(previous.timestamp)
            guard delta > expectedInterval + tolerance else { return nil }
            return MonitoringGap(startedAt: previous.timestamp, endedAt: next.timestamp, duration: delta)
        }
    }
}
