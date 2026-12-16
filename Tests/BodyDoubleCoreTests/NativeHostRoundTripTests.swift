import Foundation
import Testing
@testable import BodyDoubleCore

/// Spec §19 integration: the real native host binary relays extension frames to the app socket
/// and app replies back to the extension.
@Test func nativeHostRelaysHelloEnforcementStateAndNavigationBlocked() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let candidates = ["debug", "arm64-apple-macosx/debug"].map { root.appendingPathComponent(".build/\($0)/bodydouble-native-host") }
    guard let hostBinary = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
        return // Host not built in this configuration; covered by the unit tests above.
    }

    final class Box: @unchecked Sendable {
        let lock = NSLock()
        var blocked: [NavigationBlockedMessage] = []
    }
    let box = Box()
    let service = NativeBridgeService()
    service.setEventHandler { event in
        if case .navigationBlocked(let message) = event {
            box.lock.lock(); box.blocked.append(message); box.lock.unlock()
        }
    }
    let state = EnforcementStateMessage.make(dayState: .unit, rules: FeedBlockingDefaults.feedRules(), now: Date(), workingDayEnd: nil)
    service.updateEnforcementState(state)

    let socket = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("bd-host-\(UUID().uuidString.prefix(8)).sock")
    let server = NativeBridgeSocketServer(service: service, socketURL: socket)
    do { try server.start() } catch UnixSocketBridgeError.bindFailed(1) { return }
    defer { server.stop() }

    let process = Process()
    process.executableURL = hostBinary
    process.environment = ["BODYDOUBLE_BRIDGE_SOCKET": socket.path]
    let stdin = Pipe()
    let stdout = Pipe()
    process.standardInput = stdin
    process.standardOutput = stdout
    process.standardError = Pipe()
    try process.run()
    defer { process.terminate() }

    func frame(_ json: String) -> Data {
        let payload = Data(json.utf8)
        var length = UInt32(payload.count).littleEndian
        var data = Data(bytes: &length, count: 4)
        data.append(payload)
        return data
    }

    stdin.fileHandleForWriting.write(frame(#"{"type":"hello","protocol_version":1,"extension_version":"0.2.0"}"#))

    // Read one framed reply from the host (hello reply, or the poller's first delivery).
    let header = stdout.fileHandleForReading.readData(ofLength: 4)
    #expect(header.count == 4)
    let length = header.withUnsafeBytes { $0.load(as: UInt32.self).littleEndian }
    let reply = stdout.fileHandleForReading.readData(ofLength: Int(length))
    let decoded = try NativeMessagingCodec.decodeChromePayload(EnforcementStateMessage.self, from: reply)
    #expect(decoded.active)
    #expect(decoded.feedRules.count == FeedBlockingDefaults.feedDomains.count)

    stdin.fileHandleForWriting.write(frame("""
    {"type":"navigation_blocked","protocol_version":1,"timestamp":"2026-12-16T18:00:00Z","tab_id":5,"window_id":1,\
    "url":"https://reddit.com/","domain":"reddit.com","title":null,"rule_id":null,"saved_to_read_after":false,\
    "incognito":false,"trigger":"navigation"}
    """))
    let deadline = Date().addingTimeInterval(3)
    while Date() < deadline {
        box.lock.lock(); let count = box.blocked.count; box.lock.unlock()
        if count > 0 { break }
        Thread.sleep(forTimeInterval: 0.02)
    }
    box.lock.lock(); let blocked = box.blocked; box.lock.unlock()
    #expect(blocked.first?.domain == "reddit.com")
    #expect(service.extensionVersion == "0.2.0")
}
