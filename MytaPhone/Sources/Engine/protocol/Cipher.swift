import CommonCrypto
import CryptoKit
import Foundation

/// Raised when a frame's MAC does not verify, or when its padding is invalid.
public struct AuthenticationException: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }

    public init(_ message: String) {
        self.message = message
    }
}

/// Which way round the 32-bit sequence number goes into the MAC counter.
public enum SeqEndian: Sendable {
    case little
    case big
}

/// AirShield per-frame cipher: AES-256-CBC plus HMAC-SHA256, encrypt-then-MAC (notes/67).
public enum AirShieldCipher {

    /// Truncated HMAC-SHA256.
    public static let TAG_SIZE: Int = 8

    /// AES block and CBC block.
    public static let BLOCK: Int = 16

    /// Modified PKCS#7: the pad byte is `pad_len + 0xC0`.
    public static let PAD_OFFSET: Int = 0xC0

    /// The constant 4-byte little-endian word ahead of the seq in the 8-byte MAC counter.
    public static let COUNTER_PREFIX: Int32 = 0x00000202

    /// Modified PKCS#7. An aligned input gets a whole block, so there is always a pad.
    public static func pad(_ data: Data) -> Data {
        let padLen = BLOCK - (data.count % BLOCK) // always 1..16, a full block when aligned
        let marker = UInt8((padLen + PAD_OFFSET) & 0xFF)
        return data + Data(repeating: marker, count: padLen)
    }

    public static func unpad(_ data: Data) throws -> Data {
        if data.isEmpty || data.count % BLOCK != 0 {
            throw AuthenticationException("ciphertext not block-aligned")
        }
        let last = Int(data[data.index(before: data.endIndex)])
        let padLen = (last + 0x40) & 0xFF // inverse of +0xC0
        if !(1...BLOCK).contains(padLen) || padLen > data.count {
            throw AuthenticationException("invalid padding length")
        }
        let start = data.endIndex - padLen
        for idx in start..<data.endIndex {
            if Int(data[idx]) != last {
                throw AuthenticationException("inconsistent padding bytes")
            }
        }
        return data.prefix(data.count - padLen)
    }

