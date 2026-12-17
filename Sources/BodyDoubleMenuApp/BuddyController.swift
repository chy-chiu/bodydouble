import AppKit
import AVFoundation
import BodyDoubleCore
import SwiftUI

// R3: the 2D buddy (spec §9.1) and the agent panel (spec §9.2). A small always-on-top, draggable,
// borderless window, bottom-right by default. The buddy's mood follows the day state and the latest
// classification; calls, nudges and short roasts appear in its speech bubble.

@MainActor
final class BuddyController: ObservableObject {
    unowned let app: MenuAppState

    @Published private(set) var mood: BuddyMood = .working
    @Published private(set) var bubble: String?
    @Published private(set) var agents: [AgentSession] = []
    @Published var agentsExpanded = false
    @Published var visible = true
    @Published var speakCalls = false

    private var baseActivity: ActivityState = .uncertain
    private var userIdle = false
    private var transientMood: BuddyMood?
    private var transientUntil: Date?
    private var bubbleUntil: Date?
    private var bubbleSticky = false
    private var tracker = AgentSessionTracker()
    private var window: NSPanel?
    private var timer: Timer?
    private let speech = AVSpeechSynthesizer()
    private var moveObserver: NSObjectProtocol?

    static let agentsFile = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/BodyDouble/agents.jsonl")

    init(app: MenuAppState) {
        self.app = app
    }

    func start() {
        if let store = app.store {
            visible = (try? store.fetchSetting(key: "buddy_visible", as: Bool.self)) ?? true
            speakCalls = (try? store.fetchSetting(key: "buddy_tts", as: Bool.self)) ?? false
            if let saved = try? store.fetchSetting(key: "agent_sessions", as: AgentSessionTracker.self) { tracker = saved }
        }
        importAgentsFile()
        refreshAgents()
        let ticker = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
        recomputeMood()
        if visible { show() }
    }

    func stop() {
        timer?.invalidate()
        saveTracker()
    }

    // MARK: Window

    func show() {
        visible = true
        try? app.store?.saveSetting(key: "buddy_visible", value: true)
        let panel = window ?? makeWindow()
        window = panel
        if !app.meeting.inMeeting { panel.orderFrontRegardless() }
    }

    /// Out of sight during a meeting; back afterwards if it was showing.
    func setMeeting(_ on: Bool) {
        if on { window?.orderOut(nil) } else if visible { show() }
    }

    func hide() {
        visible = false
        try? app.store?.saveSetting(key: "buddy_visible", value: false)
        window?.orderOut(nil)
    }

    func toggle() { visible ? hide() : show() }

    func setSpeakCalls(_ on: Bool) {
        speakCalls = on
        try? app.store?.saveSetting(key: "buddy_tts", value: on)
    }

