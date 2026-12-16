import Foundation
import UserNotifications

public enum NotificationServiceError: Error, Equatable, Sendable {
    case permissionDenied
    case unavailableOutsideAppBundle
}

public final class NotificationService: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    public static let shared = NotificationService()
    public static var sharedIfAvailable: NotificationService? {
        guard isAvailableInCurrentProcess else { return nil }
        return NotificationService()
    }

    public static var isAvailableInCurrentProcess: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
    }

    private let center: UNUserNotificationCenter

    public init(center: UNUserNotificationCenter = .current()) {
        self.center = center
        super.init()
        self.center.delegate = self
    }

    public func requestAuthorization() async throws -> Bool {
        try await center.requestAuthorization(options: [.alert, .sound, .badge])
    }

    public func authorizationStatus() async -> UNAuthorizationStatus {
        await center.notificationSettings().authorizationStatus
    }

    public func deliver(intervention: StoredIntervention) async throws {
        let status = await authorizationStatus()
        guard status == .authorized || status == .provisional else {
            throw NotificationServiceError.permissionDenied
        }

        let content = UNMutableNotificationContent()
        content.title = intervention.title
        content.body = intervention.message
        if let action = intervention.suggestedNextAction {
            content.subtitle = action
        }
        content.sound = .default

        let request = UNNotificationRequest(
            identifier: intervention.id.uuidString,
            content: content,
            trigger: nil
        )
        try await center.add(request)
    }

    /// A plain notification (unit calls, check-ins). Silently skipped when not authorized.
    public func deliver(identifier: String, title: String, body: String) async {
        let status = await authorizationStatus()
        guard status == .authorized || status == .provisional else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    public func deliverTestNotification() async throws {
        if await authorizationStatus() == .notDetermined {
            _ = try await requestAuthorization()
        }
        let action = InterventionAction(stage: 1, surface: .notification)
        let message = InterventionMessage(
            title: "BodyDouble test",
            message: "Notifications are available for interventions.",
            suggestedNextAction: "Return to the current goal."
        )
        let intervention = StoredIntervention(
            episodeID: UUID(),
            createdAt: Date(),
            action: action,
            message: message
        )
        try await deliver(intervention: intervention)
    }

    public func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }
}
