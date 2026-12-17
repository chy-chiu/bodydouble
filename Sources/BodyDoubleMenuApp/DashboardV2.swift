import BodyDoubleCore
import SwiftUI

// R5: v2 dashboard (spec §13). Units, time to return, strikes, estimate accuracy, read-after, reel.

struct V2TodaySection: View {
    @ObservedObject var day: DayController
    @ObservedObject var feed: FeedEnforcementController
    @ObservedObject var timelapse: TimelapseController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Today").font(.title2.weight(.semibold))
                Text(day.statusLine).foregroundStyle(.secondary)
                Spacer()
                if day.plan?.committedAt == nil || day.plan?.noWork == true {
                    Button("Plan today") { day.openPlanning() }
                }
                Button("Refresh") { day.refreshMetrics() }
            }
            let metrics = day.todayV2
            HStack(alignment: .top, spacing: 12) {
                MetricCard(title: "Sessions done", value: "\((metrics?.units.done ?? 0) + (metrics?.units.partly ?? 0))", symbol: "checkmark.circle", tint: .green)
                MetricCard(title: "Minutes of work", value: String(format: "%.0f", metrics?.focusedMinutesInUnits ?? 0), symbol: "scope", tint: .purple)
                MetricCard(title: "Strikes", value: "\(metrics?.strikeCount ?? 0)", symbol: "hand.raised", tint: .orange)
                MetricCard(title: "Time to return", value: metrics?.medianTimeToReturnSeconds.map { String(format: "%.0f s", $0) } ?? "—", symbol: "arrow.uturn.backward.circle", tint: .blue)
            }
            if let trend = day.returnTrend.sentence { Text("Median time to return: \(trend)").font(.callout) }
            if let sentence = metrics?.returnSentence { Text(sentence).font(.callout).foregroundStyle(.secondary) }

            HStack(alignment: .top, spacing: 16) {
                GroupBox("Sessions") {
                    VStack(alignment: .leading, spacing: 6) {
                        if day.units.isEmpty { Text("No sessions today.").foregroundStyle(.secondary) }
                        ForEach(day.units.sorted { $0.position < $1.position }) { unit in
                            HStack(alignment: .top) {
                                Image(systemName: Self.symbol(unit.status)).foregroundStyle(Self.color(unit.status))
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("\(DayController.time(unit.actualStart ?? unit.plannedStart))  \(unit.title)").lineLimit(1)
                                    if let note = unit.checkinNote ?? unit.skipReason {
                                        Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                Spacer()
                                if unit.strikes > 0 { Text("\(unit.strikes)").font(.caption).foregroundStyle(.orange) }
                            }
                        }
                        if let paused = metrics?.pausedMinutes, paused > 0 {
                            Text(String(format: "Paused %.0f min: %@", paused, (metrics?.pauseReasons ?? []).joined(separator: "; ")))
                                .font(.caption.bold()).foregroundStyle(.purple)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
                }
                VStack(alignment: .leading, spacing: 12) {
                    GroupBox("Strikes by site") {
                        VStack(alignment: .leading, spacing: 4) {
                            if (metrics?.strikesBySite ?? []).isEmpty { Text("None today.").foregroundStyle(.secondary) }
                            ForEach(metrics?.strikesBySite ?? [], id: \.name) { item in
                                LabeledContent(item.name, value: "\(item.count)")
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                    GroupBox("Strikes by hour") {
                        HourBars(counts: metrics?.strikesByHour ?? [:]).frame(height: 60).padding(6)
                    }
                    GroupBox("Estimate accuracy") {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(UnitKind.allCases, id: \.self) { kind in
                                let value = day.weekMultipliers[kind]
                                LabeledContent(kind.rawValue.capitalized, value: value.map {
                                    $0.isReady ? String(format: "%.2f× (%d sessions)", $0.multiplier, $0.sampleCount) : "\($0.sampleCount)/\(EstimateCalibrator.minimumSamples) sessions"
                                } ?? "—")
                            }
                        }.padding(6)
                    }
                }
                .frame(width: 300)
            }
            TodayCalendarSection(day: day)
        }
        .onAppear { day.refreshMetrics() }
    }

    static func symbol(_ status: UnitStatus) -> String {
        switch status {
        case .done: "checkmark.circle.fill"
        case .partial: "circle.lefthalf.filled"
        case .notDone: "xmark.circle"
        case .skipped: "arrow.uturn.right.circle"
        case .missed: "clock.badge.exclamationmark"
        case .active: "play.circle.fill"
        case .planned: "circle"
        }
    }

    static func color(_ status: UnitStatus) -> Color {
        switch status {
        case .done: .green
        case .partial: .yellow
        case .notDone: .red
        case .skipped, .missed: .secondary
        case .active: .blue
        case .planned: .secondary
        }
    }
}

struct HourBars: View {
    let counts: [Int: Int]

    var body: some View {
        let hours = Array(6...23)
        let maxCount = max(counts.values.max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(hours, id: \.self) { hour in
                VStack(spacing: 1) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.orange.opacity(counts[hour] == nil ? 0.15 : 0.85))
                        .frame(height: max(CGFloat(counts[hour] ?? 0) / CGFloat(maxCount) * 44, 2))
                    if hour % 3 == 0 { Text("\(hour)").font(.system(size: 8)).foregroundStyle(.secondary) } else { Text(" ").font(.system(size: 8)) }
                }
                .help("\(hour):00 — \(counts[hour] ?? 0) strikes")
            }
        }
    }
}

