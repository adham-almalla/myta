import Foundation

/// Asks `look` until it has the answer. A connection that comes back within five minutes costs nothing, so a phone
/// asleep for a while goes on where it was.
func poll(_ first: Double, _ last: Double, _ look: () async throws -> String?) async throws -> String {
    var wait = first, lost = 0.0
    while true {
        try await Task.sleep(nanoseconds: UInt64(wait * 1e9))
        do {
            if let done = try await look() { return done }
            lost = 0
        } catch let e as BotError {
            if e.why != .unreachable || lost > 300 { throw e }
            lost += wait
        }
        wait = min(wait * 1.25, last)
    }
}

/// An agent spoken to in JSON over HTTP. Ported from Visor's agents/HttpAgents.kt.
private func agentSend(_ url: String, _ headers: [String: String], _ body: JSON? = nil) async throws -> JSON {
    try secured(url)
    let a = try await BotHTTP.shared.send(url, headers: body == nil ? headers : headers.merging(["content-type": "application/json"]) { x, _ in x },
                                          body: body.map { botJson($0) })
    if a.code == 401 || a.code == 403 { throw BotError(.refused, "HTTP \(a.code)") }
    if a.code >= 500 { throw BotError(.unreachable, "HTTP \(a.code)") }
    guard let o = botObject(a.data), !(a.code == 404 && o.object("error") == nil) else { throw BotError(.notAnAgent, "HTTP \(a.code)") }
    guard (200..<300).contains(a.code) else {
        let said = o.object("error")?.text("message") ?? o.text("error")
        throw BotError(.failed, "HTTP \(a.code): \(said.prefix(200))")
    }
    return o
}

/// A Hermes agent's API server: each task is a run, looked at until it ends, so a lost connection loses nothing.
final class HermesBot: BotLink, @unchecked Sendable {
    private let api: String, headers: [String: String], events: BotEvents

    init(_ c: BotConfig, _ events: BotEvents) {
        var u = addressOf(c.url)
        if u.hasSuffix("/v1") { u.removeLast(3) }
        api = u; headers = ["authorization": "Bearer \(c.secret)"]; self.events = events
    }

    func check() async throws {
        guard try await agentSend("\(api)/v1/capabilities", headers).text("object") == "hermes.api_server.capabilities" else { throw BotError(.notAnAgent, "no Hermes") }
    }

    func ask(_ text: String, past: [Exchange]) async throws -> String {
        // The same key makes a second try the same run.
        let h = headers.merging(["idempotency-key": UUID().uuidString.lowercased()]) { a, _ in a }
        let run = try await patiently { try await agentSend("\(api)/v1/runs", h, ["input": text, "instructions": BotWords.agent, "session_id": "myta"]) }.text("run_id")
        guard !run.isEmpty else { throw BotError(.notAnAgent, "no run") }
        var open = Set<String>()
        defer { open.forEach(events.settled) }
        return try await poll(0.5, 3) {
            let now = try await agentSend("\(api)/v1/runs/\(pyQuote(run))", headers)
            var asked = Set<String>()
            for control in now.list("pending_controls") where control.text("kind") == "approval" {
                let shown = control.object("payload") ?? control, id = control.text("prompt_id")
                let what = ["command", "description", "prompt", "message"].map { shown.text($0) }.first { !$0.isEmpty }
                    // Nothing it is known by: all of it, so nobody allows what they can't see.
                    ?? String(decoding: botJson(shown), as: UTF8.self)
                asked.insert(id)
                if open.insert(id).inserted {
                    events.asks(BotApproval(id: id, kind: .hermes, what: what, run: run,
                                            generation: control["execution_generation"] != nil ? control.whole("execution_generation") : now.whole("execution_generation")))
                }
            }
            open.subtracting(asked).forEach(events.settled)
            open = asked
            let out = now.text("output").trimmingCharacters(in: .whitespacesAndNewlines)
            switch now.text("status") {
            case "completed", "failed", "cancelled", "interrupted", "unknown":
                // A turn that ran out of steps still says what it found.
                guard !out.isEmpty else { throw BotError(.failed, String(now.text("error").prefix(200))) }
                return out
            default: return nil
            }
        }
    }

    func resolve(_ a: BotApproval, allow: Bool) async throws {
        _ = try await agentSend("\(api)/v1/runs/\(pyQuote(a.run))/approval", headers,
                                ["request_id": a.id, "execution_generation": a.generation, "choice": allow ? "once" : "deny"])
    }
}

