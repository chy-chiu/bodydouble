import Foundation

public enum InferenceFreshnessPolicy {
    public static func isFresh(
        requestedObservation: ObservationMetadata,
        currentObservation: ObservationMetadata?,
        receivedAt: Date = Date(),
        maximumAge: TimeInterval = 45
    ) -> Bool {
        guard receivedAt.timeIntervalSince(requestedObservation.observedAt) <= maximumAge,
              let currentObservation else { return false }
        guard requestedObservation.appBundleID == currentObservation.appBundleID,
              requestedObservation.processID == currentObservation.processID else { return false }

        if let requestedTabID = requestedObservation.browserTabID {
            guard currentObservation.browserTabID == requestedTabID else { return false }
            if let requestedDomain = requestedObservation.domain?.lowercased(),
               currentObservation.domain?.lowercased() != requestedDomain { return false }
        }
        return true
    }
}
