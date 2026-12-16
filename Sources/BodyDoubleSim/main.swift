import BodyDoubleCore
import Foundation

let gameRule = try Rule(
    type: .applicationBlacklist,
    pattern: "com.example.game",
    matchMode: .exact,
    category: .game,
    autoClose: true
)

let engine = RuleEngine(rules: [gameRule])
let monitor = DeterministicMonitor(ruleEngine: engine)
let observation = ObservationMetadata(appName: "Example Game", appBundleID: "com.example.game")
let classification = monitor.classify(observation)

print("BodyDouble deterministic simulation")
print("state=\(classification.state.rawValue) category=\(classification.category.rawValue) source=\(classification.source.rawValue)")

if let episode = monitor.startEpisodeIfNeeded(observation: observation, classification: classification) {
    let policy = InterventionPolicy(thresholds: .shortenedTest)
    let action = policy.action(episode: episode, now: episode.confirmedAt.addingTimeInterval(45), matchedRule: gameRule)
    print("episode=\(episode.id.uuidString) action_stage=\(action?.stage ?? 0) surface=\(action?.surface.rawValue ?? "none") auto_close=\(action?.shouldAttemptAppTermination == true)")
}
