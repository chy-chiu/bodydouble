import Foundation

public struct SidecarRestartPolicy: Codable, Equatable, Sendable {
    public var maximumRestarts: Int
    public var initialDelay: TimeInterval
    public var maximumDelay: TimeInterval
    public var stableRunResetInterval: TimeInterval

    public init(
        maximumRestarts: Int = 3,
        initialDelay: TimeInterval = 1,
        maximumDelay: TimeInterval = 30,
        stableRunResetInterval: TimeInterval = 300
    ) {
        self.maximumRestarts = max(0, maximumRestarts)
        self.initialDelay = max(0, initialDelay)
        self.maximumDelay = max(initialDelay, maximumDelay)
        self.stableRunResetInterval = max(0, stableRunResetInterval)
    }

    public func delay(beforeRestart attempt: Int) -> TimeInterval {
        min(initialDelay * pow(2, Double(max(0, attempt))), maximumDelay)
    }
}

public final class SidecarProcessSupervisor: @unchecked Sendable {
    public typealias StatusHandler = @Sendable (ServiceHealth, String?) -> Void

    public let executableURL: URL
    public let arguments: [String]
    public let environment: [String: String]
    public let policy: SidecarRestartPolicy

    private let queue = DispatchQueue(label: "BodyDouble.SidecarProcessSupervisor")
    private let statusHandler: StatusHandler
    private var process: Process?
    private var restartCount = 0
    private var intentionallyStopped = false
    private var launchedAt: Date?

    public init(
        executableURL: URL,
        arguments: [String],
        environment: [String: String] = ProcessInfo.processInfo.environment,
        policy: SidecarRestartPolicy = SidecarRestartPolicy(),
        statusHandler: @escaping StatusHandler = { _, _ in }
    ) {
        self.executableURL = executableURL
        self.arguments = arguments
        self.environment = environment
        self.policy = policy
        self.statusHandler = statusHandler
    }

    public func start() {
        queue.async { [weak self] in
            guard let self else { return }
            self.intentionallyStopped = false
            guard self.process?.isRunning != true else { return }
            self.launch()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.intentionallyStopped = true
            if self.process?.isRunning == true { self.process?.terminate() }
            self.process = nil
            self.statusHandler(.unavailable, "Managed sidecar stopped.")
        }
    }

    private func launch() {
        guard FileManager.default.isExecutableFile(atPath: executableURL.path) else {
            statusHandler(.unavailable, "Configured sidecar executable is not executable.")
            return
        }
        statusHandler(.starting, restartCount == 0 ? nil : "Restart attempt \(restartCount) of \(policy.maximumRestarts).")
        let next = Process()
        next.executableURL = executableURL
        next.arguments = arguments
        next.environment = environment
        next.standardOutput = FileHandle.nullDevice
        next.standardError = FileHandle.nullDevice
        next.terminationHandler = { [weak self] terminated in
            self?.queue.async { [weak self] in self?.didTerminate(terminated) }
        }
        do {
            try next.run()
            process = next
            launchedAt = Date()
            statusHandler(.healthy, nil)
        } catch {
            process = nil
            scheduleRestart(reason: "Sidecar launch failed: \(error.localizedDescription)")
        }
    }

    private func didTerminate(_ terminated: Process) {
        guard process === terminated else { return }
        process = nil
        guard !intentionallyStopped else { return }
        if let launchedAt, Date().timeIntervalSince(launchedAt) >= policy.stableRunResetInterval {
            restartCount = 0
        }
        scheduleRestart(reason: "Sidecar exited with status \(terminated.terminationStatus).")
    }

    private func scheduleRestart(reason: String) {
        guard !intentionallyStopped else { return }
        guard restartCount < policy.maximumRestarts else {
            statusHandler(.unavailable, "\(reason) Restart limit reached.")
            return
        }
        let delay = policy.delay(beforeRestart: restartCount)
        restartCount += 1
        statusHandler(.degraded, "\(reason) Retrying in \(String(format: "%.1f", delay)) seconds.")
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.intentionallyStopped else { return }
            self.launch()
        }
    }
}
