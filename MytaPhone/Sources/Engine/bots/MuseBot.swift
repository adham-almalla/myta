import CryptoKit
import Foundation

// Muse, on the machine Meta keeps for the person's account: Noise XX over a WebSocket, and HTTP requests in protobuf inside
// it, as Meta's Muse Gadget SDK does. Ported from Visor's muse package, without the gadget's commands.

/// One direction of a Noise session: AES-256-GCM, the nonce a counter.
struct NoiseCipher {
    private let key: SymmetricKey
    private var count: UInt64 = 0
    init(_ key: Data) { self.key = SymmetricKey(data: key) }

    private func nonce() -> AES.GCM.Nonce {
        try! AES.GCM.Nonce(data: Data(count: 4) + withUnsafeBytes(of: count.bigEndian) { Data($0) })
    }
    mutating func seal(_ plain: Data, _ ad: Data = Data()) throws -> Data {
        let b = try AES.GCM.seal(plain, using: key, nonce: nonce(), authenticating: ad)
        count += 1
        return b.ciphertext + b.tag
    }
    mutating func open(_ sealed: Data, _ ad: Data = Data()) throws -> Data {
        guard sealed.count >= 16 else { throw BotError(.failed, "a sealed message of \(sealed.count) bytes") }
        let plain = try AES.GCM.open(.init(nonce: nonce(), ciphertext: sealed.dropLast(16), tag: sealed.suffix(16)), using: key, authenticating: ad)
        count += 1
        return plain
    }
}

/// Noise_XX_25519_AESGCM_SHA256 from the initiator's side, with no prologue and empty payloads.
struct NoiseHandshake {
    private var h: Data, ck: Data
    private var cipher: NoiseCipher?
    private let ephemeral = Curve25519.KeyAgreement.PrivateKey()

    init() {
        h = Data("Noise_XX_25519_AESGCM_SHA256".utf8); h.append(Data(count: 32 - h.count))
        ck = h
        mix(Data())
    }
    private mutating func mix(_ d: Data) { h = Data(SHA256.hash(data: h + d)) }
    private func expand(_ secret: Data) -> (Data, Data) {
        func mac(_ k: Data, _ d: Data) -> Data { Data(HMAC<SHA256>.authenticationCode(for: d, using: SymmetricKey(data: k))) }
        let prk = mac(ck, secret), first = mac(prk, Data([1]))
        return (first, mac(prk, first + Data([2])))
    }
    private mutating func mixKey(_ mine: Curve25519.KeyAgreement.PrivateKey, _ theirs: Data) throws {
        let s = try mine.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: theirs)).withUnsafeBytes { Data($0) }
        let (next, key) = expand(s)
        ck = next; cipher = NoiseCipher(key)
    }
    private mutating func seal(_ plain: Data) throws -> Data {
        let out = try cipher?.seal(plain, h) ?? plain
        mix(out)
        return out
    }
    private mutating func open(_ sealed: Data) throws -> Data {
        guard cipher != nil else { throw BotError(.failed, "no key yet") }
        let out = try cipher!.open(sealed, h)
        mix(sealed)
        return out
    }
    mutating func first() throws -> Data {
        let mine = ephemeral.publicKey.rawRepresentation
        mix(mine)
        return mine + (try seal(Data()))
    }
    /// The answer to the other side's message, and the ciphers to send and to receive with.
    mutating func finish(_ message: Data) throws -> (Data, NoiseCipher, NoiseCipher) {
        let second = Data(message)
        guard second.count >= 96 else { throw BotError(.failed, "Muse's handshake is \(second.count) bytes") }
        let theirs = second.subdata(in: 0..<32)
        mix(theirs)
        try mixKey(ephemeral, theirs)
        let theirStatic = try open(second.subdata(in: 32..<80))
        try mixKey(ephemeral, theirStatic)
        _ = try open(second.subdata(in: 80..<second.count))
        // The token at the upgrade already says who this is, so the static key is a new one each time.
        let mine = Curve25519.KeyAgreement.PrivateKey()
        let sealed = try seal(mine.publicKey.rawRepresentation)
        try mixKey(mine, theirs)
        let third = sealed + (try seal(Data()))
        let (send, receive) = expand(Data())
        return (third, NoiseCipher(send), NoiseCipher(receive))
    }
}

