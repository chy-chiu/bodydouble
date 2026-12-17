import AppKit
import AVFoundation
import BodyDoubleCore
import ScreenCaptureKit

// Timelapse recorder. Records all displays (plus the camera inset) whenever the Mac is in use: each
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
        let name = TimelapsePaths.nextVideoName(unitID: recording.unitID, existing: recording.files)
        recording.files.append(name)
        let folder = TimelapsePaths.directory(localDate: localDate, root: root)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try TimelapsePaths.save(recording, root: root)
        } catch {
            lastError = "Timelapse folder not writable: \(error.localizedDescription)"
            return
        }
        session = TimelapseSession(recording: recording, videoURL: folder.appendingPathComponent(name), root: root, width: settings.width)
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
        guard !idle, !app.monitoringPaused, app.activityState != .protected else { return }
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

    func videoURLs(_ recording: TimelapseRecording) -> [URL] {
        let folder = TimelapsePaths.directory(localDate: recording.localDate, root: root)
        return recording.files.map { folder.appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// One playable item for several recordings back to back (a unit's files, or the daily reel).
    func composition(_ recordings: [TimelapseRecording]) async -> AVPlayerItem? {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { return nil }
        var cursor = CMTime.zero
        for recording in recordings {
            for url in videoURLs(recording) {
                let asset = AVURLAsset(url: url)
                guard let source = try? await asset.loadTracks(withMediaType: .video).first,
                      let duration = try? await asset.load(.duration), duration > .zero else { continue }
                try? track.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: cursor)
                cursor = cursor + duration
            }
        }
        return cursor > .zero ? AVPlayerItem(asset: composition) : nil
    }
}

/// Owns one unit's writer and metadata off the main actor.
actor TimelapseSession {
    let unitID: UUID
    private var recording: TimelapseRecording
    private let videoURL: URL
    private let root: URL
    private let width: Int
    private var writer: TimelapseWriter?
    private var capturing = false
    private var finished = false

    init(recording: TimelapseRecording, videoURL: URL, root: URL, width: Int) {
        self.unitID = recording.unitID
        self.recording = recording
        self.videoURL = videoURL
        self.root = root
        self.width = width
    }

    /// Captures every display, tiles them with the camera picture (1×2 for one screen plus the
    /// camera, 2×2 for more), appends one frame, and returns the recording's total frame count.
    /// Every picture keeps its aspect ratio inside its tile.
    func captureFrame(camera: CGImage?) async throws -> Int {
        guard !capturing, !finished else { return recording.frameTimes.count }
        capturing = true
        defer { capturing = false }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let main = CGMainDisplayID()
        let displays = content.displays.sorted {
            $0.displayID == main ? true : $1.displayID == main ? false : $0.frame.minX < $1.frame.minX
        }
        guard let first = displays.first else { throw ScreenCaptureKitServiceError.noDisplays }
        let layout = TimelapseGrid(tiles: displays.count + (camera == nil ? 0 : 1),
                                   tileAspect: Double(first.width) / Double(max(first.height, 1)),
                                   frameWidth: width)
        var images: [CGImage] = []
        for display in displays {
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let config = SCStreamConfiguration()
            let fit = min(Double(layout.tileWidth) / Double(max(display.width, 1)), Double(layout.tileHeight) / Double(max(display.height, 1)))
            config.width = max(Int(Double(display.width) * fit), 2)
            config.height = max(Int(Double(display.height) * fit), 2)
            config.showsCursor = true
            config.capturesAudio = false
            images.append(try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config))
        }
        if let camera { images.append(camera) }
        guard let frame = layout.compose(images) else { return recording.frameTimes.count }
        if writer == nil {
            writer = try TimelapseWriter(url: videoURL, width: frame.width, height: frame.height)
        }
        guard !finished, let writer, try writer.append(frame) else { return recording.frameTimes.count }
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
        await writer?.finish()
        writer = nil
        if !FileManager.default.fileExists(atPath: videoURL.path) {
            recording.files.removeAll { $0 == videoURL.lastPathComponent }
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
