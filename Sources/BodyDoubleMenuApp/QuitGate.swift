import AppKit
import SwiftUI

/// Quitting goes through a short conversation with Meep: say why, see the alternatives,
/// then type a phrase and wait out a countdown. Logout, restart and shutdown skip it.
@MainActor
final class QuitGate: ObservableObject {
    enum Step { case why, offer, confirm }

    @Published var step: Step = .why
    @Published var reason = ""
    @Published var typed = ""
    @Published var secondsLeft = 0
    @Published private(set) var meepReply = ""

    private unowned let app: MenuAppState
    private var window: NSWindow?
    private var timer: Timer?
    private(set) var approved = false

    static let waitSeconds = 10

    init(app: MenuAppState) { self.app = app }

    var inSession: Bool { app.day.activeUnit != nil }
    var sessionTitle: String? { app.day.activeUnit?.title }

    var phrase: String { inSession ? "I am quitting in the middle of a session" : "I want to stop BodyDouble" }

    var opener: String {
        if let unit = app.day.activeUnit {
            var text = "Wait! You're in the middle of “\(unit.title)”."
            if let start = unit.actualStart {
                let left = Int((start.addingTimeInterval(Double(unit.plannedMinutes) * 60).timeIntervalSinceNow / 60).rounded(.up))
                if left > 0 { text += " Only \(left) min to go." }
            }
            return text + " Quitting stops blocking, the timelapse and me. What's going on?"
        }
        if app.day.activePause != nil || app.day.state == .breakTime {
            return "You're already on a break. Quitting turns off site limits until you open me again. Why quit?"
        }
        return "Quitting turns off site limits and puts me away until you open BodyDouble again. Why quit?"
    }

    var phraseMatches: Bool {
        typed.trimmingCharacters(in: .whitespaces).lowercased() == phrase.lowercased()
    }

    var canQuit: Bool { phraseMatches && secondsLeft == 0 }

    /// Whether the current quit came from logout, restart or shutdown.
    static var isSystemQuit: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication,
              let descriptor = event.attributeDescriptor(forKeyword: kAEQuitReason)
                ?? event.paramDescriptor(forKeyword: kAEQuitReason) else { return false }
        let why = descriptor.typeCodeValue != 0 ? descriptor.typeCodeValue : descriptor.enumCodeValue
        return [kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAEShowShutdownDialog, kAERestart, kAEShutDown]
            .map { OSType($0) }.contains(why)
    }

    func present() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        step = .why
        reason = ""
        typed = ""
        meepReply = ""
        app.buddy.say("Leaving already?", mood: .calling, seconds: 8)
        let hosting = NSHostingController(rootView: QuitGateView(gate: self))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 460, height: 380),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "Quit BodyDouble?"
        window.contentViewController = hosting
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.center()
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closed() }
        }
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func submitReason() {
        let why = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard why.count >= 3 else { return }
        meepReply = Self.reply(to: why, inSession: inSession)
        step = .offer
    }

    func continueToConfirm() {
        typed = ""
        secondsLeft = Self.waitSeconds
        step = .confirm
        timer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.secondsLeft > 0 { self.secondsLeft -= 1 }
                if self.secondsLeft == 0 { self.timer?.invalidate() }
            }
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func pauseInstead(minutes: Int) {
        log(outcome: "paused \(minutes) min")
        app.day.startPause(minutes: minutes, reason: reason.isEmpty ? "Wanted to quit" : reason)
        app.buddy.say("Good call. See you in \(minutes) min.", mood: .cheering, seconds: 8)
        dismiss()
    }

    func endSessionInstead() {
        log(outcome: "ended session instead")
        dismiss()
        app.day.endSessionPrompt()
    }

    func stay() {
        log(outcome: "stayed")
        app.buddy.say("Yay. Back to it!", mood: .cheering, seconds: 6)
        dismiss()
    }

    func quit() {
        guard canQuit else { return }
        log(outcome: "quit")
        approved = true
        dismiss()
        NSApp.terminate(nil)
    }

    private func dismiss() {
        timer?.invalidate()
        let window = self.window
        self.window = nil
        window?.close()
    }

    private func closed() {
        timer?.invalidate()
        window = nil
    }

    /// The last 100 quit attempts, for the weekly review.
    private func log(outcome: String) {
        struct Entry: Codable { var at: Date; var reason: String; var inSession: Bool; var outcome: String }
        let store = app.store
        var entries = (try? store?.fetchSetting(key: "quit_log", as: [Entry].self)) ?? []
        entries.append(Entry(at: Date(), reason: reason, inSession: inSession, outcome: outcome))
        try? store?.saveSetting(key: "quit_log", value: Array(entries.suffix(100)))
    }

    private static func reply(to why: String, inSession: Bool) -> String {
        let text = why.lowercased()
        func has(_ words: [String]) -> Bool { words.contains { text.contains($0) } }
        if has(["tired", "sleep", "exhausted", "burnt", "burned", "break", "rest"]) {
            return "Then rest! A pause gives you that, and I'll still be here to welcome you back."
        }
        if has(["done", "finished", "finish", "complete", "shipped"]) {
            return inSession ? "Nice! End the session instead so it counts as done." : "Nice work today. A pause keeps your limits on if you come back later."
        }
        if has(["annoying", "blocking", "block", "closed", "reddit", "twitter", "youtube", "x.com", "news"]) {
            return "That's me doing my job. Is the site really what you need right now, or is this the itch talking?"
        }
        if has(["bug", "broken", "crash", "slow", "restart", "update"]) {
            return "Fair. If something's broken, quit and open me straight back up."
        }
        if has(["meeting", "call", "lunch", "dinner", "eat", "out", "leaving", "away"]) {
            return "A pause covers that, and I'll stop watching until you're back."
        }
        return inSession ? "Hmm. You're close. Could a short pause do instead?" : "Hmm. Could a short pause do instead?"
    }
}

struct QuitGateView: View {
    @ObservedObject var gate: QuitGate
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            bubble(gate.opener)
            switch gate.step {
            case .why:
                TextField("Tell Meep why…", text: $gate.reason)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { gate.submitReason() }
                Spacer(minLength: 0)
                HStack {
                    Button("Never mind") { gate.stay() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("Tell Meep") { gate.submitReason() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(gate.reason.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
                }
            case .offer:
                userBubble(gate.reason)
                bubble(gate.meepReply)
                Spacer(minLength: 0)
                HStack {
                    Button("Pause 15 min") { gate.pauseInstead(minutes: 15) }
                    if gate.inSession { Button("End session") { gate.endSessionInstead() } }
                    Spacer()
                    Button("Still quit…") { gate.continueToConfirm() }
                    Button("Stay") { gate.stay() }.keyboardShortcut(.defaultAction)
                }
            case .confirm:
                userBubble(gate.reason)
                bubble("Okay. Type this to quit:")
                Text(gate.phrase)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.disabled)
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                TextField("", text: $gate.typed)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .onSubmit { gate.quit() }
                Spacer(minLength: 0)
                HStack {
                    Button("Stay") { gate.stay() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button(gate.secondsLeft > 0 ? "Quit (\(gate.secondsLeft))" : "Quit") { gate.quit() }
                        .disabled(!gate.canQuit)
                }
            }
        }
        .padding(20)
        .frame(width: 460, height: 380)
        .onAppear { focused = true }
        .onChange(of: gate.step) { _, _ in focused = true }
    }

    private func bubble(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("Meep").font(.caption.bold()).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
            Text(text)
                .padding(10)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 20)
        }
    }

    private func userBubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 60)
            Text(text)
                .padding(10)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
