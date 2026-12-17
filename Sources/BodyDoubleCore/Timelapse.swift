import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

// Spec §11: per-unit timelapse. One frame every 2 s of each display and the camera, each stream in its
// own H.264 file at 30 fps (a 50-minute unit plays in about 50 s), laid out together at playback.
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

/// One stream of a recording part: a screen or the camera, in its own file at its own shape.
public struct TimelapseStreamFile: Codable, Equatable, Sendable {
    /// "screen" or "camera".
    public var kind: String
    public var name: String
    /// The part's frame index at which this stream's video begins (a screen plugged in later).
    public var startFrame: Int

    public init(kind: String, name: String, startFrame: Int) {
        self.kind = kind
        self.name = name
        self.startFrame = startFrame
    }
}

/// Everything recorded between one start and stop. Streams share frame times: frame n of every
/// stream (counting from its startFrame) was captured at the same moment.
public struct TimelapsePart: Codable, Equatable, Sendable {
    public var streams: [TimelapseStreamFile]

    public init(streams: [TimelapseStreamFile] = []) { self.streams = streams }
}

/// Sidecar JSON next to each video: wall-clock time of every frame, plus markers.
public struct TimelapseRecording: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID { unitID }
    public var unitID: UUID
    public var unitTitle: String
    public var localDate: String
    /// Older recordings: one pre-composed video per start. Newer ones use `parts`.
    public var files: [String]
    public var parts: [TimelapsePart]?
    public var frameTimes: [Date]
    public var markers: [TimelapseMarker]
    /// nil for a work unit; "between" for time recorded outside units.
    public var segment: String?

    public var isUnit: Bool { segment == nil }

    /// Every video file, old-style and per-stream.
    public var allFiles: [String] { files + (parts ?? []).flatMap { $0.streams.map(\.name) } }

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

    /// Whether the next append will be taken.
    public var isReady: Bool { writer.status == .writing && input.isReadyForMoreMediaData }

    /// Draws the picture (aspect-fitted on black; nil for an all-black frame) and appends it.
    /// Returns false if the input was busy.
    @discardableResult
    public func append(_ image: CGImage?) throws -> Bool {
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
        if let image {
            let scale = min(Double(width) / Double(image.width), Double(height) / Double(image.height))
            let drawWidth = Double(image.width) * scale
            let drawHeight = Double(image.height) * scale
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: (Double(width) - drawWidth) / 2, y: (Double(height) - drawHeight) / 2, width: drawWidth, height: drawHeight))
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


/// Lays pictures out for playback so each keeps its exact shape: up to three share one row, four
/// go in two rows of two, more in rows of three. Pictures in a row are scaled to a common height so
/// the row fills the width exactly. Rects have their origin at the top left.
public enum TimelapseLayout {
    public static func rows(_ sizes: [CGSize], width: Double) -> (rects: [CGRect], height: Double) {
        let count = sizes.count
        guard count > 0, width > 0 else { return ([], 0) }
        let perRow = count <= 3 ? count : count == 4 ? 2 : 3
        var rects: [CGRect] = []
        var y = 0.0
        var index = 0
        while index < count {
            let row = sizes[index..<min(index + perRow, count)]
            let aspects = row.map { $0.height > 0 ? $0.width / $0.height : 16.0 / 10.0 }
            let height = width / aspects.reduce(0, +)
            var x = 0.0
            for aspect in aspects {
                rects.append(CGRect(x: x, y: y, width: aspect * height, height: height))
                x += aspect * height
            }
            y += height
            index += perRow
        }
        return (rects, y)
    }
}

/// Builds playback for recordings: each part's streams play in parallel tracks, laid out per part
/// (TimelapseLayout) so every picture keeps its shape. Old single-file recordings play as they are.
public enum TimelapseComposer {
    /// One playable item for several recordings back to back (a unit's parts, or the daily reel).
    /// Each part's streams play in parallel tracks, laid out per part so every picture keeps its shape.
    public static func compose(_ recordings: [TimelapseRecording], root: URL, renderWidth: Double = 1920) async -> (AVComposition, AVVideoComposition)? {
        struct Placed { var track: Int; var size: CGSize }
        let composition = AVMutableComposition()
        var tracks: [AVMutableCompositionTrack] = []
        var segments: [(range: CMTimeRange, placed: [Placed])] = []
        var cursor = CMTime.zero
        let fps = TimelapseSettings.playbackFPS
        for recording in recordings {
            let folder = TimelapsePaths.directory(localDate: recording.localDate, root: root)
            let groups: [[(name: String, startFrame: Int)]] = recording.files.map { [($0, 0)] }
                + (recording.parts ?? []).map { $0.streams.map { ($0.name, $0.startFrame) } }
            for group in groups {
                var placed: [Placed] = []
                var length = CMTime.zero
                for stream in group {
                    let asset = AVURLAsset(url: folder.appendingPathComponent(stream.name))
                    guard FileManager.default.fileExists(atPath: asset.url.path),
                          let source = try? await asset.loadTracks(withMediaType: .video).first,
                          let duration = try? await asset.load(.duration), duration > .zero,
                          let size = try? await source.load(.naturalSize), size.width > 0, size.height > 0 else { continue }
                    let index = placed.count
                    if index == tracks.count {
                        guard let track = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { break }
                        tracks.append(track)
                    }
                    let offset = CMTime(value: CMTimeValue(stream.startFrame), timescale: fps)
                    guard (try? tracks[index].insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: source, at: cursor + offset)) != nil else { continue }
                    placed.append(Placed(track: index, size: size))
                    length = max(length, offset + duration)
                }
                guard length > .zero else { continue }
                segments.append((CMTimeRange(start: cursor, duration: length), placed))
                cursor = cursor + length
            }
        }
        guard cursor > .zero else { return nil }
        let layouts = segments.map { TimelapseLayout.rows($0.placed.map(\.size), width: renderWidth) }
        let renderHeight = (layouts.map(\.height).max() ?? 1080).rounded(.up)
        var instructions: [AVMutableVideoCompositionInstruction] = []
        for (segment, layout) in zip(segments, layouts) {
            let instruction = AVMutableVideoCompositionInstruction()
            instruction.timeRange = segment.range
            let top = (renderHeight - layout.height) / 2
            instruction.layerInstructions = tracks.enumerated().map { index, track in
                let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
                if let slot = segment.placed.firstIndex(where: { $0.track == index }) {
                    let rect = layout.rects[slot]
                    let size = segment.placed[slot].size
                    let transform = CGAffineTransform(scaleX: rect.width / size.width, y: rect.height / size.height)
                        .concatenating(CGAffineTransform(translationX: rect.minX, y: rect.minY + top))
                    layer.setTransform(transform, at: segment.range.start)
                } else {
                    layer.setOpacity(0, at: segment.range.start)
                }
                return layer
            }
            instructions.append(instruction)
        }
        let video = AVMutableVideoComposition()
        video.renderSize = CGSize(width: renderWidth, height: renderHeight)
        video.frameDuration = CMTime(value: 1, timescale: fps)
        video.instructions = instructions
        return (composition, video)
    }
}
