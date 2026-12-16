import Darwin
import Foundation

public enum InferenceSidecarError: Error, Equatable, Sendable {
    case invalidSocketPath
    case imageTooLarge
    case invalidResponse
    case sidecarError(String)
    case socketFailed(Int32)
    case connectFailed(Int32)
    case writeFailed(Int32)
    case shortRead
}

public struct InferenceRuntimeStatus: Codable, Equatable, Sendable {
    public var health: String
    public var backend: String?
    public var visionModelPath: String?
    public var textModelPath: String?
    public var reason: String?
    public var endpoint: String?

    enum CodingKeys: String, CodingKey {
        case health
        case backend
        case visionModelPath = "vision_model_path"
        case textModelPath = "text_model_path"
        case reason
        case endpoint
    }
}

public enum InferenceSocketPaths {
    public static func defaultInferenceSocket(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base.appendingPathComponent("BodyDouble", isDirectory: true)
            .appendingPathComponent("inference.sock")
    }
}

public final class InferenceSidecarClient: @unchecked Sendable {
    public let socketURL: URL
    public var timeoutMilliseconds: Int32
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(socketURL: URL, timeoutMilliseconds: Int32 = 30_000) {
        self.socketURL = socketURL
        self.timeoutMilliseconds = timeoutMilliseconds
        self.encoder = JSONEncoder()
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601
    }

    public func health() throws -> InferenceRuntimeStatus {
        let request = InferenceControlRequest(operation: "health")
        let response = try sendControl(request)
        guard response.success else {
            throw InferenceSidecarError.sidecarError(response.error ?? "unknown")
        }
        guard let runtime = response.runtime else {
            throw InferenceSidecarError.invalidResponse
        }
        return runtime
    }

    public func classifyScreenshot(
        imagePNGData: Data,
        metadata: ObservationMetadata,
        goals: GoalContext?,
        recentClassifications: [ActivityEvent] = []
    ) throws -> ClassificationResult {
        guard imagePNGData.count <= 50_000_000 else {
            throw InferenceSidecarError.imageTooLarge
        }
        let request = InferenceControlRequest(
            operation: "classify_screenshot",
            observationID: metadata.id.uuidString,
            metadata: metadata,
            goals: goals,
            recentClassifications: recentClassifications.suffix(5).map(RecentClassificationContext.init)
        )
        let frame = try InferenceFrameCodec.imageRequestFrame(header: request, imageBytes: imagePNGData, encoder: encoder)
        let responseData = try send(frame: frame)
        let response = try decoder.decode(InferenceResponse.self, from: responseData)
        guard response.success else {
            throw InferenceSidecarError.sidecarError(response.error ?? "unknown")
        }
        guard let classification = response.classification else {
            throw InferenceSidecarError.invalidResponse
        }
        return classification.toDomain()
    }

    public func generateIntervention(context: [String: String]) throws -> InterventionMessage {
        let request = InferenceControlRequest(operation: "generate_intervention", context: context)
        let response = try sendControl(request)
        guard response.success else {
            throw InferenceSidecarError.sidecarError(response.error ?? "unknown")
        }
        guard let intervention = response.intervention else {
            throw InferenceSidecarError.invalidResponse
        }
        return InterventionMessage(
            title: intervention.title,
            message: intervention.message,
            suggestedNextAction: intervention.suggestedNextAction
        )
    }

    public func chat(messages: [[String: String]], groundedContext: [String: String]) throws -> String {
        let request = InferenceControlRequest(
            operation: "chat",
            context: groundedContext,
            messages: messages.map(ChatPromptMessage.init)
        )
        let response = try sendControl(request)
        guard response.success else {
            throw InferenceSidecarError.sidecarError(response.error ?? "unknown")
        }
        guard let message = response.chat?.message, !message.isEmpty else {
            throw InferenceSidecarError.invalidResponse
        }
        return String(message.prefix(2_000))
    }

    private func sendControl(_ request: InferenceControlRequest) throws -> InferenceResponse {
        let frame = try InferenceFrameCodec.controlFrame(request, encoder: encoder)
        let responseData = try send(frame: frame)
        return try decoder.decode(InferenceResponse.self, from: responseData)
    }

    private func send(frame: Data) throws -> Data {
        let fd = try connectSocket()
        defer { close(fd) }
        try writeAll(frame, fileDescriptor: fd)

        var pollDescriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        let pollResult = poll(&pollDescriptor, 1, timeoutMilliseconds)
        guard pollResult > 0, pollDescriptor.revents & Int16(POLLIN) != 0 else {
            throw InferenceSidecarError.shortRead
        }
        return try readJSONFrame(fileDescriptor: fd)
    }

    private func connectSocket() throws -> Int32 {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw InferenceSidecarError.socketFailed(errno)
        }

