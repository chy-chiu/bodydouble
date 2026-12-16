import Foundation

// Spec §9.2: Claude Code sessions shown beside the buddy. Claude Code hooks pipe their JSON input to
// `bodydouble-native-host --agent-event`, which sends an `agent_event` message over the app socket
// (or appends it to agents.jsonl when the app is down).

public enum AgentHookEvent: String, Codable, CaseIterable, Sendable {
    case sessionStart = "SessionStart"
    case userPromptSubmit = "UserPromptSubmit"
    case stop = "Stop"
    case notification = "Notification"
    case sessionEnd = "SessionEnd"
}

public struct AgentEventMessage: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var sessionID: String
    public var cwd: String?
    public var event: AgentHookEvent
    public var message: String?
    public var at: Date

    public init(sessionID: String, cwd: String?, event: AgentHookEvent, message: String?, at: Date) {
        self.type = NativeMessageType.agentEvent.rawValue
        self.protocolVersion = 1
        self.sessionID = sessionID
        self.cwd = cwd
        self.event = event
        self.message = message.map { String($0.prefix(300)) }
        self.at = at
    }

    enum CodingKeys: String, CodingKey {
        case type, cwd, event, message, at
        case protocolVersion = "protocol_version"
        case sessionID = "session_id"
    }

    /// Builds a message from the JSON Claude Code passes to a hook on stdin
    /// (`session_id`, `cwd`, `hook_event_name`, and `message` for notifications).
    public static func fromHookInput(_ data: Data, now: Date) -> AgentEventMessage? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let sessionID = object["session_id"] as? String, !sessionID.isEmpty,
              let name = object["hook_event_name"] as? String,
              let event = AgentHookEvent(rawValue: name) else { return nil }
        return AgentEventMessage(sessionID: sessionID, cwd: object["cwd"] as? String, event: event, message: object["message"] as? String, at: now)
    }

    public static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }()

    public static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    /// Parses one agents.jsonl line: an encoded message, or raw hook input written by the shell fallback.
    public static func parseLine(_ line: String, now: Date) -> AgentEventMessage? {
        let data = Data(line.utf8)
        if let message = try? decoder.decode(AgentEventMessage.self, from: data), message.type == NativeMessageType.agentEvent.rawValue {
            return message
        }
        return fromHookInput(data, now: now)
    }
}

public enum AgentSessionState: String, Codable, CaseIterable, Sendable {
    case working
    case waitingForYou = "waiting_for_you"
    case idle
    case ended

    public var label: String {
        switch self {
        case .working: "working"
        case .waitingForYou: "waiting for you"
        case .idle: "idle"
        case .ended: "ended"
        }
    }
}

public struct AgentSession: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var cwd: String?
    public var state: AgentSessionState
    public var stateSince: Date
    public var lastEventAt: Date
    public var lastMessage: String?

    public var project: String {
        guard let cwd, !cwd.isEmpty else { return "session \(id.prefix(6))" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }
}

public struct AgentSessionTracker: Codable, Equatable, Sendable {
    public static let idleAfter: TimeInterval = 30 * 60
    /// Ended sessions stay visible briefly, then drop off the panel.
    public static let endedVisibleFor: TimeInterval = 10 * 60

    public private(set) var sessions: [String: AgentSession] = [:]

    public init() {}

    public mutating func apply(_ message: AgentEventMessage) {
        let next: AgentSessionState = switch message.event {
        case .sessionStart: .idle
        case .userPromptSubmit: .working
        case .stop, .notification: .waitingForYou
        case .sessionEnd: .ended
        }
        if var session = sessions[message.sessionID] {
            guard message.at >= session.lastEventAt else { return }
            if session.state != next { session.stateSince = message.at }
            session.state = next
            session.lastEventAt = message.at
            session.cwd = message.cwd ?? session.cwd
            if message.event == .notification { session.lastMessage = message.message }
            sessions[message.sessionID] = session
        } else {
            sessions[message.sessionID] = AgentSession(
                id: message.sessionID, cwd: message.cwd, state: next, stateSince: message.at,
                lastEventAt: message.at, lastMessage: message.event == .notification ? message.message : nil
            )
        }
    }

    /// Sessions as they should be shown at `now`: idle after 30 minutes without events, ended ones
    /// dropped after 10 minutes. Waiting first, then working, then the rest; newest first within a group.
    public func current(now: Date) -> [AgentSession] {
        sessions.values.compactMap { session -> AgentSession? in
            var shown = session
            if shown.state == .ended {
                return now.timeIntervalSince(shown.lastEventAt) > Self.endedVisibleFor ? nil : shown
            }
            if now.timeIntervalSince(shown.lastEventAt) >= Self.idleAfter, shown.state != .idle {
                shown.state = .idle
                shown.stateSince = shown.lastEventAt.addingTimeInterval(Self.idleAfter)
            }
            return shown
        }
        .sorted { lhs, rhs in
            let order: [AgentSessionState] = [.waitingForYou, .working, .idle, .ended]
            let l = order.firstIndex(of: lhs.state) ?? 9
            let r = order.firstIndex(of: rhs.state) ?? 9
            return l == r ? lhs.lastEventAt > rhs.lastEventAt : l < r
        }
    }

    public func count(_ state: AgentSessionState, now: Date) -> Int {
        current(now: now).filter { $0.state == state }.count
    }

    /// Drops sessions that ended long ago so the stored tracker stays small.
    public mutating func prune(now: Date) {
        sessions = sessions.filter { now.timeIntervalSince($0.value.lastEventAt) < 24 * 60 * 60 }
    }
}
