import CryptoKit
import Foundation

/// Reconnect channel-binding, the "TX/RX challenge", cracked 2026-06-13 (notes/76).
public struct HandshakeBinding: Equatable, Hashable, Sendable, CustomStringConvertible {
    /// 16 bytes.
    public let myChallenge: Data
    /// 16 bytes.
    public let glChallenge: Data
    /// 32 bytes.
    public let mySeed: Data
    /// 32 bytes.
    public let glSeed: Data
    /// 64 raw bytes of `x ‖ y`, our ephemeral.
    public let myPub: Data
    /// 64 raw bytes of `x ‖ y`, the glasses' EnableEncryption pubkey.
    public let glPub: Data
    /// 64 raw bytes of `x ‖ y`, the glasses' RequestEncryption pubkey.
    public let glReqPub: Data
    public let ecdhSecret: Data

    public init(
        myChallenge: Data,
        glChallenge: Data,
        mySeed: Data,
        glSeed: Data,
        myPub: Data = Data(),
        glPub: Data = Data(),
        glReqPub: Data = Data(),
        ecdhSecret: Data = Data()
    ) {
        self.myChallenge = myChallenge
        self.glChallenge = glChallenge
        self.mySeed = mySeed
        self.glSeed = glSeed
        self.myPub = myPub
        self.glPub = glPub
        self.glReqPub = glReqPub
        self.ecdhSecret = ecdhSecret
    }

    /// The TX-cipher builder's `getTxChallenge`: the peer's challenge with the
    /// peer's RequestEncryption pubkey, and our seed with our pubkey.
    public func primary() -> Data {
        Self.twoLevel(glChallenge, mySeed, glReqPub, myPub)
    }

    private func tx(_ c: Data, _ s: Data) -> Data {
        Self.twoLevel(c, s, glPub, myPub)
    }

    private func rx(_ c: Data, _ s: Data) -> Data {
        Self.twoLevel(c, s, myPub, glPub)
    }

    /// Exhaustive over the oracle-proven input set.
    public func candidates() -> [Candidate] {
        let myc = myChallenge
        let glc = glChallenge
        let mys = mySeed
        let gls = glSeed
        return [
            Candidate(name: "tx(glc,gls)", value: tx(glc, gls)),
            Candidate(name: "tx(myc,gls)", value: tx(myc, gls)),
            Candidate(name: "rx(glc,mys)", value: rx(glc, mys)),
            Candidate(name: "rx(myc,mys)", value: rx(myc, mys)),
            Candidate(name: "rx(glc,gls)", value: rx(glc, gls)),
            Candidate(name: "rx(myc,gls)", value: rx(myc, gls)),
            Candidate(name: "tx(myc,mys)", value: tx(myc, mys)),
            Candidate(name: "tx(glc,mys)", value: tx(glc, mys)),
        ]
    }

    public var description: String {
        "HandshakeBinding(myPub=\(myPub.count)B, glPub=\(glPub.count)B)"
    }

    private static func twoLevel(_ challenge: Data, _ seed: Data, _ remPub: Data, _ myPub: Data) -> Data {
        sha(sha(challenge, remPub), sha(seed, myPub))
    }

    private static func sha(_ parts: Data...) -> Data {
        var hasher = SHA256()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }
}

/// One candidate channel binding, with the name the reference gives it.
public struct Candidate: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let name: String
    public let value: Data

    public init(name: String, value: Data) {
        self.name = name
        self.value = value
    }

    public var description: String { "Candidate(\(name))" }
}