    private func makeWindow() -> NSPanel {
        let size = NSSize(width: 250, height: 330)
        let panel = BuddyPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.contentViewController = NSHostingController(rootView: BuddyView(buddy: self, day: app.day))
        if let saved = try? app.store?.fetchSetting(key: "buddy_origin", as: [Double].self), saved.count == 2,
           NSScreen.screens.contains(where: { $0.frame.contains(NSPoint(x: saved[0] + 20, y: saved[1] + 20)) }) {
            panel.setFrameOrigin(NSPoint(x: saved[0], y: saved[1]))
        } else if let frame = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.maxX - size.width - 16, y: frame.minY + 16))
        }
        moveObserver = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let frame = self?.window?.frame else { return }
                try? self?.app.store?.saveSetting(key: "buddy_origin", value: [Double(frame.origin.x), Double(frame.origin.y)])
            }
        }
        return panel
    }

    // MARK: Speech

    func say(_ text: String, mood: BuddyMood, seconds: TimeInterval = 8) {
        bubble = String(text.prefix(160))
        bubbleUntil = Date().addingTimeInterval(seconds)
        bubbleSticky = false
        if mood != baseMood() { setTransient(mood, seconds: min(seconds, 6)) }
    }

    /// Unit and break-end calls stay in the bubble until answered; optional text-to-speech.
    func call(_ text: String) {
        bubble = String(text.prefix(160))
        bubbleSticky = true
        bubbleUntil = nil
        setTransient(.calling, seconds: 60 * 5)
        if speakCalls {
            speech.stopSpeaking(at: .immediate)
            speech.speak(AVSpeechUtterance(string: text))
        }
    }

    /// A strike: the buddy looks at the user, with the short roast in the bubble.
    func noticed(_ line: String) {
        say(line, mood: .noticed, seconds: 10)
    }

    /// Tabs closed without a strike (a site limit, or the sweep when blocking starts): a nudge back to work.
    func siteClosed(_ names: [String], why: String?) {
        guard !names.isEmpty else { return }
        let list = names.count <= 2 ? names.joined(separator: " and ") : "\(names[0]), \(names[1]) and \(names.count - 2) more"
        let closed = "Closed \(list)" + (why.map { " (\($0))." } ?? ".")
        if app.day.state == .paused || app.day.state == .breakTime {
            say(closed, mood: .sleeping, seconds: 6)
            return
        }
        let nudge = ["Hey, go back to focus!", "Back to it!", "Eyes on the work.", "That's enough of that. Focus!"].randomElement() ?? "Back to focus!"
        say("\(closed) \(nudge)", mood: .noticed, seconds: 10)
    }

    func returned() {
        say(["Back. Nice.", "There you are.", "Good. Keep going.", "That's the move."].randomElement() ?? "Back.", mood: .cheering, seconds: 4)
    }

    private func setTransient(_ mood: BuddyMood, seconds: TimeInterval) {
        transientMood = mood
        transientUntil = Date().addingTimeInterval(seconds)
        recomputeMood()
    }

    // MARK: Mood

    func dayStateChanged(to state: DayState) {
        if state != .gap, transientMood == .calling {
            transientMood = nil
            bubbleSticky = false
            bubbleUntil = Date().addingTimeInterval(4)
        }
        recomputeMood()
    }

    /// Set from each sample once input has been idle past the threshold (and no one is on camera).
    func setIdle(_ idle: Bool) {
        guard idle != userIdle else { return }
        userIdle = idle
        recomputeMood()
    }

    func observe(activity: ActivityState) {
        baseActivity = activity
        recomputeMood()
    }

    private func baseMood() -> BuddyMood {
        // Working by default; asleep while the user is idle, paused or on a break.
        if userIdle { return .sleeping }
        switch app.day.state {
        case .paused, .breakTime: return .sleeping
        case .off, .planning, .gap: return .working
        case .unit: return baseActivity == .distracted ? .noticed : .working
        }
    }

    private func recomputeMood() {
        let next = transientMood ?? baseMood()
        if next != mood { mood = next }
    }

    private func tick() {
        let now = Date()
        if let until = transientUntil, now >= until {
            transientMood = nil
            transientUntil = nil
        }
        // A call is answered once the panel and overlay are gone.
        if transientMood == .calling, app.day.panelMode == .none, app.day.state != .breakTime, app.day.nextUnit?.calledAt == nil {
            transientMood = nil
            bubbleSticky = false
            bubbleUntil = now.addingTimeInterval(3)
        }
        if !bubbleSticky, let until = bubbleUntil, now >= until {
            bubble = nil
            bubbleUntil = nil
        }
        // Wake as soon as there is input again rather than waiting for the next 10 s sample.
        if userIdle, IdleTimeReader.idleSeconds() < 3 { userIdle = false }
        recomputeMood()
        if Int(now.timeIntervalSince1970) % 30 == 0 { refreshAgents() }
    }

    // MARK: Agents (spec §9.2)

    func apply(_ message: AgentEventMessage) {
        let before = tracker.count(.waitingForYou, now: Date())
        tracker.apply(message)
        refreshAgents()
        saveTracker()
        let waiting = tracker.count(.waitingForYou, now: Date())
        if waiting > before, let session = tracker.sessions[message.sessionID] {
            say("\(session.project) is waiting on you.", mood: .noticed, seconds: 6)
        }
    }

    private func refreshAgents() {
        tracker.prune(now: Date())
        agents = tracker.current(now: Date())
    }

    private func saveTracker() {
        try? app.store?.saveSetting(key: "agent_sessions", value: tracker)
    }

    /// Reads events the hook wrote while the app was down, then empties the file.
    private func importAgentsFile() {
        guard let text = try? String(contentsOf: Self.agentsFile, encoding: .utf8), !text.isEmpty else { return }
        var count = 0
        for line in text.split(whereSeparator: \.isNewline) {
            if let message = AgentEventMessage.parseLine(String(line), now: Date()) {
                tracker.apply(message)
                count += 1
            }
        }
        try? Data().write(to: Self.agentsFile)
        saveTracker()
        if count > 0 { app.appendLog("Imported \(count) Claude Code events from agents.jsonl.") }
    }

    var agentsWaiting: Int { agents.filter { $0.state == .waitingForYou }.count }
    var agentsWorking: Int { agents.filter { $0.state == .working }.count }
}