/// What came back on one request's stream. `status` is 0 except in the frame with the answer's head.
struct MuseFrame { let stream: Int64; let status: Int; let data: Data; let ends: Bool; var reset: String? }

/// The frames of the requests, sealed on the way out and put together on the way in.
struct MuseTransport {
    private var sending: NoiseCipher, receiving: NoiseCipher
    private var last: Int64 = 0
    private var parts: [Int64: (total: Int, chunks: [Int: Data])] = [:]
    static let maxChunk = 65_489

    init(_ s: NoiseCipher, _ r: NoiseCipher) { sending = s; receiving = r }

    private static func text(_ n: Int, _ s: String) -> Data { Wire.fieldBytes(n, Data(s.utf8)) }

    mutating func request(_ verb: String, _ path: String, _ headers: [String: String], _ body: Data, ends: Bool, gadget: Bool) throws -> (Int64, [Data]) {
        last += 1
        var r = Self.text(1, verb) + Self.text(2, path)
        for (k, v) in headers { r += Wire.fieldBytes(3, Self.text(1, k) + Self.text(2, v)) }
        if !body.isEmpty { r += Wire.fieldBytes(4, body) }
        if ends { r += Wire.fieldVarint(5, 1) }
        return (last, try seal(last, 2, r, gadget))
    }
    mutating func more(_ stream: Int64, _ data: Data, ends: Bool, gadget: Bool) throws -> [Data] {
        try seal(stream, 4, Wire.fieldBytes(1, data) + (ends ? Wire.fieldVarint(2, 1) : Data()), gadget)
    }
    mutating func cancel(_ stream: Int64) throws -> [Data] {
        try seal(stream, 5, Wire.fieldVarint(1, 1) + Self.text(2, "consumer closed"), false)
    }
    private mutating func seal(_ stream: Int64, _ field: Int, _ message: Data, _ gadget: Bool) throws -> [Data] {
        let envelope = (gadget ? Wire.fieldVarint(1, 6) : Data()) + Wire.fieldBytes(2, Wire.fieldVarint(1, stream) + Wire.fieldBytes(field, message))
        let id = Int64.random(in: 1...Int64.max)
        let total = (envelope.count + Self.maxChunk - 1) / Self.maxChunk
        return try (0..<total).map { i in
            let chunk = envelope.subdata(in: i * Self.maxChunk..<min(envelope.count, (i + 1) * Self.maxChunk))
            return try sending.seal(Wire.fieldVarint(1, id) + (i > 0 ? Wire.fieldVarint(2, Int64(i)) : Data()) + Wire.fieldVarint(3, Int64(total)) + Wire.fieldBytes(4, chunk))
        }
    }
    /// The frame that `sealed` completes; nil while there is more of it to come.
    mutating func open(_ sealed: Data) throws -> MuseFrame? {
        let c = try Wire.parse(try receiving.open(sealed))
        guard let whole = try join(c.varint(1), Int(c.varint(2)), c.has(3) ? Int(c.varint(3)) : 1, c.bytes(4)) else { return nil }
        let f = try Wire.parse(try Wire.parse(whole).bytes(1)), s = f.varint(1)
        if f.has(3) { let r = try Wire.parse(f.bytes(3)); return MuseFrame(stream: s, status: Int(r.varint(1)), data: r.bytes(3), ends: r.varint(4) != 0) }
        if f.has(4) { let d = try Wire.parse(f.bytes(4)); return MuseFrame(stream: s, status: 0, data: d.bytes(1), ends: d.varint(2) != 0) }
        if f.has(5) {
            let r = try Wire.parse(f.bytes(5)), why = String(decoding: r.bytes(2), as: UTF8.self)
            return MuseFrame(stream: s, status: 0, data: Data(), ends: true, reset: why.isEmpty ? "code \(r.varint(1))" : why)
        }
        return nil
    }
    private mutating func join(_ id: Int64, _ index: Int, _ total: Int, _ data: Data) throws -> Data? {
        if total == 1 { return data }
        guard 2...256 ~= total, 0..<total ~= index, parts[id] != nil || parts.count < 16, parts[id]?.total ?? total == total else { throw BotError(.failed, "chunk \(index) of \(total)") }
        parts[id, default: (total, [:])].chunks[index] = data
        guard let m = parts[id], m.chunks.count == total else { return nil }
        parts[id] = nil
        return (0..<total).reduce(into: Data()) { $0 += m.chunks[$1]! }
    }
}

