import Foundation

public final class NativeBridgeService: @unchecked Sendable {
    private let lock = NSLock()
    private var storedLatestActiveTab: ActiveTabChangedMessage?
    private var storedCloseResults: [CloseTabResultMessage] = []
    private var pendingCommands: [CloseTabCommand] = []
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init() {
        self.encoder = JSONEncoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601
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

    public func queueCloseTab(tabID: Int, expectedDomain: String, commandID: String = UUID().uuidString) -> CloseTabCommand {
        let command = CloseTabCommand(commandID: commandID, tabID: tabID, expectedDomain: expectedDomain)
        lock.lock()
        pendingCommands.append(command)
        lock.unlock()
        return command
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
                let response = pendingCommands.isEmpty ? nil : pendingCommands.removeFirst()
                lock.unlock()
                return try response.map { try encoder.encode($0) }

            case .closeTabResult:
                let message = try decoder.decode(CloseTabResultMessage.self, from: payload)
                guard message.protocolVersion == 1 else { return nil }
                lock.lock()
                storedCloseResults.append(message)
                lock.unlock()
                return nil

            case .nativeHostStatus:
                let message = try decoder.decode(NativeHostStatusMessage.self, from: payload)
                guard message.protocolVersion == 1 else { return nil }
                lock.lock()
                let response = pendingCommands.isEmpty ? nil : pendingCommands.removeFirst()
                lock.unlock()
                return try response.map { try encoder.encode($0) }

            case .closeTab:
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
