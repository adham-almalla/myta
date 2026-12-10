import Foundation

/// Why the services went quiet.
public enum Diagnosis: Sendable, Equatable {
    /// Trust completed and the canary answered. Nothing is wrong.
    case healthy
    /// The glasses answered, the canary or their own credential, and did not accept ours. They no longer know this key.
    case evicted
    /// Nothing answered. This says nothing about the key, because nothing was asked.
    case linkDown
    /// Trust reported success and the canary said nothing.
    case unknown
}

public func diagnose(trustOk: Bool, canaryAnswered: Bool, credentialReceived: Bool = false) -> Diagnosis {
    if !canaryAnswered {
        if !trustOk && credentialReceived { return .evicted }
        return !trustOk ? .linkDown : .unknown
    }
    return trustOk ? .healthy : .evicted
}

/// The bundle's recorded state after a check.
public func stateAfter(previousState: String, diagnosis: Diagnosis) -> String {
    switch diagnosis {
    case .healthy: return BundleState.VERIFIED
    case .evicted: return BundleState.EVICTED
    default: return previousState
    }
}
