import Foundation

public enum NativeMessageType: String, Codable, Sendable {
    case activeTabChanged = "active_tab_changed"
    case closeTab = "close_tab"
    case closeTabResult = "close_tab_result"
    case nativeHostStatus = "native_host_status"
}

public struct ActiveTabChangedMessage: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var timestamp: Date
    public var windowID: Int
    public var tabID: Int
    public var url: String?
    public var domain: String?
    public var title: String?
    public var incognito: Bool

    enum CodingKeys: String, CodingKey {
        case type
        case protocolVersion = "protocol_version"
        case timestamp
        case windowID = "window_id"
        case tabID = "tab_id"
        case url
        case domain
        case title
        case incognito
    }
}

public struct NativeHostStatusMessage: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var timestamp: Date
    public var status: String

    public init(status: String, timestamp: Date = Date()) {
        self.type = "native_host_status"
        self.protocolVersion = 1
        self.timestamp = timestamp
        self.status = status
    }

    enum CodingKeys: String, CodingKey {
        case type
        case protocolVersion = "protocol_version"
        case timestamp
        case status
    }
}

public struct CloseTabCommand: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var commandID: String
    public var tabID: Int
    public var expectedDomain: String

    public init(commandID: String, tabID: Int, expectedDomain: String) {
        self.type = NativeMessageType.closeTab.rawValue
        self.protocolVersion = 1
        self.commandID = commandID
        self.tabID = tabID
        self.expectedDomain = expectedDomain
    }

    enum CodingKeys: String, CodingKey {
        case type
        case protocolVersion = "protocol_version"
        case commandID = "command_id"
        case tabID = "tab_id"
        case expectedDomain = "expected_domain"
    }
}

public struct CloseTabResultMessage: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var commandID: String
    public var success: Bool
    public var error: String?

    enum CodingKeys: String, CodingKey {
        case type
        case protocolVersion = "protocol_version"
        case commandID = "command_id"
        case success
        case error
    }
}

public enum NativeMessagingCodec {
    public static func encodeChromeFrame<T: Encodable>(_ message: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let payload = try encoder.encode(message)
        var length = UInt32(payload.count).littleEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        return frame
    }

    public static func decodeChromePayload<T: Decodable>(_ type: T.Type, from payload: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(type, from: payload)
    }

    public static func messageType(from payload: Data) throws -> NativeMessageType? {
        let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any]
        guard let type = object?["type"] as? String else { return nil }
        return NativeMessageType(rawValue: type)
    }

    public static func isExtensionOutboundMessage(_ payload: Data) -> Bool {
        guard let type = try? messageType(from: payload) else { return false }
        return type == .closeTab
    }
}