final class BuddyPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Views

struct BuddyView: View {
    @ObservedObject var buddy: BuddyController
    @ObservedObject var day: DayController

    var body: some View {
        VStack(spacing: 4) {
            Spacer(minLength: 0)
            if let text = buddy.bubble {
                SpeechBubble(text: text)
                    .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .bottom)))
            }
            BuddyCharacter(mood: buddy.mood)
                .frame(width: 110, height: 110)
                .onTapGesture { day.app.showProductWindow(tab: .today) }
            caption
            if !buddy.agents.isEmpty { AgentPanelView(buddy: buddy) }
        }
        .padding(8)
        .frame(width: 250, height: 330, alignment: .bottom)
        .animation(.spring(duration: 0.35), value: buddy.bubble)
        .animation(.easeInOut(duration: 0.3), value: buddy.agentsExpanded)
        .contextMenu {
            Button("Open Dashboard") { day.app.showProductWindow(tab: .today) }
            Button("Start a Session Now") { day.showAdHocPrompt() }
            Button(buddy.speakCalls ? "Stop Speaking Calls" : "Speak Calls Aloud") { buddy.setSpeakCalls(!buddy.speakCalls) }
            Button("Hide Buddy") { buddy.hide() }
        }
    }

    @ViewBuilder private var caption: some View {
        switch day.state {
        case .unit:
            if let unit = day.activeUnit {
                captionBox(unit.title, DayController.clock(unit.dueEnd.timeIntervalSince(day.now)))
            }
        case .breakTime:
            if let rest = day.activeBreak { captionBox("Break", DayController.clock(rest.plannedEnd.timeIntervalSince(day.now))) }
        case .gap:
            if let next = day.nextUnit { captionBox("Next: \(next.title)", DayController.time(next.plannedStart)) }
        case .paused:
            captionBox("Paused", day.activePause.map { DayController.clock($0.plannedEnd.timeIntervalSince(day.now)) } ?? "")
        case .planning:
            captionBox("Planning", "")
        case .off:
            EmptyView()
        }
    }

    private func captionBox(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 1) {
            Text(title).font(.caption.weight(.semibold)).lineLimit(1)
            if !detail.isEmpty { Text(detail).font(.system(.callout, design: .rounded).monospacedDigit()) }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
    }
}

struct SpeechBubble: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.callout)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: 230)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            .overlay(alignment: .bottom) {
                Triangle().fill(.regularMaterial).frame(width: 14, height: 8).offset(y: 8)
            }
            .padding(.bottom, 6)
    }
}

private struct Triangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct AgentPanelView: View {
    @ObservedObject var buddy: BuddyController

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Button {
                buddy.agentsExpanded.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: buddy.agentsExpanded ? "chevron.down" : "chevron.right").font(.caption2)
                    Text(summary).font(.caption.weight(.medium))
                }
            }
            .buttonStyle(.plain)
            if buddy.agentsExpanded {
                ForEach(buddy.agents.prefix(5)) { session in
                    HStack(spacing: 6) {
                        Circle().fill(color(session.state)).frame(width: 7, height: 7)
                        Text(session.project).font(.caption).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(Self.ago(session.stateSince)).font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                    }
                    .help(session.lastMessage ?? session.state.label)
                }
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .frame(width: 220, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
    }

    private var summary: String {
        var parts: [String] = []
        if buddy.agentsWaiting > 0 { parts.append("\(buddy.agentsWaiting) waiting") }
        if buddy.agentsWorking > 0 { parts.append("\(buddy.agentsWorking) working") }
        return parts.isEmpty ? "\(buddy.agents.count) agent\(buddy.agents.count == 1 ? "" : "s")" : "Agents: " + parts.joined(separator: ", ")
    }

    private func color(_ state: AgentSessionState) -> Color {
        switch state {
        case .working: .green
        case .waitingForYou: .orange
        case .idle: .gray
        case .ended: .secondary
        }
    }

    static func ago(_ date: Date) -> String {
        let minutes = max(Int(Date().timeIntervalSince(date) / 60), 0)
        return minutes < 60 ? "\(minutes)m" : "\(minutes / 60)h\(minutes % 60)m"
    }
}

// MARK: - Character (SwiftUI shapes, no 3D)

