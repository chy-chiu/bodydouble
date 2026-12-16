import Foundation

// Thin typed client for the Claude Messages API (spec §12.1). There is no official Swift SDK,
// so this posts JSON with URLSession. Every caller has a deterministic fallback; this client
// never blocks a card or call.

public enum ClaudeEffort: String, Codable, CaseIterable, Sendable {
    case low
    case medium
    case high
}

public enum ClaudeFeature: String, Codable, CaseIterable, Sendable {
    case roast
    case blocker
    case planning
    case chat

    public var defaultEffort: ClaudeEffort {
        switch self {
        case .roast: .low
        case .blocker, .chat: .medium
        case .planning: .high
        }
    }
}

public enum ClaudeClientError: Error, Equatable, Sendable {
    case missingAPIKey
    case http(status: Int, body: String)
    case refusal(category: String?)
    case truncated
    case noText
    case invalidJSON(String)
}

public protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, URLResponse)
}

public struct URLSessionTransport: HTTPTransport {
    public init() {}

    public func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        try await URLSession.shared.data(for: request)
    }
}

public struct ClaudeClient: Sendable {
    public static let defaultModel = "claude-opus-5-5"
    public static let apiVersion = "2026-10-21"
    public static let fallbackBeta = "server-side-fallback-2026-07-01"

    public var endpoint: URL
    public var apiKeyProvider: @Sendable () -> String?
    public var transport: any HTTPTransport
    /// Which API the text features use. `.openAIResponses` routes every call to `OpenAIResponses`.
    public var settings: TextProviderSettings

    public init(
        endpoint: URL? = nil,
        transport: any HTTPTransport = URLSessionTransport(),
        settings: TextProviderSettings = TextProviderSettings(),
        apiKeyProvider: @escaping @Sendable () -> String?
    ) {
        self.endpoint = endpoint ?? settings.anthropicEndpoint
        self.transport = transport
        self.settings = settings
        self.apiKeyProvider = apiKeyProvider
    }

    public var hasAPIKey: Bool {
        apiKeyProvider()?.isEmpty == false
    }

    /// Builds the request without sending it. `schemaJSON` is a JSON Schema object for
    /// `output_config.format`; the model's reply is then guaranteed to be that JSON.
    public func makeRequest(
        model: String,
        system: String,
        user: String,
        effort: ClaudeEffort,
        schemaJSON: String,
        maxTokens: Int,
        timeout: TimeInterval
    ) throws -> URLRequest {
        guard let key = apiKeyProvider(), !key.isEmpty else { throw ClaudeClientError.missingAPIKey }
        guard let schemaData = schemaJSON.data(using: .utf8),
              let schema = try JSONSerialization.jsonObject(with: schemaData) as? [String: Any] else {
            throw ClaudeClientError.invalidJSON("schema")
        }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": [["role": "user", "content": user]],
            "output_config": [
                "effort": effort.rawValue,
                "format": ["type": "json_schema", "schema": schema]
            ],
            // On a safety decline, the API re-runs the request on a fallback model in the same call.
            "fallbacks": "default"
        ]
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    /// Sends a structured-output request and returns the JSON text the model produced.
    public func structuredJSON(
        model: String,
        system: String,
        user: String,
        effort: ClaudeEffort,
        schemaJSON: String,
        maxTokens: Int = 4000,
        timeout: TimeInterval = 30
    ) async throws -> Data {
        if settings.provider == .openAIResponses {
            return try await responsesStructuredJSON(model: model, system: system, user: user, effort: effort, schemaJSON: schemaJSON, maxTokens: maxTokens, timeout: timeout)
        }
        let request = try makeRequest(
            model: model,
            system: system,
            user: user,
            effort: effort,
            schemaJSON: schemaJSON,
            maxTokens: maxTokens,
            timeout: timeout
        )
        let (data, response) = try await transport.send(request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ClaudeClientError.http(status: http.statusCode, body: String(String(decoding: data, as: UTF8.self).prefix(500)))
        }
        return try Self.extractJSON(fromResponse: data)
    }

    public func structured<T: Decodable>(
        _ type: T.Type,
        model: String,
        system: String,
        user: String,
        effort: ClaudeEffort,
        schemaJSON: String,
        maxTokens: Int = 4000,
        timeout: TimeInterval = 30
    ) async throws -> T {
        let json = try await structuredJSON(
            model: model,
            system: system,
            user: user,
            effort: effort,
            schemaJSON: schemaJSON,
            maxTokens: maxTokens,
            timeout: timeout
        )
        do {
            return try JSONDecoder().decode(T.self, from: json)
        } catch {
            throw ClaudeClientError.invalidJSON(String(decoding: json.prefix(300), as: UTF8.self))
        }
    }

    /// Checks `stop_reason` before reading content, then joins the text blocks.
    /// Thinking and fallback blocks are skipped.
    public static func extractJSON(fromResponse data: Data) throws -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeClientError.invalidJSON("response")
        }
        let stopReason = object["stop_reason"] as? String
        if stopReason == "refusal" {
            let details = object["stop_details"] as? [String: Any]
            throw ClaudeClientError.refusal(category: details?["category"] as? String)
        }
        if stopReason == "max_tokens" {
            throw ClaudeClientError.truncated
        }
        let blocks = object["content"] as? [[String: Any]] ?? []
        let text = blocks
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let json = text.data(using: .utf8) else { throw ClaudeClientError.noText }
        return json
    }
}
