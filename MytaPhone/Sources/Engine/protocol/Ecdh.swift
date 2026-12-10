import CryptoKit
import Foundation

/// ECDH helpers on secp256r1, NIST P-256.
public enum Ecdh {

    private static let COORDINATE_BYTES = 32

    /// Generate an ephemeral secp256r1 key pair.
    public static func generateEphemeral() -> EphemeralKeyPair {
        let priv = P256.KeyAgreement.PrivateKey()
        return EphemeralKeyPair(privateKey: priv, publicKey64: priv.publicKey.rawRepresentation)
    }

    /// Rebuild a private key from its 32-byte big-endian scalar.
    public static func privateKeyFromScalar(_ scalar: Data) throws -> P256.KeyAgreement.PrivateKey {
        guard scalar.count == COORDINATE_BYTES else {
            throw ProtocolFormatException("private scalar must be \(COORDINATE_BYTES) bytes, got \(scalar.count)")
        }
        return try P256.KeyAgreement.PrivateKey(rawRepresentation: scalar)
    }

    /// Reconstruct a public key from 64 raw bytes of `x ‖ y`.
    public static func publicKeyFromRaw(_ peerPublic64: Data) throws -> P256.KeyAgreement.PublicKey {
        guard peerPublic64.count == 64 else {
            throw ProtocolFormatException("peer public key must be 64 bytes, got \(peerPublic64.count)")
        }
        return try P256.KeyAgreement.PublicKey(rawRepresentation: peerPublic64)
    }

    /// The wire form of a public key: 64 raw bytes of `x ‖ y`.
    public static func rawFromPublicKey(_ key: P256.KeyAgreement.PublicKey) -> Data {
        key.rawRepresentation
    }

    /// ECDH key agreement to a 32-byte shared secret, the raw X coordinate of the shared point.
    public static func computeSharedSecret(
        privateKey: P256.KeyAgreement.PrivateKey,
        peerPublic64: Data
    ) throws -> Data {
        let peer = try publicKeyFromRaw(peerPublic64)
        let secret = try privateKey.sharedSecretFromKeyAgreement(with: peer)
        return secret.withUnsafeBytes { Data($0) }
    }
}

/// An ephemeral key pair with its public half already in wire form.
public struct EphemeralKeyPair: Sendable {
    public let privateKey: P256.KeyAgreement.PrivateKey
    public let publicKey64: Data

    public init(privateKey: P256.KeyAgreement.PrivateKey, publicKey64: Data) {
        self.privateKey = privateKey
        self.publicKey64 = publicKey64
    }
}
