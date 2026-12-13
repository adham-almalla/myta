import CryptoKit
import Foundation
import Compression

/// Change owner: make a key WE generated the glasses' owner. Port of provision/Provision.kt.

// notes/39: graph.meta.com does not resolve at all. The hardware tier is what issues receipts.
public let GRAPH_BASE = "https://graph.facebook-hardware.com"
private let PAIR_PROTOCOL_VERSION = "4"

public class ProvisioningError: Error, CustomStringConvertible, LocalizedError, @unchecked Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

/// 0x1042: the glasses already have an owner, and Meta's receipt names a different account.
public final class WrongOwnerError: ProvisioningError, @unchecked Sendable {
    public init() { super.init("These glasses belong to another Meta account") }
}

private func hwAppToken() throws -> String {
    guard !MetaTokens.hw.isEmpty else { throw ProvisioningError("This build has no Meta app token (HW).") }
    return MetaTokens.hw
}

/// An ownership receipt as carried over svc36: {1: signature, 2: JSON body}.
public struct Receipt: Sendable {
    public let signature: Data
    public let bodyJson: Data

    public func encode() -> Data { Wire.fieldBytes(1, signature) + Wire.fieldBytes(2, bodyJson) }

    public var info: [String: Any] { jsonObject(bodyJson) ?? [:] }

    public static func decode(_ data: Data) throws -> Receipt {
        let fields = try Wire.parse(data)
        return Receipt(signature: fields.bytes(1), bodyJson: fields.bytes(2))
    }
}

/// IdentityResponse fields 1 and 2.
public struct DeviceIdentity: Sendable {
    public let certDer: Data
    public let serial: String

    public static func decode(_ data: Data) throws -> DeviceIdentity {
        let fields = try Wire.parse(data)
        return DeviceIdentity(certDer: fields.bytes(1), serial: String(decoding: fields.bytes(2), as: UTF8.self))
    }
}

/// An owner key in the two forms the flow and the store need.
public struct OwnerKey: Sendable {
    public let pem: Data
    public let publicKey64: Data
}

/// A fresh EC P-256 owner key, PKCS#8 PEM as `save_owner_key` writes it.
public func generateOwnerKey() throws -> OwnerKey {
    let key = P256.Signing.PrivateKey()
    let body = key.derRepresentation.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
    let pem = Data("-----BEGIN PRIVATE KEY-----\n\(body)\n-----END PRIVATE KEY-----\n".utf8)
    return OwnerKey(pem: pem, publicKey64: publicKeyOf(try readPrivateKeyPem(pem)))
}

/// Load an existing owner key in the same shape `generateOwnerKey` returns.
public func ownerKeyFromPem(_ pem: Data) throws -> OwnerKey {
    OwnerKey(pem: pem, publicKey64: publicKeyOf(try readPrivateKeyPem(pem)))
}

/// Python's `json.dumps(value)` with its defaults (", " and ": ", ensure_ascii), for a flat dict of strings.
func pyJsonDumps(_ pairs: [(String, String)]) -> String {
    "{" + pairs.map { pyJsonString($0.0) + ": " + pyJsonString($0.1) }.joined(separator: ", ") + "}"
}

func pyJsonString(_ value: String) -> String {
    var out = "\""
    for unit in value.utf16 {
        switch unit {
        case 0x22: out += "\\\""
        case 0x5C: out += "\\\\"
        case 0x0A: out += "\\n"
        case 0x0D: out += "\\r"
        case 0x09: out += "\\t"
        case 0x08: out += "\\b"
        case 0x0C: out += "\\f"
        case 0x20...0x7E: out.append(Character(UnicodeScalar(UInt8(unit))))
        default: out += String(format: "\\u%04x", unit)
        }
    }
    return out + "\""
}

