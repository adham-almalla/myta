import CryptoKit
import Foundation

/// AirShield key schedule, live-confirmed 2026-06-11 (notes/67).
public enum Kdf {

    public static let AIRSHIELD_INFO = Data("AirShield".utf8)
    public static let HMAC_DERIVE_LABEL = Data("hmac_derive".utf8)

    /// Derive ONE direction's key set, in the live-confirmed construction.
    public static func deriveDirectionKeys(
        ecdhSecret: Data,
        nonce: Data,
        seed: Data,
        preambleIv: Data,
        info: Data = AIRSHIELD_INFO
    ) -> SessionKeys {
        precondition(ecdhSecret.count == 32, "ECDH secret must be 32 bytes, got \(ecdhSecret.count)")
        precondition(preambleIv.count == 16, "preamble IV must be 16 bytes, got \(preambleIv.count)")

        let aesSalt = sha256(nonce, seed)
        let hmacSalt = sha256(seed, nonce, HMAC_DERIVE_LABEL)
        let ikm = SymmetricKey(data: ecdhSecret)
        let aesKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: aesSalt, info: info, outputByteCount: 32)
        let hmacKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: ikm, salt: hmacSalt, info: info, outputByteCount: 32)
        return SessionKeys(
            aesKey: aesKey.withUnsafeBytes { Data($0) },
            hmacKey: hmacKey.withUnsafeBytes { Data($0) },
            iv: preambleIv
        )
    }

    private static func sha256(_ parts: Data...) -> Data {
        var hasher = SHA256()
        for part in parts { hasher.update(data: part) }
        return Data(hasher.finalize())
    }
}

/// One direction's key set: AES-256, HMAC-SHA256, and the initial CBC IV.
public struct SessionKeys: Equatable, Hashable, Sendable, CustomStringConvertible {
    /// 32 bytes.
    public let aesKey: Data
    /// 32 bytes.
    public let hmacKey: Data
    /// 16 bytes, the preamble nonce, which is this direction's initial CBC IV.
    public let iv: Data

    public init(aesKey: Data, hmacKey: Data, iv: Data) {
        self.aesKey = aesKey
        self.hmacKey = hmacKey
        self.iv = iv
    }

    public var description: String {
        "SessionKeys(aes=32B, hmac=32B, iv=\(iv.count)B)"
    }
}