/// Manus: a task in the person's account, gone on with for the questions that follow within the hour.
final class ManusBot: BotLink, @unchecked Sendable {
    private let api: String, headers: [String: String], events: BotEvents
    private let lock = NSLock()
    private var task: String, usedAt: Double

    init(_ c: BotConfig, _ events: BotEvents, api: String = BotKind.manus.api) {
        self.api = api; headers = ["x-manus-api-key": c.secret]; self.events = events
        let p = c.session.split(separator: "|").map(String.init)
        task = p.first ?? ""; usedAt = p.count > 1 ? Double(p[1]) ?? 0 : 0
    }

    private func send(_ path: String, _ body: JSON? = nil) async throws -> JSON {
        let a = try await agentSend("\(api)/\(path)", headers, body)
        if a["ok"] as? Bool == false {
            let code = a.object("error")?.text("code") ?? ""
            throw BotError(code == "unauthenticated" ? .refused : .failed, code)
        }
        return a
    }

    func check() async throws { _ = try await send("user.me") }

    private func latest(_ id: String) async throws -> [JSON] {
        try await send("task.listMessages?task_id=\(pyQuote(id))&order=desc&limit=30").list("messages")
    }

    func ask(_ text: String, past: [Exchange]) async throws -> String {
        let message: JSON = ["content": [["type": "text", "text": "\(BotWords.agent)\n\n\(text)"]]]
        let now = Date().timeIntervalSince1970
        let known = lock.withLock { !task.isEmpty && now - usedAt < 3600 ? task : nil }
        var before = Set<String>(), id = ""
        if let known {
            // What the task already held is no answer to this.
            before = Set(try await latest(known).map { $0.text("id") })
            _ = try await send("task.sendMessage", ["task_id": known, "message": message])
            id = known
        } else { id = try await send("task.create", ["message": message]).text("task_id") }
        guard !id.isEmpty else { throw BotError(.failed, "no task") }
        let kept = id
        lock.withLock { task = kept; usedAt = now }
        events.keep { $0.session = "\(kept)|\(now)" }
        return try await poll(2, 10) {
            let fresh = try await latest(kept).filter { !before.contains($0.text("id")) }
            let words = (fresh.first { $0.text("type") == "assistant_message" }?.object("assistant_message")?.text("content") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let state = fresh.first { $0.text("type") == "status_update" }?.object("status_update") ?? [:]
            switch state.text("agent_status") {
            case "stopped":
                guard !words.isEmpty else { throw BotError(.failed, "it answered without words") }
                return words
            case "error":
                throw BotError(.failed, String((fresh.first { $0.text("type") == "error_message" }?.object("error_message")?.text("content") ?? "the task failed").prefix(200)))
            case "waiting":
                let d = state.object("status_detail") ?? [:], why = d.text("waiting_description")
                if ["messageAskUser", "cascadeAskUser"].contains(d.text("waiting_for_event_type")) { return words.isEmpty ? why : words }
                return [words, why, "Open Manus to go on."].filter { !$0.isEmpty }.joined(separator: " ")
            default: return nil
            }
        }
    }
}

/// A ChatGPT dot. OpenAI has no API for one, so its chat is written in as ChatGPT's page does, from that page. It can stop
/// working whenever the page changes. Ported from Visor's agents/DotLink.kt.
public final class DotBot: BotLink, @unchecked Sendable {
    /// Runs the body of an async function on chatgpt.com, in the web view where the person signed in: the JSON it returned.
    public typealias Page = @Sendable (String) async throws -> String
    public static let home = "https://chatgpt.com/", login = "https://chatgpt.com/auth/login"
    /// Tells whether somebody is signed in on the page it runs on.
    public static let signedIn = "if (location.origin !== 'https://chatgpt.com') return { yes: false };" +
        "const r = await fetch('/api/auth/session', { cache: 'no-store' }); const s = r.ok ? await r.json() : {}; return { yes: !!s.accessToken };"

    private let c: BotConfig, page: Page
    public init(_ c: BotConfig, page: @escaping Page) { self.c = c; self.page = page }

    private var at: JSON { ["dot": c.dot, "account": c.account] }

    public func check() async throws { _ = try await Self.call(page, "const d = await api('/tbo/' + a.dot); return { ok: d.id === a.dot };", at) }

