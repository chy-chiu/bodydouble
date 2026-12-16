import Foundation
import Testing
@testable import BodyDoubleCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func hook(_ event: String, session: String = "s1", cwd: String = "/Users/me/code/paper", message: String? = nil) -> Data {
    var object: [String: Any] = ["session_id": session, "cwd": cwd, "hook_event_name": event, "transcript_path": "/tmp/x.jsonl"]
    if let message { object["message"] = message }
    return try! JSONSerialization.data(withJSONObject: object)
}

@Test func hookInputParsesKnownEventsOnly() {
    let message = AgentEventMessage.fromHookInput(hook("Notification", message: "Claude needs your permission"), now: t0)
    #expect(message?.event == .notification)
    #expect(message?.sessionID == "s1")
    #expect(message?.message == "Claude needs your permission")
    #expect(AgentEventMessage.fromHookInput(hook("PreToolUse"), now: t0) == nil)
    #expect(AgentEventMessage.fromHookInput(Data("not json".utf8), now: t0) == nil)
}

@Test func agentSessionStatesFollowHookEvents() {
    var tracker = AgentSessionTracker()
    tracker.apply(AgentEventMessage.fromHookInput(hook("SessionStart"), now: t0)!)
    #expect(tracker.current(now: t0).first?.state == .idle)
    #expect(tracker.current(now: t0).first?.project == "paper")

    tracker.apply(AgentEventMessage.fromHookInput(hook("UserPromptSubmit"), now: t0 + 10)!)
    #expect(tracker.current(now: t0 + 20).first?.state == .working)
    tracker.apply(AgentEventMessage.fromHookInput(hook("Stop"), now: t0 + 100)!)
    #expect(tracker.current(now: t0 + 110).first?.state == .waitingForYou)
    #expect(tracker.count(.waitingForYou, now: t0 + 110) == 1)

    // An older event arriving late does not move the state back.
    tracker.apply(AgentEventMessage.fromHookInput(hook("UserPromptSubmit"), now: t0 + 50)!)
    #expect(tracker.current(now: t0 + 110).first?.state == .waitingForYou)

    // No events for 30 minutes: idle.
    #expect(tracker.current(now: t0 + 100 + 30 * 60).first?.state == .idle)

    tracker.apply(AgentEventMessage.fromHookInput(hook("SessionEnd"), now: t0 + 200)!)
    #expect(tracker.current(now: t0 + 210).first?.state == .ended)
    #expect(tracker.current(now: t0 + 200 + 11 * 60).isEmpty)
}

@Test func agentSessionsSortWaitingFirst() {
    var tracker = AgentSessionTracker()
    tracker.apply(AgentEventMessage.fromHookInput(hook("UserPromptSubmit", session: "a", cwd: "/x/alpha"), now: t0)!)
    tracker.apply(AgentEventMessage.fromHookInput(hook("Stop", session: "b", cwd: "/x/beta"), now: t0)!)
    #expect(tracker.current(now: t0 + 1).map(\.project) == ["beta", "alpha"])
}

@Test func agentsFileLinesAcceptEncodedAndRawEvents() throws {
    let encoded = String(decoding: try AgentEventMessage.encoder.encode(AgentEventMessage.fromHookInput(hook("Stop"), now: t0)!), as: UTF8.self)
    #expect(AgentEventMessage.parseLine(encoded, now: t0 + 999)?.at == t0)
    #expect(AgentEventMessage.parseLine(String(decoding: hook("Stop"), as: UTF8.self), now: t0)?.event == .stop)
    #expect(AgentEventMessage.parseLine("garbage", now: t0) == nil)
}

@Test func bridgeEmitsAgentEventsAndRejectsThemFromTheExtension() throws {
    final class Box: @unchecked Sendable { var events: [AgentEventMessage] = [] }
    let box = Box()
    let service = NativeBridgeService()
    service.setEventHandler { if case .agentEvent(let message) = $0 { box.events.append(message) } }
    let payload = try AgentEventMessage.encoder.encode(AgentEventMessage.fromHookInput(hook("Stop"), now: t0)!)
    #expect(service.handleExtensionPayload(payload) != nil)
    #expect(box.events.first?.event == .stop)
    #expect(!NativeMessageType.agentEvent.isExtensionToApp)
    #expect(!NativeMessageType.agentEvent.isAppToExtension)
}

@Test func roastTemplatesMentionAgentsOnlyWhenSomeAreWaiting() {
    let base = RoastContext(unitGoal: "Write intro", minutesIntoUnit: 10, attempted: "reddit.com", timeOfDay: "10:00", roastIntensity: 3, coachingPrompt: "")
    for seed in 0..<60 {
        #expect(!RoastTemplates.fallback(context: base, seed: seed).message.contains("agent"))
    }
    var waiting = base
    waiting.agentsWaiting = 2
    let lines = (0..<200).map { RoastTemplates.fallback(context: waiting, seed: $0).message }
    #expect(lines.contains { $0.contains("2 agents are waiting") })
}

/// The real host binary in hook mode delivers to the app socket, or appends to agents.jsonl.
@Test func nativeHostAgentEventModeDeliversToSocket() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let candidates = ["debug", "arm64-apple-macosx/debug"].map { root.appendingPathComponent(".build/\($0)/bodydouble-native-host") }
    guard let hostBinary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else { return }

    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var events: [AgentEventMessage] = []
    }
    let box = Box()
    let service = NativeBridgeService()
    service.setEventHandler { event in
        if case .agentEvent(let message) = event { box.lock.lock(); box.events.append(message); box.lock.unlock() }
    }
    let socket = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("bd-agent-\(UUID().uuidString.prefix(8)).sock")
    let server = NativeBridgeSocketServer(service: service, socketURL: socket)
    do { try server.start() } catch UnixSocketBridgeError.bindFailed(1) { return }
    defer { server.stop() }

    let process = Process()
    process.executableURL = hostBinary
    process.arguments = ["--agent-event"]
    process.environment = ["BODYDOUBLE_BRIDGE_SOCKET": socket.path, "HOME": NSTemporaryDirectory()]
    let stdin = Pipe()
    process.standardInput = stdin
    process.standardOutput = Pipe()
    process.standardError = Pipe()
    try process.run()
    stdin.fileHandleForWriting.write(hook("UserPromptSubmit", session: "live"))
    try stdin.fileHandleForWriting.close()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    box.lock.lock(); let events = box.events; box.lock.unlock()
    #expect(events.first?.sessionID == "live")
    #expect(events.first?.event == .userPromptSubmit)
}
