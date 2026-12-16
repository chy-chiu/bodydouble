import Foundation

// Alternative text provider: any endpoint that speaks the OpenAI Responses API (`POST {base}/responses`),
// including OpenAI itself and compatible local or hosted servers. The app's text features call
// `ClaudeClient`, which routes here when `TextProviderSettings.provider` is `.openAIResponses`.
// Screenshots are never sent to either provider.

public enum TextProvider: String, Codable, CaseIterable, Sendable {
    case anthropic
    case openAIResponses = "openai_responses"

    public var displayName: String {
        switch self {
        case .anthropic: "Anthropic (Claude)"
        case .openAIResponses: "OpenAI Responses API"
        }
    }
}

public struct TextProviderSettings: Codable, Equatable, Sendable {
    public var provider: TextProvider
    /// Empty means https://api.anthropic.com.
    public var anthropicBaseURL: String
    public var openAIBaseURL: String
    /// Used whenever a feature's model setting still names a Claude model.
    public var openAIModel: String
    /// Send `reasoning.effort`. Turn off for models or servers that reject it.
    public var openAISendsReasoningEffort: Bool

    public init(
        provider: TextProvider = .anthropic,
        anthropicBaseURL: String = "",
        openAIBaseURL: String = "https://api.openai.com/v1",
        openAIModel: String = "",
        openAISendsReasoningEffort: Bool = true
    ) {
        self.provider = provider
        self.anthropicBaseURL = anthropicBaseURL
        self.openAIBaseURL = openAIBaseURL
        self.openAIModel = openAIModel
        self.openAISendsReasoningEffort = openAISendsReasoningEffort
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = TextProviderSettings()
        provider = (try? c.decode(TextProvider.self, forKey: .provider)) ?? d.provider
        anthropicBaseURL = (try? c.decode(String.self, forKey: .anthropicBaseURL)) ?? d.anthropicBaseURL
        openAIBaseURL = (try? c.decode(String.self, forKey: .openAIBaseURL)) ?? d.openAIBaseURL
        openAIModel = (try? c.decode(String.self, forKey: .openAIModel)) ?? d.openAIModel
        openAISendsReasoningEffort = (try? c.decode(Bool.self, forKey: .openAISendsReasoningEffort)) ?? d.openAISendsReasoningEffort
    }

    public var anthropicEndpoint: URL {
        let base = anthropicBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, var url = URL(string: base) else { return URL(string: "https://api.anthropic.com/v1/messages")! }
        if !url.path.hasSuffix("/messages") {
            if !url.path.hasSuffix("/v1") { url.appendPathComponent("v1") }
            url.appendPathComponent("messages")
        }
        return url
    }

    public var openAIEndpoint: URL? {
        let base = openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var url = URL(string: base.isEmpty ? "https://api.openai.com/v1" : base), url.scheme != nil else { return nil }
        if !url.path.hasSuffix("/responses") { url.appendPathComponent("responses") }
        return url
    }

    /// Feature model settings default to Claude model ids; map those to the OpenAI model.
    public func resolvedModel(_ requested: String) -> String {
        guard provider == .openAIResponses else { return requested }
        let trimmed = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed.hasPrefix("claude-") ? openAIModel : trimmed
    }
}

public enum OpenAIResponses {
    static func request(
        endpoint: URL,
        key: String,
        body: [String: Any],
        timeout: TimeInterval
    ) throws -> URLRequest {
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("Bearer \(key)", forHTTPHeaderField: "authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    static func baseBody(settings: TextProviderSettings, model: String, system: String, input: [[String: Any]], effort: ClaudeEffort, maxTokens: Int) throws -> [String: Any] {
        guard !model.isEmpty else {
            throw ClaudeClientError.invalidJSON("No OpenAI model is set. Add one in Settings → AI.")
        }
        var body: [String: Any] = [
            "model": model,
            "instructions": system,
            "input": input,
            "max_output_tokens": maxTokens,
            "store": false
        ]
        if settings.openAISendsReasoningEffort { body["reasoning"] = ["effort": effort.rawValue] }
        return body
    }

    /// Checks status, refusals and truncation, then returns the output items.
    public static func outputItems(fromResponse data: Data) throws -> [[String: Any]] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ClaudeClientError.invalidJSON("response")
        }
        let items = object["output"] as? [[String: Any]] ?? []
        for item in items where item["type"] as? String == "message" {
            for part in item["content"] as? [[String: Any]] ?? [] where part["type"] as? String == "refusal" {
                throw ClaudeClientError.refusal(category: part["refusal"] as? String)
            }
        }
        if object["status"] as? String == "incomplete" {
            let reason = (object["incomplete_details"] as? [String: Any])?["reason"] as? String
            if reason == "max_output_tokens" { throw ClaudeClientError.truncated }
            throw ClaudeClientError.refusal(category: reason)
        }
        return items
    }

    public static func outputText(_ items: [[String: Any]]) -> String {
        items.filter { $0["type"] as? String == "message" }
            .flatMap { $0["content"] as? [[String: Any]] ?? [] }
            .filter { $0["type"] as? String == "output_text" }
            .compactMap { $0["text"] as? String }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func send(_ request: URLRequest, transport: any HTTPTransport) async throws -> [[String: Any]] {
        let (data, response) = try await transport.send(request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ClaudeClientError.http(status: http.statusCode, body: String(String(decoding: data, as: UTF8.self).prefix(500)))
        }
        return try outputItems(fromResponse: data)
    }

    /// Chat Completions-style function definitions → Responses function tools.
    static func tools(from anthropicTools: [[String: Any]]) -> [[String: Any]] {
        anthropicTools.map { tool in
            [
                "type": "function",
                "name": tool["name"] as? String ?? "",
                "description": tool["description"] as? String ?? "",
                "parameters": tool["input_schema"] as? [String: Any] ?? ["type": "object", "properties": [:] as [String: Any]]
            ]
        }
    }
}

