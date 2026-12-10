import Foundation

/// Which direction of the svc36 trust exchange succeeded.
public struct TrustResult: Sendable, CustomStringConvertible {
    public let txOk: Bool
    public let rxOk: Bool
    /// The status the glasses answered our credential with, when it was not SUCCESS. Nil when they said nothing.
    public let refusal: Int?

    public var complete: Bool { txOk && rxOk }

    public init(txOk: Bool, rxOk: Bool, refusal: Int? = nil) {
        self.txOk = txOk
        self.rxOk = rxOk
        self.refusal = refusal
    }

    public var description: String {
        "TrustResult(txOk=\(txOk), rxOk=\(rxOk), refusal=\(String(describing: refusal)))"
    }
}

/// The svc36 exchange the session runs between the handshake and EndLinkSetup.
public protocol TrustExchange: Sendable {
    func run(connection: DataXConnection, binding: HandshakeBinding) async throws -> TrustResult
}