/// Muse's edge refused the connection with this HTTP status.
struct MuseRefused: Error { let status: Int }

/// One connection to a person's Muse, registered there as the gadget `node`. Requests share it, each on its own stream.
final class MuseSession: @unchecked Sendable {
    private final class Stream {
        let frame: (MuseFrame) -> Void, fail: (Error) -> Void
        init(_ frame: @escaping (MuseFrame) -> Void, _ fail: @escaping (Error) -> Void) { self.frame = frame; self.fail = fail }
    }
    private let lock = NSRecursiveLock()
    private let node: String
    private var streams: [Int64: Stream] = [:]
    private var handshake: NoiseHandshake? = NoiseHandshake()
    private var transport: MuseTransport?
    private var socket: BotSocket?
    private let ready = Promise<Bool>(), registered = Promise<Bool>()
    private var control: Int64 = 0
    private var up = true
    private let removed: @Sendable () -> Void
    var alive: Bool { lock.withLock { up } }
    private static let limit = 4 << 20

    init(_ url: String, token: String, node: String, removed: @escaping @Sendable () -> Void) throws {
        self.node = node; self.removed = removed
        socket = try BotSocket(url, headers: ["Authorization": "Bearer \(token)"], opened: { [weak self] s in
            guard let self, let first = self.lock.withLock({ try? self.handshake?.first() }) else { return }
            s.send(.data(first))
        }, heard: { [weak self] s, m in
            guard let self, case .data(let d) = m else { return }
            do { try self.hear(s, d) } catch { self.end(BotError(.failed, "Muse sent something unreadable")) }
        }, ended: { [weak self] e, status in self?.end(status.map { MuseRefused(status: $0) } ?? e) })
    }

    private func hear(_ s: BotSocket, _ d: Data) throws {
        let shook = try lock.withLock { () -> Bool in
            guard var shake = handshake, transport == nil else { return false }
            let (third, send, receive) = try shake.finish(d)
            handshake = nil
            transport = MuseTransport(send, receive)
            s.send(.data(third))
            return true
        }
        if shook { return ready.finish(.success(true)) }
        let (stream, frame) = try lock.withLock { () -> (Stream?, MuseFrame?) in
            guard let f = try transport?.open(d) else { return (nil, nil) }
            return (f.ends ? streams.removeValue(forKey: f.stream) : streams[f.stream], f)
        }
        if let frame { stream?.frame(frame) }
    }

    func open() async throws {
        socket?.start()
        do {
            guard try await ready.value(within: 20) != nil else { throw BotError(.unreachable, "Muse did not answer") }
            try register()
            guard try await registered.value(within: 20) != nil else { throw BotError(.unreachable, "Muse did not register Myta") }
        } catch { close(); throw error }
    }

    private func register() throws {
        var rest = Data()
        let id = try start("POST", "/api/gadget/control", [:], Data(), ends: false, gadget: true, Stream({ [weak self] f in
            guard let self else { return }
            if f.status != 0, !(200..<300).contains(f.status) { return self.end(MuseRefused(status: f.status)) }
            rest += f.data
            while rest.count >= 4 {
                let size = rest.prefix(4).enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
                if size > Self.limit { return self.end(BotError(.failed, "a message of Muse's is too long")) }
                if rest.count < 4 + size { break }
                let m = botObject(rest.subdata(in: rest.startIndex + 4..<rest.startIndex + 4 + size))
                rest = Data(rest.dropFirst(4 + size))
                if let m { self.control(m) }
            }
            if f.ends { self.end(BotError(.unreachable, "Muse closed the connection")) }
        }, { _ in }))
        lock.withLock { control = id }
        // One of the platforms the SDK registers with; Muse knows no phone here.
        try tell(["type": "req", "id": "myta-register", "method": "link.register", "params": [
            "node_id": node, "display_name": "Myta", "platform": "linux", "version": "1.0.0", "device_family": "gadget", "model_id": "myta-glasses",
            "metadata": ["model_name": "Myta, for Meta glasses"], "is_wakeup_supported": false, "commands_v2": JSON()] as JSON])
    }

