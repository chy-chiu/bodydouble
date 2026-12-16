import EventKit
import Foundation

// Spec §6.6: calendar access through EventKit only. BodyDouble writes unit events to the calendar the
// user picks (macOS syncs it to Google) and only ever updates or deletes events it created, which it
// recognises by the bodydouble://unit/<id> URL.

public struct CalendarInfo: Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var source: String
    public var writable: Bool
}

public enum CalendarAccess: Equatable, Sendable {
    case notDetermined
    case granted
    case denied
}

public enum UnitEventFormat {
    public static let urlScheme = "bodydouble"

    public static func url(unitID: UUID) -> URL {
        URL(string: "\(urlScheme)://unit/\(unitID.uuidString)")!
    }

    public static func unitID(from url: URL?) -> UUID? {
        guard let url, url.scheme == urlScheme, url.host == "unit" else { return nil }
        return UUID(uuidString: url.lastPathComponent)
    }

    public static func title(_ unit: WorkUnit) -> String { "🎯 \(unit.title)" }

    /// The event covers what happened: actual start to actual end, and while a session runs past
    /// its planned length the event grows with it.
    public static func interval(_ unit: WorkUnit, now: Date = Date()) -> DateInterval {
        let start = unit.actualStart ?? unit.plannedStart
        let planned = start.addingTimeInterval(TimeInterval(unit.plannedMinutes * 60))
        let end: Date
        if let actualEnd = unit.actualEnd {
            end = actualEnd
        } else if unit.status == .active {
            end = max(planned, now)
        } else {
            end = planned
        }
        return DateInterval(start: start, end: max(end, start.addingTimeInterval(60)))
    }

    public static func notes(_ unit: WorkUnit) -> String {
        var lines = ["Goal: \(unit.goal)"]
        if let first = unit.firstStep { lines.append("First step: \(first)") }
        lines.append("Kind: \(unit.kind.rawValue), planned \(unit.plannedMinutes) min + \(unit.breakMinutes) min break")
        if let start = unit.actualStart, let end = unit.actualEnd {
            lines.append("Worked \(Int((end.timeIntervalSince(start) / 60).rounded())) min")
        }
        lines.append("Created by BodyDouble.")
        return lines.joined(separator: "\n")
    }
}

public final class CalendarService: @unchecked Sendable {
    private let store = EKEventStore()

    public init() {}

    public var access: CalendarAccess {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .authorized: .granted
        case .notDetermined: .notDetermined
        default: .denied
        }
    }

    public func requestAccess() async -> Bool {
        do {
            return try await store.requestFullAccessToEvents()
        } catch {
            return false
        }
    }

    public func calendars() -> [CalendarInfo] {
        guard access == .granted else { return [] }
        return store.calendars(for: .event).map {
            CalendarInfo(id: $0.calendarIdentifier, title: $0.title, source: $0.source?.title ?? "", writable: $0.allowsContentModifications)
        }
        .sorted { ($0.source, $0.title) < ($1.source, $1.title) }
    }

    /// Events in the interval that BodyDouble did not create, as busy blocks. All-day events are ignored.
    public func busyIntervals(from start: Date, to end: Date) -> [BusyInterval] {
        guard access == .granted, end > start else { return [] }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate)
            .filter { !$0.isAllDay && UnitEventFormat.unitID(from: $0.url) == nil && $0.availability != .free }
            .map { BusyInterval(start: $0.startDate, end: $0.endDate, title: $0.title ?? "") }
            .sorted { $0.start < $1.start }
    }

    /// Creates or updates the unit's event. Returns the event identifier, or nil when there is no access
    /// or no calendar selected.
    @discardableResult
    public func upsert(unit: WorkUnit, calendarID: String?) throws -> String? {
        guard access == .granted, let calendarID, let calendar = store.calendar(withIdentifier: calendarID) else { return nil }
        let event: EKEvent
        if let existingID = unit.calendarEventID, let existing = store.event(withIdentifier: existingID),
           UnitEventFormat.unitID(from: existing.url) == unit.id {
            event = existing
        } else {
            event = EKEvent(eventStore: store)
            event.calendar = calendar
        }
        event.title = UnitEventFormat.title(unit)
        event.notes = UnitEventFormat.notes(unit)
        event.url = UnitEventFormat.url(unitID: unit.id)
        let interval = UnitEventFormat.interval(unit)
        event.startDate = interval.start
        event.endDate = interval.end
        try store.save(event, span: .thisEvent, commit: true)
        return event.eventIdentifier
    }

    /// Deletes the event only when it is one BodyDouble created for this unit.
    public func deleteEvent(for unit: WorkUnit) throws {
        guard access == .granted, let id = unit.calendarEventID, let event = store.event(withIdentifier: id),
              UnitEventFormat.unitID(from: event.url) == unit.id else { return }
        try store.remove(event, span: .thisEvent, commit: true)
    }
}
