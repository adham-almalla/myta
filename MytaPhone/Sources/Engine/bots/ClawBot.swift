import CryptoKit
import Foundation

// OpenClaw's gateway: JSON frames over one WebSocket, by its published protocol 4. A client proves itself with an Ed25519
// key over the gateway's nonce, and the owner's setup code pairs that key once. Ported from Visor's agents/ClawLink.kt.

/// What `openclaw qr` shows: where the gateway is, and the token that pairs one device.
public struct ClawCode: Sendable {
    public let urls: [String]
    let token: String
    let expiresAt: Int64

    /// Reads the code as text or from its QR code; nil when it's something else.
    public init?(_ text: String) {
        var t = text.filter { !$0.isWhitespace }
        if let r = t.range(of: "://") { t = String(t[r.upperBound...]) }
        guard let last = t.matches(of: #/[A-Za-z0-9_+/=-]{40,}/#).last, let d = base64UrlDecode(String(last.output)), let o = botObject(d) else { return nil }
        var seen = Set<String>()
        urls = ((o["urls"] as? [String] ?? []) + [o.text("url")]).filter { ($0.hasPrefix("ws://") || $0.hasPrefix("wss://")) && seen.insert($0).inserted }
        token = o.text("bootstrapToken"); expiresAt = o.whole("expiresAtMs")
        if urls.isEmpty || token.isEmpty { return nil }
    }
}

/// The gateway refused a call, with its own code.
struct ClawRefused: Error { let code: String, detail: String, message: String, requestId: String, retryMs: Int64 }

struct ClawIdentity: Sendable {
    let seed: Data
    static let os = "ios", version = "1.0"
    private static let scopes = ["operator.approvals", "operator.read", "operator.write"] // never operator.admin

    func connect(_ challenge: JSON, token: String, bootstrap: Bool) throws -> JSON {
        let key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed), pub = key.publicKey.rawRepresentation
        let id = SHA256.hash(data: pub).map { String(format: "%02x", $0) }.joined()
        let nonce = challenge.text("nonce"), at = challenge.whole("ts")
        guard !nonce.isEmpty else { throw BotError(.notAnAgent, "no nonce") }
        let signed = ["v3", id, "gateway-client", "ui", "operator", Self.scopes.joined(separator: ","), String(at), token, nonce, Self.os, "phone"].joined(separator: "|")
        return [
            "minProtocol": 4, "maxProtocol": 4,
            "client": ["id": "gateway-client", "displayName": "Myta", "version": Self.version, "platform": Self.os, "deviceFamily": "phone", "mode": "ui"],
            "role": "operator", "scopes": Self.scopes,
            // Without it the gateway takes the run for one nobody watches, and denies what needs approval.
            "caps": ["approvals"],
            "auth": [bootstrap ? "bootstrapToken" : "token": token],
            "locale": "en-US", "userAgent": "Myta/\(Self.version)",
            "device": ["id": id, "publicKey": base64Url(pub), "signature": base64Url(try key.signature(for: Data(signed.utf8))), "signedAt": at, "nonce": nonce] as JSON,
        ]
    }
}

/// One open socket to a gateway.
final class ClawSocket: @unchecked Sendable {
    private let hello = Promise<Data>()
    private let lock = NSLock()
    private var calls: [String: Promise<Data>] = [:]
    private var next = 0
    private var socket: BotSocket?
    private var up = false
    var alive: Bool { lock.withLock { up } }

    /// Payloads cross as JSON bytes: `{"v": …}`.
    private static func wrap(_ v: Any?) -> Data { botJson(["v": v ?? NSNull()]) }

    init(_ url: String, _ identity: ClawIdentity, token: String, bootstrap: Bool, event: @escaping (String, JSON) -> Void = { _, _ in }) throws {
        socket = try BotSocket(url, heard: { [weak self] s, m in
            guard let self else { return }
            var raw = Data()
            switch m { case .string(let t): raw = Data(t.utf8); case .data(let d): raw = d; @unknown default: return }
            guard let f = botObject(raw) else { return }
            switch f.text("type") {
            case "event":
                let payload = f.object("payload") ?? [:]
                guard f.text("event") == "connect.challenge" else { return event(f.text("event"), payload) }
                do {
                    let p = try identity.connect(payload, token: token, bootstrap: bootstrap)
                    s.send(.string(String(decoding: botJson(["type": "req", "id": "connect", "method": "connect", "params": p]), as: UTF8.self)))
                } catch { self.hello.finish(.failure(error)) }
            case "res":
                let id = f.text("id")
                let waiting: Promise<Data>? = id == "connect" ? self.hello : self.lock.withLock { self.calls[id] }
                if f.yes("ok") {
                    if id == "connect" { self.lock.withLock { self.up = true } }
                    waiting?.finish(.success(Self.wrap(f["payload"])))
                } else {
                    let e = f.object("error") ?? [:], d = e.object("details") ?? [:]
                    waiting?.finish(.failure(ClawRefused(code: e.text("code"), detail: d.text("code"), message: String(e.text("message").prefix(300)), requestId: d.text("requestId"),
                                                         retryMs: e["retryAfterMs"] != nil ? e.whole("retryAfterMs") : d.whole("retryAfterMs"))))
                }
            default: break
            }
        }, ended: { [weak self] e, _ in
            guard let self else { return }
            let open = self.lock.withLock { () -> [Promise<Data>] in self.up = false; return Array(self.calls.values) }
            self.hello.finish(.failure(e))
            open.forEach { $0.finish(.failure(e)) }
        })
    }