    private func control(_ m: JSON) {
        if m.text("id") == "myta-register", m.text("method").isEmpty {
            if m["ok"] as? Bool == false || !(m["error"] == nil || m["error"] is NSNull) { return end(BotError(.failed, "Muse did not register Myta")) }
            registered.finish(.success(true))
        } else if ["link.unpaired", "node.unpaired"].contains(m.text("event")) {
            removed()
            end(BotError(.signIn, "Myta was removed in the Muse app"))
        } else if m.text("method") == "link.invoke" {
            try? tell(["method": "link.result", "id": m["id"] ?? "", "ok": false, "error": "this gadget runs no commands"])
        }
    }

    private func tell(_ o: JSON) throws {
        let json = botJson(o)
        try lock.withLock {
            guard up, transport != nil else { throw BotError(.unreachable, "the connection to Muse closed") }
            put(try transport!.more(control, withUnsafeBytes(of: UInt32(json.count).littleEndian) { Data($0) } + json, ends: false, gadget: true))
        }
    }

    // Under the lock: frames go out in the order they were sealed in, or Muse cannot open them.
    private func put(_ frames: [Data]) { frames.forEach { socket?.send(.data($0)) } }

    private func start(_ verb: String, _ path: String, _ headers: [String: String], _ body: Data, ends: Bool, gadget: Bool, _ stream: Stream) throws -> Int64 {
        try lock.withLock {
            guard up, transport != nil else { throw BotError(.unreachable, "the connection to Muse closed") }
            let (id, frames) = try transport!.request(verb, path, headers, body, ends: ends, gadget: gadget)
            streams[id] = stream
            put(frames)
            return id
        }
    }

    private func drop(_ id: Int64) {
        lock.withLock { if streams.removeValue(forKey: id) != nil, up, let f = try? transport?.cancel(id) { put(f) } }
    }

    private func headers(_ accept: String) -> [String: String] {
        ["Content-Type": "application/json", "Accept": accept, "x-request-id": UUID().uuidString.lowercased(), "x-app-id": "musegadget"]
    }

    /// One request with a JSON answer: the HTTP status and the body.
    func call(_ verb: String, _ path: String, _ body: JSON?, gadget: Bool = false) async throws -> (Int, Data) {
        let done = Promise<(Int, Data)>()
        var status = 0, all = Data()
        let id = try start(verb, path, headers("application/json"), body.map { botJson($0) } ?? Data(), ends: true, gadget: gadget, Stream({ f in
            if let r = f.reset { return done.finish(.failure(BotError(.failed, "Muse dropped the request: \(r)"))) }
            if f.status != 0 { status = f.status }
            all += f.data
            if all.count > Self.limit { return done.finish(.failure(BotError(.failed, "Muse's answer is too long"))) }
            if f.ends { done.finish(.success((status, all))) }
        }, { done.finish(.failure($0)) }))
        defer { drop(id) }
        guard let r = try await done.value(within: 60) else { throw BotError(.unreachable, "Muse did not answer") }
        return r
    }

    /// The events of the chat from now on, one JSON object each; nil when Muse has no such chat yet.
    func follow(_ chat: String) async throws -> (events: AsyncThrowingStream<Data, Error>, stop: @Sendable () -> Void)? {
        let head = Promise<Int>()
        var into: AsyncThrowingStream<Data, Error>.Continuation!
        let events = AsyncThrowingStream<Data, Error> { into = $0 }
        let out = into!
        var rest = Data()
        func line(_ d: Data) { if let o = botObject(d), o.text("type") == "event" { out.yield(d) } }
        let id = try start("POST", "/chat/subscribe", headers("application/x-ndjson"), botJson(["session_id": chat]), ends: true, gadget: false, Stream({ f in
            if let r = f.reset {
                let e = BotError(.unreachable, "Muse closed the chat: \(r)")
                head.finish(.failure(e)); return out.finish(throwing: e)
            }
            if f.status != 0 { head.finish(.success(f.status)) }
            rest += f.data
            while let n = rest.firstIndex(of: 10) { line(Data(rest[rest.startIndex..<n])); rest = Data(rest[(n + 1)...]) }
            if rest.count > Self.limit { rest = Data() }
            if f.ends { line(rest); out.finish() }
        }, { head.finish(.failure($0)); out.finish(throwing: $0) }))
        let stop: @Sendable () -> Void = { [weak self] in self?.drop(id); out.finish() }
        do {
            guard let status = try await head.value(within: 20) else { throw BotError(.unreachable, "Muse did not open the chat") }
            if (200..<300).contains(status) { return (events, stop) }
            stop()
            if status == 404 { return nil }
            throw BotError(.failed, "Muse did not open the chat: HTTP \(status)")
        } catch { stop(); throw error }
    }

