import Foundation

// Spec §12.5: chat and summaries on the Claude API. Chat is a manual tool-use loop: read tools return
// local data; write tools only create proposals that the user confirms in the app. Nothing the model
// returns changes data by itself.

public enum ChatToolName: String, CaseIterable, Sendable {
    case getTodayPlan = "get_today_plan"
    case getUnit = "get_unit"
    case getStrikes = "get_strikes"
    case getEstimateAccuracy = "get_estimate_accuracy"
    case getTodaySummary = "get_today_summary"
    case getRecentDistractionEpisodes = "get_recent_distraction_episodes"
    case getRules = "get_rules"
    case proposeUnitChange = "propose_unit_change"
    case proposeBlocklistRule = "propose_blocklist_rule"

    public var isProposal: Bool { rawValue.hasPrefix("propose_") }
}

public enum ClaudeChatTools {
    private static var rangeSchema: [String: Any] { [
        "type": "object",
        "properties": [
            "days": ["type": "integer", "description": "How many days back from today to include (1 = today only). Default 1."]
        ],
        "additionalProperties": false
    ] }

    public static var definitions: [[String: Any]] { [
        [
            "name": ChatToolName.getTodayPlan.rawValue,
            "description": "Today's plan: every work session with id, title, goal, first step, kind, planned start, status, check-in and note, plus the current day state.",
            "input_schema": ["type": "object", "properties": [:] as [String: Any], "additionalProperties": false]
        ],
        [
            "name": ChatToolName.getUnit.rawValue,
            "description": "One work session by id, including strikes during it and where the user left off.",
            "input_schema": ["type": "object", "properties": ["id": ["type": "string"]], "required": ["id"], "additionalProperties": false]
        ],
        [
            "name": ChatToolName.getStrikes.rawValue,
            "description": "Feed or browser attempts (strikes) with time, target site or app, strike number and seconds until the user returned to work.",
            "input_schema": rangeSchema
        ],
        [
            "name": ChatToolName.getEstimateAccuracy.rawValue,
            "description": "Per session kind (deep, shallow): how much actual effort sessions took compared with the plan, as a multiplier, and the sample size.",
            "input_schema": rangeSchema
        ],
        [
            "name": ChatToolName.getTodaySummary.rawValue,
            "description": "Today's v2 metrics (sessions done, median time to return, strikes by site and hour, focused minutes in sessions) and the v1 activity minutes.",
            "input_schema": ["type": "object", "properties": [:] as [String: Any], "additionalProperties": false]
        ],
        [
            "name": ChatToolName.getRecentDistractionEpisodes.rawValue,
            "description": "Recent v1 distraction episodes (non-feed drift such as games or video).",
            "input_schema": ["type": "object", "properties": ["limit": ["type": "integer"]], "additionalProperties": false]
        ],
        [
            "name": ChatToolName.getRules.rawValue,
            "description": "All blocking and allow rules, including the instant-block feed rules.",
            "input_schema": ["type": "object", "properties": [:] as [String: Any], "additionalProperties": false]
        ],
        [
            "name": ChatToolName.proposeUnitChange.rawValue,
            "description": "Propose changing one planned session (edit its text or length, or skip it with a reason). The user must confirm in the app; nothing changes until then.",
            "input_schema": [
                "type": "object",
                "properties": [
                    "unit_id": ["type": "string"],
                    "action": ["type": "string", "enum": ["edit", "skip"]],
                    "title": ["type": "string"],
                    "goal": ["type": "string"],
                    "first_step": ["type": "string"],
                    "minutes": ["type": "integer"],
                    "reason": ["type": "string", "description": "Required for skip."],
                    "summary": ["type": "string", "description": "One sentence shown to the user describing the change."]
                ],
                "required": ["unit_id", "action", "summary"],
                "additionalProperties": false
            ]
        ],

        [
            "name": ChatToolName.proposeBlocklistRule.rawValue,
            "description": "Propose adding a site to the instant-block feed list. The user must confirm.",
            "input_schema": [
                "type": "object",
                "properties": ["domain": ["type": "string"], "summary": ["type": "string"]],
                "required": ["domain", "summary"],
                "additionalProperties": false
            ]
        ]
    ] }

    public static let system = """
    You are the chat inside BodyDouble, a local Mac app that helps one person stay in planned work sessions (the tools call them units) \
    and stop feed-scrolling. Answer from the tools' data only. Distinguish what the data shows from \
    guesses, avoid causal claims ("cards were followed by a return", not "cards caused"), and never \
    diagnose. Be brief and concrete. You cannot change anything yourself: to change the plan or the \
    blocklist, call a propose_ tool; the user confirms in the app. Never say a change was made. \
    Plain text, no markdown headings.
    """
}

public struct ChatTurn: Equatable, Sendable {
    public var role: String
    public var text: String