/// Python's `json.dumps` of any JSONSerialization value, in the key order JSONSerialization gives.
/// Only reached when the server sends the receipt body as an object rather than a string.
private func pyJsonDumpsAny(_ value: Any) -> String {
    switch value {
    case let s as String: return pyJsonString(s)
    case let n as NSNumber:
        if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
        return n.stringValue
    case let a as [Any]: return "[" + a.map(pyJsonDumpsAny).joined(separator: ", ") + "]"
    case let d as [String: Any]: return "{" + d.map { pyJsonString($0.key) + ": " + pyJsonDumpsAny($0.value) }.joined(separator: ", ") + "}"
    default: return "null"
    }
}

/// pair_request then pair.
public struct PairingBackend: Sendable {
    let token: String
    let universe: String
    let http: HttpPost

    public init(token: String, universe: String = "ar", http: HttpPost = URLSessionPost()) {
        self.token = token
        self.universe = universe
        self.http = http
    }

    private func common() throws -> [(String, String)] {
        [
            ("access_token", try hwAppToken()),
            ("user_access_token", token),
            ("user_token_universe", universe),
            ("pair_protocol_version", PAIR_PROTOCOL_VERSION),
        ]
    }

    private func post(_ method: String, _ fields: [(String, String)], receiptKey: String) async throws -> Receipt {
        // DIVERGENCE: the reference sets no user agent, so neither does this; URLSession sends its own.
        let reply = try await http.post("\(GRAPH_BASE)/\(method)", headers: [
            "Content-Type": "application/x-www-form-urlencoded",
            "Content-Encoding": "gzip",
        ], body: gzip(Data(pyUrlencode(fields).utf8)))
        if reply.status >= 400 {
            let detail = String(String(decoding: reply.body, as: UTF8.self).prefix(300))
            throw ProvisioningError("\(method): HTTP \(reply.status) \(detail)")
        }
        guard let payload = jsonObject(reply.body) else { throw ProvisioningError("\(method): response was not JSON") }
        if let error = payload["error"] {
            let message: String
            if let obj = error as? [String: Any], let m = obj["message"] { message = "\(m)" } else { message = "\(error)" }
            throw ProvisioningError("\(method): \(message)")
        }
        guard let value = payload[receiptKey] else { throw ProvisioningError("\(method): no \(receiptKey) in the response") }
        guard let signature = jsonText(payload, "receipt_signature") else {
            throw ProvisioningError("\(method): no receipt_signature in the response")
        }
        let body = (value as? String) ?? pyJsonDumpsAny(value)
        return Receipt(signature: lenientBase64(signature), bodyJson: Data(body.utf8))
    }

    public func pairRequest(certDer: Data, serial: String, deviceNonce: Data, appPubkey: Data) async throws -> Receipt {
        var fields = try common()
        fields.append(("device_cert", certDer.base64EncodedString()))
        fields.append(("serial_number", serial))
        fields.append(("additional_data", pyJsonDumps([
            ("device_nonce", deviceNonce.base64EncodedString()),
            ("app_pubkey", appPubkey.base64EncodedString()),
            ("secondary_cert", ""),
        ])))
        return try await post("pair_request", fields, receiptKey: "pending_ownership_receipt")
    }

    public func pair(devicePendingReceipt: Receipt) async throws -> Receipt {
        var fields = try common()
        fields.append(("device_pending_ownership_receipt", String(decoding: devicePendingReceipt.bodyJson, as: UTF8.self)))
        fields.append(("device_pending_ownership_receipt_signature", devicePendingReceipt.signature.base64EncodedString()))
        // ephemeral_pairing_flag is OMITTED for a normal pairing (notes_old/62).
        return try await post("pair", fields, receiptKey: "final_ownership_receipt")
    }
}

