import Foundation

public enum InterventionSurface: String, Codable, Sendable {
    case notification
    case persistentNotification = "persistent_notification"
    case overlay
    case modal
    case appTermination = "app_termination"
    case tabClosure = "tab_closure"
    case gentleNotification = "gentle_notification"
    case blockCard = "block_card"
    case blockerCard = "blocker_card"
}

public struct InterventionAction: Codable, Equatable, Sendable {
    public var stage: Int
    public var surface: InterventionSurface
    public var shouldAttemptAppTermination: Bool
    public var shouldAttemptTabClosure: Bool

    public init(stage: Int, surface: InterventionSurface, shouldAttemptAppTermination: Bool = false, shouldAttemptTabClosure: Bool = false) {
        self.stage = stage
        self.surface = surface
        self.shouldAttemptAppTermination = shouldAttemptAppTermination
        self.shouldAttemptTabClosure = shouldAttemptTabClosure
    }
}

public struct InterventionThresholds: Codable, Equatable, Sendable {
    public var hard: [TimeInterval]
    public var general: [TimeInterval]
    public var productiveOffTaskGentle: TimeInterval

    public static let realtime = InterventionThresholds(
        hard: [0, 60, 180, 300, 420],
        general: [60, 180, 300, 480],
        productiveOffTaskGentle: 300
    )

    public static let shortenedTest = InterventionThresholds(
        hard: [0, 10, 20, 30, 40],
        general: [10, 20, 30, 40],
        productiveOffTaskGentle: 10
    )
}

public struct InterventionPolicy: Sendable {
    public var thresholds: InterventionThresholds

    public init(thresholds: InterventionThresholds = .realtime) {
        self.thresholds = thresholds
    }

    public func action(
        episode: DistractionEpisode,
        now: Date,
        matchedRule: Rule?,
        isReopening: Bool = false
    ) -> InterventionAction? {
        let elapsed = now.timeIntervalSince(episode.confirmedAt)
        let hard = episode.category == .game || episode.category == .porn
        let schedule = hard ? thresholds.hard : thresholds.general
        let stage: Int
        if isReopening, episode.highestInterventionStage > 0 {
            stage = episode.highestInterventionStage
        } else {
            guard let latest = latestStage(elapsed: elapsed, schedule: schedule),
                  latest > episode.highestInterventionStage else { return nil }
            stage = latest
        }

        if hard {
            switch stage {
            case 1:
                return InterventionAction(stage: stage, surface: .notification)
            case 2:
                return InterventionAction(stage: stage, surface: .persistentNotification)
            case 3:
                return InterventionAction(stage: stage, surface: .overlay)
            case 4:
                return InterventionAction(stage: stage, surface: .modal)
            default:
                let allowed = matchedRule?.autoClose == true
                return InterventionAction(
                    stage: stage,
                    surface: episode.browserTabID == nil ? .appTermination : .tabClosure,
                    shouldAttemptAppTermination: allowed && episode.browserTabID == nil,
                    shouldAttemptTabClosure: allowed && episode.browserTabID != nil
                )
            }
        }

        switch stage {
        case 1:
            return InterventionAction(stage: stage, surface: .notification)
        case 2:
            return InterventionAction(stage: stage, surface: .persistentNotification)
        case 3:
            return InterventionAction(stage: stage, surface: .overlay)
        default:
            return InterventionAction(stage: stage, surface: .modal)
        }
    }

    public func productiveOffTaskAction(sustainedDuration: TimeInterval) -> InterventionAction? {
        sustainedDuration >= thresholds.productiveOffTaskGentle
            ? InterventionAction(stage: 1, surface: .gentleNotification)
            : nil
    }

    private func latestStage(elapsed: TimeInterval, schedule: [TimeInterval]) -> Int? {
        var latest: Int?
        for (index, threshold) in schedule.enumerated() where elapsed >= threshold {
            latest = index + 1
        }
        return latest
    }
}

public struct InterventionMessage: Codable, Equatable, Sendable {
    public var title: String
    public var message: String
    public var suggestedNextAction: String?

    public init(title: String, message: String, suggestedNextAction: String? = nil) {
        self.title = String(title.prefix(60))
        self.message = String(message.prefix(300))
        self.suggestedNextAction = suggestedNextAction.map { String($0.prefix(160)) }
    }

    public static func fallback(activity: String, goal: String) -> InterventionMessage {
        InterventionMessage(
            title: "Return to the goal",
            message: "\(activity) is not moving today’s goal forward. Close it and take the smallest next step.",
            suggestedNextAction: "Open the work for: \(goal)"
        )
    }
}
