import Foundation
import Testing
@testable import BodyDoubleCore

@Test func sqliteStoreAppliesMigrationsAndPersistsGoalsRulesEventsAndHeartbeats() throws {
    let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-\(UUID().uuidString).sqlite")
    let store = try SQLiteStore(url: url)

    let goal = try GoalContext(
        localDate: "2026-07-18",
        primaryGoal: "Finish Methods",
        secondaryGoals: ["Run baseline"],
        acceptableSupportingActivities: ["Read relevant papers"],
        completionPercentage: 25
    )
    let rule = try Rule(
        type: .applicationBlacklist,
        pattern: "com.example.game",
        matchMode: .exact,
        category: .game,
        autoClose: true,
        allowForcedTermination: true
    )
    let observation = ObservationMetadata(appName: "Example Game", appBundleID: "com.example.game")
    let classification = ClassificationResult(
        state: .distracted,
        category: .game,
        confidence: 1,
        goalRelevance: 0,
        source: .applicationRule,
        reason: "Rule matched.",
        matchedRuleID: rule.id
    )
    let event = ActivityEvent(observation: observation, classification: classification, goalID: goal.id)
    let heartbeat = Heartbeat(timestamp: Date(), monitoringState: "active", scheduleActive: true)

    try store.save(goal: goal)
    try store.save(rule: rule)
    try store.save(activityEvent: event)
    try store.save(heartbeat: heartbeat)

    #expect(try store.fetchGoals(localDate: "2026-07-18") == [goal])
    let fetchedRule = try #require(store.fetchRules().first)
    #expect(fetchedRule.id == rule.id)
    #expect(fetchedRule.type == rule.type)
    #expect(fetchedRule.pattern == rule.pattern)
    #expect(fetchedRule.matchMode == rule.matchMode)
    #expect(fetchedRule.category == rule.category)
    #expect(fetchedRule.enabled == rule.enabled)
    #expect(fetchedRule.autoClose == rule.autoClose)
    #expect(fetchedRule.allowForcedTermination == rule.allowForcedTermination)
    #expect(try store.fetchActivityEvents().first?.state == .distracted)
    #expect(try store.fetchHeartbeats().count == 1)
}

@Test func sqliteStoreKeepsProtectedEventRedacted() throws {
    let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-\(UUID().uuidString).sqlite")
    let store = try SQLiteStore(url: url)
    let observation = ObservationMetadata(
        appName: "Vivaldi",
        appBundleID: "com.vivaldi.Vivaldi",
        windowTitle: "Private",
        url: "https://bank.example/private",
        domain: "bank.example",
        pageTitle: "Account"
    )
    let classification = ClassificationResult(
        state: .protected,
        category: .other,
        confidence: 1,
        goalRelevance: 0,
        source: .protectedRule,
        reason: "Protected."
    )

    try store.save(activityEvent: ActivityEvent(observation: observation, classification: classification))
    let event = try #require(store.fetchActivityEvents().first)

    #expect(event.state == .protected)
    #expect(event.windowTitle == nil)
    #expect(event.url == nil)
    #expect(event.domain == nil)
    #expect(event.pageTitle == nil)
}

@Test func sqliteDatabaseFileUsesUserOnlyPermissions() throws {
    let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-\(UUID().uuidString).sqlite")
    _ = try SQLiteStore(url: url)

    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    let permissions = attributes[.posixPermissions] as? NSNumber
    #expect(permissions?.intValue == 0o600)
}