// MARK: - Pixel-art buddy
//
// An original 24×21 pixel creature drawn on a 32×30 cell grid, animated in whole cells at 8 fps
// so it stays crisp. Drop `<mood>.png` sprite strips (square frames left to right) into
// ~/Library/Application Support/BodyDouble/Buddy/ to replace the built-in art per mood,
// e.g. working.png, watching.png, noticed.png, cheering.png, break.png, calling.png, sleeping.png.

struct BuddyCharacter: View {
    let mood: BuddyMood

    var body: some View {
        SwiftUI.TimelineView(.animation(minimumInterval: 1.0 / 8)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            Canvas(rendersAsynchronously: false) { gc, size in
                if let frames = BuddySpriteSheets.shared.frames(for: mood), !frames.isEmpty {
                    let frame = frames[Int(t * 8) % frames.count]
                    let side = min(size.width, size.height)
                    gc.draw(Image(decorative: frame, scale: 1).interpolation(.none),
                            in: CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side))
                } else {
                    PixelBuddy.render(mood: mood, t: t).draw(in: &gc, size: size)
                }
            }
        }
        .accessibilityLabel("Buddy, \(mood.rawValue)")
    }
}

/// User-supplied sprite strips, loaded once.
final class BuddySpriteSheets: @unchecked Sendable {
    static let shared = BuddySpriteSheets()
    private var cache: [BuddyMood: [CGImage]] = [:]
    private let lock = NSLock()

    static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/BodyDouble/Buddy", isDirectory: true)
    }

    func frames(for mood: BuddyMood) -> [CGImage]? {
        lock.withLock {
            if let cached = cache[mood] { return cached }
            let url = Self.directory.appendingPathComponent("\(mood.rawValue).png")
            var frames: [CGImage] = []
            if let image = NSImage(contentsOf: url)?.cgImage(forProposedRect: nil, context: nil, hints: nil), image.height > 0 {
                let count = max(image.width / image.height, 1)
                frames = (0..<count).compactMap { image.cropping(to: CGRect(x: $0 * image.height, y: 0, width: image.height, height: image.height)) }
            }
            cache[mood] = frames
            return frames
        }
    }
}

struct PixelGrid {
    static let width = 32
    static let height = 30
    var cells = Array(repeating: Array(repeating: Character("."), count: PixelGrid.width), count: PixelGrid.height)

    mutating func put(_ x: Int, _ y: Int, _ c: Character) {
        guard (0..<Self.width).contains(x), (0..<Self.height).contains(y) else { return }
        cells[y][x] = c
    }

    mutating func stamp(_ rows: [String], x: Int, y: Int) {
        for (dy, row) in rows.enumerated() {
            for (dx, c) in row.enumerated() where c != "." { put(x + dx, y + dy, c) }
        }
    }

    func draw(in gc: inout GraphicsContext, size: CGSize) {
        let cell = floor(min(size.width / Double(Self.width), size.height / Double(Self.height)))
        guard cell > 0 else { return }
        let originX = floor((size.width - cell * Double(Self.width)) / 2)
        let originY = floor((size.height - cell * Double(Self.height)) / 2)
        for (y, row) in cells.enumerated() {
            for (x, c) in row.enumerated() where c != "." {
                guard let color = PixelBuddy.palette[c] else { continue }
                gc.fill(Path(CGRect(x: originX + Double(x) * cell, y: originY + Double(y) * cell, width: cell, height: cell)), with: .color(color))
            }
        }
    }
}