    static func aesCbc(key: Data, iv: Data, data: Data, encrypt: Bool) throws -> Data {
        let op = CCOperation(encrypt ? kCCEncrypt : kCCDecrypt)
        let outLength = data.count + kCCBlockSizeAES128
        var outData = Data(count: outLength)
        var numBytes = 0
        let status = outData.withUnsafeMutableBytes { outBytes in
            data.withUnsafeBytes { inBytes in
                iv.withUnsafeBytes { ivBytes in
                    key.withUnsafeBytes { keyBytes in
                        CCCrypt(
                            op,
                            CCAlgorithm(kCCAlgorithmAES),
                            CCOptions(0), // NoPadding
                            keyBytes.baseAddress,
                            key.count,
                            ivBytes.baseAddress,
                            inBytes.baseAddress,
                            data.count,
                            outBytes.baseAddress,
                            outLength,
                            &numBytes
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else {
            throw AuthenticationException("AES-CBC failed with status \(status)")
        }
        outData.removeSubrange(numBytes..<outData.count)
        return outData
    }

    static func seqBytes(_ seq: Int32, endian: SeqEndian) -> Data {
        var v = endian == .little ? seq.littleEndian : seq.bigEndian
        return withUnsafeBytes(of: &v) { Data($0) }
    }
}

/// Stateful per-channel cipher: `seal` for tx and `unseal` for rx on AirShield DATA frame bodies.
public final class FrameCrypto {
    private let aesKey: Data
    private let hmacKey: SymmetricKey
    private let hmacKeyData: Data
    private var txIv: Data
    private var rxIv: Data
    private var txSeq: Int32
    private var rxSeq: Int32
    private let seqEndian: SeqEndian
    private let chainIv: Bool
    private let counterPrefix: Int32

    public init(
        keys: SessionKeys,
        seqEndian: SeqEndian = .little,
        chainIv: Bool = true,
        counterPrefix: Int32 = AirShieldCipher.COUNTER_PREFIX,
        initTxSeq: Int32 = 0,
        initRxSeq: Int32 = 0
    ) {
        precondition(
            keys.aesKey.count == 32 && keys.hmacKey.count == 32 && keys.iv.count == AirShieldCipher.BLOCK,
            "bad key/iv sizes for AES-256-CBC + HMAC-SHA256"
        )
        self.aesKey = keys.aesKey
        self.hmacKeyData = keys.hmacKey
        self.hmacKey = SymmetricKey(data: keys.hmacKey)
        self.txIv = keys.iv
        self.rxIv = keys.iv
        self.seqEndian = seqEndian
        self.chainIv = chainIv
        self.counterPrefix = counterPrefix
        self.txSeq = initTxSeq
        self.rxSeq = initRxSeq
    }

    /// A relayed stream's cipher: the SAME AES-256 and HMAC-SHA256 keys, the seq RESET to 0, and the
    /// IV taken from this stream's current chained value.
    public func forkStream() -> FrameCrypto {
        let forked = FrameCrypto(
            keys: SessionKeys(aesKey: aesKey, hmacKey: hmacKeyData, iv: txIv),
            seqEndian: seqEndian,
            chainIv: chainIv,
            counterPrefix: counterPrefix,
            initTxSeq: 0,
            initRxSeq: 0
        )
        forked.txIv = txIv
        forked.rxIv = rxIv
        return forked
    }

    private func mac(seq: Int32, blockCount: Int, ciphertext: Data) -> Data {
        var prefix = counterPrefix.littleEndian
        var macInput = withUnsafeBytes(of: &prefix) { Data($0) }
        macInput.append(AirShieldCipher.seqBytes(seq, endian: seqEndian))
        macInput.append(UInt8(blockCount & 0xFF))
        macInput.append(ciphertext)
        let digest = HMAC<SHA256>.authenticationCode(for: macInput, using: hmacKey)
        return Data(digest).prefix(AirShieldCipher.TAG_SIZE)
    }

    public func seal(_ plaintext: Data) throws -> Data {
        let ciphertext = try AirShieldCipher.aesCbc(
            key: aesKey,
            iv: txIv,
            data: AirShieldCipher.pad(plaintext),
            encrypt: true
        )
        let blockCount = (ciphertext.count / AirShieldCipher.BLOCK) - 1
        precondition((0...0xFF).contains(blockCount), "plaintext too large for a single AirShield frame")
        let tag = mac(seq: txSeq, blockCount: blockCount, ciphertext: ciphertext)
        var frame = Data(capacity: AirShieldCipher.TAG_SIZE + 1 + ciphertext.count)
        frame.append(tag)
        frame.append(UInt8(blockCount))
        frame.append(ciphertext)
        if chainIv {
            txIv = ciphertext.suffix(AirShieldCipher.BLOCK)
        }
        txSeq &+= 1
        return frame
    }

    /// Verify and decrypt one DATA frame body.
    public func unseal(_ frame: Data, verifyUnpad: Bool = true) throws -> Data {
        if frame.count < AirShieldCipher.TAG_SIZE + 1 + AirShieldCipher.BLOCK {
            throw AuthenticationException("frame too short")
        }
        let s = frame.startIndex
        let tag = frame.subdata(in: s..<(s + AirShieldCipher.TAG_SIZE))
        let blockCount = Int(frame[s + AirShieldCipher.TAG_SIZE])
        let ciphertext = frame.subdata(in: (s + AirShieldCipher.TAG_SIZE + 1)..<frame.endIndex)
        if ciphertext.count != (blockCount + 1) * AirShieldCipher.BLOCK {
            throw AuthenticationException("ciphertext length != block_count")
        }
        let expected = mac(seq: rxSeq, blockCount: blockCount, ciphertext: ciphertext)
        if !constantTimeEqual(tag, expected) {
            throw AuthenticationException("MAC verification failed")
        }
        var plaintext = try AirShieldCipher.aesCbc(key: aesKey, iv: rxIv, data: ciphertext, encrypt: false)
        if verifyUnpad {
            plaintext = try AirShieldCipher.unpad(plaintext)
        }
        if chainIv {
            rxIv = ciphertext.suffix(AirShieldCipher.BLOCK)
        }
        rxSeq &+= 1
        return plaintext
    }

    private func constantTimeEqual(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for (x, y) in zip(a, b) {
            diff |= x ^ y
        }
        return diff == 0
    }
}