@Test func sqliteStoreRoundTripsEpisodesInterventionsSchedulesChatSettingsAndCorrections() throws {
    let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-\(UUID().uuidString).sqlite")
    let store = try SQLiteStore(url: url)
    let now = Date()

    var episode = DistractionEpisode(
        startedAt: now,
        confirmedAt: now,
        category: .game,
        triggerSource: .applicationRule,
        appBundleID: "com.example.game",
        highestInterventionStage: 2,
        timeToReturnSeconds: 45,
        verifiedReturnAt: now.addingTimeInterval(945),
        subsequentFocusDurationSeconds: 900,
        returnConfidence: 1,
        outcome: .returnedToTask
    )
    episode.endedAt = now.addingTimeInterval(120)
    let action = InterventionAction(stage: 2, surface: .persistentNotification)
    let intervention = StoredIntervention(
        episodeID: episode.id,
        createdAt: now,
        action: action,
        message: InterventionMessage(title: "Return", message: "Back to the goal."),
        deliverySuccess: true
    )
    try store.save(episode: episode)
    try store.save(intervention: intervention)
    let returnObservation = ReturnObservation(observedAt: now.addingTimeInterval(45), state: .onTask, category: .work)
    try store.save(returnObservation: returnObservation, episodeID: episode.id)

    let schedule = Schedule(windows: [
        WorkWindow(weekdays: [.monday, .wednesday], start: TimeOfDay(hour: 9, minute: 15), end: TimeOfDay(hour: 12, minute: 30))
    ])
    try store.save(schedule: schedule)
    try store.saveSetting(key: "coaching_prompt", value: "Be direct")

    let session = ChatSession(title: "Today")
    let message = ChatMessage(sessionID: session.id, createdAt: now, role: .user, text: "What happened?")
    try store.save(chatSession: session)
    try store.save(chatMessage: message)

    let observation = ObservationMetadata(observedAt: now, appName: "Browser", appBundleID: "browser")
    let classification = ClassificationResult(
        state: .distracted,
        category: .video,
        confidence: 0.9,
        goalRelevance: 0,
        source: .model,
        reason: "Video"
    )
    let event = ActivityEvent(observation: observation, classification: classification)
    try store.save(activityEvent: event)
    let correction = ClassificationCorrection(
        activityEventID: event.id,
        originalState: event.state,
        originalCategory: event.category,
        correctedState: .onTask,
        correctedCategory: .work,
        note: "Work tutorial"
    )
    try store.save(correction: correction)

    let fetchedEpisode = try #require(store.fetchEpisodes().first)
    #expect(fetchedEpisode.id == episode.id)
    #expect(fetchedEpisode.category == episode.category)
    #expect(fetchedEpisode.highestInterventionStage == 2)
    #expect(fetchedEpisode.timeToReturnSeconds == 45)
    #expect(abs(try #require(fetchedEpisode.verifiedReturnAt).timeIntervalSince(try #require(episode.verifiedReturnAt))) < 0.001)
    #expect(fetchedEpisode.returnConfidence == 1)
    #expect(fetchedEpisode.outcome == .returnedToTask)
    let fetchedReturn = try #require(store.fetchReturnObservations(episodeID: episode.id).first)
    #expect(abs(fetchedReturn.observedAt.timeIntervalSince(returnObservation.observedAt)) < 0.001)
    #expect(fetchedReturn.state == returnObservation.state)
    #expect(fetchedReturn.category == returnObservation.category)
    let fetchedIntervention = try #require(store.fetchInterventions().first)
    #expect(fetchedIntervention.id == intervention.id)
    #expect(fetchedIntervention.episodeID == episode.id)
    #expect(fetchedIntervention.surface == .persistentNotification)
    #expect(try store.snapshot().episodes.map(\.id) == [episode.id])
    #expect(try store.snapshot().interventions.map(\.id) == [intervention.id])
    #expect(try store.fetchSchedule().windows.count == 2)
    #expect(try store.fetchSetting(key: "coaching_prompt", as: String.self) == "Be direct")
    #expect(try store.fetchChatSessions().map(\.id) == [session.id])
    let fetchedMessage = try #require(store.fetchChatMessages(sessionID: session.id).first)
    #expect(fetchedMessage.id == message.id)
    #expect(fetchedMessage.text == message.text)
    let fetchedCorrection = try #require(store.fetchCorrections(activityEventID: event.id).first)
    #expect(fetchedCorrection.id == correction.id)
    #expect(fetchedCorrection.originalState == .distracted)
    #expect(fetchedCorrection.correctedState == .onTask)
    let correctedEvent = try #require(store.fetchActivityEvents().first)
    #expect(correctedEvent.wasCorrected)
    #expect(correctedEvent.state == .onTask)
    #expect(correctedEvent.category == .work)

    let daily = DailySummary(localDate: "2026-07-18", baseScore: 60, scoreAdjustment: 9, finalScore: 69, adjustmentReason: "Test", summary: "A local summary")
    let weekly = WeeklySummary(weekStartDate: "2026-07-13", summary: "A local weekly summary")
    try store.save(dailySummary: daily)
    try store.save(weeklySummary: weekly)
    let maybeDaily = try store.fetchDailySummary(localDate: daily.localDate)
    let fetchedDaily = try #require(maybeDaily)
    #expect(fetchedDaily.scoreAdjustment == 5)
    #expect(fetchedDaily.summary == daily.summary)
    #expect(try store.fetchWeeklySummary(weekStartDate: weekly.weekStartDate)?.summary == weekly.summary)
}

@Test func sqliteStoreDeletesAllUserDataWithoutRemovingSchema() throws {
    let url = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
        .appendingPathComponent("bodydouble-\(UUID().uuidString).sqlite")
    let store = try SQLiteStore(url: url)
    let goal = try GoalContext(localDate: "2026-08-01", primaryGoal: "Ship")
    let rule = try Rule(type: .domainBlacklist, pattern: "example.com", matchMode: .exactOrSubdomain, category: .generalBrowsing)
    let session = ChatSession(title: "Delete me")
    try store.save(goal: goal)
    try store.save(rule: rule)
    try store.save(chatSession: session)
    try store.save(chatMessage: ChatMessage(sessionID: session.id, role: .user, text: "Hello"))
    try store.saveSetting(key: "coaching_prompt", value: "Direct")

    try store.deleteAllUserData()

    #expect(try store.fetchGoals().isEmpty)
    #expect(try store.fetchRules().isEmpty)
    #expect(try store.fetchChatSessions().isEmpty)
    #expect(try store.fetchSetting(key: "coaching_prompt", as: String.self) == nil)
    try store.save(goal: goal)
    #expect(try store.fetchGoals() == [goal])
}
