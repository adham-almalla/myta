import CryptoKit
import Foundation
import Security

/// The client proves it holds the owner key the glasses already know.

/// The secp256r1 group order (big-endian 32 bytes).
private let SECP256R1_ORDER: [UInt8] = [
    0xFF, 0xFF, 0xFF, 0xFF, 0x00, 0x00, 0x00, 0x00,
    0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xBC, 0xE6, 0xFA, 0xAD, 0xA7, 0x17, 0x9E, 0x84,
    0xF3, 0xB9, 0xCA, 0xC2, 0xFC, 0x63, 0x25, 0x51,
]

/// SECP256R1_ORDER >> 1 (big-endian 32 bytes).
private let HALF_ORDER: [UInt8] = [
    0x7F, 0xFF, 0xFF, 0xFF, 0x80, 0x00, 0x00, 0x00,
    0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
    0xDE, 0x73, 0x7D, 0x56, 0xD3, 0x8B, 0xCF, 0x42,
    0x79, 0xDC, 0xE5, 0x61, 0x7E, 0x31, 0x92, 0xA8,
]

private let TRUST_PUSH_TYPES: Set<Int> = [
    IdentityMsgType.enableTrustEc.rawValue,
    IdentityMsgType.enableTrust.rawValue,
]

public let TRUST_TIMEOUT_MILLIS: Int64 = 5_000

/// ENABLE_TRUST, message type 0x1000.
/// Signs `txChallenge` (a 32-byte SHA-256 digest) directly with ECDSA P-256 without hashing again.
public func buildEnableTrust(credentials: Credentials, txChallenge: Data) throws -> Data {
    precondition(txChallenge.count == 32, "the channel binding is a SHA-256 digest and must be 32 bytes, got \(txChallenge.count)")

    let key = credentials.appEcKey
    let attributes: [String: Any] = [
        kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
        kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        kSecAttrKeySizeInBits as String: 256,
    ]
    var error: Unmanaged<CFError>?
    guard let secKey = SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, &error) else {
        throw CredentialsException("failed to create SecKey for signing", cause: error?.takeRetainedValue())
    }
    guard let derSig = SecKeyCreateSignature(
        secKey,
        .ecdsaSignatureDigestX962SHA256,
        txChallenge as CFData,
        &error
    ) as Data? else {
        throw CredentialsException("ECDSA signing failed", cause: error?.takeRetainedValue())
    }
    return try enableTrustPayload(publicKey64: credentials.appPublicKey, derSignature: derSig)
}

/// The message body, given a DER signature.
func enableTrustPayload(publicKey64: Data, derSignature: Data) throws -> Data {
    let (r, s) = try decodeDerSignature(derSignature)
    let rFixed = try fixedWidth32(r)
    let sFixed = try fixedWidth32(s)
    let canonicalS = compareBigEndian(sFixed, HALF_ORDER) > 0 ? subtractBigEndian(SECP256R1_ORDER, sFixed) : sFixed
    let raw = rFixed + canonicalS
    let pubHash = Data(SHA256.hash(data: publicKey64))
    return Wire.fieldBytes(1, pubHash) +
        Wire.fieldBytes(2, Data(raw)) +
        Wire.fieldVarint(3, Int64(RESIGN_PROVISIONING_CAPABILITIES))
}

private func decodeDerSignature(_ der: Data) throws -> (Data, Data) {
    do {
        let sequence = DerReader(try DerReader(der).read(DerReader.SEQUENCE))
        let r = try sequence.readIntegerBytes()
        let s = try sequence.readIntegerBytes()
        return (r, s)
    } catch {
        throw CredentialsException("the signature is not in the expected format", cause: error)
    }
}

private func fixedWidth32(_ bytes: Data) throws -> [UInt8] {
    let arr = Array(bytes)
    if arr.count == 32 { return arr }
    if arr.count == 33 && arr[0] == 0 { return Array(arr.dropFirst()) }
    if arr.count < 32 { return [UInt8](repeating: 0, count: 32 - arr.count) + arr }
    throw CredentialsException("the signature does not fit a P-256 coordinate")
}

private func compareBigEndian(_ a: [UInt8], _ b: [UInt8]) -> Int {
    for (x, y) in zip(a, b) {
        if x != y { return x < y ? -1 : 1 }
    }
    return 0
}

private func subtractBigEndian(_ a: [UInt8], _ b: [UInt8]) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: 32)
    var borrow: Int = 0
    for i in (0..<32).reversed() {
        let diff = Int(a[i]) - Int(b[i]) - borrow
        if diff < 0 {
            out[i] = UInt8(diff + 256)
            borrow = 1
        } else {
            out[i] = UInt8(diff)
            borrow = 0
        }
    }
    return out
}

/// The svc36 exchange, filling `session`'s seam.
public final class IdentityTrustExchange: TrustExchange, @unchecked Sendable {
    private let timeoutMillis: Int64
    private let enableTrust: @Sendable (Data) throws -> Data

    public init(
        timeoutMillis: Int64 = TRUST_TIMEOUT_MILLIS,
        enableTrust: @escaping @Sendable (Data) throws -> Data
    ) {
        self.timeoutMillis = timeoutMillis
        self.enableTrust = enableTrust
    }

    public convenience init(
        credentials: Credentials,
        timeoutMillis: Int64 = TRUST_TIMEOUT_MILLIS
    ) {
        self.init(timeoutMillis: timeoutMillis) { challenge in
            try buildEnableTrust(credentials: credentials, txChallenge: challenge)
        }
    }

    public func run(connection: DataXConnection, binding: HandshakeBinding) async throws -> TrustResult {
        precondition(connection.hasReader, "the trust exchange bounds its wait and needs the session's reader")

        let ourChannel = connection.openChannel(serviceId: ServiceId.identity.rawValue)
        try await connection.send(
            ourChannel,
            payload: try enableTrust(binding.primary()),
            messageType: IdentityMsgType.enableTrust.rawValue,
            serviceId: ServiceId.identity.rawValue
        )
        let ourStatusChannel = DataXConnection.mirror(ourChannel)

        var txOk = false
        var rxOk = false
        var refusal: Int?
        var deferred: [DataXMessage] = []

        let deadline = Date().addingTimeInterval(Double(timeoutMillis) / 1000.0)
        defer { connection.pushback(deferred) }

        while !(txOk && rxOk) {
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 { break }

            let message: DataXMessage? = try await withThrowingTaskGroup(of: DataXMessage?.self) { group in
                group.addTask {
                    try await connection.receive()
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
                    return nil
                }
                let first = try await group.next() ?? nil
                group.cancelAll()
                return first
            }

            guard let message else { break }
            let info = message.info
            if info.flags.hasError && info.channelId == ourStatusChannel {
                if info.errorId == IdentityStatus.success.rawValue {
                    txOk = true
                } else {
                    refusal = info.errorId
                }
            } else if (info.channelId & 0x8000) != 0 &&
                info.serviceId == ServiceId.identity.rawValue &&
                TRUST_PUSH_TYPES.contains(info.messageType) {
                try await connection.sendStatus(
                    DataXConnection.mirror(info.channelId),
                    errorId: IdentityStatus.success.rawValue
                )
                rxOk = true
            } else {
                deferred.append(message)
            }
        }

        return TrustResult(txOk: txOk, rxOk: rxOk, refusal: refusal)
    }
}
