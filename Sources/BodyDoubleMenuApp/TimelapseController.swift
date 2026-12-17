import AppKit
import AVFoundation
import BodyDoubleCore
import ScreenCaptureKit

// Timelapse recorder. Records each display and the camera, each in its own file, whenever the Mac is in use: each
// unit gets its own recording, and time outside units goes into "between units" segments. Frames are
// skipped while idle, while paused, and while a protected app or site is in front. Frames are written
// to disk here (unlike classification screenshots, which stay in memory and go only to the local model).

@MainActor
final class TimelapseController: ObservableObject {
    unowned let app: MenuAppState

    @Published var settings = TimelapseSettings()
    @Published private(set) var recordingUnitID: UUID?
    @Published private(set) var lastError: String?
    @Published private(set) var framesThisUnit = 0
    @Published private(set) var isRecording = false
    /// True while frames are skipped because the user is idle (past the idle threshold).
    @Published private(set) var pausedForIdle = false
    /// True while frames are skipped for meeting mode.
    @Published private(set) var pausedForMeeting = false

    private var session: TimelapseSession?
    private var timer: Timer?
    private var cleanupDoneFor: String?
    private let camera = CameraFrameSource()

    /// A recent camera picture for the presence check, or nil when the camera is off or silent.
    var presenceImage: CGImage? { settings.cameraEnabled ? camera.recentImage() : nil }
    let root = TimelapsePaths.root()

    init(app: MenuAppState) {
        self.app = app
        if let saved = try? app.store?.fetchSetting(key: "timelapse_settings", as: TimelapseSettings.self) {
            settings = saved
        }
        // One-time switch to always-on recording with the camera, as asked.
        if (try? app.store?.fetchSetting(key: "timelapse_always_on_v1", as: Bool.self)) != true {
            settings.enabled = true
            settings.cameraEnabled = true
            settings.width = max(settings.width, 1920)
            try? app.store?.saveSetting(key: "timelapse_settings", value: settings)
            try? app.store?.saveSetting(key: "timelapse_always_on_v1", value: true)
        }
    }

    /// Starts recording at launch; called once the day controller has loaded.
    func start() {
        dayStateChanged(to: app.day.state, unit: app.day.activeUnit)
    }

    func saveSettings() {
        try? app.store?.saveSetting(key: "timelapse_settings", value: settings)
        if !settings.cameraEnabled { camera.stop() }
        if !settings.enabled { stopAll() }
        dayStateChanged(to: app.day.state, unit: app.day.activeUnit)
    }

    /// Stops the timer, camera and current file (recording turned off, or the app is stopping).
    func stopAll() {
        stopTimer()
        camera.stop()
        finish()
    }

    // MARK: State

    private var stopping = false
    private var segmentIsUnit = false
    private var segmentDate = ""

    func dayStateChanged(to state: DayState, unit: WorkUnit?) {
        cleanupIfNeeded()
        guard settings.enabled, !stopping else { return }
        if state == .unit, let unit {
            if session?.unitID != unit.id {
                // A session always records the camera; it can be turned off again from the dashboard.
                if !settings.cameraEnabled {
                    settings.cameraEnabled = true
                    try? app.store?.saveSetting(key: "timelapse_settings", value: settings)
                    app.appendLog("Camera turned on for the session.")
                }
                finish()
                begin(unit)
            }
        } else if session == nil || segmentIsUnit || segmentDate != LocalDate.string(Date()) {
            finish()
            beginBetween()
        }
        if settings.cameraEnabled { camera.start() }
        startTimer()
    }

    private func beginBetween() {
        let localDate = LocalDate.string(Date())
        let recording = TimelapseRecording(unitID: UUID(), unitTitle: "Between sessions", localDate: localDate, segment: "between")
        open(recording, localDate: localDate)
        segmentIsUnit = false
    }

    private func begin(_ unit: WorkUnit) {
        let localDate = LocalDate.string(Date())
        var recording = TimelapsePaths.loadRecordings(localDate: localDate, root: root).first { $0.unitID == unit.id }
            ?? TimelapseRecording(unitID: unit.id, unitTitle: unit.title, localDate: localDate)
        recording.unitTitle = unit.title
        open(recording, localDate: localDate)
        segmentIsUnit = true
        app.appendLog("Timelapse recording for session “\(unit.title)”.")
    }

