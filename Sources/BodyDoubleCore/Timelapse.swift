import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

// Spec §11: per-unit timelapse. One frame every 2 s of the main display (optionally with a circular
// camera picture-in-picture), encoded as H.264 at 30 fps, so a 50-minute unit plays in about 50 s.
// Recordings live in ~/Library/Application Support/BodyDouble/timelapse/YYYY-MM-DD/.

public struct TimelapseSettings: Codable, Equatable, Sendable {
    public var enabled: Bool
    public var intervalSeconds: Double
    public var cameraEnabled: Bool
    public var retentionDays: Int
    public var width: Int

    public init(enabled: Bool = true, intervalSeconds: Double = 2, cameraEnabled: Bool = true, retentionDays: Int = 30, width: Int = 1920) {
        self.enabled = enabled
        self.intervalSeconds = intervalSeconds
        self.cameraEnabled = cameraEnabled
        self.retentionDays = retentionDays
        self.width = width
    }

    public static let playbackFPS: Int32 = 30
}

public struct TimelapseMarker: Codable, Equatable, Sendable {
    public var kind: TimelapseMarkerKind
    public var at: Date

    public init(kind: TimelapseMarkerKind, at: Date) {
        self.kind = kind
        self.at = at
    }
}

/// Sidecar JSON next to each video: wall-clock time of every frame, plus markers.
public struct TimelapseRecording: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID { unitID }
    public var unitID: UUID
    public var unitTitle: String
    public var localDate: String
    public var files: [String]
    public var frameTimes: [Date]
    public var markers: [TimelapseMarker]
    /// nil for a work unit; "between" for time recorded outside units.
    public var segment: String?

    public var isUnit: Bool { segment == nil }

    public init(unitID: UUID, unitTitle: String, localDate: String, files: [String] = [], frameTimes: [Date] = [], markers: [TimelapseMarker] = [], segment: String? = nil) {
        self.segment = segment
        self.unitID = unitID
        self.unitTitle = unitTitle
        self.localDate = localDate
        self.files = files
        self.frameTimes = frameTimes
        self.markers = markers
    }

    public var playbackSeconds: Double { Double(frameTimes.count) / Double(TimelapseSettings.playbackFPS) }

    /// Where a wall-clock moment falls in the video, in seconds; nil if outside the recording.
    public func videoSeconds(for date: Date) -> Double? {
        guard let first = frameTimes.first, let last = frameTimes.last, date >= first.addingTimeInterval(-5), date <= last.addingTimeInterval(5) else { return nil }
        let index = frameTimes.firstIndex { $0 >= date } ?? (frameTimes.count - 1)
        return Double(index) / Double(TimelapseSettings.playbackFPS)
    }

    /// Markers as fractions (0...1) of the playback length, for drawing ticks on the scrubber.
    public func markerPositions() -> [(kind: TimelapseMarkerKind, fraction: Double)] {
        let total = playbackSeconds
        guard total > 0 else { return [] }
        return markers.compactMap { marker in
            videoSeconds(for: marker.at).map { (marker.kind, min(max($0 / total, 0), 1)) }
        }
    }
}

public enum TimelapsePaths {
    public static func root(fileManager: FileManager = .default) -> URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/BodyDouble/timelapse", isDirectory: true)
    }

    public static func directory(localDate: String, root: URL) -> URL {
        root.appendingPathComponent(localDate, isDirectory: true)
    }

    public static func metadataURL(unitID: UUID, localDate: String, root: URL) -> URL {
        directory(localDate: localDate, root: root).appendingPathComponent("\(unitID.uuidString).json")
    }

    /// The next free video file for a unit: <unit-id>.mp4, then <unit-id>-2.mp4 after a restart.
    public static func nextVideoName(unitID: UUID, existing: [String]) -> String {
        let base = unitID.uuidString
        if !existing.contains("\(base).mp4") { return "\(base).mp4" }
        var n = 2
        while existing.contains("\(base)-\(n).mp4") { n += 1 }
        return "\(base)-\(n).mp4"
    }

    /// Day folders (YYYY-MM-DD) older than the retention window.
    public static func expiredDayFolders(_ names: [String], now: Date, retentionDays: Int, calendar: Calendar = .current) -> [String] {
        guard let cutoff = calendar.date(byAdding: .day, value: -max(retentionDays, 1), to: calendar.startOfDay(for: now)) else { return [] }
        let cutoffString = LocalDate.string(cutoff, calendar: calendar)
        return names.filter { name in
            name.count == 10 && name.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil && name < cutoffString
        }
    }

    public static func loadRecordings(localDate: String, root: URL) -> [TimelapseRecording] {
        let folder = directory(localDate: localDate, root: root)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.compactMap { name in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent(name)) else { return nil }
            return try? JSONDecoder().decode(TimelapseRecording.self, from: data)
        }
        .sorted { ($0.frameTimes.first ?? .distantPast) < ($1.frameTimes.first ?? .distantPast) }
    }

    public static func save(_ recording: TimelapseRecording, root: URL) throws {
        let folder = directory(localDate: recording.localDate, root: root)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try JSONEncoder().encode(recording).write(to: metadataURL(unitID: recording.unitID, localDate: recording.localDate, root: root), options: .atomic)
    }
}

public enum TimelapseError: Error, Equatable, Sendable {
    case writerSetupFailed(String)
    case notWriting
    case pixelBufferFailed
}

/// Appends CGImages as consecutive 30 fps frames to one H.264 file. Not thread-safe: use from one actor.
public final class TimelapseWriter: @unchecked Sendable {
    public let url: URL
    public let width: Int
    public let height: Int
    public private(set) var frameCount: Int64 = 0
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor

