import Foundation
import Testing
@testable import BodyDoubleCore

@Test func inferenceControlFrameUsesBigEndianLengthPrefix() throws {
    struct Payload: Encodable {
        var protocolVersion = 1
        var operation = "health"

        enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol_version"
            case operation
        }
    }

    let frame = try InferenceFrameCodec.controlFrame(Payload())
    let length = UInt32(bigEndianBytes: frame.prefix(4))
    let payload = frame.dropFirst(4)

    #expect(length == payload.count)
    #expect(String(decoding: payload, as: UTF8.self).contains("\"operation\":\"health\""))
}

@Test func inferenceImageFrameAppendsRawImageAfterHeader() throws {
    struct Payload: Encodable {
        var protocolVersion = 1
        var operation = "classify_screenshot"

        enum CodingKeys: String, CodingKey {
            case protocolVersion = "protocol_version"
            case operation
        }
    }

    let image = Data([1, 2, 3, 4, 5])
    let frame = try InferenceFrameCodec.imageRequestFrame(header: Payload(), imageBytes: image)
    let headerLength = Int(UInt32(bigEndianBytes: frame.prefix(4)))
    let imageLengthStart = 4 + headerLength
    let imageLength = UInt64(bigEndianBytes: frame[imageLengthStart..<(imageLengthStart + 8)])
    let imageBytes = frame.suffix(image.count)

    #expect(imageLength == image.count)
    #expect(Data(imageBytes) == image)
}

private extension UInt32 {
    init(bigEndianBytes bytes: Data.SubSequence) {
        self = bytes.reduce(0) { ($0 << 8) | UInt32($1) }
    }
}

private extension UInt64 {
    init(bigEndianBytes bytes: Data.SubSequence) {
        self = bytes.reduce(0) { ($0 << 8) | UInt64($1) }
    }
}
