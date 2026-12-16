import Foundation
import Testing
@testable import BodyDoubleCore

@Test func nativeHostStatusPollPullsQueuedCommandWithoutTabChange() throws {
    let service = NativeBridgeService()
    let queued = service.queueCloseTab(tabID: 42, expectedDomain: "example.com", commandID: "immediate")
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let status = try encoder.encode(NativeHostStatusMessage(status: "ready"))

    let response = try #require(service.handleExtensionPayload(status))
    let command = try NativeMessagingCodec.decodeChromePayload(CloseTabCommand.self, from: response)

    #expect(command == queued)
    #expect(service.handleExtensionPayload(status) == nil)
}

@Test func unixSocketServerRoundTripsLengthPrefixedFrames() throws {
    let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-\(UUID().uuidString).sock")
    let server = UnixSocketServer(socketURL: url) { payload in
        Data("ack:\(String(decoding: payload, as: UTF8.self))".utf8)
    }
    do {
        try server.start()
    } catch UnixSocketBridgeError.bindFailed(1) {
        return
    }
    defer { server.stop() }
    Thread.sleep(forTimeInterval: 0.05)

    let response = try UnixSocketClient(socketURL: url).send(Data("hello".utf8), responseTimeoutMilliseconds: 500)

    #expect(response == Data("ack:hello".utf8))
}

@Test func nativeBridgeServiceQueuesCloseCommandOnNextActiveTabMessage() throws {
    let service = NativeBridgeService()
    let queued = service.queueCloseTab(tabID: 123, expectedDomain: "example.com", commandID: "cmd-1")
    let payload = """
    {
      "type": "active_tab_changed",
      "protocol_version": 1,
      "timestamp": "2026-07-18T15:00:00Z",
      "window_id": 42,
      "tab_id": 123,
      "url": "https://example.com/path",
      "domain": "example.com",
      "title": "Example",
      "incognito": false
    }
    """.data(using: .utf8)!

    let response = try #require(service.handleExtensionPayload(payload))
    let decoded = try NativeMessagingCodec.decodeChromePayload(CloseTabCommand.self, from: response)

    #expect(decoded == queued)
    #expect(service.latestActiveTab?.tabID == 123)
}

@Test func nativeBridgeSocketServerAcceptsExtensionPayload() throws {
    let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-\(UUID().uuidString).sock")
    let service = NativeBridgeService()
    let server = NativeBridgeSocketServer(service: service, socketURL: url)
    do {
        try server.start()
    } catch UnixSocketBridgeError.bindFailed(1) {
        return
    }
    defer { server.stop() }
    Thread.sleep(forTimeInterval: 0.05)

    let payload = """
    {
      "type": "active_tab_changed",
      "protocol_version": 1,
      "timestamp": "2026-07-18T15:00:00Z",
      "window_id": 42,
      "tab_id": 321,
      "url": "https://example.org",
      "domain": "example.org",
      "title": "Example",
      "incognito": false
    }
    """.data(using: .utf8)!

    _ = try UnixSocketClient(socketURL: url).send(payload, responseTimeoutMilliseconds: 100)

    #expect(service.latestActiveTab?.tabID == 321)
}

@Test func nativeBridgeServiceRecordsCloseResults() throws {
    let service = NativeBridgeService()
    let payload = """
    {
      "type": "close_tab_result",
      "protocol_version": 1,
      "command_id": "cmd-1",
      "success": true,
      "error": null
    }
    """.data(using: .utf8)!

    let response = service.handleExtensionPayload(payload)

    #expect(response == nil)
    #expect(service.closeResults.count == 1)
    #expect(service.closeResults[0].success)
}

@Test func nativeBridgeClientReconnectsAfterAppSocketRestart() throws {
    let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-\(UUID().uuidString).sock")
    let first = UnixSocketServer(socketURL: url) { _ in Data("first".utf8) }
    do {
        try first.start()
    } catch UnixSocketBridgeError.bindFailed(1) {
        return
    }
    Thread.sleep(forTimeInterval: 0.05)
    #expect(try UnixSocketClient(socketURL: url).send(Data("ping".utf8), responseTimeoutMilliseconds: 500) == Data("first".utf8))
    first.stop()

    #expect(throws: (any Error).self) {
        _ = try UnixSocketClient(socketURL: url).send(Data("during restart".utf8), responseTimeoutMilliseconds: 50)
    }

    let restarted = UnixSocketServer(socketURL: url) { _ in Data("reconnected".utf8) }
    try restarted.start()
    defer { restarted.stop() }
    Thread.sleep(forTimeInterval: 0.05)
    #expect(try UnixSocketClient(socketURL: url).send(Data("ping".utf8), responseTimeoutMilliseconds: 500) == Data("reconnected".utf8))
}
