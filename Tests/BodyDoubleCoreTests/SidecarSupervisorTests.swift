import Testing
@testable import BodyDoubleCore

@Test func sidecarRestartPolicyUsesBoundedExponentialBackoff() {
    let policy = SidecarRestartPolicy(maximumRestarts: 3, initialDelay: 2, maximumDelay: 5)

    #expect(policy.maximumRestarts == 3)
    #expect(policy.delay(beforeRestart: 0) == 2)
    #expect(policy.delay(beforeRestart: 1) == 4)
    #expect(policy.delay(beforeRestart: 2) == 5)
    #expect(policy.delay(beforeRestart: 20) == 5)
}
