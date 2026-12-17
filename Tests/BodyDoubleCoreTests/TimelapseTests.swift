import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import BodyDoubleCore

private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

@Test func videoNamesContinueAfterRestart() {
    let id = UUID()
    #expect(TimelapsePaths.nextVideoName(unitID: id, existing: []) == "\(id.uuidString).mp4")
    #expect(TimelapsePaths.nextVideoName(unitID: id, existing: ["\(id.uuidString).mp4"]) == "\(id.uuidString)-2.mp4")
    #expect(TimelapsePaths.nextVideoName(unitID: id, existing: ["\(id.uuidString).mp4", "\(id.uuidString)-2.mp4"]) == "\(id.uuidString)-3.mp4")
}

@Test func retentionDeletesOnlyOldDayFolders() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = calendar.date(from: DateComponents(year: 2027, month: 3, day: 31, hour: 12))!
    let names = ["2027-02-27", "2027-02-28", "2027-03-01", "2027-03-31", "notes.txt", "2027-1-1"]
    #expect(TimelapsePaths.expiredDayFolders(names, now: now, retentionDays: 30, calendar: calendar) == ["2027-02-27", "2027-02-28"])
}

@Test func markersMapToVideoTime() {
    let frames = (0..<60).map { t0 + Double($0) * 2 }   // 2 minutes of frames, 2 s apart
    let recording = TimelapseRecording(
        unitID: UUID(), unitTitle: "x", localDate: "2027-01-01", frameTimes: frames,
        markers: [TimelapseMarker(kind: .strike, at: t0 + 60), TimelapseMarker(kind: .returned, at: t0 + 90), TimelapseMarker(kind: .strike, at: t0 + 3600)]
    )
    #expect(recording.playbackSeconds == 2)
    #expect(recording.videoSeconds(for: t0 + 60) == 1)
    let positions = recording.markerPositions()
    #expect(positions.count == 2)
    #expect(positions[0].kind == .strike)
    #expect(abs(positions[0].fraction - 0.5) < 0.001)
    #expect(abs(positions[1].fraction - 0.75) < 0.001)
}

