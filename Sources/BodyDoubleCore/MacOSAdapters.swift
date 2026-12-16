import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

public struct PermissionSnapshot: Codable, Equatable, Sendable {
    public var accessibilityTrusted: Bool
    public var screenRecordingLikelyGranted: Bool
    public var notificationsKnown: Bool

    public init(accessibilityTrusted: Bool, screenRecordingLikelyGranted: Bool, notificationsKnown: Bool) {
        self.accessibilityTrusted = accessibilityTrusted
        self.screenRecordingLikelyGranted = screenRecordingLikelyGranted
        self.notificationsKnown = notificationsKnown
    }
}

public enum MacOSPermissionStatus {
    public static func snapshot() -> PermissionSnapshot {
        PermissionSnapshot(
            accessibilityTrusted: AXIsProcessTrusted(),
            screenRecordingLikelyGranted: CGPreflightScreenCaptureAccess(),
            notificationsKnown: false
        )
    }

    public static func requestAccessibilityPrompt() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    public static func requestScreenRecordingPrompt() {
        _ = CGRequestScreenCaptureAccess()
    }

    public static func openPrivacySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy") else { return }
        NSWorkspace.shared.open(url)
    }
}

public enum IdleTimeReader {
    public static func idleSeconds() -> TimeInterval {
        // kCGAnyInputEventType (~0). `.null` is a real event type that never fires, so it reported
        // time since login and marked every sample idle.
        guard let anyInput = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    }
}

public enum AccessibilityWindowTitleReader {
    public static func focusedWindowTitle(processID: pid_t) -> String? {
        guard AXIsProcessTrusted() else { return nil }

        let appElement = AXUIElementCreateApplication(processID)
        if let title = titleFromFocusedWindow(appElement: appElement) {
            return title
        }
        return titleFromFirstWindow(appElement: appElement)
    }

    private static func titleFromFocusedWindow(appElement: AXUIElement) -> String? {
        var focusedWindow: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedWindow)
        guard result == .success, let windowElement = focusedWindow else { return nil }
        return title(from: windowElement as! AXUIElement)
    }

    private static func titleFromFirstWindow(appElement: AXUIElement) -> String? {
        var windowsValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsValue)
        guard result == .success, let windows = windowsValue as? [AXUIElement] else { return nil }
        return windows.lazy.compactMap { title(from: $0) }.first
    }

    private static func title(from windowElement: AXUIElement) -> String? {
        var titleValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(windowElement, kAXTitleAttribute as CFString, &titleValue)
        guard result == .success else { return nil }
        let title = (titleValue as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return title?.isEmpty == false ? title : nil
    }
}

public enum ForegroundApplicationReader {
    public static func current(idleSeconds: TimeInterval? = nil, includeWindowTitle: Bool = true) -> ObservationMetadata? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let processID = app.processIdentifier
        return ObservationMetadata(
            appName: app.localizedName ?? app.bundleIdentifier ?? "Unknown",
            appBundleID: app.bundleIdentifier ?? "unknown",
            processID: processID,
            windowTitle: includeWindowTitle ? AccessibilityWindowTitleReader.focusedWindowTitle(processID: processID) : nil,
            idleSeconds: idleSeconds ?? IdleTimeReader.idleSeconds()
        )
    }
}

public enum AccessibilityWindowRaiser {
    /// Raises the window of `processID` whose title equals `title` (or, failing that, contains it).
    @discardableResult
    public static func raise(processID: pid_t, title: String) -> Bool {
        guard AXIsProcessTrusted(), !title.isEmpty else { return false }
        let appElement = AXUIElementCreateApplication(processID)
        var windowsValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsValue) == .success,
              let windows = windowsValue as? [AXUIElement] else { return false }
        func windowTitle(_ window: AXUIElement) -> String? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXTitleAttribute as CFString, &value) == .success else { return nil }
            return value as? String
        }
        let match = windows.first { windowTitle($0) == title }
            ?? windows.first { windowTitle($0)?.localizedCaseInsensitiveContains(title) == true }
        guard let window = match else { return false }
        AXUIElementSetAttributeValue(window, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, window)
        return AXUIElementPerformAction(window, kAXRaiseAction as CFString) == .success
    }
}
