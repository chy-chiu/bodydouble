import AppKit
import CoreGraphics
import Foundation
import ScreenCaptureKit

public struct ScreenCaptureConfiguration: Codable, Equatable, Sendable {
    public var maximumLongestSide: Int
    public var showsCursor: Bool

    public init(maximumLongestSide: Int = 2048, showsCursor: Bool = false) {
        self.maximumLongestSide = maximumLongestSide
        self.showsCursor = showsCursor
    }
}

public struct ScreenCaptureResult: Sendable {
    public var observationID: UUID
    public var capturedAt: Date
    public var displayCount: Int
    public var montagePNGData: Data
    public var pixelWidth: Int
    public var pixelHeight: Int
}

public enum ScreenCaptureKitServiceError: Error, Equatable, Sendable {
    case noDisplays
    case captureFailed(String)
    case montageFailed
    case pngEncodingFailed
}

public actor ScreenCaptureKitService {
    private var captureInProgress = false

    public init() {}

    public func captureAllDisplaysMontage(
        observationID: UUID = UUID(),
        configuration: ScreenCaptureConfiguration = ScreenCaptureConfiguration()
    ) async throws -> ScreenCaptureResult {
        guard !captureInProgress else {
            throw ScreenCaptureKitServiceError.captureFailed("A capture is already in progress.")
        }
        captureInProgress = true
        defer { captureInProgress = false }

        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let displays = content.displays
        guard !displays.isEmpty else {
            throw ScreenCaptureKitServiceError.noDisplays
        }

        var images: [CGImage] = []
        for display in displays {
            let filter = SCContentFilter(display: display, excludingWindows: [])
            let streamConfig = SCStreamConfiguration()
            streamConfig.width = display.width
            streamConfig.height = display.height
            streamConfig.showsCursor = configuration.showsCursor
            streamConfig.capturesAudio = false
            if #available(macOS 14.2, *) {
                streamConfig.includeChildWindows = true
            }
            do {
                let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: streamConfig)
                images.append(image)
            } catch {
                throw ScreenCaptureKitServiceError.captureFailed(String(describing: error))
            }
        }

        guard let montage = Self.makeHorizontalMontage(images: images, maximumLongestSide: configuration.maximumLongestSide) else {
            throw ScreenCaptureKitServiceError.montageFailed
        }
        guard let png = Self.pngData(from: montage) else {
            throw ScreenCaptureKitServiceError.pngEncodingFailed
        }

        return ScreenCaptureResult(
            observationID: observationID,
            capturedAt: Date(),
            displayCount: displays.count,
            montagePNGData: png,
            pixelWidth: montage.width,
            pixelHeight: montage.height
        )
    }

    private static func makeHorizontalMontage(images: [CGImage], maximumLongestSide: Int) -> CGImage? {
        let totalWidth = images.reduce(0) { $0 + $1.width }
        let maxHeight = images.map(\.height).max() ?? 0
        guard totalWidth > 0, maxHeight > 0 else { return nil }

        let scale = min(1.0, Double(maximumLongestSide) / Double(max(totalWidth, maxHeight)))
        let width = max(1, Int(Double(totalWidth) * scale))
        let height = max(1, Int(Double(maxHeight) * scale))

        guard let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }

        context.setFillColor(NSColor.black.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))

        var x = 0.0
        for image in images {
            let drawWidth = Double(image.width) * scale
            let drawHeight = Double(image.height) * scale
            let y = (Double(height) - drawHeight) / 2
            context.draw(image, in: CGRect(x: x, y: y, width: drawWidth, height: drawHeight))
            x += drawWidth
        }

        return context.makeImage()
    }

    private static func pngData(from image: CGImage) -> Data? {
        let bitmap = NSBitmapImageRep(cgImage: image)
        return bitmap.representation(using: .png, properties: [:])
    }
}