        let path = socketURL.path
        guard path.utf8.count < MemoryLayout.size(ofValue: sockaddr_un().sun_path) else {
            close(fd)
            throw InferenceSidecarError.invalidSocketPath
        }
        var address = sockaddr_un()
        let addressLength = MemoryLayout.offset(of: \sockaddr_un.sun_path)! + path.utf8.count + 1
        let pathCapacity = MemoryLayout.size(ofValue: address.sun_path)
        address.sun_len = UInt8(addressLength)
        address.sun_family = sa_family_t(AF_UNIX)
        _ = withUnsafeMutablePointer(to: &address.sun_path) { pointer in
            path.withCString { source in
                strncpy(
                    UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: CChar.self),
                    source,
                    pathCapacity - 1
                )
            }
        }

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                Darwin.connect(fd, sockaddrPointer, socklen_t(addressLength))
            }
        }
        guard result == 0 else {
            let error = errno
            close(fd)
            throw InferenceSidecarError.connectFailed(error)
        }
        return fd
    }

    private func readJSONFrame(fileDescriptor: Int32) throws -> Data {
        let header = try readExactly(fileDescriptor: fileDescriptor, byteCount: 4)
        let length = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard length <= 10_000_000 else {
            throw InferenceSidecarError.invalidResponse
        }
        return try readExactly(fileDescriptor: fileDescriptor, byteCount: Int(length))
    }

    private func readExactly(fileDescriptor: Int32, byteCount: Int) throws -> Data {
        var data = Data(count: byteCount)
        var offset = 0
        while offset < byteCount {
            let bytesRead = data.withUnsafeMutableBytes { rawBuffer in
                read(fileDescriptor, rawBuffer.baseAddress!.advanced(by: offset), byteCount - offset)
            }
            guard bytesRead > 0 else {
                throw InferenceSidecarError.shortRead
            }
            offset += bytesRead
        }
        return data
    }

    private func writeAll(_ data: Data, fileDescriptor: Int32) throws {
        var offset = 0
        while offset < data.count {
            let written = data.withUnsafeBytes { rawBuffer in
                write(fileDescriptor, rawBuffer.baseAddress!.advanced(by: offset), data.count - offset)
            }
            guard written > 0 else {
                throw InferenceSidecarError.writeFailed(errno)
            }
            offset += written
        }
    }
}

public enum InferenceFrameCodec {
    public static func controlFrame<T: Encodable>(_ header: T, encoder: JSONEncoder = JSONEncoder()) throws -> Data {
        let payload = try encoder.encode(header)
        var length = UInt32(payload.count).bigEndian
        var frame = Data(bytes: &length, count: 4)
        frame.append(payload)
        return frame
    }

    public static func imageRequestFrame<T: Encodable>(
        header: T,
        imageBytes: Data,
        encoder: JSONEncoder = JSONEncoder()
    ) throws -> Data {
        var frame = try controlFrame(header, encoder: encoder)
        var imageLength = UInt64(imageBytes.count).bigEndian
        frame.append(Data(bytes: &imageLength, count: 8))
        frame.append(imageBytes)
        return frame
    }
}

private struct InferenceControlRequest: Encodable {
    var protocolVersion = 1
    var requestID = UUID().uuidString
    var operation: String
    var observationID: String?
    var timeout: Double = 30
    var modelIdentifier: String?
    var metadata: ObservationMetadata?
    var goals: GoalContext?
    var recentClassifications: [RecentClassificationContext]?
    var context: [String: String]?
    var messages: [ChatPromptMessage]?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case requestID = "request_id"
        case operation
        case observationID = "observation_id"
        case timeout
        case modelIdentifier = "model_identifier"
        case metadata
        case goals
        case recentClassifications = "recent_classifications"
        case context
        case messages
    }
}

private struct ChatPromptMessage: Encodable {
    var role: String
    var content: String

    init(_ value: [String: String]) {
        role = value["role"] ?? "user"
        content = value["content"] ?? ""
    }
}

private struct RecentClassificationContext: Encodable {
    var observedAt: Date
    var appBundleID: String
    var domain: String?
    var state: ActivityState
    var category: ActivityCategory
    var confidence: Double

    init(_ event: ActivityEvent) {
        observedAt = event.observedAt
        appBundleID = event.appBundleID
        domain = event.domain
        state = event.state
        category = event.category
        confidence = event.confidence
    }

    enum CodingKeys: String, CodingKey {
        case observedAt = "observed_at"
        case appBundleID = "app_bundle_id"
        case domain, state, category, confidence
    }
}

private struct InferenceResponse: Decodable {
    var protocolVersion: Int
    var requestID: String?
    var success: Bool
    var error: String?
    var runtime: InferenceRuntimeStatus?
    var classification: SidecarClassification?
    var intervention: SidecarIntervention?
    var chat: SidecarChat?

    enum CodingKeys: String, CodingKey {
        case protocolVersion = "protocol_version"
        case requestID = "request_id"
        case success
        case error
        case runtime
        case classification
        case intervention
        case chat
    }
}

private struct SidecarChat: Decodable {
    var message: String
}

private struct SidecarClassification: Decodable {
    var state: ActivityState
    var category: ActivityCategory
    var confidence: Double
    var goalRelevance: Double
    var reason: String
    var visibleActivitySummary: String?
    var sensitiveContentDetected: Bool

    enum CodingKeys: String, CodingKey {
        case state
        case category
        case confidence
        case goalRelevance = "goal_relevance"
        case reason
        case visibleActivitySummary = "visible_activity_summary"
        case sensitiveContentDetected = "sensitive_content_detected"
    }

    func toDomain() -> ClassificationResult {
        ClassificationResult(
            state: state,
            category: category,
            confidence: confidence,
            goalRelevance: goalRelevance,
            source: .model,
            reason: reason,
            visibleActivitySummary: visibleActivitySummary,
            sensitiveContentDetected: sensitiveContentDetected
        )
    }
}

private struct SidecarIntervention: Decodable {
    var title: String
    var message: String
    var suggestedNextAction: String?

    enum CodingKeys: String, CodingKey {
        case title
        case message
        case suggestedNextAction = "suggested_next_action"
    }
}
