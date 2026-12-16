import Foundation

// "Where did the time go": turns the 10 s activity samples into merged segments per site or app,
// and totals per context, for a unit or the whole day.

public struct ActivitySegment: Equatable, Sendable {
    public var start: Date
    public var end: Date
    /// Domain for browser samples, otherwise the app name. "Away" when idle.
    public var context: String
    public var appName: String
    public var state: ActivityState

    public var seconds: TimeInterval { end.timeIntervalSince(start) }
}

public struct ContextTotal: Equatable, Sendable {
    public var context: String
    public var seconds: TimeInterval
    public var distractedSeconds: TimeInterval
    public var onTaskSeconds: TimeInterval

    public var minutes: Double { seconds / 60 }
}

public enum ActivityTimeline {
    public static let awayContext = "Away"
    /// Samples arrive every 10 s; a longer gap (sleep, app closed) counts only this much.
    public static let maxSampleSeconds: TimeInterval = 30

    public static func context(for event: ActivityEvent) -> String {
        if event.state == .idle { return awayContext }
        if let domain = event.domain?.lowercased(), !domain.isEmpty {
            return domain.hasPrefix("www.") ? String(domain.dropFirst(4)) : domain
        }
        return event.appName.isEmpty ? event.appBundleID : event.appName
    }

    public static func segments(events: [ActivityEvent], from: Date, to: Date, maxSample: TimeInterval = maxSampleSeconds) -> [ActivitySegment] {
        guard to > from else { return [] }
        let sorted = events.sorted { $0.observedAt < $1.observedAt }
        var result: [ActivitySegment] = []
        for (index, event) in sorted.enumerated() {
            let next = index + 1 < sorted.count ? sorted[index + 1].observedAt : event.observedAt.addingTimeInterval(maxSample)
            let start = max(event.observedAt, from)
            let end = min(min(next, event.observedAt.addingTimeInterval(maxSample)), to)
            guard end > start else { continue }
            let context = context(for: event)
            if var last = result.last, last.context == context, last.state == event.state, start.timeIntervalSince(last.end) < 1 {
                last.end = end
                result[result.count - 1] = last
            } else {
                result.append(ActivitySegment(start: start, end: end, context: context, appName: event.appName, state: event.state))
            }
        }
        return result
    }

    public static func totals(_ segments: [ActivitySegment]) -> [ContextTotal] {
        var byContext: [String: ContextTotal] = [:]
        for segment in segments {
            var total = byContext[segment.context] ?? ContextTotal(context: segment.context, seconds: 0, distractedSeconds: 0, onTaskSeconds: 0)
            total.seconds += segment.seconds
            if segment.state == .distracted { total.distractedSeconds += segment.seconds }
            if segment.state == .onTask { total.onTaskSeconds += segment.seconds }
            byContext[segment.context] = total
        }
        return byContext.values.sorted { $0.seconds == $1.seconds ? $0.context < $1.context : $0.seconds > $1.seconds }
    }

    /// Screen time per calendar day, Screen Time style: active (not Away) time per context.
    /// - Parameter days: the start of each day to report, oldest first.
    public static func dailyUsage(events: [ActivityEvent], days: [Date], now: Date, calendar: Calendar = .current) -> [DayUsage] {
        let sorted = events.sorted { $0.observedAt < $1.observedAt }
        return days.map { dayStart in
            let dayEnd = min(calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart, now)
            let dayEvents = sorted.filter { $0.observedAt >= dayStart.addingTimeInterval(-maxSampleSeconds) && $0.observedAt < dayEnd }
            let totals = totals(segments(events: dayEvents, from: dayStart, to: dayEnd)).filter { $0.context != awayContext }
            return DayUsage(day: dayStart, totals: totals)
        }
    }

    /// Adds per-context totals across days.
    public static func combine(_ days: [DayUsage]) -> [ContextTotal] {
        var byContext: [String: ContextTotal] = [:]
        for day in days {
            for total in day.totals {
                var sum = byContext[total.context] ?? ContextTotal(context: total.context, seconds: 0, distractedSeconds: 0, onTaskSeconds: 0)
                sum.seconds += total.seconds
                sum.distractedSeconds += total.distractedSeconds
                sum.onTaskSeconds += total.onTaskSeconds
                byContext[total.context] = sum
            }
        }
        return byContext.values.sorted { $0.seconds == $1.seconds ? $0.context < $1.context : $0.seconds > $1.seconds }
    }
}

public struct DayUsage: Equatable, Sendable {
    public var day: Date
    /// Active contexts only (Away excluded), most time first.
    public var totals: [ContextTotal]

    public var activeSeconds: TimeInterval { totals.reduce(0) { $0 + $1.seconds } }
    public var distractedSeconds: TimeInterval { totals.reduce(0) { $0 + $1.distractedSeconds } }
}


/// Active time laid end to end: Away gaps are closed up so the strip shows only time in use.
/// `offset` is seconds of active time before a moment; gaps mark where time was skipped.
public struct CompressedTimeline: Equatable, Sendable {
    /// One stretch on the same site or app. Away time inside it (reading, thinking) is not
    /// counted but does not split it either: `pieces` are the active parts, `seconds` their sum.
    public struct Block: Equatable, Sendable {
        public var segment: ActivitySegment
        public var offset: TimeInterval
        public var pieces: [ActivitySegment]
        public var seconds: TimeInterval
        public var distractedSeconds: TimeInterval

        /// First start to last end, including the away time inside.
        public var span: DateInterval { DateInterval(start: segment.start, end: segment.end) }
    }

    public private(set) var blocks: [Block] = []
    /// Offsets where at least `minimumGap` of time was skipped between different contexts.
    public private(set) var gapOffsets: [TimeInterval] = []
    public private(set) var total: TimeInterval = 0

    public init(segments: [ActivitySegment], minimumGap: TimeInterval = 120) {
        var offset: TimeInterval = 0
        var previousEnd: Date?
        for segment in segments.sorted(by: { $0.start < $1.start }) where segment.context != ActivityTimeline.awayContext {
            let distracted = segment.state == .distracted ? segment.seconds : 0
            if var last = blocks.last, last.segment.context == segment.context {
                last.segment.end = max(last.segment.end, segment.end)
                if segment.state == .distracted { last.segment.state = .distracted }
                last.pieces.append(segment)
                last.seconds += segment.seconds
                last.distractedSeconds += distracted
                blocks[blocks.count - 1] = last
            } else {
                if let previousEnd, segment.start.timeIntervalSince(previousEnd) >= minimumGap, offset > 0 {
                    gapOffsets.append(offset)
                }
                blocks.append(Block(segment: segment, offset: offset, pieces: [segment], seconds: segment.seconds, distractedSeconds: distracted))
            }
            offset += segment.seconds
            previousEnd = segment.end
        }
        total = offset
    }

    /// Active seconds before `date` (clamped to the timeline).
    public func offset(at date: Date) -> TimeInterval {
        var result: TimeInterval = 0
        for block in blocks {
            var inner = block.offset
            for piece in block.pieces {
                if date <= piece.start { return inner }
                if date < piece.end { return inner + date.timeIntervalSince(piece.start) }
                inner += piece.seconds
            }
            result = inner
        }
        return result
    }

    /// The block at an offset, for hover.
    public func block(at offset: TimeInterval) -> Block? {
        blocks.last { $0.offset <= offset } .flatMap { offset < $0.offset + $0.seconds ? $0 : nil }
    }
}