enum PixelBuddy {
    static func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
    }

    static let palette: [Character: Color] = [
        "K": hex(0x26303F), // outline
        "B": hex(0x7FD8BE), // body
        "L": hex(0xC4F5E6), // highlight
        "D": hex(0x52A893), // shade
        "E": hex(0x26303F), // eyes, mouth
        "W": hex(0xFFFFFF),
        "P": hex(0xFF9AA2), // cheeks, inner ears, tongue
        "R": hex(0xFF4D5E), // alert
        "Y": hex(0xFFD45C), // sparkle
        "G": hex(0x9AA5B8), // laptop
        "H": hex(0x6C778A), // laptop base
        "C": hex(0xFFF4E0), // mug
        "S": hex(0xD6DCE6), // steam
        "Z": hex(0x8FA3FF), // sleep
        "O": Color.black.opacity(0.16) // shadow
    ]

    static let body: [String] = [
        "....KK............KK....",
        "...KLBK..........KLBK...",
        "...KBPBK........KBPBK...",
        "...KBPBBKKKKKKKKBBPBK...",
        "..KBBBBBLLBBBBBBBBBBBK..",
        "..KBBLLLBBBBBBBBBBBBBK..",
        ".KBBLLBBBBBBBBBBBBBBBBK.",
        ".KBLLBBBBBBBBBBBBBBBBBK.",
        ".KBLBBBBBBBBBBBBBBBBBBK.",
        ".KBBBBBBBBBBBBBBBBBBBBK.",
        ".KBBBBBBBBBBBBBBBBBBBBK.",
        ".KBBBBBBBBBBBBBBBBBBBBK.",
        ".KBBBBBBBBBBBBBBBBBBBBK.",
        ".KBBBBBBBBBBBBBBBBBBBBK.",
        ".KBBBBBBBBBBBBBBBBBBBDK.",
        ".KDBBBBBBBBBBBBBBBBBBDK.",
        "..KDBBBBBBBBBBBBBBBBDK..",
        "..KDDBBBBBBBBBBBBBBDDK..",
        "...KDDDDDDDDDDDDDDDDK...",
        "...KDDDKKKKKKKKKKDDDK...",
        "....KKK..........KKK...."
    ]

    static let laptop: [String] = [
        ".KKKKKKKKKKKK.",
        ".KGGGGGGGGGGK.",
        ".KGGGGGWGGGGK.",
        ".KGGGGGGGGGGK.",
        "KKKKKKKKKKKKKK",
        "KHHHHHHHHHHHHK",
        ".KKKKKKKKKKKK."
    ]

    static let mug: [String] = [
        "KKKKK..",
        "KCCCKKK",
        "KCPCK.K",
        "KCCCKKK",
        "KCCCK..",
        ".KKK..."
    ]

    static let alert: [String] = ["RR", "RR", "RR", "RR", "..", "RR"]
    static let sparkle: [String] = ["..Y..", "..Y..", "YYWYY", "..Y..", "..Y.."]
    static let smallSparkle: [String] = [".Y.", "YWY", ".Y."]
    static let zee: [String] = ["ZZZ", ".Z.", "ZZZ"]
    static let bell: [String] = [
        "...K...",
        "..KYK..",
        ".KYYYK.",
        ".KYWYK.",
        ".KYYYK.",
        "KYYYYYK",
        "KKKKKKK",
        "...K..."
    ]

    // Eye columns (left edge of each 2-wide eye) relative to the body sprite.
    static let eyeColumns = [6, 16]

    static func render(mood: BuddyMood, t: Double) -> PixelGrid {
        var grid = PixelGrid()
        let frame = Int(t * 8)
        let blink = t.truncatingRemainder(dividingBy: 4.2) < 0.16
        var bx = 4
        var by = 8

        switch mood {
        case .cheering:
            by += [0, -2, -3, -2][frame % 4]
        case .calling:
            by += [0, -1][(frame / 2) % 2]
        case .noticed:
            bx += [0, 1, 0, -1][frame % 4]
        case .sleeping:
            by += (frame / 16) % 2
        case .working:
            by += (frame / 4) % 2
        default:
            by += (frame / 6) % 2
        }

        // Ground shadow stays put while the body bobs.
        for x in 10...21 { grid.put(x, 29, "O") }
        grid.stamp(body, x: bx, y: by)

        func px(_ x: Int, _ y: Int, _ c: Character) { grid.put(bx + x, by + y, c) }
        func openEyes(dx: Int = 0, dy: Int = 0) {
            for x0 in eyeColumns {
                let x = x0 + dx
                px(x, 9 + dy, "W"); px(x + 1, 9 + dy, "E")
                px(x, 10 + dy, "E"); px(x + 1, 10 + dy, "E")
                px(x, 11 + dy, "E"); px(x + 1, 11 + dy, "E")
            }
        }
        func closedEyes(row: Int = 10) {
            for x0 in eyeColumns { px(x0 - 1, row, "E"); px(x0, row, "E"); px(x0 + 1, row, "E"); px(x0 + 2, row, "E") }
        }
        func happyEyes() {
            for x0 in eyeColumns { px(x0, 9, "E"); px(x0 + 1, 9, "E"); px(x0 - 1, 10, "E"); px(x0 + 2, 10, "E") }
        }
        func contentEyes() {
            for x0 in eyeColumns { px(x0 - 1, 10, "E"); px(x0 + 2, 10, "E"); px(x0, 11, "E"); px(x0 + 1, 11, "E") }
        }
        func cheeks() { for x in [3, 4, 19, 20] { px(x, 12, "P") } }
        func smile() { px(10, 12, "E"); px(13, 12, "E"); px(11, 13, "E"); px(12, 13, "E") }
        func openMouth() { px(11, 12, "E"); px(12, 12, "E"); px(10, 13, "E"); px(11, 13, "P"); px(12, 13, "P"); px(13, 13, "E"); px(11, 14, "E"); px(12, 14, "E") }
        func flatMouth() { px(11, 13, "E"); px(12, 13, "E") }

        switch mood {
        case .working:
            if blink { closedEyes(row: 11) } else { openEyes(dy: 1) }
            cheeks(); flatMouth()
            grid.stamp(laptop, x: bx + 5, y: by + 14)
            // Paws tapping on the keyboard edge.
            let left = frame % 2 == 0
            grid.stamp(["KK", "BK"], x: bx + 4, y: by + 16 + (left ? 0 : 1))
            grid.stamp(["KK", "KB"], x: bx + 18, y: by + 16 + (left ? 1 : 0))
        case .watching:
            let look = [0, 0, -1, -1, 0, 0, 1, 1][(frame / 8) % 8]
            if blink { closedEyes() } else { openEyes(dx: look) }
            cheeks(); smile()
        case .noticed:
            for x0 in eyeColumns {
                px(x0 - 1, 9, "W"); px(x0, 9, "W"); px(x0 + 1, 9, "E")
                px(x0 - 1, 10, "E"); px(x0, 10, "W"); px(x0 + 1, 10, "E")
                px(x0 - 1, 11, "E"); px(x0, 11, "E"); px(x0 + 1, 11, "E")
            }
            openMouth()
            grid.stamp(alert, x: bx + 11, y: max(by - 8, 0))
        case .cheering:
            happyEyes(); cheeks(); openMouth()
            let on = frame % 4 < 2
            grid.stamp(on ? sparkle : smallSparkle, x: 1, y: on ? 3 : 4)
            grid.stamp(on ? smallSparkle : sparkle, x: 27, y: on ? 5 : 3)
            grid.stamp(smallSparkle, x: on ? 24 : 5, y: 0)
        case .onBreak:
            contentEyes(); cheeks(); smile()
            grid.stamp(mug, x: bx + 17, y: by + 12)
            let rise = (frame / 3) % 3
            grid.put(bx + 18, by + 10 - rise, "S")
            grid.put(bx + 20, by + 9 - ((rise + 1) % 3), "S")
        case .calling:
            if blink { closedEyes() } else { openEyes() }
            cheeks(); openMouth()
            let ring = frame % 4
            let bellX = 12 + [0, 1, 0, -1][ring]
            grid.stamp(bell, x: bellX, y: 0)
            if ring % 2 == 0 {
                grid.stamp(["Y.", ".Y", "Y."], x: bellX - 3, y: 2)
                grid.stamp([".Y", "Y.", ".Y"], x: bellX + 8, y: 2)
            }
        case .sleeping:
            closedEyes(row: 11); cheeks(); flatMouth()
            // Three Zs drift up and to the right, one after another.
            let step = (frame / 5) % 3
            for i in 0..<3 where (i + step) % 3 != 2 {
                grid.stamp(zee, x: 22 + i * 3, y: [5, 2, 0][i])
            }
        }
        return grid
    }
}