    private func open(_ existing: TimelapseRecording, localDate: String) {
        var recording = existing
        var parts = recording.parts ?? []
        parts.append(TimelapsePart())
        recording.parts = parts
        let folder = TimelapsePaths.directory(localDate: localDate, root: root)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try TimelapsePaths.save(recording, root: root)
        } catch {
            lastError = "Timelapse folder not writable: \(error.localizedDescription)"
            return
        }
        session = TimelapseSession(recording: recording, folder: folder, root: root, width: settings.width)
        isRecording = true
        recordingUnitID = recording.isUnit ? recording.unitID : nil
        segmentDate = localDate
        framesThisUnit = recording.frameTimes.count
    }

    /// Awaited on quit so the open file gets its final index.
    func finishForQuit() async {
        stopping = true
        stopTimer()
        guard let session else { return }
        self.session = nil
        isRecording = false
        recordingUnitID = nil
        camera.stop()
        await session.finish()
    }


    /// Closes the current file; the timer and camera keep running for the next segment.
    private func finish() {
        guard let session else { return }
        self.session = nil
        isRecording = false
        recordingUnitID = nil
        Task {
            await session.finish()
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        let interval = max(settings.intervalSeconds, 0.5)
        let ticker = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.captureFrame() }
        }
        timer = ticker
        RunLoop.main.add(ticker, forMode: .common)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private func captureFrame() {
        if segmentDate != LocalDate.string(Date()) {
            // New day: close yesterday's file and start today's folder.
            dayStateChanged(to: app.day.state, unit: app.day.activeUnit)
        }
        guard let session else { return }
        // Skip frames while idle (the same threshold as everywhere else), paused, or while a
        // protected app or site is in front.
        let idle = app.presentIdleSeconds() >= app.idleThresholdSeconds
        if idle != pausedForIdle {
            pausedForIdle = idle
            app.appendLog(idle ? "Timelapse paused: idle." : "Timelapse resumed.")
        }
        if pausedForMeeting != app.meeting.inMeeting { pausedForMeeting = app.meeting.inMeeting }
        guard !idle, !app.monitoringPaused, !app.meeting.inMeeting, app.activityState != .protected else { return }
        let cameraImage = settings.cameraEnabled ? camera.latestImage : nil
        Task {
            do {
                let count = try await session.captureFrame(camera: cameraImage)
                framesThisUnit = count
                lastError = nil
            } catch {
                lastError = "Timelapse frame failed: \(error)"
            }
        }
    }

    func mark(_ kind: TimelapseMarkerKind, at date: Date) {
        guard let session else { return }
        Task { await session.mark(TimelapseMarker(kind: kind, at: date)) }
    }

    // MARK: Retention (default 30 days)

    private func cleanupIfNeeded() {
        let today = LocalDate.string(Date())
        guard cleanupDoneFor != today else { return }
        cleanupDoneFor = today
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        for name in TimelapsePaths.expiredDayFolders(names, now: Date(), retentionDays: settings.retentionDays) {
            try? FileManager.default.removeItem(at: root.appendingPathComponent(name, isDirectory: true))
            app.appendLog("Deleted timelapse folder \(name) (older than \(settings.retentionDays) days).")
        }
    }

    // MARK: Playback data

    func recordings(localDate: String) -> [TimelapseRecording] {
        TimelapsePaths.loadRecordings(localDate: localDate, root: root)
    }

    /// One playable item for several recordings back to back (a unit's parts, or the daily reel).
    func composition(_ recordings: [TimelapseRecording]) async -> AVPlayerItem? {
        guard let (asset, video) = await TimelapseComposer.compose(recordings, root: root) else { return nil }
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = video
        return item
    }
}

