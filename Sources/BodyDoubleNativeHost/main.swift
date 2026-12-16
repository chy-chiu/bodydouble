import BodyDoubleCore
import Foundation

final class NativeHost: @unchecked Sendable {
    let input: FileHandle
    let output: FileHandle
    let error: FileHandle
    let socketURL: URL
    private let outputLock = NSLock()

    init(input: FileHandle, output: FileHandle, error: FileHandle, socketURL: URL? = nil) {
        self.input = input
        self.output = output
        self.error = error
        if let socketURL {
            self.socketURL = socketURL
        } else if let override = ProcessInfo.processInfo.environment["BODYDOUBLE_BRIDGE_SOCKET"], !override.isEmpty {
            self.socketURL = URL(fileURLWithPath: override)
        } else {
            self.socketURL = (try? UnixSocketPaths.defaultBridgeSocket()) ?? URL(fileURLWithPath: "/tmp/bodydouble-vivaldi-native-bridge.sock")
        }
    }

    func run() {
        writeDiagnostic("relay started")
        startCommandPoller()
        while true {
            guard let payload = readChromePayload() else { return }
            forwardToApp(payload: payload)
        }
    }

    private func startCommandPoller() {
        Thread.detachNewThread { [weak self] in
            while let self {
                self.pollForAppCommand()
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }

    private func pollForAppCommand() {
        do {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let payload = try encoder.encode(NativeHostStatusMessage(status: "ready"))
            let client = UnixSocketClient(socketURL: socketURL)
            guard let response = try client.send(payload, responseTimeoutMilliseconds: 200),
                  NativeMessagingCodec.isExtensionOutboundMessage(response) else { return }
            try writeChromePayload(response)
        } catch {
            // The app may be closed or restarting. The next bounded poll reconnects.
        }
    }

    private func readChromePayload() -> Data? {
        let header = input.readData(ofLength: 4)
        guard header.count == 4 else { return nil }
        let length = header.withUnsafeBytes { rawBuffer -> UInt32 in
            rawBuffer.load(as: UInt32.self).littleEndian
        }
        guard length <= 1_000_000 else {
            writeDiagnostic("dropping oversized native message")
            return nil
        }
        let payload = input.readData(ofLength: Int(length))
        guard payload.count == Int(length) else { return nil }
        return payload
    }

    private func forwardToApp(payload: Data) {
        do {
            guard let type = try NativeMessagingCodec.messageType(from: payload) else {
                writeDiagnostic("dropping message without recognized type")
                return
            }
            guard type.isExtensionToApp else {
                writeDiagnostic("dropping unexpected extension-to-app message")
                return
            }

            let client = UnixSocketClient(socketURL: socketURL)
            guard let response = try client.send(payload, responseTimeoutMilliseconds: 250) else {
                return
            }
            if NativeMessagingCodec.isExtensionOutboundMessage(response) {
                try writeChromePayload(response)
            }
        } catch {
            writeDiagnostic("app bridge unavailable or rejected message")
        }
    }

    private func writeChromePayload(_ payload: Data) throws {
        var length = UInt32(payload.count).littleEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        outputLock.lock()
        output.write(frame)
        outputLock.unlock()
    }

    private func writeDiagnostic(_ message: String) {
        guard let data = "BodyDouble native host: \(message)\n".data(using: .utf8) else { return }
        error.write(data)
    }
}

/// Claude Code hook mode: read the hook's JSON from stdin, send it to the app, or append it to
/// agents.jsonl when the app is not running. Always exits 0 and never blocks Claude Code for long.
func runAgentEventMode() -> Never {
    let input = FileHandle.standardInput.readDataToEndOfFile()
    guard let message = AgentEventMessage.fromHookInput(input, now: Date()),
          let payload = try? AgentEventMessage.encoder.encode(message) else { exit(0) }
    let socketURL: URL
    if let override = ProcessInfo.processInfo.environment["BODYDOUBLE_BRIDGE_SOCKET"], !override.isEmpty {
        socketURL = URL(fileURLWithPath: override)
    } else {
        socketURL = (try? UnixSocketPaths.defaultBridgeSocket()) ?? URL(fileURLWithPath: "/tmp/bodydouble-vivaldi-native-bridge.sock")
    }
    if (try? UnixSocketClient(socketURL: socketURL).send(payload, responseTimeoutMilliseconds: 300)) != nil {
        exit(0)
    }
    let directory = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/BodyDouble", isDirectory: true)
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("agents.jsonl")
    var line = payload
    line.append(0x0A)
    if let handle = try? FileHandle(forWritingTo: file) {
        handle.seekToEndOfFile()
        handle.write(line)
        try? handle.close()
    } else {
        try? line.write(to: file)
    }
    exit(0)
}

if CommandLine.arguments.contains("--agent-event") {
    runAgentEventMode()
}

let nativeHost = NativeHost(input: .standardInput, output: .standardOutput, error: .standardError)
nativeHost.run()
