import CoreGraphics
import Foundation
import Vision

// "Still here?" When there has been no keyboard or mouse input for a minute (reading, thinking,
// watching), the camera picture is checked for a face or upper body. Seen counts as present, so
// reading does not turn into Away. The camera picture never leaves the Mac.

public enum PresenceDetector {
    /// True when the picture shows a face or a person's upper body.
    public static func personVisible(in image: CGImage) -> Bool {
        let faces = VNDetectFaceRectanglesRequest()
        let bodies = VNDetectHumanRectanglesRequest()
        bodies.upperBodyOnly = true
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([faces, bodies])) != nil else { return false }
        let faceSeen = !(faces.results ?? []).isEmpty
        let bodySeen = (bodies.results ?? []).contains { $0.confidence >= 0.5 }
        return faceSeen || bodySeen
    }
}

/// Turns raw input idle time into "away" time, using camera sightings.
public struct PresenceTracker: Sendable {
    /// No input for this long: start looking at the camera.
    public static let checkAfterSeconds: TimeInterval = 60
    /// How often to look while there is no input.
    public static let checkEverySeconds: TimeInterval = 15

    public private(set) var lastSeenAt: Date?
    public private(set) var lastCheckAt: Date?

    public init() {}

    /// True when the camera should be checked now.
    public func shouldCheck(rawIdle: TimeInterval, now: Date) -> Bool {
        guard rawIdle >= Self.checkAfterSeconds else { return false }
        guard let lastCheckAt else { return true }
        return now.timeIntervalSince(lastCheckAt) >= Self.checkEverySeconds
    }

    /// Records a camera check. `visible` is nil when there was no camera picture.
    public mutating func record(visible: Bool?, now: Date) {
        lastCheckAt = now
        if visible == true { lastSeenAt = now }
    }

    /// Seconds since the person was last known to be there: the later of their last input and
    /// their last sighting on camera.
    public func effectiveIdle(rawIdle: TimeInterval, now: Date) -> TimeInterval {
        let lastInput = now.addingTimeInterval(-rawIdle)
        guard let lastSeenAt, lastSeenAt > lastInput else { return rawIdle }
        return max(now.timeIntervalSince(lastSeenAt), 0)
    }
}
