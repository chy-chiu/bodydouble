import Foundation
import Testing
@testable import BodyDoubleCore

@Test func returnVerificationRequiresTwelveOfFifteenOnTaskMinutes() {
    let start = Date()
    let observations = (0..<15).map { index in
        ReturnObservation(
            observedAt: start.addingTimeInterval(Double(index) * 60),
            state: index < 12 ? .onTask : .uncertain,
            category: .work
        )
    }

    let result = ReturnVerifier.verify(observations: observations, interventionAt: start)

    #expect(result.successful)
    #expect(result.onTaskIntervals == 12)
    #expect(result.returnConfidence == 1)
    #expect(result.timeToInitialReturnSeconds == 0)
}

@Test func returnVerificationStartsFifteenMinuteWindowAtInitialReturn() {
    let intervention = Date()
    let returnStart = intervention.addingTimeInterval(4 * 60)
    let observations = (0..<15).map { index in
        ReturnObservation(
            observedAt: returnStart.addingTimeInterval(Double(index) * 60),
            state: index < 12 ? .onTask : .uncertain,
            category: .work
        )
    }

    let result = ReturnVerifier.verify(observations: observations, interventionAt: intervention)

    #expect(result.successful)
    #expect(result.initialReturnAt == returnStart)
    #expect(result.timeToInitialReturnSeconds == 240.0)
    #expect(result.verifiedReturnAt == returnStart.addingTimeInterval(15 * 60))
}

@Test func returnBeginningAfterFiveMinutesIsNotSuccessful() {
    let intervention = Date()
    let returnStart = intervention.addingTimeInterval(6 * 60)
    let observations = (0..<15).map { index in
        ReturnObservation(
            observedAt: returnStart.addingTimeInterval(Double(index) * 60),
            state: .onTask,
            category: .work
        )
    }

    let result = ReturnVerifier.verify(observations: observations, interventionAt: intervention)

    #expect(!result.successful)
    #expect(result.initialReturnAt == nil)
}

@Test func hardDistractionPreventsSuccessfulReturn() {
    let start = Date()
    var observations = (0..<15).map { index in
        ReturnObservation(
            observedAt: start.addingTimeInterval(Double(index) * 60),
            state: .onTask,
            category: .work
        )
    }
    observations[8] = ReturnObservation(
        observedAt: start.addingTimeInterval(8 * 60),
        state: .distracted,
        category: .game
    )

    let result = ReturnVerifier.verify(observations: observations, interventionAt: start)

    #expect(!result.successful)
    #expect(result.hardDistractionSeen)
}

@Test func returnVerificationCountsMinuteBucketsRatherThanRawSamples() {
    let start = Date()
    let duplicateSamples = (0..<30).map { index in
        ReturnObservation(
            observedAt: start.addingTimeInterval(Double(index) * 2),
            state: .onTask,
            category: .work
        )
    }

    let result = ReturnVerifier.verify(observations: duplicateSamples, interventionAt: start)

    #expect(!result.successful)
    #expect(result.onTaskIntervals == 1)
}

@Test func productivityScoreExcludesIdlePauseAndUnmonitoredByConstruction() {
    let score = ProductivityScorer.score(
        onTaskMinutes: 60,
        productiveOffTaskMinutes: 30,
        distractedMinutes: 30,
        goalCompletionPercentage: 50,
        requestedAdjustment: -8,
        reason: "Adjustment should be clamped."
    )

    #expect(score.activityScore == 60)
    #expect(score.baseScore == 57)
    #expect(score.adjustment == -5)
    #expect(score.finalScore == 52)
}

@Test func noProductivityScoreWhenDenominatorIsZero() {
    let score = ProductivityScorer.score(
        onTaskMinutes: 0,
        productiveOffTaskMinutes: 0,
        distractedMinutes: 0,
        goalCompletionPercentage: 100
    )

    #expect(score.finalScore == nil)
}