// MARK: - Icons

enum AppIcons {
    /// The buddy's head as a 16×12 template silhouette (eyes and mouth cut out) for the menu bar.
    static let menuBarSprite: [String] = [
        "..KK........KK..",
        "..KKK......KKK..",
        "..KKKKKKKKKKKK..",
        ".KKKKKKKKKKKKKK.",
        ".KKKKKKKKKKKKKK.",
        ".KKK..KKKK..KKK.",
        ".KKK..KKKK..KKK.",
        ".KKKKKKKKKKKKKK.",
        ".KKKKK.KK.KKKKK.",
        ".KKKKKK..KKKKKK.",
        "..KKKKKKKKKKKK..",
        "...KKK....KKK..."
    ]

    @MainActor
    static func menuBarImage() -> NSImage? {
        let rows = menuBarSprite
        let cell: CGFloat = 1.125
        let size = NSSize(width: CGFloat(rows[0].count) * cell, height: CGFloat(rows.count) * cell + 2)
        let image = NSImage(size: size, flipped: true) { _ in
            NSColor.black.setFill()
            for (y, row) in rows.enumerated() {
                for (x, c) in row.enumerated() where c == "K" {
                    NSRect(x: CGFloat(x) * cell, y: 1 + CGFloat(y) * cell, width: cell, height: cell).fill()
                }
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "BodyDouble"
        return image
    }
}