/// `b64decode` without validate=: characters outside the alphabet are discarded.
func lenientBase64(_ text: String) -> Data {
    let kept = text.filter { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/") }
    let padded = kept + String(repeating: "=", count: (4 - kept.count % 4) % 4)
    return Data(base64Encoded: padded) ?? Data()
}

/// A gzip member: header, raw deflate (Compression's ZLIB is raw RFC 1951), CRC-32 and size trailer.
func gzip(_ data: Data) -> Data {
    var out = Data([0x1F, 0x8B, 0x08, 0x00, 0, 0, 0, 0, 0x00, 0xFF])
    let capacity = data.count + 1024
    var dst = [UInt8](repeating: 0, count: capacity)
    let n = data.withUnsafeBytes { src in
        compression_encode_buffer(&dst, capacity, src.bindMemory(to: UInt8.self).baseAddress!, data.count, nil, COMPRESSION_ZLIB)
    }
    if n == 0 && !data.isEmpty {
        // Fall back to stored blocks, which every inflater accepts.
        var stored = Data()
        var i = 0
        repeat {
            let len = min(65535, data.count - i)
            let last: UInt8 = i + len >= data.count ? 1 : 0
            stored.append(last)
            stored.append(contentsOf: [UInt8(len & 0xFF), UInt8(len >> 8), UInt8(~len & 0xFF), UInt8((~len >> 8) & 0xFF)])
            stored.append(data[data.startIndex + i ..< data.startIndex + i + len])
            i += len
        } while i < data.count
        out.append(stored)
    } else if data.isEmpty {
        out.append(contentsOf: [0x03, 0x00])
    } else {
        out.append(contentsOf: dst[0..<n])
    }
    let crc = crc32(data)
    let size = UInt32(truncatingIfNeeded: data.count)
    for v in [crc, size] { out.append(contentsOf: [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8(v >> 24)]) }
    return out
}

private let crcTable: [UInt32] = (0..<256).map { i in
    var c = UInt32(i)
    for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1 }
    return c
}

func crc32(_ data: Data) -> UInt32 {
    var c: UInt32 = 0xFFFFFFFF
    for b in data { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
    return c ^ 0xFFFFFFFF
}

/// The steps a setup reports as it reaches each one, for the person watching it.
public enum ProvisionStep: String, Sendable {
    case token, connect, secureLink, identity, skipChallenge, pairRequest, startChangeOwner, pair, finishChangeOwner
}

/// The six svc36 steps, over an open DataX connection.
public final class ProvisioningFlow: @unchecked Sendable {
    private let connection: DataXConnection
    private let backend: PairingBackend
    private let appPubkey: Data
    private let timeoutMillis: Int64
    private let onStep: @Sendable (ProvisionStep) -> Void
    private let channel: Int
    private let transport: Transport?
    private var first = true

    public init(connection: DataXConnection, backend: PairingBackend, appPubkey: Data, timeoutMillis: Int64 = 20_000,
                transport: Transport? = nil, onStep: @escaping @Sendable (ProvisionStep) -> Void = { _ in }) {
        self.transport = transport
        self.connection = connection
        self.backend = backend
        self.appPubkey = appPubkey
        self.timeoutMillis = timeoutMillis
        self.onStep = onStep
        self.channel = connection.openChannel(serviceId: ServiceId.identity.rawValue)
    }

    private func send(_ type: IdentityMsgType, _ payload: Data = Data()) async throws {
        // A peer names a channel's service only on that channel's first message.
        try await connection.send(channel, payload: payload, messageType: type.rawValue,
                                  serviceId: first ? ServiceId.identity.rawValue : nil)
        first = false
    }

    /// Wait for one message type, bounded. DataXConnection.receive ignores task cancellation, so the bound is a
    /// watchdog that closes the link, which fails the pending receive.
    private func await(_ type: IdentityMsgType) async throws -> Data {
        let mirror = DataXConnection.mirror(channel)
        let expired = SettledFlag()
        let transport = self.transport
        let watchdog = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeoutMillis) * 1_000_000)
            if !Task.isCancelled, expired.claim() { transport?.close() }
        }
        defer { watchdog.cancel() }
        do {
            while true {
                let message = try await connection.receive()
                if message.info.messageType == type.rawValue { return message.payload }
                if message.info.flags.hasError && message.info.channelId == mirror {
                    if message.info.errorId == IdentityStatus.invalidUserId.rawValue { throw WrongOwnerError() }
                    throw ProvisioningError(String(format: "glasses answered status 0x%04x while awaiting ", message.info.errorId) + "\(type)")
                }
            }
        } catch let error as ProvisioningError {
            throw error
        } catch {
            if !expired.claim() { throw ProvisioningError("timed out awaiting \(type)") }
            throw error
        }
    }

    public func run() async throws -> Receipt {
        onStep(.identity)
        try await send(.identityRequest)
        let identity = try DeviceIdentity.decode(try await self.await(.identityResponse))

        onStep(.skipChallenge)
        try await send(.skipChallenge)
        let nonce = try Wire.parse(try await self.await(.skipChallengeAck)).bytes(1)

        onStep(.pairRequest)
        let pending = try await backend.pairRequest(certDer: identity.certDer, serial: identity.serial, deviceNonce: nonce, appPubkey: appPubkey)

        onStep(.startChangeOwner)
        try await send(.startChangeOwnerReq, pending.encode())
        let devicePending = try Receipt.decode(try await self.await(.startChangeOwnerResp))

        onStep(.pair)
        let final = try await backend.pair(devicePendingReceipt: devicePending)

        onStep(.finishChangeOwner)
        try await send(.finishChangeOwnerReq, final.encode())
        _ = try await self.await(.finishChangeOwnerResp)
        return final
    }
}