@Test func recordingMetadataRoundTrips() throws {
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("bd-tl-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let recording = TimelapseRecording(unitID: UUID(), unitTitle: "Intro", localDate: "2027-01-01", files: ["a.mp4"], frameTimes: [t0], markers: [TimelapseMarker(kind: .strike, at: t0)])
    try TimelapsePaths.save(recording, root: root)
    #expect(TimelapsePaths.loadRecordings(localDate: "2027-01-01", root: root) == [recording])
}

@Test func writerEncodesFramesAt30FPS() async throws {
    let url = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("bd-tl-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    let context = CGContext(data: nil, width: 321, height: 181, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 321, height: 181))
    let image = context.makeImage()!
    let writer = try TimelapseWriter(url: url, width: 321, height: 181)
    #expect(writer.width == 320)
    var appended = 0
    while appended < 15 {
        if try writer.append(appended % 2 == 0 ? image : nil) { appended += 1 } else { try await Task.sleep(nanoseconds: 5_000_000) }
    }
    await writer.finish()
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration)
    #expect(abs(duration.seconds - 0.5) < 0.05)
    let tracks = try await asset.loadTracks(withMediaType: .video)
    #expect(tracks.count == 1)
}

@Test func emptyWriterLeavesNoFile() async throws {
    let url = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("bd-tl-\(UUID().uuidString).mp4")
    let writer = try TimelapseWriter(url: url, width: 64, height: 64)
    await writer.finish()
    #expect(!FileManager.default.fileExists(atPath: url.path))
}

@Test func unfinishedRecordingStillPlaysUpToLastFragment() async throws {
    let url = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("bd-tl-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    let context = CGContext(data: nil, width: 128, height: 72, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 128, height: 72))
    let image = context.makeImage()!
    // Never finished, as if the app quit mid-unit. Keep the writer alive until the asset is read.
    let writer = try TimelapseWriter(url: url, width: 128, height: 72)
    var appended = 0
    while appended < 100 {
        if try writer.append(image) { appended += 1 } else { try await Task.sleep(nanoseconds: 5_000_000) }
    }
    try await Task.sleep(nanoseconds: 500_000_000)
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration)
    #expect(duration.seconds >= 1.0)
    withExtendedLifetime(writer) {}
}

@Test func layoutKeepsEveryPictureShapeAndFillsTheWidth() {
    // A 16:10 screen and a 4:3 camera share one row at the same height.
    let pair = TimelapseLayout.rows([CGSize(width: 1512, height: 945), CGSize(width: 1280, height: 960)], width: 1920)
    #expect(pair.rects.count == 2)
    #expect(abs(pair.rects[0].height - pair.rects[1].height) < 0.001)
    #expect(abs(pair.rects[1].maxX - 1920) < 0.001)
    #expect(abs(pair.rects[0].width / pair.rects[0].height - 1.6) < 0.001)
    #expect(abs(pair.rects[1].width / pair.rects[1].height - 4.0 / 3.0) < 0.001)
    #expect(abs(pair.height - 1920 / (1.6 + 4.0 / 3.0)) < 0.001)
    // Four pictures: two rows of two; the second row starts below the first.
    let quad = TimelapseLayout.rows(Array(repeating: CGSize(width: 16, height: 9), count: 4), width: 1920)
    #expect(abs(quad.rects[2].minY - 540) < 0.001 && quad.rects[2].minX == 0)
    #expect(abs(quad.height - 1080) < 0.001)
    #expect(TimelapseLayout.rows([], width: 1920).rects.isEmpty)
}

@Test func separateStreamsPlayTogetherWithTheirOwnShapes() async throws {
    let root = URL(fileURLWithPath: "/private/tmp").appendingPathComponent("bd-tl-root-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: root) }
    let folder = TimelapsePaths.directory(localDate: "2027-01-01", root: root)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func solid(_ w: Int, _ h: Int, red: CGFloat) -> CGImage {
        let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: red, green: 0.2, blue: 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()!
    }
    // Screen 16:10 for 30 frames; camera 4:3 joins at frame 10.
    let screen = try TimelapseWriter(url: folder.appendingPathComponent("s.mp4"), width: 320, height: 200)
    let camera = try TimelapseWriter(url: folder.appendingPathComponent("c.mp4"), width: 160, height: 120)
    var frame = 0
    while frame < 30 {
        guard screen.isReady, frame < 10 || camera.isReady else { try await Task.sleep(nanoseconds: 5_000_000); continue }
        try screen.append(solid(320, 200, red: 0.9))
        if frame >= 10 { try camera.append(frame % 2 == 0 ? solid(160, 120, red: 0.1) : nil) }
        frame += 1
    }
    await screen.finish()
    await camera.finish()
    var recording = TimelapseRecording(unitID: UUID(), unitTitle: "Two streams", localDate: "2027-01-01",
                                       frameTimes: Array(repeating: Date(), count: 30))
    recording.parts = [TimelapsePart(streams: [TimelapseStreamFile(kind: "screen", name: "s.mp4", startFrame: 0),
                                               TimelapseStreamFile(kind: "camera", name: "c.mp4", startFrame: 10)])]
    let (asset, video) = try #require(await TimelapseComposer.compose([recording], root: root, renderWidth: 1920))
    #expect(abs(try await asset.load(.duration).seconds - 1.0) < 0.05)
    // 1.6 + 1.333 aspect in one row at 1920 wide.
    #expect(abs(video.renderSize.height - (1920 / (1.6 + 4.0 / 3.0)).rounded(.up)) < 1)
    let generator = AVAssetImageGenerator(asset: asset)
    generator.videoComposition = video
    let image = try await generator.image(at: CMTime(value: 20, timescale: 30)).image
    #expect(image.width == 1920)
}
