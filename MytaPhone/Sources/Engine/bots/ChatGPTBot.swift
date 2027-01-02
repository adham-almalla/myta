import CryptoKit
import Foundation

/// "Sign in with ChatGPT": the person's own plan answers, with no API key. Ported from Visor's ChatGptPlan.kt.
public enum ChatGPTSignIn {
    struct Places { var authorize = "https://auth.openai.com/api/accounts/authorize", token = "https://auth.openai.com/api/accounts/oauth/token", api = "https://api.openai.com/v1" }
    static let scope = "chatgpt.tokens.use.direct", resource = "https://api.openai.com/v1"

    /// The whole sign-in. `open` shows the page, and `back` hears that the browser is done with it.
    public static func run(open: @escaping @Sendable (URL) -> Void, back: @escaping @Sendable () -> Void) async throws -> BotConfig { try await run(Places(), open: open, returned: back) }

    static func run(_ at: Places, open: @escaping @Sendable (URL) -> Void, returned: @escaping @Sendable () -> Void = {}) async throws -> BotConfig {
        let back = try Loopback(port: 1455)
        defer { back.close() }
        let host = "urn:uuid:\(UUID().uuidString.lowercased())", redirect = "http://127.0.0.1:\(back.port)/auth/callback"
        // A refused code is asked for once more.
        for again in [false, true] {
            let state = base64Url(randomBytes(32)), nonce = base64Url(randomBytes(32)), verifier = base64Url(randomBytes(64))
            let challenge = base64Url(Data(SHA256.hash(data: Data(verifier.utf8))))
            let q = pyUrlencode([
                ("response_type", "code"), ("client_id", "dynamic_agent_client"), ("agent_name_hint", "Myta"), ("ext_agent_host_id", host), ("redirect_uri", redirect),
                ("scope", "openid profile email offline_access resource.invoke \(scope)"), ("resource", resource), ("state", state), ("nonce", nonce),
                ("code_challenge", challenge), ("code_challenge_method", "S256"),
            ])
            guard let page = URL(string: "\(at.authorize)?\(q)") else { throw BotError(.failed) }
            open(page)
            let q2 = parseQs(URLComponents(string: try await back.wait("/auth/callback"))?.percentEncodedQuery ?? "")
            returned()
            func got(_ k: String) -> String { q2[k]?.first ?? "" }
            guard got("state") == state else { throw BotError(.failed, "the sign-in came back for another request") }
            if !got("error").isEmpty { throw got("error") == "access_denied" ? CancellationError() : BotError(.failed, "ChatGPT said \(got("error"))") }
            let client = got("client_id"), code = got("code")
            guard !client.isEmpty, !code.isEmpty else { throw BotError(.failed, "the sign-in came back without a code") }
            let t: JSON
            do {
                t = try await tokens(at, [("grant_type", "authorization_code"), ("client_id", client), ("code", code), ("code_verifier", verifier), ("redirect_uri", redirect), ("resource", resource)])
            } catch let e as BotError where e.why == .signIn && !again { continue }
            guard t.text("scope").split(separator: " ").contains(Substring(scope)) else { throw BotError(.plan, "the plan was not shared") }
            let claims = claims(t.text("id_token"))
            let aud = claims["aud"] as? [String] ?? [claims.text("aud")]
            guard claims.text("nonce") == nonce, aud.contains(client), claims.text("iss").hasPrefix("https://auth.openai.com") else { throw BotError(.failed, "the sign-in's identity doesn't match") }
            var c = BotConfig(kind: .chatgpt)
            c.client = client; c.host = host; c.name = claims.text("email")
            take(t, &c)
            return c
        }
        throw BotError(.failed)
    }

    static func claims(_ jwt: String) -> JSON {
        let p = jwt.split(separator: ".")
        return p.count == 3 ? base64UrlDecode(String(p[1])).flatMap(botObject) ?? [:] : [:]
    }

    static func take(_ t: JSON, _ c: inout BotConfig) {
        c.secret = t.text("access_token")
        if !t.text("refresh_token").isEmpty { c.refresh = t.text("refresh_token") }
        let life = t.whole("expires_in")
        c.expires = Date().timeIntervalSince1970 + Double(life > 0 ? life : 3600)
    }

    static func tokens(_ at: Places, _ form: [(String, String)]) async throws -> JSON {
        let a = try await BotHTTP.shared.send(at.token, headers: ["content-type": "application/x-www-form-urlencoded", "accept": "application/json"], body: Data(pyUrlencode(form).utf8))
        let o = botObject(a.data) ?? [:]
        if (200..<300).contains(a.code), !o.text("access_token").isEmpty { return o }
        let why = (o.object("error")?.text("code")).flatMap { $0.isEmpty ? nil : $0 } ?? o.text("error")
        if ["invalid_grant", "refresh_token_reused", "refresh_token_expired", "refresh_token_invalidated"].contains(why) || a.code == 401 { throw BotError(.signIn, why) }
        throw BotError(a.code >= 500 || a.code == 429 ? .unreachable : .failed, "ChatGPT's sign-in answered \(a.code) \(why)")
    }
}