/// What one provisioning connection produced.
public struct ProvisioningResult: Sendable {
    public let serial: String
    public let userId: String
    /// DIVERGENCE: the reference returns the path it wrote. The key itself comes back here.
    public let keyPem: Data
    public let reusedKey: Bool
}

/// Run change owner over `transport` and return the key it installed. Port of ProvisionSession.kt.
public func provision(
    transport: Transport,
    source: TokenSource,
    existingKeyPem: Data? = nil,
    timeoutMillis: Int64 = 20_000,
    onStep: @escaping @Sendable (ProvisionStep) -> Void = { _ in }
) async throws -> ProvisioningResult {
    let key = try existingKeyPem.map(ownerKeyFromPem) ?? generateOwnerKey()
    onStep(.token)
    let token = try await source.get()
    let backend = PairingBackend(token: token.value, universe: token.universe)

    onStep(.connect)
    try await transport.connect()
    let final: Receipt
    do {
        onStep(.secureLink)
        let link = SecureLink(transport: transport)
        try await handshakeWithDeadline(transport) { try await link.open() }
        let connection = DataXConnection(link: link, registry: ChannelRegistry())
        let reader = connection.startReader()
        defer {
            // Close first: a read blocked on the socket does not answer cancellation.
            transport.close()
            reader.cancel()
        }
        final = try await ProvisioningFlow(connection: connection, backend: backend, appPubkey: key.publicKey64,
                                           timeoutMillis: timeoutMillis, transport: transport, onStep: onStep).run()
    } catch {
        transport.close()
        throw error
    }
    let info = final.info
    return ProvisioningResult(serial: jsonText(info, "serial") ?? "", userId: jsonText(info, "user_id") ?? "",
                              keyPem: key.pem, reusedKey: existingKeyPem != nil)
}

private func handshakeWithDeadline(_ transport: Transport, _ body: @escaping @Sendable () async throws -> Void) async throws {
    // One flag decides whether the body or the watchdog finished first, so a link that just came up is never closed.
    let settled = SettledFlag()
    let watchdog = Task {
        try? await Task.sleep(nanoseconds: UInt64(GlassesSession.LINK_SETUP_READ_TIMEOUT_MILLIS) * 1_000_000)
        if !Task.isCancelled, settled.claim() { transport.close() }
    }
    defer { watchdog.cancel() }
    do {
        try await body()
        _ = settled.claim()
    } catch {
        if !(error is CancellationError), !settled.claim() {
            throw ProvisioningError("the glasses stopped answering during link setup")
        }
        throw error
    }
}

private final class SettledFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func claim() -> Bool { lock.withLock { if done { return false }; done = true; return true } }
}
