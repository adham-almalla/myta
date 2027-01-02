import CryptoKit
import XCTest
@testable import Engine

final class BotTests: XCTestCase {
    private func config(_ k: BotKind, _ change: (inout BotConfig) -> Void = { _ in }) -> BotConfig {
        var c = BotConfig(kind: k); c.secret = "key"; c.model = "m-\(UUID().uuidString.prefix(6))"; change(&c); return c
    }
    private func why(_ work: () async throws -> Void) async -> BotError.Why? {
        do { try await work(); return nil } catch { return (error as? BotError)?.why }
    }

    func testSpokenWords() {
        XCTAssertEqual(spokenAnswer("**Yes**, it [opens](https://a.b/c) at 9 ([site](https://a.b)).\n\n- Free entry https://x.y/z"), "Yes, it opens at 9. Free entry")
        XCTAssertEqual(spokenAnswer("<think>hm</think>Paris."), "Paris.")
        XCTAssertEqual(spokenAnswer("نعم، يفتح الساعة التاسعة."), "نعم، يفتح الساعة التاسعة.")
        XCTAssertEqual(spokenAnswer("It is 5 * 3 = 15 and snake_case stays."), "It is 5 * 3 = 15 and snake_case stays.")
    }

    func testOnlyNearAddressesGoWithoutEncryption() {
        for near in ["http://192.168.1.5:8642", "http://mac.local:1", "http://10.0.0.2", "http://100.101.1.2", "http://box.tail1.ts.net", "ws://localhost:1", "http://[fe80::1]:5"] { XCTAssertTrue(isNear(near), near) }
        for far in ["http://example.com", "http://8.8.8.8", "http://172.32.0.1", "http://192.168.1.5.evil.com", "http://300.1.1.1"] { XCTAssertFalse(isNear(far), far) }
        XCTAssertEqual(addressOf(" 192.168.1.5:80/ "), "http://192.168.1.5:80")
        XCTAssertEqual(addressOf("example.com/v1"), "https://example.com/v1")
        XCTAssertThrowsError(try secured("http://example.com"))
        XCTAssertEqual(ApiBot.serverBase("10.0.0.1:1234"), "http://10.0.0.1:1234/v1")
        XCTAssertEqual(ApiBot.serverBase("https://a.b/x/chat/completions"), "https://a.b/x")
    }

    func testClaudeApi() async throws {
        let s = try StandIn.http { r in
            if r.path.hasPrefix("/models") { return .json(["data": [["id": "claude-haiku-5-5", "display_name": "Haiku", "created_at": "2026-01-01T00:00:00Z"], ["id": "claude-sonnet-5-6", "display_name": "Sonnet", "created_at": "2026-02-01T00:00:00Z"]], "has_more": false]) }
            if r.json["output_config"] != nil { return .json(["error": ["message": "output_config.effort is not supported"]], 400) }
            return .json(["stop_reason": "end_turn", "content": [["type": "text", "text": "Let me look."], ["type": "server_tool_use"], ["type": "web_search_tool_result"], ["type": "text", "text": "It is "], ["type": "text", "text": "sunny."]]])
        }
        defer { s.stop() }
        let b = ApiBot(config(.anthropic), base: s.http)
        let all = try await b.models()
        XCTAssertEqual(all.map(\.name), ["Sonnet", "Haiku"])
        XCTAssertEqual(ApiBot.first(.anthropic, all)?.id, "claude-sonnet-5-6")
        let said = try await b.ask("weather?", past: [Exchange(asked: "a", answer: "b")])
        XCTAssertEqual(said, "It is sunny.")
        let last = s.seen.last!
        XCTAssertEqual(last.headers["x-api-key"], "key")
        XCTAssertEqual(last.json.list("messages").map { $0.text("content") }, ["a", "b", "weather?"])
    }

    func testChatDropsWhatAServerRefuses() async throws {
        let s = try StandIn.http { r in
            if r.json["reasoning_effort"] != nil { return .json(["error": ["message": "unknown field reasoning_effort"]], 400) }
            if r.json["max_tokens"] != nil { return .json(["error": ["message": "use max_completion_tokens"]], 400) }
            return .json(["choices": [["finish_reason": "stop", "message": ["content": "<think>x</think>Hi"]]]])
        }
        defer { s.stop() }
        let said = try await ApiBot(config(.groq), base: s.http).ask("hi", past: [])
        XCTAssertEqual(said, "Hi")
        XCTAssertEqual(s.seen.last?.headers["authorization"], "Bearer key")
    }