/// Owns one part's writers (one per screen, one for the camera) and the metadata, off the main actor.
actor TimelapseSession {
    let unitID: UUID
    private var recording: TimelapseRecording
    private let folder: URL
    private let root: URL
    private let width: Int
    private let partIndex: Int
    private let baseName: String
    /// Keyed by stream: "screen-<display id>" or "camera".
    private var writers: [String: TimelapseWriter] = [:]
    private var framesInPart = 0
    private var capturing = false
    private var finished = false

    static let cameraWidth = 640

    init(recording: TimelapseRecording, folder: URL, root: URL, width: Int) {
        self.unitID = recording.unitID
        self.recording = recording
        self.folder = folder
        self.root = root
        self.width = width
        self.partIndex = (recording.parts?.count ?? 1) - 1
        self.baseName = "\(recording.unitID.uuidString)-p\(partIndex + 1)"
    }

    /// Captures every display and the camera picture, each into its own file at its own shape, and
    /// returns the recording's total frame count. A stream with no picture this time (camera off, a
    /// display unplugged) gets a black frame, so frame n is the same moment in every stream.
    func captureFrame(camera: CGImage?) async throws -> Int {
        guard !capturing, !finished else { return recording.frameTimes.count }
        // Skip the tick unless every stream can take a frame, so the streams stay in step.
        guard writers.values.allSatisfy(\.isReady) else { return recording.frameTimes.count }
        capturing = true
        defer { capturing = false }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let main = CGMainDisplayID()
        let displays = content.displays.sorted {
            $0.displayID == main ? true : $1.displayID == main ? false : $0.frame.minX < $1.frame.minX
        }
        guard !displays.isEmpty else { throw ScreenCaptureKitServiceError.noDisplays }
        var images: [(key: String, kind: String, image: CGImage)] = []
        for display in displays {
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            let scale = min(1, Double(width) / Double(max(display.width, 1)))
            config.width = max(Int(Double(display.width) * scale) / 2 * 2, 2)
            config.height = max(Int(Double(display.height) * scale) / 2 * 2, 2)
            config.showsCursor = true
            config.capturesAudio = false
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            images.append(("screen-\(display.displayID)", "screen", image))
        }
        if let camera { images.append(("camera", "camera", camera)) }
        guard !finished else { return recording.frameTimes.count }
        for item in images where writers[item.key] == nil {
            let name = "\(baseName).\(item.key).mp4"
            let size = item.kind == "camera"
                ? (Self.cameraWidth, Self.cameraWidth * item.image.height / max(item.image.width, 1))
                : (item.image.width, item.image.height)
            writers[item.key] = try TimelapseWriter(url: folder.appendingPathComponent(name), width: size.0, height: size.1)
            recording.parts?[partIndex].streams.append(TimelapseStreamFile(kind: item.kind, name: name, startFrame: framesInPart))
            try? TimelapsePaths.save(recording, root: root)
        }
        guard writers.values.allSatisfy(\.isReady) else { return recording.frameTimes.count }
        for (key, writer) in writers {
            try writer.append(images.first { $0.key == key }?.image)
        }
        framesInPart += 1
        recording.frameTimes.append(Date())
        if recording.frameTimes.count % 15 == 0 { try? TimelapsePaths.save(recording, root: root) }
        return recording.frameTimes.count
    }

    func mark(_ marker: TimelapseMarker) {
        recording.markers.append(marker)
        try? TimelapsePaths.save(recording, root: root)
    }

    func finish() async {
        finished = true
        for writer in writers.values { await writer.finish() }
        writers = [:]
        if var part = recording.parts?[partIndex] {
            part.streams.removeAll { !FileManager.default.fileExists(atPath: folder.appendingPathComponent($0.name).path) }
            if part.streams.isEmpty { recording.parts?.remove(at: partIndex) } else { recording.parts?[partIndex] = part }
        }
        try? TimelapsePaths.save(recording, root: root)
    }
}

// MARK: - Camera picture-in-picture (optional, off by default)

final class CameraFrameSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "bodydouble.camera")
    private let lock = NSLock()
    private var image: CGImage?
    private var imageAt = Date.distantPast
    private var configured = false
    private let context = CIContext()

    var latestImage: CGImage? {
        lock.lock()
        defer { lock.unlock() }
        return image
    }

    /// The latest picture if it is under `maxAge` seconds old.
    func recentImage(maxAge: TimeInterval = 10) -> CGImage? {
        lock.lock()
        defer { lock.unlock() }
        return Date().timeIntervalSince(imageAt) <= maxAge ? image : nil
    }

    func start() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            queue.async { self.configureAndRun() }
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                if granted { self.queue.async { self.configureAndRun() } }
            }
        default:
            break
        }
    }

    func stop() {
        queue.async {
            if self.session.isRunning { self.session.stopRunning() }
            self.lock.lock()
            self.image = nil
            self.lock.unlock()
        }
    }

    private func configureAndRun() {
        if !configured {
            session.beginConfiguration()
            session.sessionPreset = .high
            if let device = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) {
                session.addInput(input)
            }
            let output = AVCaptureVideoDataOutput()
            output.alwaysDiscardsLateVideoFrames = true
            output.setSampleBufferDelegate(self, queue: queue)
            if session.canAddOutput(output) { session.addOutput(output) }
            session.commitConfiguration()
            configured = true
        }
        if !session.isRunning { session.startRunning() }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let ciImage = CIImage(cvPixelBuffer: buffer)
        guard let cgImage = context.createCGImage(ciImage, from: ciImage.extent) else { return }
        lock.lock()
        image = cgImage
        imageAt = Date()
        lock.unlock()
    }
}