struct V2WeekSection: View {
    @ObservedObject var day: DayController

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("This week").font(.title2.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 8) {
                GridRow {
                    Text("Day").bold(); Text("Sessions done").bold(); Text("Time to return").bold(); Text("Strikes").bold()
                }
                Divider()
                ForEach(day.weekRows, id: \.localDate) { row in
                    GridRow {
                        Text(row.localDate)
                        Text("\(row.unitsDone)")
                        Text(row.medianTimeToReturnSeconds.map { String(format: "%.0f s", $0) } ?? "—")
                        Text("\(row.strikes)")
                    }
                }
            }
            .padding()
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 12))
            HStack(alignment: .top, spacing: 16) {
                GroupBox("Top attempted sites") {
                    VStack(alignment: .leading, spacing: 4) {
                        if day.weekTopSites.isEmpty { Text("None this week.").foregroundStyle(.secondary) }
                        ForEach(day.weekTopSites, id: \.name) { LabeledContent($0.name, value: "\($0.count)") }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
                GroupBox("Estimate multipliers") {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(UnitKind.allCases, id: \.self) { kind in
                            LabeledContent(kind.rawValue.capitalized, value: day.weekMultipliers[kind].map { String(format: "%.2f× over %d sessions", $0.multiplier, $0.sampleCount) } ?? "—")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                }
            }
        }
        .onAppear { day.refreshMetrics() }
    }
}

// MARK: - Where your time went (per unit and across the day)

/// Categorical slots from the reference palette, in fixed order (light, dark).
enum TimeBreakdownPalette {
    static let slots: [(UInt32, UInt32)] = [
        (0x257DE0, 0x338CED), // blue
        (0xF47230, 0xE76624), // orange
        (0x00B894, 0x00A888), // aqua
        (0xF2A600, 0xD28E05), // yellow
        (0xEE7FAC, 0xE24D8B), // magenta
        (0x6A4CE2, 0x9887EF)  // violet
    ]
    static let other = dynamic(0xA3A3A3, 0x6E6E6E)
    static let away = dynamic(0xE4E4E4, 0x333333)

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                           blue: CGFloat(value & 0xFF) / 255, alpha: 1)
        })
    }

    /// One fixed colour per use group (UseCase), so a site is always the same colour.
    static func color(for useCase: UseCase) -> Color {
        switch useCase {
        case .coding: dynamic(slots[0].0, slots[0].1)
        case .entertainment: dynamic(slots[1].0, slots[1].1)
        case .research: dynamic(slots[2].0, slots[2].1)
        case .communication: dynamic(slots[3].0, slots[3].1)
        case .admin: dynamic(slots[4].0, slots[4].1)
        case .writing: dynamic(slots[5].0, slots[5].1)
        case .other: other
        }
    }

    @MainActor
    static func assignments(dayTotals: [ContextTotal]) -> [String: Color] {
        var map: [String: Color] = [:]
        for total in dayTotals where total.context != ActivityTimeline.awayContext {
            map[total.context] = color(for: UseCaseClassifier.shared.useCase(for: total.context))
        }
        return map
    }

    /// Time per use group, most first.
    @MainActor
    static func groupTotals(_ totals: [ContextTotal]) -> [(UseCase, TimeInterval)] {
        var sums: [UseCase: TimeInterval] = [:]
        for total in totals where total.context != ActivityTimeline.awayContext {
            sums[UseCaseClassifier.shared.useCase(for: total.context), default: 0] += total.seconds
        }
        return sums.sorted { $0.value > $1.value }
    }
}

