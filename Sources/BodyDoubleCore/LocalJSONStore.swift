import Foundation

public struct BodyDoubleSnapshot: Codable, Equatable, Sendable {
    public var goals: [GoalContext]
    public var rules: [Rule]
    public var activityEvents: [ActivityEvent]
    public var activityIntervals: [ActivityInterval]
    public var episodes: [DistractionEpisode]
    public var interventions: [StoredIntervention]
    public var heartbeats: [Heartbeat]

    public init(
        goals: [GoalContext] = [],
        rules: [Rule] = [],
        activityEvents: [ActivityEvent] = [],
        activityIntervals: [ActivityInterval] = [],
        episodes: [DistractionEpisode] = [],
        interventions: [StoredIntervention] = [],
        heartbeats: [Heartbeat] = []
    ) {
        self.goals = goals
        self.rules = rules
        self.activityEvents = activityEvents
        self.activityIntervals = activityIntervals
        self.episodes = episodes
        self.interventions = interventions
        self.heartbeats = heartbeats
    }
}

public final class LocalJSONStore: @unchecked Sendable {
    public let url: URL
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder
    private let queue = DispatchQueue(label: "BodyDouble.LocalJSONStore")
    private var snapshot: BodyDoubleSnapshot

    public init(url: URL) throws {
        self.url = url
        self.encoder = JSONEncoder()
        self.encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        self.encoder.dateEncodingStrategy = .iso8601
        self.decoder = JSONDecoder()
        self.decoder.dateDecodingStrategy = .iso8601

        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            self.snapshot = try decoder.decode(BodyDoubleSnapshot.self, from: data)
        } else {
            self.snapshot = BodyDoubleSnapshot()
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try persistUnlocked()
        }
    }

    public static func defaultURL(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base.appendingPathComponent("BodyDouble", isDirectory: true)
            .appendingPathComponent("bodydouble-dev-store.json")
    }

    public func read() -> BodyDoubleSnapshot {
        queue.sync { snapshot }
    }

    public func update(_ mutate: @escaping (inout BodyDoubleSnapshot) -> Void) throws {
        try queue.sync {
            mutate(&snapshot)
            try persistUnlocked()
        }
    }

    private func persistUnlocked() throws {
        let data = try encoder.encode(snapshot)
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).tmp")
        try data.write(to: temporary, options: [.atomic])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
        try FileManager.default.moveItem(at: temporary, to: url)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
