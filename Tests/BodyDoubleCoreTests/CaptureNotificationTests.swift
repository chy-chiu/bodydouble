import Foundation
import Testing
@testable import BodyDoubleCore

@Test func screenCaptureConfigurationDefaultsToSpecMontageSize() {
    let configuration = ScreenCaptureConfiguration()
    #expect(configuration.maximumLongestSide == 2048)
    #expect(configuration.showsCursor == false)
}

@Test func notificationFallbackInterventionFitsSchemaLimits() {
    let message = InterventionMessage.fallback(
        activity: String(repeating: "Game", count: 100),
        goal: String(repeating: "Goal", count: 100)
    )
    #expect(message.title.count <= 60)
    #expect(message.message.count <= 300)
    #expect((message.suggestedNextAction ?? "").count <= 160)
}
