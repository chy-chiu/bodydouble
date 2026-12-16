import Foundation

public struct ReturnObservation: Codable, Equatable, Sendable {
    public var observedAt: Date
    public var state: ActivityState
    public var category: ActivityCategory

    public init(observedAt: Date, state: ActivityState, category: ActivityCategory) {
        self.observedAt = observedAt
        self.state = state
        self.category = category
    }
}

public struct ReturnVerificationResult: Codable, Equatable, Sendable {
    public var successful: Bool
    public var onTaskIntervals: Int
    public var hardDistractionSeen: Bool
    public var returnConfidence: Double
    public var initialReturnAt: Date?
    public var timeToInitialReturnSeconds: TimeInterval?
    public var verifiedReturnAt: Date?
}

public enum ReturnVerifier {
    public static func verify(observations: [ReturnObservation], interventionAt: Date) -> ReturnVerificationResult {
        let initialDeadline = interventionAt.addingTimeInterval(5 * 60)
        let initialReturn = observations
            .filter { $0.observedAt >= interventionAt && $0.observedAt <= initialDeadline && $0.state == .onTask }
            .map(\.observedAt)
            .min()
        guard let windowStart = initialReturn else {
            return ReturnVerificationResult(
                successful: false,
                onTaskIntervals: 0,
                hardDistractionSeen: observations.contains { $0.category == .game || $0.category == .porn },
                returnConfidence: 0,
                initialReturnAt: nil,
                timeToInitialReturnSeconds: nil,
                verifiedReturnAt: nil
            )
        }
        let windowEnd = windowStart.addingTimeInterval(15 * 60)
        let relevant = observations
            .filter { $0.observedAt >= windowStart && $0.observedAt < windowEnd }
            .sorted { $0.observedAt < $1.observedAt }

        let minuteBuckets = Dictionary(grouping: relevant) { observation in
            Int(observation.observedAt.timeIntervalSince(windowStart) / 60)
        }
        let onTask = minuteBuckets.values.filter { bucket in
            let onTaskCount = bucket.filter { $0.state == .onTask }.count
            return onTaskCount > bucket.count / 2
        }.count
        let hard = relevant.contains { $0.category == .game || $0.category == .porn }
        let successful = onTask >= 12 && !hard
        let confidence = min(Double(onTask) / 12.0, 1.0)
        return ReturnVerificationResult(
            successful: successful,
            onTaskIntervals: onTask,
            hardDistractionSeen: hard,
            returnConfidence: hard ? 0 : confidence,
            initialReturnAt: windowStart,
            timeToInitialReturnSeconds: windowStart.timeIntervalSince(interventionAt),
            verifiedReturnAt: successful ? windowEnd : nil
        )
    }
}
