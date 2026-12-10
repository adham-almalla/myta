import Foundation

/// Reconnect, prove the key still works, and only then call it verified.
public protocol SessionProbe: Sendable {
    func runTrust() async throws -> Bool
    func readCanary() async throws -> Bool
    func credentialReceived() async throws -> Bool
}

public extension SessionProbe {
    func credentialReceived() async throws -> Bool { false }
}

public struct VerificationResult: Sendable {
    public let diagnosis: Diagnosis
    public let trustOk: Bool
    public let canaryAnswered: Bool
    public let bundle: IdentityBundle

    public init(diagnosis: Diagnosis, trustOk: Bool, canaryAnswered: Bool, bundle: IdentityBundle) {
        self.diagnosis = diagnosis
        self.trustOk = trustOk
        self.canaryAnswered = canaryAnswered
        self.bundle = bundle
    }
}

/// Check `bundle` against the glasses, and return it with its recorded state brought up to date.
public func verifyBundle(
    _ bundle: IdentityBundle,
    openSession: () async throws -> SessionProbe
) async throws -> VerificationResult {
    let trustOk: Bool
    let canaryAnswered: Bool
    let credentialReceived: Bool
    do {
        let probe = try await openSession()
        trustOk = try await probe.runTrust()
        canaryAnswered = try await probe.readCanary()
        credentialReceived = try await probe.credentialReceived()
    } catch is CancellationError {
        throw CancellationError()
    } catch {
        return VerificationResult(diagnosis: .linkDown, trustOk: false, canaryAnswered: false, bundle: bundle)
    }

    let verdict = diagnose(trustOk: trustOk, canaryAnswered: canaryAnswered, credentialReceived: credentialReceived)
    return VerificationResult(
        diagnosis: verdict,
        trustOk: trustOk,
        canaryAnswered: canaryAnswered,
        bundle: bundle.withState(stateAfter(previousState: bundle.state, diagnosis: verdict))
    )
}
