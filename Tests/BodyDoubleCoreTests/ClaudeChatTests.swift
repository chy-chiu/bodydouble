import Foundation
import Testing
@testable import BodyDoubleCore

/// Replies with each queued body in turn and records the requests.
private final class SequenceTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var bodies: [String]
    private(set) var requests: [[String: Any]] = []

    init(_ bodies: [String]) { self.bodies = bodies }

    func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        let object = (try? JSONSerialization.jsonObject(with: request.httpBody ?? Data())) as? [String: Any] ?? [:]
        let body: String = lock.withLock {
            requests.append(object)
            return bodies.isEmpty ? #"{"stop_reason":"end_turn","content":[]}"# : bodies.removeFirst()
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@Test func chatLoopRunsReadToolsAndRecordsProposalsWithoutApplyingThem() async throws {
    let transport = SequenceTransport([
        #"{"stop_reason":"tool_use","content":[{"type":"thinking","thinking":"","signature":"sig"},{"type":"tool_use","id":"t1","name":"get_today_plan","input":{}}]}"#,
        #"{"stop_reason":"tool_use","content":[{"type":"tool_use","id":"t2","name":"propose_blocklist_rule","input":{"domain":"lobste.rs","summary":"Block lobste.rs"}}]}"#,
        #"{"stop_reason":"end_turn","content":[{"type":"text","text":"You have 2 units left. I proposed blocking lobste.rs."}]}"#
    ])
    let client = ClaudeClient(transport: transport, apiKeyProvider: { "sk-test" })
    final class Calls: @unchecked Sendable { var names: [String] = [] }
    let calls = Calls()
    let result = try await client.chat(model: "claude-opus-5-5", history: [ChatTurn(role: "assistant", text: "hi"), ChatTurn(role: "user", text: "earlier")], userText: "What's left?") { name, _ in
        calls.names.append(name)
        return #"{"units":[]}"#
    }
    #expect(result.text.contains("2 units left"))
    #expect(result.toolsUsed == ["get_today_plan", "propose_blocklist_rule"])
    #expect(calls.names == ["get_today_plan"])
    #expect(result.proposals.first?.name == "propose_blocklist_rule")
    #expect(result.proposals.first?.inputJSON.contains("lobste.rs") == true)

    #expect(transport.requests.count == 3)
    let first = transport.requests[0]
    #expect((first["tools"] as? [[String: Any]])?.count == ChatToolName.allCases.count)
    #expect((first["output_config"] as? [String: Any])?["effort"] as? String == "medium")
    #expect(first["fallbacks"] as? String == "default")
    #expect(first["thinking"] == nil)
    // History is trimmed to start with a user turn.
    #expect((first["messages"] as? [[String: Any]])?.first?["role"] as? String == "user")
    // The assistant turn (with its thinking block) is passed back unchanged before the tool result.
    let second = transport.requests[1]["messages"] as? [[String: Any]] ?? []
    let assistant = second[second.count - 2]
    #expect(((assistant["content"] as? [[String: Any]])?.first?["signature"] as? String) == "sig")
    let toolResult = (second.last?["content"] as? [[String: Any]])?.first
    #expect(toolResult?["tool_use_id"] as? String == "t1")
}

@Test func chatLoopSurfacesRefusalsAndMissingKey() async {
    let refusal = SequenceTransport([#"{"stop_reason":"refusal","stop_details":{"category":"cyber"},"content":[]}"#])
    await #expect(throws: ClaudeClientError.refusal(category: "cyber")) {
        try await ClaudeClient(transport: refusal, apiKeyProvider: { "k" }).chat(model: "m", history: [], userText: "x") { _, _ in "{}" }
    }
    await #expect(throws: ClaudeClientError.missingAPIKey) {
        try await ClaudeClient(transport: refusal, apiKeyProvider: { nil }).chat(model: "m", history: [], userText: "x") { _, _ in "{}" }
    }
}

// MARK: - OpenAI Responses provider

private let responsesSettings = TextProviderSettings(provider: .openAIResponses, openAIBaseURL: "http://localhost:1234/v1", openAIModel: "test-model")

@Test func responsesStructuredOutputUsesJSONSchemaAndMapsClaudeModels() async throws {
    struct Out: Decodable, Equatable { var answer: String }
    let transport = SequenceTransport([
        #"{"status":"completed","output":[{"type":"reasoning","summary":[]},{"type":"message","role":"assistant","content":[{"type":"output_text","text":"{\"answer\":\"hi\"}"}]}]}"#
    ])
    let client = ClaudeClient(transport: transport, settings: responsesSettings, apiKeyProvider: { "sk-o" })
    let out = try await client.structured(Out.self, model: "claude-opus-5-5", system: "sys", user: "u", effort: .high,
                                          schemaJSON: #"{"type":"object","properties":{"answer":{"type":"string"}}}"#)
    #expect(out == Out(answer: "hi"))
    let body = transport.requests[0]
    #expect(body["model"] as? String == "test-model")
    #expect(body["instructions"] as? String == "sys")
    #expect(body["store"] as? Bool == false)
    #expect((body["reasoning"] as? [String: Any])?["effort"] as? String == "high")
    let format = ((body["text"] as? [String: Any])?["format"] as? [String: Any])
    #expect(format?["type"] as? String == "json_schema")
    #expect(body["output_config"] == nil)
}

@Test func responsesEndpointAndModelResolution() {
    #expect(responsesSettings.openAIEndpoint?.absoluteString == "http://localhost:1234/v1/responses")
    #expect(TextProviderSettings(provider: .openAIResponses, openAIBaseURL: "https://x.test/v1/responses").openAIEndpoint?.absoluteString == "https://x.test/v1/responses")
    #expect(responsesSettings.resolvedModel("gpt-custom") == "gpt-custom")
    #expect(responsesSettings.resolvedModel("claude-opus-5-5") == "test-model")
    #expect(TextProviderSettings().resolvedModel("claude-opus-5-5") == "claude-opus-5-5")
    #expect(TextProviderSettings(anthropicBaseURL: "https://proxy.test").anthropicEndpoint.absoluteString == "https://proxy.test/v1/messages")
    #expect(TextProviderSettings().anthropicEndpoint.absoluteString == "https://api.anthropic.com/v1/messages")
}

@Test func responsesSurfaceRefusalTruncationAndHTTPErrors() {
    #expect(throws: ClaudeClientError.refusal(category: "no")) {
        try OpenAIResponses.outputItems(fromResponse: Data(#"{"status":"completed","output":[{"type":"message","content":[{"type":"refusal","refusal":"no"}]}]}"#.utf8))
    }
    #expect(throws: ClaudeClientError.truncated) {
        try OpenAIResponses.outputItems(fromResponse: Data(#"{"status":"incomplete","incomplete_details":{"reason":"max_output_tokens"},"output":[]}"#.utf8))
    }
}

@Test func responsesChatLoopRunsFunctionCallsAndKeepsProposalsPending() async throws {
    let transport = SequenceTransport([
        #"{"status":"completed","output":[{"type":"reasoning","id":"rs_1","summary":[]},{"type":"function_call","id":"fc_1","call_id":"c1","name":"get_today_plan","arguments":"{}"},{"type":"function_call","id":"fc_2","call_id":"c2","name":"propose_blocklist_rule","arguments":"{\"domain\":\"lobste.rs\",\"summary\":\"Block lobste.rs\"}"}]}"#,
        #"{"status":"completed","output":[{"type":"message","content":[{"type":"output_text","text":"Two units left."}]}]}"#
    ])
    let client = ClaudeClient(transport: transport, settings: responsesSettings, apiKeyProvider: { "sk-o" })
    let result = try await client.chat(model: "claude-opus-5-5", history: [], userText: "left?") { _, _ in #"{"units":[]}"# }
    #expect(result.text == "Two units left.")
    #expect(result.toolsUsed == ["get_today_plan", "propose_blocklist_rule"])
    #expect(result.proposals.map(\.name) == ["propose_blocklist_rule"])
    let first = transport.requests[0]
    let tools = first["tools"] as? [[String: Any]] ?? []
    #expect(tools.first?["type"] as? String == "function")
    #expect(tools.first?["parameters"] != nil)
    let input = transport.requests[1]["input"] as? [[String: Any]] ?? []
    // user, call 1, output 1, call 2, output 2 — reasoning items and item ids are not replayed.
    #expect(input.count == 5)
    #expect(input[1]["id"] == nil && input[1]["call_id"] as? String == "c1")
    #expect(input[2]["type"] as? String == "function_call_output")
    #expect((input[4]["output"] as? String)?.contains("shown_to_user") == true)
}