    func testSearchRefusedIsAskedWithout() async throws {
        let s = try StandIn.http { r in
            if r.json["tools"] != nil { return .json(["error": ["message": "tools are not supported"]], 400) }
            return .json(["output": [["type": "message", "content": [["type": "output_text", "text": "Done"]]]]])
        }
        defer { s.stop() }
        let said = try await ApiBot(config(.grok), base: s.http).ask("hi", past: [])
        XCTAssertEqual(said, "Done")
    }

    func testGeminiAndErrors() async throws {
        let s = try StandIn.http { r in
            if r.path.contains("bad-key") { return .json(["error": ["message": "API key not valid"]], 400) }
            if r.path.contains("poor") { return .json(["error": ["message": "your credit balance is too low"]], 400) }
            if r.path.contains("busy") { return .json(["error": ["message": "slow down"]], 429) }
            if r.path.contains("gone") { return .json(["error": ["message": "model not found"]], 404) }
            return .json(["candidates": [["content": ["parts": [["text": "thinking", "thought": true], ["text": "42"]]]]]])
        }
        defer { s.stop() }
        func ask(_ m: String) async throws -> String { try await ApiBot(config(.gemini) { $0.model = m }, base: s.http).ask("?", past: []) }
        let said = try await ask("gemini-9-flash")
        XCTAssertEqual(said, "42")
        let a = await why { _ = try await ask("bad-key") }, b = await why { _ = try await ask("poor") }, c = await why { _ = try await ask("busy") }, d = await why { _ = try await ask("gone") }
        XCTAssertEqual([a, b, c, d], [.refused, .credit, .limit, .model])
    }

    func testRedirectsAreNotFollowed() async throws {
        let other = try StandIn.http { _ in .json(["object": "hermes.api_server.capabilities"]) }
        let s = try StandIn.http { r in .init(code: 302, location: other.http + r.path) }
        defer { s.stop(); other.stop() }
        let e = await why { try await HermesBot(config(.hermes) { $0.url = s.http }, BotEvents()).check() }
        XCTAssertNotNil(e)
        XCTAssertTrue(other.seen.isEmpty)
    }