/// Swatch, group name and time for each use group: the stripe's legend.
struct UseCaseLegend: View {
    let totals: [ContextTotal]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(TimeBreakdownPalette.groupTotals(totals), id: \.0) { group, seconds in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(TimeBreakdownPalette.color(for: group)).frame(width: 10, height: 10)
                    Text(group.label)
                    Text(ActivityStrip.duration(seconds)).foregroundStyle(.secondary).monospacedDigit()
                }
            }
        }
        .font(.caption)
    }
}

struct TimeBreakdownSection: View {
    @ObservedObject private var useCases = UseCaseClassifier.shared
    let events: [ActivityEvent]
    let units: [WorkUnit]
    let now: Date
    let timelapse: TimelapseController

    private var dayStart: Date {
        let first = events.first?.observedAt ?? now
        let firstUnit = units.compactMap(\.actualStart).min() ?? first
        return min(first, firstUnit)
    }

    var body: some View {
        // Away time is left as a gap: only time the Mac was in use is shown.
        let daySegments = ActivityTimeline.segments(events: events, from: dayStart, to: now)
            .filter { $0.context != ActivityTimeline.awayContext }
        let dayTotals = ActivityTimeline.totals(daySegments)
        let colors = TimeBreakdownPalette.assignments(dayTotals: dayTotals)
        let worked = units.filter { $0.actualStart != nil }.sorted { ($0.actualStart ?? now) < ($1.actualStart ?? now) }
        let recordings = timelapse.recordings(localDate: LocalDate.string(now))

        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                if daySegments.isEmpty {
                    Text("Nothing recorded yet today. Activity is sampled every 10 seconds while the Mac is in use.")
                        .foregroundStyle(.secondary)
                } else {
                    ActivityStrip(segments: daySegments, colors: colors, height: 22, units: worked)
                    UseCaseLegend(totals: dayTotals)
                    ContextList(totals: dayTotals, colors: colors, limit: 8)

                    if !worked.isEmpty { Divider() }
                    ForEach(worked) { unit in
                        UnitBreakdown(unit: unit, events: events, now: now, colors: colors,
                                      recording: recordings.first { $0.unitID == unit.id }, timelapse: timelapse)
                    }
                }
            }
            .padding(8)
        } label: {
            Label("Where your time went", systemImage: "chart.bar.xaxis")
        }
    }
}

private struct UnitBreakdown: View {
    let unit: WorkUnit
    let events: [ActivityEvent]
    let now: Date
    let colors: [String: Color]
    let recording: TimelapseRecording?
    let timelapse: TimelapseController
    @State private var showVideo = false

    var body: some View {
        let start = unit.actualStart ?? now
        let end = unit.actualEnd ?? min(now, unit.dueEnd)
        let segments = ActivityTimeline.segments(events: events, from: start, to: end)
            .filter { $0.context != ActivityTimeline.awayContext }
        let totals = ActivityTimeline.totals(segments)
        let offTask = totals.reduce(0) { $0 + $1.distractedSeconds }

        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(unit.title).font(.headline)
                    .help("\(DayController.time(start))–\(DayController.time(end))")
                Spacer()
                if offTask >= 60 {
                    Label("\(Int(offTask / 60)) min off-task", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(unit.status.rawValue.replacingOccurrences(of: "_", with: " ")).font(.caption).foregroundStyle(.secondary)
                if let recording {
                    Button(showVideo ? "Hide timelapse" : "Timelapse · \(Int(recording.playbackSeconds)) s") { showVideo.toggle() }
                        .controlSize(.small)
                }
            }
            if showVideo, let recording {
                InlineTimelapsePlayer(timelapse: timelapse, recordings: [recording])
            }
            if segments.isEmpty {
                Text("No samples during this session.").font(.caption).foregroundStyle(.secondary)
            } else {
                ActivityStrip(segments: segments, colors: colors, height: 14)
                ContextList(totals: totals, colors: colors, limit: 5)
            }
        }
    }
}

/// One horizontal bar per stretch of time, colored by site or app. Hover shows the details.
/// Time in use, laid end to end with no gaps: Away time is left out and blocks touch.
/// Hover shows what and when; pinch or the − / + buttons zoom, and the strip scrolls when zoomed.
struct ActivityStrip: View {
    let segments: [ActivitySegment]
    let colors: [String: Color]
    let height: CGFloat
    var units: [WorkUnit] = []