    public init(role: String, text: String) {
        self.role = role
        self.text = text
    }
}

public struct ClaudeChatResult: Equatable, Sendable {
    public var text: String
    public var toolsUsed: [String]
    public var proposals: [ChatToolCall]
}

public struct ChatToolCall: Equatable, Sendable {
    public var name: String
    public var inputJSON: String
}

extension ClaudeClient {
    /// Runs the manual tool loop. `execute` answers read tools with JSON text; proposal tools are
    /// recorded and answered with "proposal shown to the user, awaiting confirmation".
    public func chat(
        model: String,
        history: [ChatTurn],
        userText: String,
        effort: ClaudeEffort = ClaudeFeature.chat.defaultEffort,
        maxIterations: Int = 6,
        timeout: TimeInterval = 120,
        execute: @Sendable (String, [String: Any]) async -> String
    ) async throws -> ClaudeChatResult {
        if settings.provider == .openAIResponses {
            return try await responsesChat(model: model, history: history, userText: userText, effort: effort, maxIterations: maxIterations, timeout: timeout, execute: execute)
        }
        guard let key = apiKeyProvider(), !key.isEmpty else { throw ClaudeClientError.missingAPIKey }
        var messages: [[String: Any]] = history.suffix(10).map { ["role": $0.role, "content": $0.text] }
        // The API needs alternating roles starting with the user.
        while let first = messages.first, first["role"] as? String != "user" { messages.removeFirst() }
        messages.append(["role": "user", "content": userText])
        var toolsUsed: [String] = []
        var proposals: [ChatToolCall] = []

        for _ in 0..<maxIterations {
            let body: [String: Any] = [
                "model": model,
                "max_tokens": 8000,
                "system": ClaudeChatTools.system,
                "messages": messages,
                "tools": ClaudeChatTools.definitions,
                "output_config": ["effort": effort.rawValue],
                "fallbacks": "default"
            ]
            var request = URLRequest(url: endpoint, timeoutInterval: timeout)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.setValue(key, forHTTPHeaderField: "x-api-key")
            request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
            request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
            request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
            let (data, response) = try await transport.send(request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw ClaudeClientError.http(status: http.statusCode, body: String(String(decoding: data, as: UTF8.self).prefix(500)))
            }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw ClaudeClientError.invalidJSON("response")
            }
            let stopReason = object["stop_reason"] as? String
            if stopReason == "refusal" {
                throw ClaudeClientError.refusal(category: (object["stop_details"] as? [String: Any])?["category"] as? String)
            }
            if stopReason == "max_tokens" { throw ClaudeClientError.truncated }
            let content = object["content"] as? [[String: Any]] ?? []
            let toolUses = content.filter { $0["type"] as? String == "tool_use" }
            if stopReason != "tool_use" || toolUses.isEmpty {
                let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
                    .joined().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty || !proposals.isEmpty else { throw ClaudeClientError.noText }
                return ClaudeChatResult(text: text, toolsUsed: toolsUsed, proposals: proposals)
            }
            // Pass the assistant turn back unchanged (thinking blocks included).
            messages.append(["role": "assistant", "content": content])
            var results: [[String: Any]] = []
            for use in toolUses {
                let name = use["name"] as? String ?? ""
                let id = use["id"] as? String ?? ""
                let input = use["input"] as? [String: Any] ?? [:]
                toolsUsed.append(name)
                let output = await runChatTool(name: name, input: input, proposals: &proposals, execute: execute)
                results.append(["type": "tool_result", "tool_use_id": id, "content": output])
            }
            messages.append(["role": "user", "content": results])
        }
        return ClaudeChatResult(text: "I ran out of steps before finishing. Try a narrower question.", toolsUsed: toolsUsed, proposals: proposals)
    }

    /// Plain text completion (weekly summary). Checks stop_reason like the structured path.
    public func text(model: String, system: String, user: String, effort: ClaudeEffort, maxTokens: Int = 4000, timeout: TimeInterval = 60) async throws -> String {
        if settings.provider == .openAIResponses {
            return try await responsesText(model: model, system: system, user: user, effort: effort, maxTokens: maxTokens, timeout: timeout)
        }
        guard let key = apiKeyProvider(), !key.isEmpty else { throw ClaudeClientError.missingAPIKey }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": [["role": "user", "content": user]],
            "output_config": ["effort": effort.rawValue],
            "fallbacks": "default"
        ]
        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.setValue(Self.fallbackBeta, forHTTPHeaderField: "anthropic-beta")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        let (data, response) = try await transport.send(request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ClaudeClientError.http(status: http.statusCode, body: String(String(decoding: data, as: UTF8.self).prefix(500)))
        }
        return String(decoding: try Self.extractJSON(fromResponse: data), as: UTF8.self)
    }
}