    func close() { end(BotError(.unreachable, "the connection to Muse closed")) }

    private func end(_ e: Error) {
        let (open, s) = lock.withLock { () -> ([Stream], BotSocket?) in
            defer { up = false; streams = [:]; socket = nil }
            return (Array(streams.values), socket)
        }
        ready.finish(.failure(e)); registered.finish(.failure(e))
        open.forEach { $0.fail(e) }
        s?.close()
    }
}

/// One question to Muse, followed through the events of its chat: the SDK's MuseTurn. Times are in seconds.
struct MuseTurn {
    private struct Reply { var text = ""; var done = false }
    private let asked: Set<String>, chat: String
    private var order: [String] = [], replies: [String: Reply] = [:], others = Set<String>()
    // The answer follows the question's own row, until another question's.
    private var ours: Bool
    private var busy = false, finished = false, changed: Double
    private var lastRow = Int64.min, lastLive = Int64.min
    private static let idle: Set = ["", "idle", "online"], over: Set = ["completed", "failed", "errored", "cancelled", "canceled"]

    init(ack: JSON, chat: String, fresh: Bool, now: Double) throws {
        let r = ack.object("result") ?? ack
        asked = Set([r.text("message_id"), r.text("reply_to_message_id")].filter { !$0.isEmpty })
        guard !asked.isEmpty else { throw BotError(.failed, "Muse did not take the question") }
        self.chat = chat; ours = fresh; changed = now
    }

    var text: String { order.compactMap { replies[$0]?.text.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: "\n\n") }

    /// Muse is done: it said so, or every reply is whole and it has been quiet for a while.
    func answered(_ now: Double) -> Bool {
        if busy || replies.values.contains(where: { !$0.done }) { return false }
        let quiet = now - changed
        return text.isEmpty ? finished && quiet >= (replies.isEmpty ? 3 : 1) : finished || quiet >= 3
    }

    /// A message is one whether its row or a live event names it.
    private static func bare(_ id: String) -> String { id.hasPrefix("assistant-msg-") ? String(id.dropFirst(14)) : id }
    private static func first(_ all: String...) -> String { all.first { !$0.isEmpty } ?? "" }

    mutating func hear(_ e: JSON, _ now: Double) {
        guard let p = e.object("payload") else { return }
        let name = e.text("event")
        if name.isEmpty || repeated(e, name) { return }
        let place = Self.first(p.text("session_id"), e.text("session_id"))
        if !place.isEmpty, place != chat { return }
        let id = Self.first(p.text("message_id"), e.text("message_id"), p.text("id"))
        if name == "message.user" { ours = asked.contains(id); return }
        let parent = Self.first(p.text("reply_to_message_id"), p.text("parent_message_id"))
        if !ours, !asked.contains(parent), replies[Self.bare(id)] == nil, replies[Self.bare(parent)] == nil { return }
        switch name {
        case "agent.status", "task.status": status(name, p, parent, now)
        case "delta.message_start", "delta.text_append", "delta.message_done", "message.assistant": message(name, p, Self.bare(id), parent, now)
        default: break
        }
    }

    // The chat's rows and its live events are numbered apart.
    private mutating func repeated(_ e: JSON, _ name: String) -> Bool {
        guard let seq = (e["seq"] as? NSNumber)?.int64Value else { return false }
        if name == "message.user" || name == "message.assistant" {
            if seq <= lastRow { return true }
            lastRow = seq
        } else {
            if seq <= lastLive { return true }
            lastLive = seq
        }
        return false
    }

    private mutating func status(_ name: String, _ p: JSON, _ parent: String, _ now: Double) {
        if !parent.isEmpty, !asked.contains(parent), replies[Self.bare(parent)] == nil { return }
        let status = p["status"] as? String, activity = p["activity_code"] as? String
        if name == "task.status", let status { finished = Self.over.contains(status) }
        if let s = activity ?? status { busy = !Self.idle.contains(s) && !Self.over.contains(s) }
        if name == "task.status", finished { busy = false }
        changed = now
    }