    public init(url: URL, width: Int, height: Int) throws {
        self.url = url
        self.width = width - width % 2
        self.height = height - height % 2
        do {
            writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        } catch {
            throw TimelapseError.writerSetupFailed(String(describing: error))
        }
        input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: self.width,
            AVVideoHeightKey: self.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: 2_500_000,
                AVVideoMaxKeyFrameIntervalKey: 60
            ]
        ])
        input.expectsMediaDataInRealTime = false
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB,
            kCVPixelBufferWidthKey as String: self.width,
            kCVPixelBufferHeightKey as String: self.height
        ])
        // Fragmented MP4: if the app quits or crashes before finish(), everything up to the last
        // fragment still plays. Without this, an unfinished file has no index and plays nothing.
        // The interval is movie time: 1 s of video = 30 frames = 1 minute of capture.
        writer.movieFragmentInterval = CMTime(seconds: 1, preferredTimescale: 600)
        guard writer.canAdd(input) else { throw TimelapseError.writerSetupFailed("Cannot add video input.") }
        writer.add(input)
        guard writer.startWriting() else {
            throw TimelapseError.writerSetupFailed(writer.error.map { String(describing: $0) } ?? "startWriting failed")
        }
        writer.startSession(atSourceTime: .zero)
    }

    /// Draws the frame (scaled to fill, letterboxed) and appends it. Returns false if the input was busy.
    @discardableResult
    public func append(_ image: CGImage, overlay: CGImage? = nil) throws -> Bool {
        guard writer.status == .writing else { throw TimelapseError.notWriting }
        guard input.isReadyForMoreMediaData else { return false }
        guard let pool = adaptor.pixelBufferPool else { throw TimelapseError.pixelBufferFailed }
        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
        guard let buffer else { throw TimelapseError.pixelBufferFailed }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue
        ) else { throw TimelapseError.pixelBufferFailed }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let scale = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
        let drawWidth = Double(image.width) * scale
        let drawHeight = Double(image.height) * scale
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: (Double(width) - drawWidth) / 2, y: (Double(height) - drawHeight) / 2, width: drawWidth, height: drawHeight))
        if let overlay {
            // Circular picture-in-picture, bottom-right.
            let side = Double(height) * 0.24
            let rect = CGRect(x: Double(width) - side - 18, y: 18, width: side, height: side)
            context.saveGState()
            context.addEllipse(in: rect)
            context.clip()
            let overlayScale = max(side / Double(overlay.width), side / Double(overlay.height))
            let ow = Double(overlay.width) * overlayScale
            let oh = Double(overlay.height) * overlayScale
            context.draw(overlay, in: CGRect(x: rect.midX - ow / 2, y: rect.midY - oh / 2, width: ow, height: oh))
            context.restoreGState()
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.9))
            context.setLineWidth(3)
            context.strokeEllipse(in: rect)
        }
        let time = CMTime(value: frameCount, timescale: TimelapseSettings.playbackFPS)
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw TimelapseError.writerSetupFailed(writer.error.map { String(describing: $0) } ?? "append failed")
        }
        frameCount += 1
        return true
    }

    public func finish() async {
        guard writer.status == .writing else { return }
        input.markAsFinished()
        if frameCount == 0 {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return
        }
        writer.endSession(atSourceTime: CMTime(value: frameCount, timescale: TimelapseSettings.playbackFPS))
        await writer.finishWriting()
    }
}


/// Tiles for one timelapse frame: one picture fills the frame, two sit side by side (1×2), three or
/// four go in a 2×2 grid, more in rows of three. Each picture is fitted into its tile without
/// stretching, centred on black.
public struct TimelapseGrid: Equatable, Sendable {
    public let columns: Int
    public let rows: Int
    public let tileWidth: Int
    public let tileHeight: Int

    public init(tiles: Int, tileAspect: Double, frameWidth: Int) {
        let count = max(tiles, 1)
        columns = count == 1 ? 1 : count <= 4 ? 2 : 3
        rows = (count + columns - 1) / columns
        let aspect = tileAspect > 0 ? tileAspect : 16.0 / 10.0
        tileWidth = max((frameWidth / columns) / 2 * 2, 2)
        tileHeight = max(Int(Double(tileWidth) / aspect) / 2 * 2, 2)
    }

    public var frameWidth: Int { columns * tileWidth }
    public var frameHeight: Int { rows * tileHeight }

    /// Where picture `index` goes, aspect-fitted, in CoreGraphics coordinates (origin bottom-left).
    public func rect(for index: Int, imageWidth: Int, imageHeight: Int) -> CGRect {
        let column = index % columns
        let row = index / columns
        let fit = min(Double(tileWidth) / Double(max(imageWidth, 1)), Double(tileHeight) / Double(max(imageHeight, 1)))
        let w = Double(imageWidth) * fit
        let h = Double(imageHeight) * fit
        let x = Double(column * tileWidth) + (Double(tileWidth) - w) / 2
        let top = Double(row * tileHeight) + (Double(tileHeight) - h) / 2
        return CGRect(x: x, y: Double(frameHeight) - top - h, width: w, height: h)
    }

    public func compose(_ images: [CGImage]) -> CGImage? {
        guard let context = CGContext(data: nil, width: frameWidth, height: frameHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: frameWidth, height: frameHeight))
        context.interpolationQuality = .high
        for (index, image) in images.prefix(columns * rows).enumerated() {
            context.draw(image, in: rect(for: index, imageWidth: image.width, imageHeight: image.height))
        }
        return context.makeImage()
    }
}
