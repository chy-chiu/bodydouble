import Foundation
import Testing
@testable import BodyDoubleCore

private func makeServer() throws -> (BodyDoubleMCPServer, URL) {
    let folder = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("bd-mcp-\(UUID().uuidString)")
    let url = folder.appendingPathComponent("db.sqlite")
    let writer = try SQLiteStore(url: url)
    let now = Date()
    let event = ActivityEvent(
        observation: ObservationMetadata(observedAt: now.addingTimeInterval(-20), appName: "Vivaldi", appBundleID: "com.vivaldi.Vivaldi",
                                         url: "https://github.com/x", domain: "github.com"),
        classification: ClassificationResult(state: .onTask, category: .work, confidence: 1, goalRelevance: 1, source: .allowlistRule, reason: "test")
    )
    try writer.save(activityEvent: event)
    let store = try SQLiteStore(url: url, readOnly: true)
    return (BodyDoubleMCPServer(store: store, timelapseRoot: folder.appendingPathComponent("timelapse"), now: { now }), folder)
}

@Test func mcpServerInitializesAndListsReadOnlyTools() throws {
    let (server, folder) = try makeServer()
    defer { try? FileManager.default.removeItem(at: folder) }
    let initialize = server.handle(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-06-18"]])
    let info = (initialize?["result"] as? [String: Any])?["serverInfo"] as? [String: Any]
    #expect(info?["name"] as? String == "bodydouble")
    #expect(server.handle(["jsonrpc": "2.0", "method": "notifications/initialized"]) == nil)
    let tools = ((server.handle(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])?["result"] as? [String: Any])?["tools"] as? [[String: Any]]) ?? []
    #expect(tools.count == 6)
    #expect(tools.allSatisfy { (($0["annotations"] as? [String: Any])?["readOnlyHint"] as? Bool) == true })
    let unknown = server.handle(["jsonrpc": "2.0", "id": 3, "method": "resources/write"])
    #expect((unknown?["error"] as? [String: Any])?["code"] as? Int == -32601)
}

@Test func mcpServerReportsTimeBreakdownAsJSONText() throws {
    let (server, folder) = try makeServer()
    defer { try? FileManager.default.removeItem(at: folder) }
    let response = server.handle(["jsonrpc": "2.0", "id": 4, "method": "tools/call",
                                  "params": ["name": "get_time_breakdown", "arguments": ["include_segments": true]]])
    let result = response?["result"] as? [String: Any]
    #expect(result?["isError"] as? Bool == false)
    let text = ((result?["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
    let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    let totals = value?["totals"] as? [[String: Any]]
    #expect(totals?.first?["name"] as? String == "github.com")
    #expect(text.contains("\"minutes\" : 0.3"))
    let bad = server.handle(["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "get_today", "arguments": ["date": "yesterday"]]])
    #expect((bad?["result"] as? [String: Any])?["isError"] as? Bool == true)
}