    private mutating func message(_ name: String, _ p: JSON, _ id: String, _ parent: String, _ now: Double) {
        if id.isEmpty || p.text("role") == "user" { return }
        let from = parent.isEmpty || Self.bare(parent) == id ? "" : parent
        if !parent.isEmpty, from.isEmpty, replies[id] == nil { return }
        if !from.isEmpty, !asked.contains(from), replies[Self.bare(from)] == nil {
            if replies[id] == nil { others.insert(id) }
            return
        }
        if others.contains(id) { return }
        if replies[id] == nil { order.append(id) }
        var r = replies[id] ?? Reply()
        changed = now
        if name == "delta.text_append", !r.done { r.text += p.text("text") }
        // Once a reply is whole only its row changes it. A row that is not ready yet may show a draft, and never empties one.
        if name == "message.assistant" || (name == "delta.message_done" && !r.done) {
            let ready = name == "delta.message_done" || p["display_text_ready"] as? Bool != false
            if let whole = Self.whole(p, id), ready || (!whole.isEmpty && !r.done) { r.text = whole }
            if ready { r.done = true }
        }
        replies[id] = r
    }

    private static func whole(_ p: JSON, _ id: String) -> String? {
        if let t = p["display_text"] as? String { return t }
        if let t = p["transcript"] as? String { return t }
        if let row = p.object("transcript")?.list("messages").last(where: { $0.text("role") == "assistant" && bare($0.text("id")) == id }), row["content"] is [Any] {
            return row.list("content").filter { $0.text("type") == "text" && $0.text("recipient").trimmingCharacters(in: .whitespaces).lowercased() != "commentary" }
                .map { $0.text("text") }.filter { !$0.isEmpty }.joined(separator: "\n")
        }
        let c = p.text("content")
        return c.isEmpty ? nil : c
    }
}

/// The person's own Muse. `secret` is the Meta login they gave for it, `host` the gadget's name, `session` the chat to go on with.
final class MuseBot: BotLink, @unchecked Sendable {
    struct Places { var login = "https://api.meta.ai/proton/login", hatch = "https://hatch-api.meta.ai/hatch", noise = "wss://hatch.metaaivm.com/v1/noise" }
    private let c: BotConfig, events: BotEvents, at: Places
    private let lock = NSLock()
    private var token = "", chat: String, open: Bool
    private var session: MuseSession?
    private var idle: Task<Void, Never>?
    private let one = Turnstile()

    init(_ c: BotConfig, _ events: BotEvents, places: Places = Places()) {
        self.c = c; self.events = events; at = places
        chat = c.session.isEmpty ? UUID().uuidString.lowercased() : c.session
        open = !c.session.isEmpty
    }

    static func node() -> String { "gadget-" + randomBytes(6).map { String(format: "%02x", $0) }.joined() }

    private func login() async throws -> String {
        let a = try await BotHTTP.shared.send(at.login, headers: ["authorization": "Bearer \(c.secret)", "content-type": "application/json", "user-agent": "Myta"],
                                              body: botJson(["frl_access_token": c.secret]), timeout: 15)
        if a.code == 401 || a.code == 403 { throw BotError(.signIn, "Meta takes the login no more") }
        guard (200..<300).contains(a.code), let t = botObject(a.data)?.text("access_token"), !t.isEmpty else { throw BotError(.unreachable, "Meta answered \(a.code)") }
        return t
    }

    /// One token for the run, renewed only when refused: a burst of new ones makes Meta end the login itself.
    private func hatch(_ path: String, _ body: JSON?) async throws -> (code: Int, data: Data) {
        for fresh in [false, true] {
            var t = lock.withLock { token }
            if fresh || t.isEmpty { t = try await login(); let n = t; lock.withLock { token = n } }
            var h = ["authorization": "Bearer \(t)", "x-api-version": "1.0.0", "user-agent": "Myta"]
            if body != nil { h["content-type"] = "application/json" }
            let a = try await BotHTTP.shared.send("\(at.hatch)/\(path)", headers: h, body: body.map { botJson($0) }, timeout: 15)
            if a.code != 401 || fresh { return a }
        }
        throw BotError(.signIn)
    }