    @State private var zoom: CGFloat = 1
    @State private var pinchStart: CGFloat?
    @State private var hover: String?

    private static let laneHeight: CGFloat = 14

    var body: some View {
        let line = CompressedTimeline(segments: segments)
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(hover ?? " ")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                if zoom > 1 {
                    Button("Fit") { withAnimation(.easeOut(duration: 0.15)) { zoom = 1 } }
                        .buttonStyle(.link).font(.caption)
                }
                Button { setZoom(zoom / 1.6) } label: { Image(systemName: "minus.magnifyingglass") }
                    .buttonStyle(.borderless).disabled(zoom <= 1)
                    .help("Zoom out")
                Button { setZoom(zoom * 1.6) } label: { Image(systemName: "plus.magnifyingglass") }
                    .buttonStyle(.borderless).disabled(zoom >= 24)
                    .help("Zoom in (or pinch)")
            }
            .font(.caption)
            GeometryReader { outer in
                ScrollView(.horizontal, showsIndicators: zoom > 1) {
                    content(line, width: outer.size.width * zoom)
                }
                .scrollDisabled(zoom <= 1)
            }
            .frame(height: totalHeight + (zoom > 1 ? 10 : 0))
            .gesture(MagnifyGesture()
                .onChanged { value in
                    if pinchStart == nil { pinchStart = zoom }
                    zoom = min(max((pinchStart ?? 1) * value.magnification, 1), 24)
                }
                .onEnded { _ in pinchStart = nil })
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Activity timeline, \(line.blocks.count) stretches, \(Self.duration(line.total)) in use")
    }

    private var totalHeight: CGFloat { height + (units.isEmpty ? 0 : Self.laneHeight + 4) }

    private func setZoom(_ value: CGFloat) {
        withAnimation(.easeOut(duration: 0.15)) { zoom = min(max(value, 1), 24) }
    }

    private func content(_ line: CompressedTimeline, width: CGFloat) -> some View {
        let scale = width / CGFloat(max(line.total, 1))
        return VStack(alignment: .leading, spacing: 4) {
            if !units.isEmpty {
                ZStack(alignment: .leading) {
                    ForEach(Array(units.enumerated()), id: \.element.id) { index, unit in
                        let start = line.offset(at: unit.actualStart ?? .distantPast)
                        let end = line.offset(at: unit.actualEnd ?? Date())
                        let w = max(CGFloat(end - start) * scale, 2)
                        RoundedRectangle(cornerRadius: 3)
                            .stroke(Color.secondary.opacity(0.6), lineWidth: 1)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color.secondary.opacity(0.08)))
                            .overlay(Text(w > 40 ? "\(index + 1). \(unit.title)" : "\(index + 1)")
                                .font(.caption2.bold()).foregroundStyle(.secondary).lineLimit(1).padding(.horizontal, 4))
                            .frame(width: w, height: Self.laneHeight)
                            .offset(x: CGFloat(start) * scale)
                            .onHover { inside in
                                if inside {
                                    let from = unit.actualStart.map(DayController.time) ?? ""
                                    let to = unit.actualEnd.map(DayController.time) ?? "now"
                                    hover = "Session \(index + 1): \(unit.title) · \(from)–\(to)"
                                } else {
                                    hover = nil
                                }
                            }
                    }
                }
                .frame(width: width, height: Self.laneHeight, alignment: .leading)
            }
            ZStack(alignment: .leading) {
                ForEach(Array(line.blocks.enumerated()), id: \.offset) { _, block in
                    let w = max(CGFloat(block.seconds) * scale, 1)
                    Rectangle()
                        .fill(color(block.segment.context))
                        .frame(width: w, height: height)
                        .offset(x: CGFloat(block.offset) * scale)
                }
            }
            .frame(width: width, height: height, alignment: .leading)
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    if let block = line.block(at: TimeInterval(point.x / max(scale, 0.0001))) {
                        let segment = block.segment
                        hover = "\(segment.context) · \(Self.duration(block.seconds)) active · \(DayController.time(segment.start))–\(DayController.time(segment.end))"
                            + (block.distractedSeconds > 0 ? " · off-task" : "")
                    }
                case .ended:
                    hover = nil
                }
            }
        }
        .frame(width: width, alignment: .leading)
    }

    private func color(_ context: String) -> Color {
        colors[context] ?? TimeBreakdownPalette.other
    }

    static func duration(_ seconds: TimeInterval) -> String {
        if seconds < 60 { return "\(Int(seconds)) s" }
        let minutes = Int((seconds / 60).rounded())
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60)h \(minutes % 60)m"
    }
}