    private static func unwrap(_ d: Data) -> Any? { botObject(d)?["v"] }

    /// Connects and proves who this is; the gateway's greeting.
    func open() async throws -> JSON {
        socket?.start()
        do {
            guard let d = try await hello.value(within: 20) else { throw BotError(.unreachable, "the gateway did not greet") }
            return Self.unwrap(d) as? JSON ?? [:]
        } catch { close(); throw error }
    }

    @discardableResult
    func call(_ method: String, _ params: JSON, wait: Double = 20) async throws -> Any? {
        let p = Promise<Data>()
        let id: String = try lock.withLock {
            guard up else { throw BotError(.unreachable, "the connection is gone") }
            next += 1; calls["m\(next)"] = p; return "m\(next)"
        }
        defer { lock.withLock { _ = calls.removeValue(forKey: id) } }
        socket?.send(.string(String(decoding: botJson(["type": "req", "id": id, "method": method, "params": params]), as: UTF8.self)))
        guard let d = try await p.value(within: wait) else { throw BotError(.unreachable, "no reply to \(method)") }
        return Self.unwrap(d)
    }

    func close() { socket?.close(); socket = nil }
}

private func clawError(_ e: Error) -> Error {
    guard let r = e as? ClawRefused else { return e }
    if r.detail == "AUTH_BOOTSTRAP_TOKEN_INVALID" { return BotError(.expired, r.message) }
    if ["AUTH", "DEVICE", "PAIRING"].contains(where: r.detail.hasPrefix) || r.code == "NOT_PAIRED" { return BotError(.refused, r.message) }
    return BotError(r.code == "UNAVAILABLE" ? .unreachable : .failed, r.message)
}

/// The person's OpenClaw. A question goes into its main conversation, the one its other apps share.
public final class ClawBot: BotLink, @unchecked Sendable {
    private let c: BotConfig, events: BotEvents
    private let identity: ClawIdentity
    private let opening = Turnstile()
    private let lock = NSLock()
    private var socket: ClawSocket?
    private var runs: [String: Promise<String>] = [:]
    private var closing: Task<Void, Never>?

    init(_ c: BotConfig, _ events: BotEvents) {
        self.c = c; self.events = events
        identity = ClawIdentity(seed: Data(base64Encoded: c.seed) ?? Data())
    }

    // MARK: Pairing

    /// Pairs this phone with the OpenClaw whose setup code was pasted or scanned. `approve` hears the command its owner has to run.
    public static func pair(_ text: String, approve: @escaping @Sendable (String) -> Void) async throws -> BotConfig {
        guard let code = ClawCode(text) else { throw BotError(.notACode, "no setup code") }
        if code.expiresAt > 0, code.expiresAt < Int64(Date().timeIntervalSince1970 * 1000) { throw BotError(.expired, "the code ran out") }
        let seed = randomBytes(32), me = ClawIdentity(seed: seed)
        var last: Error = BotError(.unreachable, "no address")
        for url in code.urls {
            do {
                try secured(url)
                var c = BotConfig(kind: .openclaw)
                c.url = url; c.seed = seed.base64EncodedString()
                c.secret = try await token(url, me, code.token, approve)
                return c
            } catch {
                last = error
                guard let b = error as? BotError, b.why == .unreachable || b.why == .notSecure else { throw error }
            }
        }
        throw last
    }

