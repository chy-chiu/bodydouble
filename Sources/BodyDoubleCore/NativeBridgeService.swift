import Foundation

public enum NativeBridgeEvent: Sendable {
    case hello(HelloMessage)
    case activeTabChanged(ActiveTabChangedMessage)
    case navigationBlocked(NavigationBlockedMessage)
    case activateTabResult(ActivateTabResultMessage)
    case closeTabResult(CloseTabResultMessage)
    case agentEvent(AgentEventMessage)
}

/// App side of the Vivaldi bridge. The native host relays extension messages here and polls
/// every 250 ms for app-to-extension messages. Each reply carries at most one outbound message:
/// a changed enforcement state first, then queued commands in order.
public final class NativeBridgeService: @unchecked Sendable {
    private let lock = NSLock()
    private var storedLatestActiveTab: ActiveTabChangedMessage?
    private var storedCloseResults: [CloseTabResultMessage] = []
    private var storedActivateResults: [ActivateTabResultMessage] = []
    private var pendingCommands: [Data] = []
    private var enforcementState: EnforcementStateMessage?
    private var enforcementStateDirty = false
    private var storedLastHostContactAt: Date?
    private var storedExtensionVersion: String?
    private var eventHandler: (@Sendable (NativeBridgeEvent) -> Void)?
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let maximumPendingCommands = 50

    public init() {
        self.encoder = JSONEncoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601
    }

    /// Called on the socket thread for every accepted extension message.
    public func setEventHandler(_ handler: (@Sendable (NativeBridgeEvent) -> Void)?) {
        lock.lock()
        eventHandler = handler
        lock.unlock()
    }

    public var latestActiveTab: ActiveTabChangedMessage? {
        lock.lock()
        defer { lock.unlock() }
        return storedLatestActiveTab
    }

    public var closeResults: [CloseTabResultMessage] {
        lock.lock()
        defer { lock.unlock() }
        return storedCloseResults
    }

    public var activateResults: [ActivateTabResultMessage] {
        lock.lock()
        defer { lock.unlock() }
        return storedActivateResults
    }

    /// Last time the native host talked to the app (any message or poll).
    public var lastHostContactAt: Date? {
        lock.lock()
        defer { lock.unlock() }
        return storedLastHostContactAt
    }

    public var extensionVersion: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedExtensionVersion
    }

    public var currentEnforcementState: EnforcementStateMessage? {
        lock.lock()
        defer { lock.unlock() }
        return enforcementState
    }

    /// Replaces the enforcement state; it is delivered on the next host poll if it changed.
    public func updateEnforcementState(_ state: EnforcementStateMessage) {
        lock.lock()
        if enforcementState != state {
            enforcementState = state
            enforcementStateDirty = true
        }
        lock.unlock()
    }

    public func queueCloseTab(tabID: Int, expectedDomain: String, commandID: String = UUID().uuidString) -> CloseTabCommand {
        let command = CloseTabCommand(commandID: commandID, tabID: tabID, expectedDomain: expectedDomain)
        enqueue(command)
        return command
    }

    @discardableResult
    public func queueActivateTab(tabID: Int, windowID: Int?) -> ActivateTabCommand {
        let command = ActivateTabCommand(tabID: tabID, windowID: windowID)
        enqueue(command)
        return command
    }

    private func enqueue<T: Encodable>(_ command: T) {
        guard let data = try? encoder.encode(command) else { return }
        lock.lock()
        pendingCommands.append(data)
        if pendingCommands.count > maximumPendingCommands {
            pendingCommands.removeFirst(pendingCommands.count - maximumPendingCommands)
        }
        lock.unlock()
    }

    private func nextOutbound(forceEnforcementState: Bool = false) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        storedLastHostContactAt = Date()
        if let state = enforcementState, enforcementStateDirty || forceEnforcementState {
            enforcementStateDirty = false
            return try? encoder.encode(state)
        }
        return pendingCommands.isEmpty ? nil : pendingCommands.removeFirst()
    }

    private func emit(_ event: NativeBridgeEvent) {
        lock.lock()
        let handler = eventHandler
        lock.unlock()
        handler?(event)
    }

    public func handleExtensionPayload(_ payload: Data) -> Data? {
        do {
            guard let type = try NativeMessagingCodec.messageType(from: payload) else {
                return nil
            }
            switch type {
            case .activeTabChanged:
                let message = try decoder.decode(ActiveTabChangedMessage.self, from: payload)
                guard message.protocolVersion == 1 else { return nil }
                lock.lock()
                storedLatestActiveTab = message
                lock.unlock()
                emit(.activeTabChanged(message))
                return nextOutbound()

            case .closeTabResult:
                let message = try decoder.decode(CloseTabResultMessage.self, from: payload)
                guard message.protocolVersion == 1 else { return nil }
                lock.lock()
                storedCloseResults.append(message)
                if storedCloseResults.count > 100 { storedCloseResults.removeFirst() }
                lock.unlock()
                emit(.closeTabResult(message))
                return nil

            case .activateTabResult:
                let message = try decoder.decode(ActivateTabResultMessage.self, from: payload)
                guard message.protocolVersion == 1 else { return nil }
                lock.lock()
                storedActivateResults.append(message)
                if storedActivateResults.count > 100 { storedActivateResults.removeFirst() }
                lock.unlock()
                emit(.activateTabResult(message))
                return nil

            case .hello:
                let message = try decoder.decode(HelloMessage.self, from: payload)
                guard message.protocolVersion == 1 else { return nil }
                lock.lock()
                storedExtensionVersion = message.extensionVersion
                lock.unlock()
                emit(.hello(message))
                // The extension just (re)connected: always answer with the current state.
                return nextOutbound(forceEnforcementState: true)

            case .navigationBlocked:
                let message = try decoder.decode(NavigationBlockedMessage.self, from: payload)
                guard message.protocolVersion == 1 else { return nil }
                emit(.navigationBlocked(message))
                return nextOutbound()

            case .nativeHostStatus:
                let message = try decoder.decode(NativeHostStatusMessage.self, from: payload)
                guard message.protocolVersion == 1 else { return nil }
                return nextOutbound()

            case .agentEvent:
                let message = try AgentEventMessage.decoder.decode(AgentEventMessage.self, from: payload)
                guard message.protocolVersion == 1 else { return nil }
                emit(.agentEvent(message))
                return Data(#"{"ok":true}"#.utf8)

            case .closeTab, .enforcementState, .activateTab:
                return nil
            }
        } catch {
            return nil
        }
    }
}

public final class NativeBridgeSocketServer: @unchecked Sendable {
    public let service: NativeBridgeService
    public let socketURL: URL
    private var server: UnixSocketServer?

    public init(service: NativeBridgeService, socketURL: URL) {
        self.service = service
        self.socketURL = socketURL
    }

    public func start() throws {
        let server = UnixSocketServer(socketURL: socketURL) { [service] payload in
            service.handleExtensionPayload(payload)
        }
        try server.start()
        self.server = server
    }

    public func stop() {
        server?.stop()
        server = nil
    }
}