final class ChatGPTBot: BotLink, @unchecked Sendable {
    private let events: BotEvents, at: ChatGPTSignIn.Places
    private let lock = NSLock()
    private var c: BotConfig
    private let renewing = Turnstile()

    init(_ c: BotConfig, _ events: BotEvents, places: ChatGPTSignIn.Places = .init()) { self.c = c; self.events = events; at = places }

    /// A token that still lasts. Renewing gives a new refresh token and ends the old one, so it runs to its end whoever waits.
    private func token(instead refused: String? = nil) async throws -> String {
        try await renewing.run { [self] in
            let now = lock.withLock { c }
            if now.secret != refused, now.expires - Date().timeIntervalSince1970 > 120 { return now.secret }
            guard !now.refresh.isEmpty else { throw BotError(.signIn) }
            return try await Task.detached { [self] in
                let t = try await ChatGPTSignIn.tokens(at, [("grant_type", "refresh_token"), ("client_id", now.client), ("refresh_token", now.refresh), ("resource", ChatGPTSignIn.resource)])
                var next = now
                ChatGPTSignIn.take(t, &next)
                let kept = next
                lock.withLock { c = kept }
                events.keep { $0.secret = kept.secret; $0.refresh = kept.refresh; $0.expires = kept.expires }
                return kept.secret
            }.value
        }
    }

    func use(_ model: String) { lock.withLock { c.model = model } }

    private static func refused(_ code: Int, _ data: Data) -> BotError {
        let t = String(decoding: data.prefix(4000), as: UTF8.self)
        if t.contains("subscription_sharing_usage_limit_exceeded") { return BotError(.limit, "the plan's limit") }
        if t.contains("subscription_sharing_user_not_eligible") { return BotError(.plan, "the plan isn't shared") }
        if t.contains("subscription_sharing_unsupported_capability") { return BotError(.failed, "the model answered 400: unsupported capability") }
        return code == 401 ? BotError(.signIn, "401") : refusal(code, data)
    }

    func models() async throws -> [BotModel] {
        var t = try await token()
        for again in [false, true] {
            let a = try await BotHTTP.shared.send("\(at.api)/models", headers: ["authorization": "Bearer \(t)"])
            if a.code == 401, !again { t = try await token(instead: t); continue }
            guard (200..<300).contains(a.code) else { throw Self.refused(a.code, a.data) }
            return (botObject(a.data)?.list("models") ?? []).filter { !$0.text("slug").isEmpty && ["", "list"].contains($0.text("visibility")) }
                .map { BotModel(id: $0.text("slug"), name: $0.text("display_name").isEmpty ? $0.text("slug") : $0.text("display_name")) }
        }
        throw BotError(.signIn)
    }

    func check() async throws { _ = try await models() }

    func ask(_ text: String, past: [Exchange]) async throws -> String {
        var model = lock.withLock { c.model }
        if model.isEmpty {
            guard let first = try await models().first else { throw BotError(.model) }
            model = first.id
            let id = first.id, name = first.name
            lock.withLock { c.model = id }
            events.keep { $0.model = id; $0.modelName = name }
        }
        var body = ApiBot.responsesBody(model, text, past, search: true)
        body["stream"] = true
        body["reasoning"] = ["effort": "low"]
        var t = try await token(), renewed = false
        while true {
            do { return try await stream(body, t) } catch let e as BotError {
                if e.why == .signIn, e.message == "401", !renewed { renewed = true; t = try await token(instead: t) }
                else if e.message.contains("answered 400"), body["reasoning"] != nil { body["reasoning"] = nil }
                else if e.message.contains("answered 400"), body["tools"] != nil { body["tools"] = nil }
                else { throw e }
            }
        }
    }

    private func stream(_ body: JSON, _ token: String) async throws -> String {
        var items: [Int64: JSON] = [:], typed = "", words: String?
        func failure(_ e: JSON) -> BotError { Self.refused(400, botJson(["error": e.object("error") ?? e])) }
        try await BotHTTP.shared.events("\(at.api)/responses", headers: ["authorization": "Bearer \(token)", "content-type": "application/json"], body: botJson(body), timeout: 90, refused: Self.refused) { e in
            switch e.text("type") {
            case "response.output_item.added", "response.output_item.done": if let i = e.object("item") { items[e.whole("output_index")] = i }
            case "response.output_text.delta": typed += e.text("delta")
            case "response.completed", "response.incomplete":
                let out = e.object("response")?.list("output") ?? []
                words = ApiBot.responseWords(out.isEmpty ? items.sorted { $0.key < $1.key }.map(\.value) : out)
                return true
            case "response.failed": throw failure(e.object("response") ?? e)
            case "error": throw failure(e)
            default: break
            }
            return false
        }
        // A stream cut short is not an answer.
        guard let words else { throw BotError(.unreachable, "the answer was cut off") }
        let said = words.isEmpty ? typed : words
        guard !said.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BotError(.failed, "it answered without words") }
        return said
    }
}
