import BodyDoubleCore
import Foundation

// bodydouble-mcp: stdio MCP server (newline-delimited JSON-RPC). Read-only; logs go to stderr.

func send(_ object: [String: Any]) {
    guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
}

let url: URL
if let index = CommandLine.arguments.firstIndex(of: "--db"), index + 1 < CommandLine.arguments.count {
    url = URL(fileURLWithPath: CommandLine.arguments[index + 1])
} else {
    url = try SQLiteStore.defaultURL()
}

let store: SQLiteStore
do {
    store = try SQLiteStore(url: url, readOnly: true)
} catch {
    FileHandle.standardError.write(Data("bodydouble-mcp: cannot open \(url.path): \(error)\n".utf8))
    exit(1)
}
let server = BodyDoubleMCPServer(store: store)

while let line = readLine(strippingNewline: true) {
    guard !line.trimmingCharacters(in: .whitespaces).isEmpty else { continue }
    guard let data = line.data(using: .utf8),
          let message = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]])
        continue
    }
    if let response = server.handle(message) { send(response) }
}