extension ClaudeClient {
    func responsesStructuredJSON(model: String, system: String, user: String, effort: ClaudeEffort, schemaJSON: String, maxTokens: Int, timeout: TimeInterval) async throws -> Data {
        guard let key = apiKeyProvider(), !key.isEmpty else { throw ClaudeClientError.missingAPIKey }
        guard let endpoint = settings.openAIEndpoint else { throw ClaudeClientError.invalidJSON("base URL") }
        guard let schemaData = schemaJSON.data(using: .utf8),
              let schema = try JSONSerialization.jsonObject(with: schemaData) as? [String: Any] else {
            throw ClaudeClientError.invalidJSON("schema")
        }
        var body = try OpenAIResponses.baseBody(
            settings: settings, model: settings.resolvedModel(model), system: system,
            input: [["role": "user", "content": user]], effort: effort, maxTokens: maxTokens
        )
        // strict: false, because these schemas leave some properties optional.
        body["text"] = ["format": ["type": "json_schema", "name": "output", "schema": schema, "strict": false]]
        let items = try await OpenAIResponses.send(OpenAIResponses.request(endpoint: endpoint, key: key, body: body, timeout: timeout), transport: transport)
        var text = OpenAIResponses.outputText(items)
        // Some compatible servers wrap JSON in a code fence.
        if text.hasPrefix("```") {
            text = text.components(separatedBy: "\n").dropFirst().joined(separator: "\n")
            if let fence = text.range(of: "```", options: .backwards) { text = String(text[..<fence.lowerBound]) }
        }
        guard !text.isEmpty, let json = text.data(using: .utf8) else { throw ClaudeClientError.noText }
        return json
    }

    func responsesText(model: String, system: String, user: String, effort: ClaudeEffort, maxTokens: Int, timeout: TimeInterval) async throws -> String {
        guard let key = apiKeyProvider(), !key.isEmpty else { throw ClaudeClientError.missingAPIKey }
        guard let endpoint = settings.openAIEndpoint else { throw ClaudeClientError.invalidJSON("base URL") }
        let body = try OpenAIResponses.baseBody(
            settings: settings, model: settings.resolvedModel(model), system: system,
            input: [["role": "user", "content": user]], effort: effort, maxTokens: maxTokens
        )
        let text = OpenAIResponses.outputText(try await OpenAIResponses.send(OpenAIResponses.request(endpoint: endpoint, key: key, body: body, timeout: timeout), transport: transport))
        guard !text.isEmpty else { throw ClaudeClientError.noText }
        return text
    }

    func responsesChat(
        model: String,
        history: [ChatTurn],
        userText: String,
        effort: ClaudeEffort,
        maxIterations: Int,
        timeout: TimeInterval,
        execute: @Sendable (String, [String: Any]) async -> String
    ) async throws -> ClaudeChatResult {
        guard let key = apiKeyProvider(), !key.isEmpty else { throw ClaudeClientError.missingAPIKey }
        guard let endpoint = settings.openAIEndpoint else { throw ClaudeClientError.invalidJSON("base URL") }
        var input: [[String: Any]] = history.suffix(10).map { ["role": $0.role, "content": $0.text] }
        input.append(["role": "user", "content": userText])
        var toolsUsed: [String] = []
        var proposals: [ChatToolCall] = []

        for _ in 0..<maxIterations {
            var body = try OpenAIResponses.baseBody(
                settings: settings, model: settings.resolvedModel(model), system: ClaudeChatTools.system,
                input: input, effort: effort, maxTokens: 8000
            )
            body["tools"] = OpenAIResponses.tools(from: ClaudeChatTools.definitions)
            let items = try await OpenAIResponses.send(OpenAIResponses.request(endpoint: endpoint, key: key, body: body, timeout: timeout), transport: transport)
            let calls = items.filter { $0["type"] as? String == "function_call" }
            if calls.isEmpty {
                let text = OpenAIResponses.outputText(items)
                guard !text.isEmpty || !proposals.isEmpty else { throw ClaudeClientError.noText }
                return ClaudeChatResult(text: text, toolsUsed: toolsUsed, proposals: proposals)
            }
            // Replay calls without item ids (with store: false the server has no copy to reference).
            for call in calls {
                let name = call["name"] as? String ?? ""
                let callID = call["call_id"] as? String ?? ""
                let arguments = call["arguments"] as? String ?? "{}"
                input.append(["type": "function_call", "call_id": callID, "name": name, "arguments": arguments])
                let parsed = (try? JSONSerialization.jsonObject(with: Data(arguments.utf8))) as? [String: Any] ?? [:]
                toolsUsed.append(name)
                let output = await runChatTool(name: name, input: parsed, proposals: &proposals, execute: execute)
                input.append(["type": "function_call_output", "call_id": callID, "output": output])
            }
        }
        return ClaudeChatResult(text: "I ran out of steps before finishing. Try a narrower question.", toolsUsed: toolsUsed, proposals: proposals)
    }

    /// Shared by both providers: proposals are recorded, never applied; read tools run locally.
    func runChatTool(name: String, input: [String: Any], proposals: inout [ChatToolCall], execute: @Sendable (String, [String: Any]) async -> String) async -> String {
        guard let tool = ChatToolName(rawValue: name) else { return #"{"error":"unknown tool"}"# }
        if tool.isProposal {
            let json = (try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
            proposals.append(ChatToolCall(name: name, inputJSON: json))
            return #"{"status":"shown_to_user","note":"Nothing changes until the user confirms in the app."}"#
        }
        return await execute(name, input)
    }
}
