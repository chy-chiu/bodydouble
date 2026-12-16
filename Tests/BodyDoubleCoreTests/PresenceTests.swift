import Foundation
import Testing
@testable import BodyDoubleCore

@Test func cameraSightingsKeepAReaderPresent() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    var tracker = PresenceTracker()
    #expect(!tracker.shouldCheck(rawIdle: 30, now: now))
    #expect(tracker.shouldCheck(rawIdle: 61, now: now))
    tracker.record(visible: true, now: now)
    #expect(!tracker.shouldCheck(rawIdle: 70, now: now.addingTimeInterval(5)))
    // Ten minutes without input, but seen 5 s ago: present.
    #expect(tracker.effectiveIdle(rawIdle: 600, now: now.addingTimeInterval(5)) == 5)
    // Not seen since: idle counts from the last sighting.
    tracker.record(visible: false, now: now.addingTimeInterval(20))
    #expect(tracker.effectiveIdle(rawIdle: 900, now: now.addingTimeInterval(300)) == 300)
    // Input after the sighting wins.
    #expect(tracker.effectiveIdle(rawIdle: 10, now: now.addingTimeInterval(300)) == 10)
    // No camera picture: raw idle time.
    var blind = PresenceTracker()
    blind.record(visible: nil, now: now)
    #expect(blind.effectiveIdle(rawIdle: 400, now: now) == 400)
}