    func testHermesRunWithApproval() async throws {
        let asked = Box<BotApproval?>(nil), settled = Box<[String]>([]), looks = Box(0)
        let s = try StandIn.http { r in
            switch (r.method, r.path) {
            case ("GET", "/v1/capabilities"): return .json(["object": "hermes.api_server.capabilities"])
            case ("POST", "/v1/runs"): return .json(["run_id": "r1"])
            case ("POST", "/v1/runs/r1/approval"): looks.change { $0 = 100 }; return .json(["ok": true])
            default:
                if looks.value >= 100 { return .json(["status": "completed", "output": "Deleted."]) }
                return .json(["status": "running", "execution_generation": 3, "pending_controls": [["kind": "approval", "prompt_id": "p1", "payload": ["command": "rm x"]]]])
            }
        }
        defer { s.stop() }
        var e = BotEvents()
        e.asks = { a in asked.change { $0 = a } }; e.settled = { i in settled.change { $0.append(i) } }
        let b = HermesBot(config(.hermes) { $0.url = s.http + "/v1" }, e)
        try await b.check()
        async let answer = b.ask("delete x", past: [])
        while asked.value == nil { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(asked.value?.what, "rm x")
        // As a notification carries it.
        let carried = try JSONDecoder().decode(BotApproval.self, from: JSONEncoder().encode(asked.value!))
        try await b.resolve(carried, allow: true)
        let said = try await answer
        XCTAssertEqual(said, "Deleted.")
        XCTAssertEqual(settled.value, ["p1"])
        let sent = s.seen.first { $0.path.hasSuffix("approval") }!.json
        XCTAssertEqual(sent.text("choice"), "once"); XCTAssertEqual(sent.whole("execution_generation"), 3)
    }

    func testManus() async throws {
        let s = try StandIn.http { r in
            if r.path == "/task.create" { return .json(["ok": true, "task_id": "t1"]) }
            if r.path.hasPrefix("/user.me") { return .json(["ok": false, "error": ["code": "unauthenticated"]]) }
            return .json(["ok": true, "messages": [["id": "2", "type": "status_update", "status_update": ["agent_status": "stopped"]], ["id": "1", "type": "assistant_message", "assistant_message": ["content": "Booked."]]]])
        }
        defer { s.stop() }
        let b = ManusBot(config(.manus), BotEvents(), api: s.http)
        let e = await why { try await b.check() }
        XCTAssertEqual(e, .refused)
        let said = try await b.ask("book", past: [])
        XCTAssertEqual(said, "Booked.")
    }

    func testClaudeAccountKeepsItsChat() async throws {
        let kept = Box(config(.claude) { $0.account = "org" })
        var gone = false
        let s = try StandIn.http { r in
            if r.path == "/api/organizations" { return .json([["uuid": "api", "capabilities": ["api"]], ["uuid": "org", "name": "Me", "capabilities": ["chat"]]]) }
            if r.path.hasSuffix("/completion") {
                if gone { gone = false; return .json(["error": "x"], 404) }
                return .events([["type": "message_start", "message": ["uuid": "leaf-\(r.json.text("prompt").suffix(3))"]], ["type": "content_block_delta", "delta": ["type": "text_delta", "text": "Looking."]],
                                ["type": "content_block_start", "content_block": ["type": "tool_use"]], ["type": "content_block_delta", "delta": ["type": "text_delta", "text": "Hel"]],
                                ["type": "content_block_delta", "delta": ["type": "text_delta", "text": "lo"]], ["type": "message_stop"]])
            }
            return .json([String: Any]())
        }
        defer { s.stop() }
        var e = BotEvents(); e.keep = { f in kept.change(f) }
        let org = try await ClaudeBot(kept.value, e, base: s.http).organization()
        XCTAssertEqual(org.id, "org")
        let one = try await ClaudeBot(kept.value, e, base: s.http).ask("one", past: [])
        XCTAssertEqual(one, "Hello")
        XCTAssertTrue(kept.value.session.hasSuffix("|leaf-one"))
        // Another launch of the app goes on in the same chat.
        let past = [Exchange(asked: "one", answer: "Hello")]
        _ = try await ClaudeBot(kept.value, e, base: s.http).ask("two", past: past)
        XCTAssertEqual(s.seen.last?.json.text("parent_message_uuid"), "leaf-one")
        XCTAssertEqual(s.seen.last?.headers["cookie"], "sessionKey=key; lastActiveOrg=org")
        gone = true
        let chats = s.seen.filter { $0.path.hasSuffix("chat_conversations") }.count
        _ = try await ClaudeBot(kept.value, e, base: s.http).ask("tri", past: past)
        XCTAssertEqual(s.seen.filter { $0.path.hasSuffix("chat_conversations") }.count, chats + 1)
    }

    func testClaudeAnswerAfterALostConnection() async throws {
        let prompt = Box("")
        let s = try StandIn.http { r in
            if r.path.hasSuffix("/completion") { prompt.change { $0 = r.json.text("prompt") }; return .events([]) }
            if r.path.contains("tree=True") { return .json(["chat_messages": [["uuid": "h", "sender": "human", "content": [["type": "text", "text": prompt.value]]], ["uuid": "a", "sender": "assistant", "parent_message_uuid": "h", "content": [["type": "text", "text": "Here."]]]]]) }
            return .json([String: Any]())
        }
        defer { s.stop() }
        let said = try await ClaudeBot(config(.claude) { $0.account = "org" }, base: s.http).ask("q", past: [])
        XCTAssertEqual(said, "Here.")
    }

    func testChatGPTSignInRefreshAndAnswer() async throws {
        let nonce = Box(""), good = Box("t1"), refreshed = Box(0)
        func jwt(_ o: JSON) -> String { "h.\(base64Url(botJson(o))).s" }
        let s = try StandIn.http { r in
            if r.path == "/token" {
                let q = parseQs(String(decoding: r.body, as: UTF8.self))
                if q["grant_type"]?.first == "refresh_token" {
                    refreshed.change { $0 += 1 }; good.change { $0 = "t2" }
                    return .json(["access_token": "t2", "refresh_token": "r2", "expires_in": 3600])
                }
                return .json(["access_token": "t1", "refresh_token": "r1", "expires_in": 3600, "scope": "openid chatgpt.tokens.use.direct",
                              "id_token": jwt(["nonce": nonce.value, "aud": ["c1"], "iss": "https://auth.openai.com", "email": "me@x.y"])])
            }
            guard r.headers["authorization"] == "Bearer \(good.value)" else { return .json(["error": "no"], 401) }
            if r.path == "/models" { return .json(["models": [["slug": "gpt-9", "display_name": "GPT-9", "visibility": "list"], ["slug": "h", "visibility": "hide"]]]) }
            return .events([["type": "response.output_item.done", "output_index": 0, "item": ["type": "message", "content": [["type": "output_text", "text": "Hi there"]]]], ["type": "response.completed", "response": ["output": [Any]()]]])
        }
        defer { s.stop() }
        let at = ChatGPTSignIn.Places(authorize: s.http + "/authorize", token: s.http + "/token", api: s.http)
        var c = try await ChatGPTSignIn.run(at) { page in
            let q = parseQs(URLComponents(url: page, resolvingAgainstBaseURL: false)!.percentEncodedQuery!)
            nonce.change { $0 = q["nonce"]![0] }
            let back = URL(string: "\(q["redirect_uri"]![0])?state=\(q["state"]![0])&client_id=c1&code=abc")!
            Task { _ = try? await URLSession.shared.data(from: back) }
        }
        XCTAssertEqual(c.name, "me@x.y"); XCTAssertEqual(c.client, "c1")
        good.change { $0 = "t2" } // the first token ended early
        let kept = Box(c)
        var e = BotEvents(); e.keep = { f in kept.change(f) }
        let said = try await ChatGPTBot(c, e, places: at).ask("hi", past: [])
        XCTAssertEqual(said, "Hi there")
        XCTAssertEqual(kept.value.refresh, "r2"); XCTAssertEqual(kept.value.model, "gpt-9"); XCTAssertEqual(refreshed.value, 1)
        c.secret = "gone"; c.refresh = ""
        let w = await why { _ = try await ChatGPTBot(c, BotEvents(), places: at).ask("hi", past: []) }
        XCTAssertEqual(w, .signIn)
    }

    func testOpenClawPairsAndAnswers() async throws {
        let tries = Box(0), approve = Box(""), asked = Box<BotApproval?>(nil), signed = Box(false)
        let s = try StandIn.socket(opened: { say in say(botJson(["type": "event", "event": "connect.challenge", "payload": ["nonce": "n1", "ts": 123]]), true) }) { d, say in
            let m = botObject(d)!, p = m.object("params") ?? [:], id = m.text("id")
            func ok(_ o: Any) { say(botJson(["type": "res", "id": id, "ok": true, "payload": o]), true) }
            func event(_ n: String, _ o: JSON) { say(botJson(["type": "event", "event": n, "payload": o]), true) }
            switch m.text("method") {
            case "connect":
                let dev = p.object("device")!, pub = base64UrlDecode(dev.text("publicKey"))!, auth = p.object("auth")!
                let token = auth.text("token") + auth.text("bootstrapToken"), idHex = SHA256.hash(data: pub).map { String(format: "%02x", $0) }.joined()
                let text = "v3|\(idHex)|gateway-client|ui|operator|operator.approvals,operator.read,operator.write|123|\(token)|n1|ios|phone"
                let fine = (try? Curve25519.Signing.PublicKey(rawRepresentation: pub))?.isValidSignature(base64UrlDecode(dev.text("signature"))!, for: Data(text.utf8)) == true
                signed.change { $0 = fine }
                if auth["bootstrapToken"] != nil {
                    tries.change { $0 += 1 }
                    if tries.value == 1 { return say(botJson(["type": "res", "id": id, "ok": false, "error": ["code": "NOT_PAIRED", "message": "pair", "details": ["code": "PAIRING_REQUIRED", "requestId": "rq7"]]]), true) }
                    return ok(["auth": ["deviceToken": "dev-token"]])
                }
                ok(["auth": ["deviceToken": "dev-token"]])
            case "chat.send":
                ok(["status": "started"])
                event("exec.approval.requested", ["id": "a1", "request": ["command": "ls", "sessionKey": "agent:main:main"]])
                event("exec.approval.requested", ["id": "a2", "request": ["command": "other", "sessionKey": "agent:main:work"]])
                event("chat", ["runId": p.text("idempotencyKey"), "state": "final", "message": ["content": [["type": "text", "text": "Two files."]]]])
            case "exec.approval.list", "plugin.approval.list": ok([Any]())
            default: ok([String: Any]())
            }
        }
        defer { s.stop() }
        let code = base64Url(botJson(["url": s.ws, "bootstrapToken": "boot", "expiresAtMs": 0]))
        XCTAssertNil(ClawCode("hello"))
        let c = try await ClawBot.pair("openclaw://\(code)") { a in approve.change { $0 = a } }
        XCTAssertEqual(approve.value, "openclaw devices approve rq7")
        XCTAssertEqual(c.secret, "dev-token"); XCTAssertTrue(signed.value)
        var e = BotEvents(); e.asks = { a in asked.change { $0 = a } }
        let b = ClawBot(c, e)
        let said = try await b.ask("files?", past: [])
        XCTAssertEqual(said, "Two files."); XCTAssertEqual(asked.value?.id, "a1")
        b.close()
    }

    func testDotArgumentsCannotEndTheirLiteral() async throws {
        let ran = Box<[String]>([])
        let page: DotBot.Page = { js in
            ran.change { $0.append(js) }
            return js.contains("idempotency_token") ? #"{"room":"r","message":"m"}"# : js.contains("limit=32") ? #"{"text":"Yo"}"# : #"{"error":"login"}"#
        }
        let b = DotBot(config(.dot), page: page)
        let said = try await b.ask("</script>\u{2028}", past: [])
        XCTAssertEqual(said, "Yo")
        XCTAssertFalse(ran.value[0].contains("</script>")); XCTAssertFalse(ran.value[0].contains("\u{2028}"))
        let w = await why { _ = try await DotBot.list(page) }
        XCTAssertEqual(w, .signIn)
    }

    /// Muse's own side of the handshake, written from the Noise specification, and its frames.
    private final class MuseSide {
        var h: Data, ck: Data, key = Data(), n: UInt64 = 0
        let s = Curve25519.KeyAgreement.PrivateKey(), e = Curve25519.KeyAgreement.PrivateKey()
        var re = Data(), send: NoiseCipher!, receive: NoiseCipher!, step = 0
        init() { h = Data("Noise_XX_25519_AESGCM_SHA256".utf8) + Data(count: 4); ck = h; mix(Data()) }
        func mix(_ d: Data) { h = Data(SHA256.hash(data: h + d)) }
        func hkdf(_ i: Data) -> (Data, Data) {
            let k = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: i), salt: ck, outputByteCount: 64).withUnsafeBytes { Data($0) }
            return (k.prefix(32), Data(k.suffix(32)))
        }
        func dh(_ k: Curve25519.KeyAgreement.PrivateKey, _ p: Data) { let (a, b) = hkdf(try! k.sharedSecretFromKeyAgreement(with: .init(rawRepresentation: p)).withUnsafeBytes { Data($0) }); ck = Data(a); key = b; n = 0 }
        func nonce() -> AES.GCM.Nonce { defer { n += 1 }; return try! .init(data: Data(count: 4) + withUnsafeBytes(of: n.bigEndian) { Data($0) }) }
        func enc(_ p: Data) -> Data { let b = try! AES.GCM.seal(p, using: .init(data: key), nonce: nonce(), authenticating: h); let o = b.ciphertext + b.tag; mix(o); return o }
        func dec(_ c: Data) -> Data { let o = try! AES.GCM.open(.init(nonce: nonce(), ciphertext: c.dropLast(16), tag: c.suffix(16)), using: .init(data: key), authenticating: h); mix(c); return o }
        func second(_ first: Data) -> Data {
            re = Data(first.prefix(32)); mix(re); mix(Data())
            let mine = e.publicKey.rawRepresentation; mix(mine); dh(e, re)
            let st = enc(s.publicKey.rawRepresentation); dh(s, re)
            return mine + st + enc(Data())
        }
        func third(_ m: Data) {
            let rs = dec(Data(m.prefix(48))); dh(e, rs); _ = dec(Data(m.dropFirst(48)))
            let (a, b) = hkdf(Data()); receive = NoiseCipher(Data(a)); send = NoiseCipher(b)
        }
    }

    func testMuse() async throws {
        let http = try StandIn.http { r in
            if r.path == "/login" { return .json(["access_token": "mt"]) }
            return .json(["vm_list": [["vm_id": "v 1", "vm_auth_token": "vt", "default": true]]])
        }
        let side = MuseSide(), subscribed = Box<Int64>(0), chats = Box(0), message = Box("")
        let ws = try StandIn.socket { d, say in
            side.step += 1
            if side.step == 1 { return say(side.second(d), false) }
            if side.step == 2 { return side.third(d) }
            let c = try! Wire.parse(try! side.receive.open(d)), f = try! Wire.parse(try! Wire.parse(c.bytes(4)).bytes(2)), id = f.varint(1)
            func answer(_ body: Data, head: Bool, ends: Bool) {
                let inner = head ? Wire.fieldBytes(3, Wire.fieldVarint(1, 200) + Wire.fieldBytes(3, body) + (ends ? Wire.fieldVarint(4, 1) : Data())) : Wire.fieldBytes(4, Wire.fieldBytes(1, body) + (ends ? Wire.fieldVarint(2, 1) : Data()))
                let whole = Wire.fieldBytes(1, Wire.fieldVarint(1, id) + inner)
                // In two chunks, as a long one comes.
                let half = whole.count / 2
                for (i, part) in [whole.subdata(in: 0..<half), whole.subdata(in: half..<whole.count)].enumerated() {
                    say(try! side.send.seal(Wire.fieldVarint(1, Int64(chats.value * 10 + side.step * 100 + Int(id))) + Wire.fieldVarint(2, Int64(i)) + Wire.fieldVarint(3, 2) + Wire.fieldBytes(4, part)), false)
                }
            }
            if f.has(4) {
                let body = try! Wire.parse(f.bytes(4)).bytes(1)
                guard botObject(body.dropFirst(4).isEmpty ? Data() : Data(body.dropFirst(4)))?.text("method") == "link.register" else { return }
                let r = botJson(["id": "myta-register", "ok": true])
                return answer(withUnsafeBytes(of: UInt32(r.count).littleEndian) { Data($0) } + r, head: false, ends: false)
            }
            guard f.has(2) else { return }
            let r = try! Wire.parse(f.bytes(2)), path = String(decoding: r.bytes(2), as: UTF8.self)
            if path == "/chat/stream" { message.change { $0 = botObject(r.bytes(4))!.text("message") }; answer(botJson(["message_id": "q1"]), head: true, ends: true) }
            if path == "/api/gadget/me" { answer(botJson(["result": ["muse_name": "Nova"]]), head: true, ends: true) }
            if path == "/chat/subscribe" {
                subscribed.change { $0 = id }
                let chat = botObject(r.bytes(4))!.text("session_id")
                let all: [JSON] = [
                    ["type": "event", "event": "message.user", "seq": 1, "payload": ["message_id": "q1", "session_id": chat]],
                    ["type": "event", "event": "delta.text_append", "seq": 1, "payload": ["message_id": "r1", "reply_to_message_id": "q1", "text": "Gre"]],
                    ["type": "event", "event": "message.assistant", "seq": 2, "payload": ["message_id": "assistant-msg-r1", "reply_to_message_id": "q1", "display_text": "Great, thanks."]],
                    ["type": "event", "event": "task.status", "seq": 2, "payload": ["status": "completed", "reply_to_message_id": "q1"]],
                ]
                answer(Data(all.map { String(decoding: botJson($0), as: UTF8.self) + "\n" }.joined().utf8), head: true, ends: false)
            }
        }
        defer { http.stop(); ws.stop() }
        let kept = Box(museConfig(login: "FRLA"))
        var e = BotEvents(); e.keep = { f in kept.change(f) }
        let b = MuseBot(kept.value, e, places: .init(login: http.http + "/login", hatch: http.http + "/hatch", noise: ws.ws + "/noise"))
        let said = try await b.ask("How are you?", past: [])
        XCTAssertEqual(said, "Great, thanks.")
        XCTAssertTrue(message.value.hasSuffix("How are you?"))
        XCTAssertFalse(kept.value.session.isEmpty)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(kept.value.name, "Nova")
        b.close()
    }
}
