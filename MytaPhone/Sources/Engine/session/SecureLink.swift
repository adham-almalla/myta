import Foundation

/// Where a handshake's random material comes from. Injectable so a test can pin it.
public protocol RandomSource: Sendable {
    func nextBytes(_ count: Int) -> Data
}

public struct SecureRandomSource: RandomSource {
    public init() {}

    public func nextBytes(_ count: Int) -> Data {
        var bytes = Data(count: count)
        bytes.withUnsafeMutableBytes { ptr in
            guard let base = ptr.baseAddress else { return }
            _ = SecRandomCopyBytes(kSecRandomDefault, count, base)
        }
        return bytes
    }
}

/// The handshake did not complete.
public struct HandshakeException: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }

    public init(_ message: String) {
        self.message = message
    }
}

/// SecureLink: the AirShield handshake plus the per-direction frame cipher.
public final class SecureLink: PlaintextLink, @unchecked Sendable {
    private let transport: Transport
    private let random: RandomSource
    private let newUuid: @Sendable () -> Data
    private let ephemeral: @Sendable () -> EphemeralKeyPair

    private let txLock = AsyncMutex()
    private let stateLock = NSLock()

    private var txCrypto: FrameCrypto?
    private var rxCrypto: FrameCrypto?
    private var pending: [Data] = []

    /// Channel binding material for a future re-sign. Nil until `open` succeeds.
    public private(set) var binding: HandshakeBinding?

    /// The code of the last skipped COMMAND frame.
    public private(set) var lastCommand: Int?

    private static let LINK_SETUP_CHANNEL = 0x8001
    private static let ENABLE_CHANNEL = 0x0001
    private static let HANDSHAKE_READS = 8

    public init(
        transport: Transport,
        random: RandomSource = SecureRandomSource(),
        newUuid: @escaping @Sendable () -> Data = { LinkUuid.random() },
        ephemeral: @escaping @Sendable () -> EphemeralKeyPair = { Ecdh.generateEphemeral() }
    ) {
        self.transport = transport
        self.random = random
        self.newUuid = newUuid
        self.ephemeral = ephemeral
    }

    /// Run the AirShield handshake and install the per-direction frame ciphers.
    public func open() async throws {
        let keyPair = ephemeral()
        let myPublic = keyPair.publicKey64
        let myChallenge = random.nextBytes(16)
        let mySeed = random.nextBytes(32)
        let myIv = random.nextBytes(16)
        let seqBytes = random.nextBytes(4)
        let s = seqBytes.startIndex
        let mySeq: Int64 =
            Int64(seqBytes[s]) |
            (Int64(seqBytes[s + 1]) << 8) |
            (Int64(seqBytes[s + 2]) << 16) |
            (Int64(seqBytes[s + 3]) << 24)

        try await sendLinkSetup(
            channelId: Self.LINK_SETUP_CHANNEL,
            messageType: .requestEncryption,
            protobuf: RequestEncryption(publicKey: myPublic, challenge: myChallenge).encode()
        )
        // Send our EnableEncryption IMMEDIATELY.
        try await sendLinkSetup(
            channelId: Self.ENABLE_CHANNEL,
            messageType: .enableEncryption,
            protobuf: EnableEncryption(publicKey: myPublic, seed: mySeed, iv: myIv, base: mySeq).encode()
        )

        var peerRequest: RequestEncryption?
        var peerEnable: EnableEncryption?
        for _ in 0..<Self.HANDSHAKE_READS {
            let sdu = try await transport.receive()
            if let first = sdu.first, (Int(first) & Framing.TYPE_MASK) == FrameType.data.rawValue {
                stateLock.withLock { pending.append(sdu) }
                continue
            }
            let info = try Header.parse(sdu)
            let payload = sdu.subdata(in: (sdu.startIndex + info.headerLen)..<sdu.endIndex)
            switch info.messageType {
            case LinkSetupMsgType.requestEncryption.rawValue:
                peerRequest = try RequestEncryption.decode(payload)
            case LinkSetupMsgType.enableEncryption.rawValue:
                peerEnable = try EnableEncryption.decode(payload)
            default:
                break
            }
            if peerRequest != nil && peerEnable != nil { break }
        }

        guard let request = peerRequest, let enable = peerEnable else {
            throw HandshakeException("handshake: missing RequestEncryption / EnableEncryption from peer")
        }

        let secret = try Ecdh.computeSharedSecret(privateKey: keyPair.privateKey, peerPublic64: enable.publicKey)

        let b = HandshakeBinding(
            myChallenge: myChallenge,
            glChallenge: request.challenge,
            mySeed: mySeed,
            glSeed: enable.seed,
            myPub: myPublic,
            glPub: enable.publicKey,
            glReqPub: request.publicKey,
            ecdhSecret: secret
        )

        let rxKeys = Kdf.deriveDirectionKeys(
            ecdhSecret: secret,
            nonce: myChallenge,
            seed: enable.seed,
            preambleIv: enable.iv
        )
        let txKeys = Kdf.deriveDirectionKeys(
            ecdhSecret: secret,
            nonce: request.challenge,
            seed: mySeed,
            preambleIv: myIv
        )
        let rx = FrameCrypto(keys: rxKeys, initRxSeq: Int32(truncatingIfNeeded: enable.base))
        let tx = FrameCrypto(keys: txKeys, initTxSeq: Int32(truncatingIfNeeded: mySeq))

        stateLock.withLock {
            self.binding = b
            self.rxCrypto = rx
            self.txCrypto = tx
        }
    }