    private func machine() async throws -> (id: String, key: String) {
        let a = try await hatch("fetch_vms", nil)
        guard (200..<300).contains(a.code) else { throw BotError(a.code == 401 ? .signIn : .unreachable, "Muse answered \(a.code)") }
        let all = (botObject(a.data)?.list("vm_list") ?? []).filter { !$0.text("vm_id").isEmpty && !$0.text("vm_auth_token").isEmpty }
        guard let m = all.first(where: { $0.yes("default") }) ?? all.first else { throw BotError(.noMuse, "this Meta account has no Muse") }
        return (m.text("vm_id"), m.text("vm_auth_token"))
    }

    func check() async throws { _ = try await machine() }

    private func connected() async throws -> MuseSession {
        idle?.cancel()
        if let s = session, s.alive { return s }
        var m = try await machine(), woken = false
        for attempt in 0..<8 {
            let s = try MuseSession("\(at.noise)?vm_id=\(pyQuote(m.id))", token: m.key, node: c.host) { [events] in events.note("Myta was removed in the Muse app") }
            do {
                try await s.open()
                session = s
                learnName(s)
                return s
            } catch let e as MuseRefused {
                events.note("Muse refused the connection: HTTP \(e.status)")
                if e.status == 401, attempt == 0 { m = try await machine() }
                // The edge has no way to a machine that sleeps until something wakes it.
                else if 502...504 ~= e.status {
                    if !woken { _ = try await hatch("vm/wake", ["vm_id": m.id, "retry_count": 0]) }
                    woken = true
                    try await Task.sleep(nanoseconds: 3_000_000_000)
                } else { throw BotError(.failed, "HTTP \(e.status)") }
            }
        }
        throw BotError(.unreachable, "Muse did not wake up")
    }

    private func learnName(_ s: MuseSession) {
        guard c.name.isEmpty else { return }
        Task { [events] in
            guard let (_, d) = try? await s.call("GET", "/api/gadget/me", nil, gadget: true),
                  let name = botObject(d)?.object("result")?.text("muse_name").trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return }
            events.keep { $0.name = String(name.prefix(40)) }
        }
    }

    func ask(_ text: String, past: [Exchange]) async throws -> String {
        try await one.run { [self] in
            defer { rest() }
            let muse = try await connected()
            var words = text
            if !open {
                // A new chat is told how to answer, and what was said before.
                let before = past.isEmpty ? "" : "\nWhat was said before:\n" + past.map { "Wearer: \($0.asked)\nYou: \($0.answer)" }.joined(separator: "\n")
                words = "[Myta: \(BotWords.agent.trimmingCharacters(in: CharacterSet(charactersIn: "[]")))\(before)]\n\n\(text)"
            }
            // A chat Muse has is listened to before the question goes; a new one is there only once it has.
            var listening = open ? try await muse.follow(chat) : nil
            let fresh = listening == nil
            defer { listening?.stop() }
            let (status, data) = try await muse.call("POST", "/chat/stream", ["message": words, "output_modality": "text", "device_id": c.host, "session_id": chat, "device": "mcu-wearable"])
            guard (200..<300).contains(status), let ack = botObject(data) else { throw BotError(.failed, "Muse answered \(status)") }
            if !open { open = true; let id = chat; events.keep { $0.session = id } }
            if listening == nil { listening = try await muse.follow(chat) }
            guard let from = listening?.events else { throw BotError(.failed, "Muse did not open the chat") }
            func now() -> Double { ProcessInfo.processInfo.systemUptime }
            let box = Box(try MuseTurn(ack: ack, chat: chat, fresh: fresh, now: now()))
            let over = Promise<Bool>()
            let hearing = Task {
                do {
                    for try await d in from { if let e = botObject(d) { box.change { $0.hear(e, ProcessInfo.processInfo.systemUptime) } } }
                    over.finish(.success(true))
                } catch { over.finish(.failure(error)) }
            }
            defer { hearing.cancel() }
            while !box.value.answered(now()) { if try await over.value(within: 0.25) != nil { break } }
            let said = box.value.text
            guard !said.isEmpty else { throw BotError(.failed, "it answered without words") }
            return said
        }
    }

    /// Lets the machine sleep once nothing was asked for a while.
    private func rest() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000_000)
            if !Task.isCancelled { self?.close() }
        }
    }

    func close() { session?.close(); session = nil }
}

final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.withLock { v } }
    func change(_ f: (inout T) -> Void) { lock.withLock { f(&v) } }
}
