import Foundation

public enum NativeMessageType: String, Codable, Sendable {
    case activeTabChanged = "active_tab_changed"
    case closeTab = "close_tab"
    case closeTabResult = "close_tab_result"
    case nativeHostStatus = "native_host_status"
    case hello
    case enforcementState = "enforcement_state"
    case navigationBlocked = "navigation_blocked"
    case activateTab = "activate_tab"
    case activateTabResult = "activate_tab_result"
    /// From the Claude Code hook (via `bodydouble-native-host --agent-event`), never from the extension.
    case agentEvent = "agent_event"

    /// Messages the extension may send to the app through the native host.
    public var isExtensionToApp: Bool {
        switch self {
        case .activeTabChanged, .closeTabResult, .hello, .navigationBlocked, .activateTabResult: true
        case .closeTab, .nativeHostStatus, .enforcementState, .activateTab, .agentEvent: false
        }
    }

    /// Messages the app may send to the extension through the native host.
    public var isAppToExtension: Bool {
        switch self {
        case .closeTab, .enforcementState, .activateTab: true
        default: false
        }
    }
}

public struct HelloMessage: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var extensionVersion: String?

    enum CodingKeys: String, CodingKey {
        case type
        case protocolVersion = "protocol_version"
        case extensionVersion = "extension_version"
    }
}

public enum NavigationBlockTrigger: String, Codable, Sendable {
    /// The user navigated to a feed while enforcement was active.
    case navigation
    /// The tab was already open when enforcement turned on.
    case sweep
    /// A read-after item saved while the app was unreachable; not a strike.
    case sync
    /// Outside a session: the site's opens per hour or minutes per day ran out.
    case budget
}

public struct NavigationBlockedMessage: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var timestamp: Date
    public var tabID: Int
    public var windowID: Int?
    public var url: String
    public var domain: String
    public var title: String?
    public var ruleID: String?
    public var savedToReadAfter: Bool
    public var incognito: Bool
    public var trigger: NavigationBlockTrigger?
    /// For budget blocks: which limit ran out, e.g. "3 opens in the last hour".
    public var detail: String?

    public init(
        timestamp: Date,
        tabID: Int,
        windowID: Int? = nil,
        url: String,
        domain: String,
        title: String? = nil,
        ruleID: String? = nil,
        savedToReadAfter: Bool,
        incognito: Bool = false,
        trigger: NavigationBlockTrigger? = .navigation
    ) {
        self.type = NativeMessageType.navigationBlocked.rawValue
        self.protocolVersion = 1
        self.timestamp = timestamp
        self.tabID = tabID
        self.windowID = windowID
        self.url = url
        self.domain = domain
        self.title = title
        self.ruleID = ruleID
        self.savedToReadAfter = savedToReadAfter
        self.incognito = incognito
        self.trigger = trigger
    }

    enum CodingKeys: String, CodingKey {
        case type, timestamp, url, domain, title, incognito, trigger, detail
        case protocolVersion = "protocol_version"
        case tabID = "tab_id"
        case windowID = "window_id"
        case ruleID = "rule_id"
        case savedToReadAfter = "saved_to_read_after"
    }
}

public struct ActivateTabCommand: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var commandID: String
    public var tabID: Int
    public var windowID: Int?

    public init(commandID: String = UUID().uuidString, tabID: Int, windowID: Int?) {
        self.type = NativeMessageType.activateTab.rawValue
        self.protocolVersion = 1
        self.commandID = commandID
        self.tabID = tabID
        self.windowID = windowID
    }

    enum CodingKeys: String, CodingKey {
        case type
        case protocolVersion = "protocol_version"
        case commandID = "command_id"
        case tabID = "tab_id"
        case windowID = "window_id"
    }
}

public struct ActivateTabResultMessage: Codable, Equatable, Sendable {
    public var type: String
    public var protocolVersion: Int
    public var commandID: String
    public var success: Bool
    public var error: String?

    enum CodingKeys: String, CodingKey {
        case type, success, error
        case protocolVersion = "protocol_version"
        case commandID = "command_id"
    }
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
        return type.isAppToExtension
    }
}
