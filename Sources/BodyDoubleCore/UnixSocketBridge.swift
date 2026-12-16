import Darwin
import Foundation

public enum UnixSocketBridgeError: Error, Equatable, Sendable {
    case invalidPath
    case socketFailed(Int32)
    case connectFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case acceptFailed(Int32)
    case shortRead
    case oversizedFrame
    case writeFailed(Int32)
}

public enum UnixSocketPaths {
    public static func defaultBridgeSocket(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base.appendingPathComponent("BodyDouble", isDirectory: true)
            .appendingPathComponent("vivaldi-native-bridge.sock")
    }
}

public enum UnixSocketFrameCodec {
    public static let maximumFrameBytes = 1_000_000

    public static func readFrame(fileDescriptor: Int32) throws -> Data? {
        guard let header = try readExactly(fileDescriptor: fileDescriptor, byteCount: 4) else {
            return nil
        }
        let length = header.withUnsafeBytes { rawBuffer -> UInt32 in
            rawBuffer.load(as: UInt32.self).bigEndian
        }
        guard length <= maximumFrameBytes else {
            throw UnixSocketBridgeError.oversizedFrame
        }
        guard let payload = try readExactly(fileDescriptor: fileDescriptor, byteCount: Int(length)) else {
            throw UnixSocketBridgeError.shortRead
        }
        return payload
    }

    public static func writeFrame(_ payload: Data, fileDescriptor: Int32) throws {
        guard payload.count <= maximumFrameBytes else {
            throw UnixSocketBridgeError.oversizedFrame
        }
        var length = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        try writeAll(frame, fileDescriptor: fileDescriptor)
    }

    private static func readExactly(fileDescriptor: Int32, byteCount: Int) throws -> Data? {
        var data = Data(count: byteCount)
        var offset = 0
        while offset < byteCount {
            let bytesRead = data.withUnsafeMutableBytes { rawBuffer in
                read(fileDescriptor, rawBuffer.baseAddress!.advanced(by: offset), byteCount - offset)
            }
            if bytesRead == 0 {
                return offset == 0 ? nil : data.prefix(offset)
            }
            if bytesRead < 0 {
                throw UnixSocketBridgeError.shortRead
            }
            offset += bytesRead
        }
        return data
    }

    private static func writeAll(_ data: Data, fileDescriptor: Int32) throws {
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeBytes { rawBuffer in
                write(fileDescriptor, rawBuffer.baseAddress!.advanced(by: offset), data.count - offset)
            }
            if written <= 0 {
                throw UnixSocketBridgeError.writeFailed(errno)
            }
            offset += written
        }
    }
}

public final class UnixSocketClient: @unchecked Sendable {
    public let socketURL: URL

    public init(socketURL: URL) {
        self.socketURL = socketURL
    }

    public func send(_ payload: Data, responseTimeoutMilliseconds: Int = 250) throws -> Data? {
        let fd = try connectSocket()
        defer { close(fd) }
        try UnixSocketFrameCodec.writeFrame(payload, fileDescriptor: fd)

        var pollDescriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let pollResult = poll(&pollDescriptor, 1, Int32(responseTimeoutMilliseconds))
        guard pollResult > 0, pollDescriptor.revents & Int16(POLLIN) != 0 else {
            return nil
        }
        return try UnixSocketFrameCodec.readFrame(fileDescriptor: fd)
    }

    private func connectSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw UnixSocketBridgeError.socketFailed(errno)
        }

        let path = socketURL.path
        var address = sockaddr_un()
        address.sun_len = UInt8(sockaddrLength(for: path))
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < unixPathCapacity else {
            close(fd)
            throw UnixSocketBridgeError.invalidPath
        }
        copy(path: path, to: &address)

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, socklen_t(sockaddrLength(for: path)))
            }
        }
        guard result == 0 else {
            let error = errno
            close(fd)
            throw UnixSocketBridgeError.connectFailed(error)
        }
        return fd
    }
}

public final class UnixSocketServer: @unchecked Sendable {
    public typealias Handler = @Sendable (Data) -> Data?

    public let socketURL: URL
    private let handler: Handler
    private var serverFD: Int32 = -1
    private var thread: Thread?
    private let lock = NSLock()
    private var running = false

    public init(socketURL: URL, handler: @escaping Handler) {
        self.socketURL = socketURL
        self.handler = handler
    }

    deinit {
        stop()
    }

    public func start() throws {
        lock.lock()
        defer { lock.unlock() }
        guard !running else { return }

        try FileManager.default.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: socketURL)

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw UnixSocketBridgeError.socketFailed(errno)
        }

        var address = sockaddr_un()
        let path = socketURL.path
        address.sun_len = UInt8(sockaddrLength(for: path))
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < unixPathCapacity else {
            close(fd)
            throw UnixSocketBridgeError.invalidPath
        }
        copy(path: path, to: &address)

        let bindResult = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.bind(fd, sockaddrPointer, socklen_t(sockaddrLength(for: path)))
            }
        }
        guard bindResult == 0 else {
            let error = errno
            close(fd)
            throw UnixSocketBridgeError.bindFailed(error)
        }
        chmod(socketURL.path, 0o600)

        guard listen(fd, 8) == 0 else {
            let error = errno
            close(fd)
            throw UnixSocketBridgeError.listenFailed(error)
        }

        serverFD = fd
        running = true
        let thread = Thread { [weak self] in
            self?.acceptLoop()
        }
        thread.name = "BodyDouble.UnixSocketServer"
        thread.start()
        self.thread = thread
    }

    public func stop() {
        lock.lock()
        let fd = serverFD
        running = false
        serverFD = -1
        lock.unlock()

        if fd >= 0 {
            shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        try? FileManager.default.removeItem(at: socketURL)
    }

    private func acceptLoop() {
        while isRunning {
            let clientFD = accept(serverFD, nil, nil)
            if clientFD < 0 {
                continue
            }
            handle(clientFD: clientFD)
            close(clientFD)
        }
    }

    private var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    private func handle(clientFD: Int32) {
        do {
            guard let payload = try UnixSocketFrameCodec.readFrame(fileDescriptor: clientFD) else { return }
            if let response = handler(payload) {
                try UnixSocketFrameCodec.writeFrame(response, fileDescriptor: clientFD)
            }
        } catch {
            return
        }
    }
}

private let unixPathCapacity = MemoryLayout.size(ofValue: sockaddr_un().sun_path)

private func sockaddrLength(for path: String) -> Int {
    MemoryLayout.offset(of: \sockaddr_un.sun_path)! + path.utf8.count + 1
}

private func copy(path: String, to address: inout sockaddr_un) {
    _ = withUnsafeMutablePointer(to: &address.sun_path) { pointer in
        path.withCString { source in
            strncpy(
                UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: CChar.self),
                source,
                unixPathCapacity - 1
            )
        }
    }
}
