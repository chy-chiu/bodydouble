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
        if try writer.append(image, overlay: appended % 2 == 0 ? image : nil) { appended += 1 } else { try await Task.sleep(nanoseconds: 5_000_000) }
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

@Test func gridLaysOutOneScreenPlusCameraSideBySideAndMoreInTwoByTwo() {
    let pair = TimelapseGrid(tiles: 2, tileAspect: 16.0 / 10.0, frameWidth: 1920)
    #expect(pair.columns == 2 && pair.rows == 1)
    #expect(pair.frameWidth == 1920 && pair.frameHeight == 600)
    let quad = TimelapseGrid(tiles: 3, tileAspect: 16.0 / 10.0, frameWidth: 1920)
    #expect(quad.columns == 2 && quad.rows == 2 && quad.frameHeight == 1200)
    #expect(TimelapseGrid(tiles: 1, tileAspect: 16.0 / 9.0, frameWidth: 1920).frameHeight == 1080)
    // A 4:3 camera picture keeps its shape: fitted to the tile height, centred horizontally.
    let camera = pair.rect(for: 1, imageWidth: 1280, imageHeight: 960)
    #expect(camera.height == 600 && camera.width == 800)
    #expect(abs(camera.minX - 1040) < 0.001)
    // Top-left tile in a 2×2 sits at the top of the frame (CoreGraphics origin is bottom-left).
    #expect(quad.rect(for: 0, imageWidth: 960, imageHeight: 600).minY == 600)
}