    /// Send EndLinkSetup as the first encrypted DATA frame.
    public func finishLinkSetup(asMain: Int = 1) async throws {
        guard stateLock.withLock({ txCrypto != nil }) else {
            throw HandshakeException("link not open")
        }
        let scopeUuid = newUuid()
        let leaseUuid = newUuid()
        precondition(
            LinkUuid.isValid(scopeUuid) && LinkUuid.isValid(leaseUuid),
            "an EndLinkSetup uuid would fail the firmware's v4 check"
        )
        let body = Wire.fieldVarint(1, Int64(asMain)) +
            Wire.fieldBytes(2, scopeUuid) +
            Wire.fieldBytes(3, leaseUuid)
        let sdu = Header.build(
            channelId: Self.LINK_SETUP_CHANNEL,
            dataLen: body.count,
            serviceId: nil,
            messageType: LinkSetupMsgType.endLinkSetup.rawValue
        ) + body
        try await sealAndSend(sdu)
    }

    public func send(_ plaintext: Data) async throws {
        guard stateLock.withLock({ txCrypto != nil }) else {
            throw HandshakeException("link not open")
        }
        try await sealAndSend(plaintext)
    }

    /// The next DATA frame's plaintext.
    public func receive() async throws -> Data {
        guard let crypto = stateLock.withLock({ rxCrypto }) else {
            throw HandshakeException("link not open")
        }
        while true {
            let queued: Data? = stateLock.withLock {
                pending.isEmpty ? nil : pending.removeFirst()
            }
            let sdu: Data
            if let queued {
                sdu = queued
            } else {
                sdu = try await transport.receive()
            }
            let frame = try Framing.unpack(sdu)
            if frame.type == FrameType.data.rawValue {
                return try crypto.unseal(frame.body, verifyUnpad: false)
            }
            if let cmd = frame.body.first {
                stateLock.withLock { lastCommand = Int(cmd) }
            }
        }
    }

    private func sendLinkSetup(
        channelId: Int,
        messageType: LinkSetupMsgType,
        protobuf: Data
    ) async throws {
        let serviceId: Int? = messageType == .requestEncryption ? ServiceId.linkSetup.rawValue : nil
        let sdu = Header.build(
            channelId: channelId,
            dataLen: protobuf.count,
            serviceId: serviceId,
            messageType: messageType.rawValue
        ) + protobuf
        try await txLock.withLock {
            try await transport.send(sdu)
        }
    }

    private func sealAndSend(_ plaintext: Data) async throws {
        try await txLock.withLock {
            guard let crypto = stateLock.withLock({ txCrypto }) else {
                throw HandshakeException("link not open")
            }
            let sealed = try crypto.seal(plaintext)
            let frame = Framing.pack(frameType: .data, streamId: 0, body: sealed)
            try await transport.send(frame)
        }
    }
}

/// Simple cooperative async mutex.
public actor AsyncMutex {
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public init() {}

    public func withLock<T>(_ body: () async throws -> T) async rethrows -> T {
        await acquire()
        defer { release() }
        return try await body()
    }

    private func acquire() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { cont in
            waiters.append(cont)
        }
    }

    private func release() {
        if waiters.isEmpty {
            locked = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}