    public func ask(_ text: String, past: [Exchange]) async throws -> String {
        let sent = try await Self.call(page, Self.send, at.merging(["text": "\(BotWords.agent)\n\n\(text)", "id": UUID().uuidString.lowercased()]) { a, _ in a })
        let where_ = at.merging(["room": sent.text("room"), "message": sent.text("message")]) { a, _ in a }
        return try await poll(0.7, 4) {
            let t = try await Self.call(page, Self.read, where_).text("text").trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? nil : t
        }
    }

    /// The dots of the account signed in on `page`.
    public static func list(_ page: Page) async throws -> [(id: String, name: String, account: String)] {
        let found = try await call(page, "const l = await api('/tbo?limit=25&include_room_preview=false'); return { account: s.account.id, items: (l.items || []).map(i => ({ id: i.id, name: i.display_name || '' })) };", [:])
        return found.list("items").filter { !$0.text("id").isEmpty }.map {
            ($0.text("id"), $0.text("name").isEmpty ? "Dot" : String($0.text("name").prefix(40)), found.text("account"))
        }
    }

    /// Runs `body` with `s`, the page's session, `a`, the arguments, and `api`, a request to ChatGPT as its page makes them.
    private static func call(_ page: Page, _ body: String, _ arguments: JSON) async throws -> JSON {
        // A slash in "</script>" or a line separator would end the literal early.
        let literal = String(decoding: botJson(arguments), as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        let text: String
        do { text = try await page("const a = \(literal);\n\(prepare)\ntry { \(body) } catch (e) { return { error: e.status ? 'http' : 'network', status: e.status || 0 }; }") }
        catch let e as CancellationError { throw e } catch { throw BotError(.unreachable, "ChatGPT's page did not load") }
        guard let o = botObject(Data(text.utf8)) else { throw BotError(.unreachable, "ChatGPT's page did not answer") }
        let status = o.whole("status")
        switch o.text("error") {
        case "": return o
        case "login": throw BotError(.signIn, "signed out of ChatGPT")
        case "http": throw BotError(status == 401 ? .signIn : status == 403 || status == 404 ? .refused : .failed, "ChatGPT answered \(status)")
        default: throw BotError(.unreachable, "no connection to ChatGPT")
        }
    }

    private static let prepare = """
    if (location.origin !== 'https://chatgpt.com') return { error: 'network' };
    let s;
    try {
      const r = await fetch('/api/auth/session', { cache: 'no-store' });
      if (!r.ok) return { error: 'http', status: r.status };
      s = await r.json();
    } catch (e) { return { error: 'network' }; }
    if (!s || !s.accessToken || !s.account || !s.account.id) return { error: 'login' };
    if (a.account && a.account !== s.account.id) return { error: 'login' };
    const api = async (path, body) => {
      const headers = { Authorization: 'Bearer ' + s.accessToken, 'ChatGPT-Account-Id': s.account.id };
      if (body) headers['Content-Type'] = 'application/json';
      const r = await fetch('/backend-api' + path, { method: body ? 'POST' : 'GET', headers, cache: 'no-store', body: body ? JSON.stringify(body) : undefined });
      if (!r.ok) throw { status: r.status };
      return r.json();
    };
    """

    private static let send = """
    const d = await api('/tbo/' + a.dot);
    const room = d.messaging_room_id;
    if (!room) return { error: 'http', status: 404 };
    const m = await api('/messaging/rooms/' + room + '/messages', { content: { text: a.text, attachments: [] }, request_id: a.id, idempotency_token: a.id });
    return { room, message: m.id || m.message_id };
    """

    // The dot's rows after the question, the first with words; one in reply to another message is not for it.
    private static let read = """
    const l = await api('/messaging/rooms/' + a.room + '/messages?limit=32&after=' + encodeURIComponent(a.message));
    for (const m of l.items || l.data || []) {
      if ((m.id || m.message_id) === a.message) continue;
      if (m.role !== 'assistant' && !String(m.account_user_id || '').startsWith('calpico-member-')) continue;
      const to = m.reply_to_message_id || (m.message_metadata || {}).reply_to_message_id;
      if (to && to !== a.message) continue;
      const text = ((m.content || {}).text || m.text || '').trim();
      if (text) return { text };
    }
    return {};
    """
}