    private static func token(_ url: String, _ me: ClawIdentity, _ bootstrap: String, _ approve: @Sendable (String) -> Void) async throws -> String {
        let until = Date().addingTimeInterval(300)
        while true {
            let s = try ClawSocket(url, me, token: bootstrap, bootstrap: true)
            defer { s.close() }
            do {
                let t = try await s.open().object("auth")?.text("deviceToken") ?? ""
                guard !t.isEmpty else { throw BotError(.refused, "it gave no token") }
                return t
            } catch let e as ClawRefused {
                guard e.detail == "PAIRING_REQUIRED", Date() < until else { throw clawError(e) }
                approve("openclaw devices approve \(e.requestId)".trimmingCharacters(in: .whitespaces))
            }
            try await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }

    // MARK: Asking

    private func connected() async throws -> ClawSocket {
        try await opening.run { [self] in
            if let s = lock.withLock({ socket }), s.alive { return s }
            do {
                try secured(c.url)
                let s = try ClawSocket(c.url, identity, token: c.secret, bootstrap: false) { [weak self] in self?.hear($0, $1) }
                _ = try await s.open()
                lock.withLock { socket = s }
                try await s.call("sessions.messages.subscribe", ["key": "main"])
                for kind in ["exec", "plugin"] {
                    if let open = try? await s.call("\(kind).approval.list", [:]) as? [Any] {
                        open.compactMap { $0 as? JSON }.compactMap { approval(kind, $0) }.forEach(events.asks)
                    }
                }
                return s
            } catch { throw clawError(error) }
        }
    }

    public func check() async throws { _ = try await connected(); rest() }

    public func ask(_ text: String, past: [Exchange]) async throws -> String {
        let id = UUID().uuidString.lowercased(), run = Promise<String>()
        lock.withLock { runs[id] = run; closing?.cancel() }
        defer { lock.withLock { _ = runs.removeValue(forKey: id) }; rest() }
        let params: JSON = ["sessionKey": "main", "message": "\(BotWords.agent)\n\n\(text)", "idempotencyKey": id]
        var sent = false, lost = Date.distantFuture
        while true {
            do {
                let now = try await connected()
                lost = .distantFuture
                // The same id never runs twice: sent again after a lost connection it tells how the run stands.
                let reply = try await now.call("chat.send", params, wait: 60) as? JSON
                sent = true
                if reply?.text("status") == "ok" { return try await finished(now, id) }
                while true {
                    if let answer = try await run.value(within: 2) { return answer }
                    if !now.alive { break }
                }
            } catch let e as ClawRefused {
                guard e.retryMs > 0 else { throw clawError(e) }
                try await Task.sleep(nanoseconds: UInt64(min(e.retryMs, 300_000)) * 1_000_000)
            } catch let e as BotError {
                guard sent, e.why == .unreachable else { throw e }
                if lost == .distantFuture { lost = Date() }
                if Date().timeIntervalSince(lost) > 300 { throw e }
                try await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    /// The answer of a run that ended while the connection was down.
    private func finished(_ now: ClawSocket, _ id: String) async throws -> String {
        let rows = (try await now.call("chat.history", ["sessionKey": "main", "limit": 20]) as? JSON)?.list("messages") ?? []
        if let asked = rows.lastIndex(where: { $0.text("idempotencyKey") == "\(id):user" }) {
            let after = rows[(asked + 1)...].prefix { $0.text("role") != "user" }.filter { $0.text("role") == "assistant" }
            if let words = after.map({ ApiBot.messageWords($0) }).last(where: { !$0.isEmpty }) { return words }
        }
        throw BotError(.failed, "the answer is not in the conversation")
    }

    private func hear(_ name: String, _ p: JSON) {
        switch name {
        case "chat":
            guard let run = lock.withLock({ runs[p.text("runId")] }) else { return }
            switch p.text("state") {
            case "final":
                let words = p.object("message").map { ApiBot.messageWords($0) } ?? ""
                run.finish(words.isEmpty ? .failure(BotError(.failed, "it answered without words")) : .success(words))
            case "error": run.finish(.failure(BotError(.failed, String(p.text("errorMessage").prefix(200)))))
            case "aborted": run.finish(.failure(BotError(.failed, "it was stopped")))
            default: break
            }
        case "exec.approval.requested": approval("exec", p).map(events.asks)
        case "plugin.approval.requested": approval("plugin", p).map(events.asks)
        case "exec.approval.resolved", "plugin.approval.resolved": events.settled(p.text("id"))
        default: break
        }
    }

    private func approval(_ type: String, _ o: JSON) -> BotApproval? {
        guard let r = o.object("request") else { return nil }
        // Approvals of the owner's other conversations are asked there.
        let session = r.text("sessionKey")
        if !session.isEmpty, !session.hasSuffix(":main") { return nil }
        let what = r.text("command").isEmpty ? [r.text("title"), r.text("description")].filter { !$0.isEmpty }.joined(separator: "\n") : r.text("command")
        guard !what.isEmpty else { return nil }
        return BotApproval(id: o.text("id"), kind: .openclaw, what: what, type: type, run: r.text("runId"), expiresAt: o.whole("expiresAtMs"))
    }

    public func resolve(_ a: BotApproval, allow: Bool) async throws {
        do { try await connected().call("\(a.type).approval.resolve", ["id": a.id, "decision": allow ? "allow-once" : "deny"]) } catch { throw clawError(error) }
        rest()
    }

    /// The connection closes once nothing was asked for a while.
    private func rest() {
        let t = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 180_000_000_000)
            guard !Task.isCancelled, let self, self.lock.withLock({ self.runs.isEmpty }) else { return }
            self.close()
        }
        lock.withLock { closing?.cancel(); closing = t }
    }

    public func close() { lock.withLock { () -> ClawSocket? in defer { socket = nil }; return socket }?.close() }
}
