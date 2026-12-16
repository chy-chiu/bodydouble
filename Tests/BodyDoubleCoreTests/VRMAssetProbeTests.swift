import Foundation
import Testing
@testable import BodyDoubleCore

@Test func vrmProbeRecognizesVersionOneCapabilities() throws {
    let glb = try makeVRMGLB([
        "extensionsUsed": ["VRMC_vrm", "VRMC_springBone"],
        "extensions": [
            "VRMC_vrm": [
                "specVersion": "1.0",
                "humanoid": ["humanBones": [:]],
                "expressions": ["preset": [:]]
            ],
            "VRMC_springBone": ["specVersion": "1.0"]
        ]
    ])

    let metadata = try VRMAssetProbe.inspect(glbData: glb)

    #expect(metadata.specificationVersion == "1.0")
    #expect(metadata.hasHumanoid)
    #expect(metadata.hasExpressions)
    #expect(metadata.usesSpringBones)
}

@Test func vrmProbeRecognizesVersionZeroAndRejectsPlainGLB() throws {
    let vrm = try makeVRMGLB([
        "extensionsUsed": ["VRM"],
        "extensions": [
            "VRM": [
                "specVersion": "0.0",
                "humanoid": [:],
                "blendShapeMaster": [:],
                "secondaryAnimation": [:]
            ]
        ]
    ])
    let plain = try makeVRMGLB(["asset": ["version": "2.0"]])

    #expect(try VRMAssetProbe.inspect(glbData: vrm).specificationVersion == "0.0")
    #expect(throws: VRMAssetProbeError.missingVRMExtension) {
        try VRMAssetProbe.inspect(glbData: plain)
    }
}

private func makeVRMGLB(_ object: [String: Any]) throws -> Data {
    var json = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    while json.count.isMultiple(of: 4) == false { json.append(0x20) }
    let totalLength = UInt32(20 + json.count)
    var data = Data([0x67, 0x6C, 0x54, 0x46])
    data.append(littleEndianBytes(2))
    data.append(littleEndianBytes(totalLength))
    data.append(littleEndianBytes(UInt32(json.count)))
    data.append(littleEndianBytes(0x4E4F534A))
    data.append(json)
    return data
}

private func littleEndianBytes(_ value: UInt32) -> Data {
    Data([
        UInt8(value & 0xFF),
        UInt8((value >> 8) & 0xFF),
        UInt8((value >> 16) & 0xFF),
        UInt8((value >> 24) & 0xFF)
    ])
}
