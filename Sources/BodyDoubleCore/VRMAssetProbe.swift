import Foundation

public struct VRMAssetMetadata: Codable, Equatable, Sendable {
    public var specificationVersion: String
    public var hasHumanoid: Bool
    public var hasExpressions: Bool
    public var usesSpringBones: Bool
    public var extensions: [String]

    public init(
        specificationVersion: String,
        hasHumanoid: Bool,
        hasExpressions: Bool,
        usesSpringBones: Bool,
        extensions: [String]
    ) {
        self.specificationVersion = specificationVersion
        self.hasHumanoid = hasHumanoid
        self.hasExpressions = hasExpressions
        self.usesSpringBones = usesSpringBones
        self.extensions = extensions
    }
}

public enum VRMAssetProbeError: Error, Equatable, LocalizedError, Sendable {
    case truncatedHeader
    case notGLB
    case unsupportedGLBVersion(UInt32)
    case invalidDeclaredLength
    case missingJSONChunk
    case oversizedJSONChunk
    case invalidJSON
    case missingVRMExtension

    public var errorDescription: String? {
        switch self {
        case .truncatedHeader: "The file is too short to contain a GLB header."
        case .notGLB: "The file is not a binary glTF/VRM asset."
        case let .unsupportedGLBVersion(version): "GLB version \(version) is unsupported; VRM requires glTF 2.0."
        case .invalidDeclaredLength: "The GLB length or first chunk length is invalid."
        case .missingJSONChunk: "The GLB does not begin with the required JSON chunk."
        case .oversizedJSONChunk: "The VRM metadata chunk is unexpectedly large."
        case .invalidJSON: "The glTF metadata is not valid JSON."
        case .missingVRMExtension: "The glTF file does not declare a VRM 0.x or VRM 1.0 extension."
        }
    }
}

public enum VRMAssetProbe {
    private static let jsonChunkType: UInt32 = 0x4E4F534A
    private static let maximumJSONChunkBytes = 16 * 1024 * 1024

    public static func inspect(url: URL) throws -> VRMAssetMetadata {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: 20), header.count == 20 else {
            throw VRMAssetProbeError.truncatedHeader
        }
        try validateHeader(header)
        let jsonLength = Int(littleEndianUInt32(header, at: 12))
        guard jsonLength > 0 else { throw VRMAssetProbeError.invalidDeclaredLength }
        guard jsonLength <= maximumJSONChunkBytes else { throw VRMAssetProbeError.oversizedJSONChunk }
        guard littleEndianUInt32(header, at: 16) == jsonChunkType else {
            throw VRMAssetProbeError.missingJSONChunk
        }
        guard let jsonData = try handle.read(upToCount: jsonLength), jsonData.count == jsonLength else {
            throw VRMAssetProbeError.invalidDeclaredLength
        }
        return try metadata(fromJSONData: jsonData)
    }

    public static func inspect(glbData: Data) throws -> VRMAssetMetadata {
        guard glbData.count >= 20 else { throw VRMAssetProbeError.truncatedHeader }
        let header = glbData.prefix(20)
        try validateHeader(Data(header))
        let jsonLength = Int(littleEndianUInt32(glbData, at: 12))
        guard jsonLength > 0, 20 + jsonLength <= glbData.count else {
            throw VRMAssetProbeError.invalidDeclaredLength
        }
        guard jsonLength <= maximumJSONChunkBytes else { throw VRMAssetProbeError.oversizedJSONChunk }
        guard littleEndianUInt32(glbData, at: 16) == jsonChunkType else {
            throw VRMAssetProbeError.missingJSONChunk
        }
        return try metadata(fromJSONData: glbData.subdata(in: 20..<(20 + jsonLength)))
    }

    private static func validateHeader(_ data: Data) throws {
        guard data.count >= 20 else { throw VRMAssetProbeError.truncatedHeader }
        guard Array(data.prefix(4)) == [0x67, 0x6C, 0x54, 0x46] else {
            throw VRMAssetProbeError.notGLB
        }
        let version = littleEndianUInt32(data, at: 4)
        guard version == 2 else { throw VRMAssetProbeError.unsupportedGLBVersion(version) }
        let declaredLength = Int(littleEndianUInt32(data, at: 8))
        guard declaredLength >= 20 else { throw VRMAssetProbeError.invalidDeclaredLength }
    }

    private static func metadata(fromJSONData data: Data) throws -> VRMAssetMetadata {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw VRMAssetProbeError.invalidJSON
        }
        let used = (root["extensionsUsed"] as? [String] ?? []).sorted()
        let extensions = root["extensions"] as? [String: Any] ?? [:]

        if let vrm = extensions["VRMC_vrm"] as? [String: Any] {
            return VRMAssetMetadata(
                specificationVersion: vrm["specVersion"] as? String ?? "1.0",
                hasHumanoid: vrm["humanoid"] != nil,
                hasExpressions: vrm["expressions"] != nil,
                usesSpringBones: extensions["VRMC_springBone"] != nil || used.contains("VRMC_springBone"),
                extensions: used
            )
        }
        if let vrm = extensions["VRM"] as? [String: Any] {
            return VRMAssetMetadata(
                specificationVersion: vrm["specVersion"] as? String ?? "0.x",
                hasHumanoid: vrm["humanoid"] != nil,
                hasExpressions: vrm["blendShapeMaster"] != nil,
                usesSpringBones: vrm["secondaryAnimation"] != nil,
                extensions: used
            )
        }
        throw VRMAssetProbeError.missingVRMExtension
    }

    private static func littleEndianUInt32(_ data: Data, at offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        return (0..<4).reduce(UInt32(0)) { value, index in
            value | (UInt32(data[data.index(data.startIndex, offsetBy: offset + index)]) << UInt32(index * 8))
        }
    }
}