/// Ranked list: swatch, name, proportional bar, minutes. Doubles as the legend and table view.
struct ContextList: View {
    let totals: [ContextTotal]
    let colors: [String: Color]
    let limit: Int
    @State private var expanded = false

    var body: some View {
        let shown = Array(totals.prefix(expanded ? totals.count : limit))
        let rest = totals.dropFirst(shown.count)
        let maxSeconds = max(shown.first?.seconds ?? 1, 1)
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 4) {
            ForEach(shown, id: \.context) { total in
                GridRow {
                    RoundedRectangle(cornerRadius: 2).fill(color(total.context)).frame(width: 10, height: 10)
                    Text(total.context).lineLimit(1).frame(minWidth: 120, maxWidth: 220, alignment: .leading)
                    GeometryReader { geometry in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(color(total.context))
                            .frame(width: max(geometry.size.width * CGFloat(total.seconds / maxSeconds), 2), height: 8)
                            .frame(maxHeight: .infinity, alignment: .center)
                    }
                    .frame(height: 12)
                    Text(ActivityStrip.duration(total.seconds)).font(.callout.monospacedDigit()).frame(width: 60, alignment: .trailing)
                    Text(total.distractedSeconds >= 30 ? "off-task" : "").font(.caption).foregroundStyle(.secondary).frame(width: 52, alignment: .leading)
                }
            }
            if !rest.isEmpty {
                GridRow {
                    RoundedRectangle(cornerRadius: 2).fill(TimeBreakdownPalette.other).frame(width: 10, height: 10)
                    Button("\(rest.count) more…") { withAnimation(.easeOut(duration: 0.15)) { expanded = true } }
                        .buttonStyle(.link)
                        .help("Show every site and app")
                    Color.clear.frame(height: 12)
                    Text(ActivityStrip.duration(rest.reduce(0) { $0 + $1.seconds })).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 60, alignment: .trailing)
                    Text("")
                }
            }
        }
        .font(.callout)
        if expanded, totals.count > limit {
            Button("Show fewer") { withAnimation(.easeOut(duration: 0.15)) { expanded = false } }
                .buttonStyle(.link).font(.caption)
        }
    }

    private func color(_ context: String) -> Color {
        if context == ActivityTimeline.awayContext { return TimeBreakdownPalette.away }
        return colors[context] ?? TimeBreakdownPalette.other
    }
}


/// Today's calendar events (read through macOS Calendar), or a button to allow access.
struct TodayCalendarSection: View {
    @ObservedObject var day: DayController

