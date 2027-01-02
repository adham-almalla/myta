import Foundation

/// Claude with the person's own claude.ai account, through the requests its web page makes. It isn't an API Anthropic offers
/// for this, so it can stop working whenever the page changes.
public final class ClaudeBot: BotLink, @unchecked Sendable {
    public static let home = "https://claude.ai", login = "https://claude.ai/login"
    static let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
    private static let root = "00000000-0000-4000-8000-000000000000"
    private let c: BotConfig, events: BotEvents, base: String
    private let lock = NSLock()
    /// The chat, and the message the next one follows.
    private var chat = "", leaf = ""

    public init(_ c: BotConfig, _ events: BotEvents = BotEvents(), base: String = ClaudeBot.home) {
        self.c = c; self.events = events; self.base = base
        let p = c.session.split(separator: "|").map(String.init)
        if p.count == 2 { chat = p[0]; leaf = p[1] }
    }

    private var headers: [String: String] {
        ["cookie": "sessionKey=\(c.secret)" + (c.account.isEmpty ? "" : "; lastActiveOrg=\(c.account)"), "origin": Self.home, "referer": Self.home + "/",
         "accept": "application/json", "content-type": "application/json", "user-agent": Self.agent]
    }

    private static func refused(_ code: Int, _ data: Data) -> BotError {
        // An ended sign-in comes as 403.
        if code == 403, String(decoding: data.prefix(4000), as: UTF8.self).contains("session_invalid") { return BotError(.signIn, "signed out of Claude") }
        switch code {
        case 401: return BotError(.signIn, "signed out of Claude")
        case 403: return BotError(.refused, "Claude answered 403")
        case 429: return BotError(.limit, "Claude's limit")
        case 500...: return BotError(.unreachable, "Claude answered \(code)")
        default: return BotError(.failed, "Claude answered \(code)")
        }
    }

    private func send(_ path: String, _ body: JSON? = nil) async throws -> Data {
        let a = try await BotHTTP.shared.send("\(base)/api/\(path)", headers: headers, body: body.map { botJson($0) })
        guard (200..<300).contains(a.code) else { throw Self.refused(a.code, a.data) }
        return a.data
    }

    /// The organization to ask in: one that chats, rather than one only for the API.
    public func organization() async throws -> (id: String, name: String) {
        let d = try await send("organizations")
        let all = ((try? JSONSerialization.jsonObject(with: d)) as? [Any])?.compactMap { $0 as? JSON }.filter { !$0.text("uuid").isEmpty } ?? []
        guard let o = all.first(where: { ($0["capabilities"] as? [String])?.contains("chat") == true }) ?? all.first else { throw BotError(.failed, "no Claude account") }
        return (o.text("uuid"), o.text("name"))
    }

    public func check() async throws { _ = try await organization() }

    private func keep(_ chat: String, _ leaf: String) {
        lock.withLock { self.chat = chat; self.leaf = leaf }
        let s = chat.isEmpty ? "" : "\(chat)|\(leaf)"
        events.keep { $0.session = s }
    }

    public func ask(_ text: String, past: [Exchange]) async throws -> String {
        let (known, from) = lock.withLock { (chat, leaf) }
        // The wearer started over, or there was no chat yet.
        if known.isEmpty || past.isEmpty { return try await begin(text, past) }
        do { return try await complete(known, from, text) } catch let e as BotError where e.message == "Claude answered 404" || e.message == "Claude answered 409" {
            // Deleted, or gone on with elsewhere. Neither took the message, so it goes into a new chat.
            return try await begin(text, past)
        }
    }

    private func begin(_ text: String, _ past: [Exchange]) async throws -> String {
        let id = UUID().uuidString.lowercased()
        _ = try await send("organizations/\(c.account)/chat_conversations", ["uuid": id, "name": "", "include_conversation_preferences": true])
        let before = past.isEmpty ? "" : "What was said before:\n" + past.map { "Me: \($0.asked)\nYou: \($0.answer)" }.joined(separator: "\n") + "\n\n"
        return try await complete(id, Self.root, "\(BotWords.agent)\n\n\(before)\(text)")
    }

    private func complete(_ chat: String, _ parent: String, _ text: String) async throws -> String {
        let human = UUID().uuidString.lowercased()
        var leaf = UUID().uuidString.lowercased(), words = "", stopped = false
        let body: JSON = [
            "prompt": text, "parent_message_uuid": parent, "turn_message_uuids": ["human_message_uuid": human, "assistant_message_uuid": leaf],
            "timezone": TimeZone.current.identifier, "locale": "en-US", "attachments": [Any](), "files": [Any](), "sync_sources": [Any](), "rendering_mode": "messages",
            "tools": [["type": "web_search_v0", "name": "web_search"]],
        ]
        do {
            try await BotHTTP.shared.events("\(base)/api/organizations/\(c.account)/chat_conversations/\(chat)/completion", headers: headers, body: botJson(body), timeout: 120,
                                            refused: Self.refused) { e in
                switch e.text("type") {
                case "message_start":
                    // Claude may give the answer another id than the one asked for.
                    if let id = e.object("message")?.text("uuid"), !id.isEmpty { leaf = id }
                case "content_block_start":
                    // What it said before it looked something up is not the answer.
                    if e.object("content_block")?.text("type").contains("tool") == true { words = "" }
                case "content_block_delta":
                    if e.object("delta")?.text("type") == "text_delta" { words += e.object("delta")?.text("text") ?? "" }
                case "completion": words += e.text("completion")
                case "error":
                    let why = e.object("error") ?? [:]
                    throw BotError(why.text("type").contains("rate") ? .limit : .failed, String(why.text("message").prefix(200)))
                case "message_stop": stopped = true; return true
                default: break
                }
                return false
            }
        } catch let e as BotError where e.why == .unreachable && !e.message.hasPrefix("Claude answered") && !e.unsent {
            // The connection went, not the question: the answer is in the chat.
            (words, leaf) = try await look(chat, human, text)
            stopped = true
        }
        if !stopped, words.isEmpty { (words, leaf) = try await look(chat, human, text) }
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BotError(.failed, "it answered without words") }
        keep(chat, leaf)
        return words
    }

    /// The answer as the chat has it, once it's there.
    private func look(_ chat: String, _ human: String, _ text: String) async throws -> (String, String) {
        let until = Date().addingTimeInterval(180)
        var leaf = "", last = ""
        let words = try await poll(1, 5) {
            guard Date() < until else { throw BotError(.failed, "no answer in the chat") }
            guard let all = botObject(try await send("organizations/\(c.account)/chat_conversations/\(chat)?tree=True&rendering_mode=messages&render_all_tools=true"))?.list("chat_messages") else { return nil }
            func said(_ m: JSON) -> String {
                let parts = m.list("content")
                return parts.isEmpty ? m.text("text") : ApiBot.claudeWords(parts)
            }
            guard let asked = all.last(where: { $0.text("sender") == "human" && ($0.text("uuid") == human || said($0) == text) })?.text("uuid"),
                  let answer = all.last(where: { $0.text("sender") == "assistant" && $0.text("parent_message_uuid") == asked }) else { return nil }
            leaf = answer.text("uuid")
            let now = said(answer)
            // Whole when it says so, or when it stopped growing.
            if !now.isEmpty, !answer.text("stop_reason").isEmpty || now == last { return now }
            last = now
            return nil
        }
        return (words, leaf)
    }
}
