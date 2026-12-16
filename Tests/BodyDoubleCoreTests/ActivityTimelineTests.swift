import Foundation
import Testing
@testable import BodyDoubleCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func sample(_ app: String, _ domain: String?, _ state: ActivityState, at offset: TimeInterval) -> ActivityEvent {
    ActivityEvent(
        observation: ObservationMetadata(observedAt: t0 + offset, appName: app, appBundleID: "x.\(app)", url: domain.map { "https://\($0)/" }, domain: domain),
        classification: ClassificationResult(state: state, category: .work, confidence: 1, goalRelevance: 1, source: .fallback, reason: "test")
    )
}

@Test func segmentsMergeConsecutiveSamplesAndCapGaps() {
    let events = [
        sample("Vivaldi", "www.github.com", .onTask, at: 0),
        sample("Vivaldi", "github.com", .onTask, at: 10),
        sample("Vivaldi", "github.com", .onTask, at: 20),
        sample("Vivaldi", "reddit.com", .distracted, at: 30),
        sample("Xcode", nil, .onTask, at: 40),
        // 10 minute gap (laptop asleep): the Xcode sample counts only 30 s.
        sample("Xcode", nil, .idle, at: 640)
    ]
    let segments = ActivityTimeline.segments(events: events, from: t0, to: t0 + 700)
    #expect(segments.map(\.context) == ["github.com", "reddit.com", "Xcode", "Away"])
    #expect(segments[0].seconds == 30)
    #expect(segments[1].seconds == 10)
    #expect(segments[2].seconds == 30)
    #expect(segments[3].seconds == 30)
}

@Test func segmentsClipToTheUnitWindow() {
    let events = [sample("Xcode", nil, .onTask, at: 0), sample("Xcode", nil, .onTask, at: 10), sample("Notes", nil, .onTask, at: 20)]
    let segments = ActivityTimeline.segments(events: events, from: t0 + 5, to: t0 + 25)
    #expect(segments.count == 2)
    #expect(segments[0].start == t0 + 5 && segments[0].end == t0 + 20)
    #expect(segments[1].end == t0 + 25)
    #expect(ActivityTimeline.segments(events: events, from: t0 + 25, to: t0 + 5).isEmpty)
}

@Test func totalsRankContextsAndSplitByState() {
    let events = [
        sample("Vivaldi", "github.com", .onTask, at: 0),
        sample("Vivaldi", "reddit.com", .distracted, at: 10),
        sample("Vivaldi", "github.com", .onTask, at: 20),
        sample("Vivaldi", "github.com", .uncertain, at: 30)
    ]
    let totals = ActivityTimeline.totals(ActivityTimeline.segments(events: events, from: t0, to: t0 + 40))
    #expect(totals.map(\.context) == ["github.com", "reddit.com"])
    #expect(totals[0].seconds == 30 && totals[0].onTaskSeconds == 20)
    #expect(totals[1].distractedSeconds == 10)
}

@Test func dailyUsageSplitsByDayAndDropsAway() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let day1 = calendar.startOfDay(for: t0)
    let day2 = calendar.date(byAdding: .day, value: 1, to: day1)!
    let late = day2.timeIntervalSince(t0) - 20 // 20 s before midnight
    let events = [
        sample("Xcode", nil, .onTask, at: late),
        sample("Xcode", nil, .onTask, at: late + 10),
        sample("Vivaldi", "youtube.com", .distracted, at: late + 20), // exactly midnight
        sample("Vivaldi", "youtube.com", .distracted, at: late + 30),
        sample("Xcode", nil, .idle, at: late + 40)
    ]
    let usage = ActivityTimeline.dailyUsage(events: events, days: [day1, day2], now: day2.addingTimeInterval(3600), calendar: calendar)
    #expect(usage[0].totals.map(\.context) == ["Xcode"])
    #expect(usage[0].activeSeconds == 20)
    #expect(usage[1].totals.map(\.context) == ["youtube.com"])
    #expect(usage[1].distractedSeconds == 20)
    let week = ActivityTimeline.combine(usage)
    #expect(week.map(\.context) == ["Xcode", "youtube.com"] || week.map(\.context) == ["youtube.com", "Xcode"])
    #expect(week.reduce(0) { $0 + $1.seconds } == 40)
}

@Test func compressedTimelineClosesAwayGaps() {
    let events = [
        sample("Xcode", nil, .onTask, at: 0),
        sample("Xcode", nil, .onTask, at: 10),
        sample("Xcode", nil, .idle, at: 20), // away for 30 s, then the laptop sleeps
        sample("Vivaldi", "github.com", .onTask, at: 600),
        sample("Vivaldi", "github.com", .onTask, at: 610)
    ]
    let segments = ActivityTimeline.segments(events: events, from: t0, to: t0 + 620)
    let line = CompressedTimeline(segments: segments)
    #expect(line.blocks.map(\.segment.context) == ["Xcode", "github.com"])
    #expect(line.total == 40)
    #expect(line.gapOffsets == [20])
    #expect(line.offset(at: t0 + 300) == 20)   // inside the gap: end of Xcode
    #expect(line.offset(at: t0 + 605) == 25)
    #expect(line.block(at: 25)?.segment.context == "github.com")
    #expect(line.block(at: 40) == nil)
}

@Test func compressedTimelineMergesTheSameContextAcrossReadingPauses() {
    let events = [
        sample("Antigravity", nil, .onTask, at: 0),
        sample("Antigravity", nil, .idle, at: 10),     // reading: no input for a while
        sample("Antigravity", nil, .onTask, at: 400),
        sample("Antigravity", nil, .onTask, at: 410),
        sample("Vivaldi", "github.com", .onTask, at: 420)
    ]
    let segments = ActivityTimeline.segments(events: events, from: t0, to: t0 + 430)
    let line = CompressedTimeline(segments: segments)
    #expect(line.blocks.map(\.segment.context) == ["Antigravity", "github.com"])
    #expect(line.blocks[0].seconds == 30)               // the away stretch is not counted
    #expect(line.blocks[0].span.duration == 420)        // but the block spans it
    #expect(line.gapOffsets.isEmpty)
    #expect(line.total == 40)
    #expect(line.offset(at: t0 + 405) == 15)
    #expect(line.block(at: 25)?.segment.context == "Antigravity")
}