    var body: some View {
        GroupBox("Calendar") {
            VStack(alignment: .leading, spacing: 4) {
                switch day.calendarAccess {
                case .granted:
                    let now = Date()
                    let events = day.busyIntervals(now: now)
                    if events.isEmpty { Text("Nothing on your calendar today.").foregroundStyle(.secondary) }
                    ForEach(Array(events.enumerated()), id: \.offset) { _, event in
                        HStack {
                            Text("\(DayController.time(event.start))–\(DayController.time(event.end))")
                                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                            Text(event.title.isEmpty ? "Busy" : event.title).lineLimit(1)
                                .foregroundStyle(event.end < now ? .secondary : .primary)
                        }
                    }
                    Text("Plans are scheduled around these. Session events are written to the calendar picked in Settings → Day.")
                        .font(.caption).foregroundStyle(.secondary)
                case .notDetermined:
                    Text("BodyDouble can read today's events to plan sessions around meetings, and add the sessions to your calendar.")
                        .font(.callout)
                    Button("Allow calendar access") { day.requestCalendarAccess() }
                case .denied:
                    Text("Calendar access is off. Turn it on in System Settings → Privacy & Security → Calendars.").font(.callout)
                    Button("Open Privacy settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")!)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }
}

/// Read later list, shown at the end of Today only when it is on or has items.
struct ReadLaterSection: View {
    @ObservedObject var feed: FeedEnforcementController

    var body: some View {
        let unread = feed.readAfter.filter { $0.openedAt == nil }
        if feed.readLaterEnabled, !unread.isEmpty {
            GroupBox("Read later") {
                VStack(alignment: .leading, spacing: 4) {
                    if feed.dayState.blocksFeeds {
                        Text("Safe to open once the day is over.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(unread.prefix(8), id: \.id) { item in
                        HStack {
                            Text(item.title ?? item.url).lineLimit(1).font(.callout)
                            Spacer()
                            Button("Open") { feed.openReadAfter(item) }.disabled(feed.dayState.blocksFeeds).controlSize(.small)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
            }
        }
    }
}

/// The day's timelapse, last on Today.
struct TodayTimelapseSection: View {
    @ObservedObject var timelapse: TimelapseController
    @State private var showReel = false

    var body: some View {
        let recordings = timelapse.recordings(localDate: LocalDate.string(Date()))
        GroupBox("Timelapse") {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button(showReel ? "Hide today's timelapse" : "Watch today's timelapse") { showReel.toggle() }
                        .disabled(recordings.isEmpty)
                    Text(recordings.isEmpty ? "Nothing recorded yet today."
                         : "\(Int(recordings.reduce(0) { $0 + $1.playbackSeconds })) s of video · 1 s ≈ 1 min")
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if timelapse.isRecording, timelapse.pausedForMeeting {
                        Label("Paused for meeting", systemImage: "mic.circle").foregroundStyle(.secondary).font(.caption)
                    } else if timelapse.isRecording, timelapse.pausedForIdle {
                        Label("Paused while idle", systemImage: "pause.circle").foregroundStyle(.secondary).font(.caption)
                    } else if timelapse.isRecording {
                        Label("Recording", systemImage: "record.circle").foregroundStyle(.red).font(.caption)
                    }
                }
                if showReel, !recordings.isEmpty { InlineTimelapsePlayer(timelapse: timelapse, recordings: recordings) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(6)
        }
    }
}


/// Screen Time style week: daily average, a stacked bar per day (top sites/apps), and a most-used
/// list for the week or the selected day.
struct WeekScreenTimeSection: View {
    @ObservedObject private var useCases = UseCaseClassifier.shared
    let events: [ActivityEvent]
    let now: Date
    @State private var selected: Int?

    var body: some View {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now)
        let days = (0..<7).reversed().compactMap { calendar.date(byAdding: .day, value: -$0, to: today) }
        let usage = ActivityTimeline.dailyUsage(events: events, days: days, now: now)
        let week = ActivityTimeline.combine(usage)
        let colors = TimeBreakdownPalette.assignments(dayTotals: week)
        let recorded = usage.filter { $0.activeSeconds > 0 }
        let average = recorded.isEmpty ? 0 : recorded.reduce(0) { $0 + $1.activeSeconds } / Double(recorded.count)
        let total = usage.reduce(0) { $0 + $1.activeSeconds }
        let shownTotals = selected.map { usage[$0].totals } ?? week

        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Daily average").font(.caption).foregroundStyle(.secondary)
                        Text(Self.hm(average)).font(.system(size: 28, weight: .semibold, design: .rounded))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("This week").font(.caption).foregroundStyle(.secondary)
                        Text(Self.hm(total)).font(.title3.weight(.medium))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Off-task").font(.caption).foregroundStyle(.secondary)
                        Text(Self.hm(usage.reduce(0) { $0 + $1.distractedSeconds })).font(.title3.weight(.medium))
                    }
                    Spacer()
                }
                WeekBars(usage: usage, colors: colors, average: average, selected: $selected)
                    .frame(height: 170)
                HStack(alignment: .center, spacing: 10) {
                    Text(selected.map { usage[$0].day.formatted(.dateTime.weekday(.wide).day().month()) } ?? "Most used this week")
                        .font(.headline)
                    if selected != nil {
                        Button("Show whole week") { selected = nil }
                            .buttonStyle(.link)
                            .font(.callout)
                    }
                    Spacer()
                }
                .frame(height: 22)
                if shownTotals.isEmpty {
                    Text("Nothing recorded.").foregroundStyle(.secondary)
                } else {
                    ContextList(totals: shownTotals, colors: colors, limit: 10)
                }
                Text("Counts time the Mac was in use (Away excluded). Click a day to see it on its own.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(8)
        } label: {
            Label("Screen time", systemImage: "hourglass")
        }
    }

    static func hm(_ seconds: TimeInterval) -> String {
        let minutes = Int((seconds / 60).rounded())
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }
}

private struct WeekBars: View {
    let usage: [DayUsage]
    let colors: [String: Color]
    let average: TimeInterval
    @Binding var selected: Int?

    var body: some View {
        let maxSeconds = max(usage.map(\.activeSeconds).max() ?? 0, average, 3600)
        GeometryReader { geometry in
            let labelHeight: CGFloat = 30
            let plotHeight = geometry.size.height - labelHeight
            let slot = geometry.size.width / CGFloat(max(usage.count, 1))
            let barWidth = min(slot * 0.56, 44)
            ZStack(alignment: .topLeading) {
                // Hour gridlines, recessive.
                ForEach(Self.gridHours(maxSeconds), id: \.self) { hours in
                    let y = plotHeight * (1 - CGFloat(Double(hours) * 3600 / maxSeconds))
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                    }
                    .stroke(Color.secondary.opacity(0.15), lineWidth: 1)
                    Text("\(hours)h").font(.caption2).foregroundStyle(.tertiary)
                        .position(x: geometry.size.width - 10, y: y - 7)
                }
                if average > 0 {
                    let y = plotHeight * (1 - CGFloat(average / maxSeconds))
                    Path { path in
                        path.move(to: CGPoint(x: 0, y: y))
                        path.addLine(to: CGPoint(x: geometry.size.width, y: y))
                    }
                    .stroke(Color.secondary, style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    Text("avg").font(.caption2).foregroundStyle(.secondary).position(x: 12, y: y - 7)
                }
                ForEach(Array(usage.enumerated()), id: \.offset) { index, day in
                    let x = slot * CGFloat(index) + (slot - barWidth) / 2
                    let dimmed = selected != nil && selected != index
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        DayStack(day: day, colors: colors, height: plotHeight * CGFloat(day.activeSeconds / maxSeconds))
                            .frame(width: barWidth)
                            .opacity(dimmed ? 0.35 : 1)
                    }
                    .frame(width: barWidth, height: plotHeight)
                    .offset(x: x)
                    VStack(spacing: 1) {
                        Text(day.day.formatted(.dateTime.weekday(.abbreviated)))
                            .font(.caption.weight(selected == index ? .bold : .regular))
                        Text(day.activeSeconds > 0 ? WeekScreenTimeSection.hm(day.activeSeconds) : "–")
                            .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .frame(width: slot)
                    .offset(x: slot * CGFloat(index), y: plotHeight + 3)
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .frame(width: slot, height: geometry.size.height)
                        .offset(x: slot * CGFloat(index))
                        .onTapGesture { selected = selected == index ? nil : index }
                        .help("\(day.day.formatted(.dateTime.weekday(.wide))): \(WeekScreenTimeSection.hm(day.activeSeconds))"
                              + day.totals.prefix(3).map { "\n\($0.context) \(WeekScreenTimeSection.hm($0.seconds))" }.joined())
                }
            }
        }
    }

    static func gridHours(_ maxSeconds: TimeInterval) -> [Int] {
        let top = Int(maxSeconds / 3600)
        let step = top > 8 ? 4 : top > 4 ? 2 : 1
        return Array(stride(from: step, through: max(top, 1), by: step))
    }
}

/// One day's bar: top contexts stacked (largest at the bottom), everything else as Other.
private struct DayStack: View {
    let day: DayUsage
    let colors: [String: Color]
    let height: CGFloat

    var body: some View {
        let named = day.totals.filter { colors[$0.context] != nil }
        let other = day.totals.filter { colors[$0.context] == nil }.reduce(0) { $0 + $1.seconds }
        let parts: [(String, TimeInterval, Color)] = named.map { ($0.context, $0.seconds, colors[$0.context]!) }
            + (other > 0 ? [("Other", other, TimeBreakdownPalette.other)] : [])
        let total = max(day.activeSeconds, 1)
        VStack(spacing: 0) {
            ForEach(Array(parts.reversed().enumerated()), id: \.offset) { _, part in
                let h = height * CGFloat(part.1 / total)
                Rectangle().fill(part.2)
                    .frame(height: max(h - (h > 4 ? 1 : 0), 0))
                    .padding(.bottom, h > 4 ? 1 : 0)
            }
        }
        .frame(height: height, alignment: .bottom)
        .clipShape(UnevenRoundedRectangle(topLeadingRadius: 4, topTrailingRadius: 4))
    }
}
