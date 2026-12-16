import Foundation

public struct ProductivityScore: Codable, Equatable, Sendable {
    public var activityScore: Double?
    public var baseScore: Double?
    public var adjustment: Double
    public var finalScore: Double?
    public var reason: String?
}

public enum ProductivityScorer {
    public static func score(
        onTaskMinutes: Double,
        productiveOffTaskMinutes: Double,
        distractedMinutes: Double,
        goalCompletionPercentage: Double,
        requestedAdjustment: Double = 0,
        reason: String? = nil
    ) -> ProductivityScore {
        let denominator = onTaskMinutes + productiveOffTaskMinutes + distractedMinutes
        guard denominator > 0 else {
            return ProductivityScore(activityScore: nil, baseScore: nil, adjustment: 0, finalScore: nil, reason: nil)
        }

        let activityScore = 100 * (onTaskMinutes + 0.4 * productiveOffTaskMinutes) / denominator
        let completion = min(max(goalCompletionPercentage, 0), 100)
        let baseScore = 0.70 * activityScore + 0.30 * completion
        let adjustment = min(max(requestedAdjustment, -5), 5)
        let final = min(max(baseScore + adjustment, 0), 100)
        return ProductivityScore(
            activityScore: activityScore,
            baseScore: baseScore,
            adjustment: adjustment,
            finalScore: final,
            reason: reason
        )
    }
}
