import Foundation

/// A model asked over its own API, with the person's key. Ported from Visor's Brain.kt and Models.kt, without its tools.
final class ApiBot: BotLink, @unchecked Sendable {
    private let c: BotConfig
    private let base: String
    /// What a server refused (a reasoning setting, web search), left out from then on.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var refused = Set<String>()
    private static let thinking = 4000, answer = 400

    init(_ c: BotConfig, base: String? = nil) {
        self.c = c
        self.base = base ?? (c.kind == .server ? Self.serverBase(c.url) : c.kind.api)
    }

    static func serverBase(_ url: String) -> String {
        var u = addressOf(url)
        if u.hasSuffix("/chat/completions") { u.removeLast("/chat/completions".count) }
        let rest = u.range(of: "://").map { u[$0.upperBound...] } ?? u[...]
        return rest.contains("/") ? u : u + "/v1"
    }

    private static func isRefused(_ k: String) -> Bool { lock.withLock { refused.contains(k) } }
    private static func refuse(_ k: String) { lock.withLock { _ = refused.insert(k) } }

    private var bearer: [String: String] { c.secret.isEmpty ? [:] : ["authorization": "Bearer \(c.secret)"] }
    private var claude: [String: String] { ["x-api-key": c.secret, "anthropic-version": "2023-06-01"] }

    private func post(_ url: String, _ headers: [String: String], _ body: JSON) async throws -> JSON {
        try secured(url)
        return try await patiently {
            let a = try await BotHTTP.shared.send(url, headers: headers.merging(["content-type": "application/json"]) { x, _ in x },
                                                  body: botJson(body), timeout: c.kind == .server ? 300 : 60)
            guard (200..<300).contains(a.code) else { throw refusal(a.code, a.data) }
            guard let o = botObject(a.data) else { throw BotError(.notAnAgent, "not JSON") }
            return o
        }
    }

    func check() async throws { _ = try await models() }

    func ask(_ text: String, past: [Exchange]) async throws -> String {
        // Web search goes along; a model that refuses it is asked again without.
        let key = "search \(c.kind.rawValue) \(c.model)"
        let search = c.kind != .server && !Self.isRefused(key)
        do { return try await ask(text, past, search: search) } catch let e as BotError where search && e.why == .failed && e.message.contains("answered 4") {
            let words = try await ask(text, past, search: false)
            Self.refuse(key)
            return words
        }
    }

    private func ask(_ text: String, _ past: [Exchange], search: Bool) async throws -> String {
        let words: String
        switch c.kind {
        case .anthropic: words = try await askClaude(text, past, search)
        case .gemini: words = try await askGemini(text, past, search)
        case .openai, .grok: words = try await askResponses(text, past, search)
        default: words = try await askChat(text, past, search)
        }
        guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw BotError(.failed, "it answered without words") }
        return words
    }

    // MARK: Claude

    private func askClaude(_ text: String, _ past: [Exchange], _ search: Bool) async throws -> String {
        var messages: [JSON] = past.flatMap { [["role": "user", "content": $0.asked], ["role": "assistant", "content": $0.answer]] }
        messages.append(["role": "user", "content": text])
        let effort = "effort \(c.model)"
        for _ in 0..<4 {
            func body() -> JSON {
                var b: JSON = ["model": c.model, "max_tokens": Self.answer + Self.thinking, "system": BotWords.system, "messages": messages]
                if search { b["tools"] = [["type": "web_search_20250305", "name": "web_search", "max_uses": 2] as JSON] }
                if !Self.isRefused(effort) { b["output_config"] = ["effort": "low"] }
                return b
            }
            let a: JSON
            do { a = try await post("\(base)/messages", claude, body()) } catch let e as BotError
                where e.message.contains("answered 400") && !Self.isRefused(effort) && (e.message.contains("effort") || e.message.contains("output_config")) {
                Self.refuse(effort)
                a = try await post("\(base)/messages", claude, body())
            }
            let blocks = a.list("content")
            // A long search is handed back half done, to be sent again as it is.
            if a.text("stop_reason") == "pause_turn" { messages.append(["role": "assistant", "content": blocks]); continue }
            return Self.claudeWords(blocks)
        }
        throw BotError(.failed, "it kept searching")
    }

    static func claudeWords(_ blocks: [JSON]) -> String {
        let last = blocks.lastIndex { ["server_tool_use", "web_search_tool_result"].contains($0.text("type")) }.map { $0 + 1 } ?? 0
        return blocks[last...].filter { $0.text("type") == "text" }.map { $0.text("text") }.joined()
    }

    // MARK: Chat Completions

    private func askChat(_ text: String, _ past: [Exchange], _ search: Bool) async throws -> String {
        var messages: [JSON] = [["role": "system", "content": BotWords.system]]
        for e in past { messages += [["role": "user", "content": e.asked], ["role": "assistant", "content": e.answer]] }
        messages.append(["role": "user", "content": text])
        let url = "\(base)/chat/completions"
        let model = c.model.isEmpty ? (try await models().first?.id ?? "") : c.model
        let noThink = "reasoning \(url) \(model)", completion = "completion \(url) \(model)"
        for _ in 0..<3 {
            let quiet = !Self.isRefused(noThink), newer = Self.isRefused(completion)
            var b: JSON = ["model": model, "messages": messages, "stream": false]
            // Told not to think, a short answer does; one that thinks anyway needs the room.
            b[newer ? "max_completion_tokens" : "max_tokens"] = quiet ? Self.answer * 2 : Self.answer + Self.thinking
            if quiet { b["reasoning_effort"] = "none" }
            if search {
                if c.kind == .openrouter { b["tools"] = [["type": "openrouter:web_search"]] }
                if c.kind == .groq { b["tools"] = [["type": "browser_search"]] }
            }
            do {
                let choice = try await post(url, bearer, b).list("choices").first ?? [:]
                let words = Self.messageWords(choice.object("message") ?? [:])
                if words.isEmpty, choice.text("finish_reason") == "length", quiet { Self.refuse(noThink); continue }
                return words
            } catch let e as BotError where e.message.contains("answered 400") {
                if !newer, e.message.contains("max_completion_tokens") { Self.refuse(completion) }
                else if quiet { Self.refuse(noThink) }
                else { throw e }
            }
        }
        throw BotError(.failed, "it refused the question")
    }

    static func messageWords(_ m: JSON) -> String {
        let t = (m["content"] as? String) ?? m.list("content").filter { $0.text("type") == "text" }.map { $0.text("text") }.joined(separator: "\n")
        return t.replacingOccurrences(of: "(?s)<think>.*?</think>", with: "", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Responses

    static func responsesBody(_ model: String, _ text: String, _ past: [Exchange], search: Bool) -> JSON {
        var input: [JSON] = []
        for e in past { input += [["role": "user", "content": e.asked], ["role": "assistant", "content": e.answer]] }
        input.append(["role": "user", "content": [["type": "input_text", "text": text]]])
        var b: JSON = ["model": model, "instructions": BotWords.system, "input": input, "store": false]
        if search { b["tools"] = [["type": "web_search"]] }
        return b
    }

    static func responseWords(_ items: [JSON]) -> String {
        let last = items.lastIndex { $0.text("type") == "web_search_call" }.map { $0 + 1 } ?? 0
        return items[last...].filter { $0.text("type") == "message" && $0.text("phase") != "commentary" }
            .flatMap { $0.list("content") }.filter { $0.text("type") == "output_text" }.map { $0.text("text") }.joined()
    }

    private func askResponses(_ text: String, _ past: [Exchange], _ search: Bool) async throws -> String {
        var b = Self.responsesBody(c.model, text, past, search: search)
        b["max_output_tokens"] = Self.answer + Self.thinking
        let key = "reasoning \(c.kind.rawValue) \(c.model)"
        if !Self.isRefused(key) {
            var quick = b
            quick["reasoning"] = ["effort": "low"]
            do { return Self.responseWords(try await post("\(base)/responses", bearer, quick).list("output")) } catch let e as BotError
                where e.message.contains("answered 400") && e.message.lowercased().contains("reasoning") { Self.refuse(key) }
        }
        return Self.responseWords(try await post("\(base)/responses", bearer, b).list("output"))
    }

    // MARK: Gemini

    private func askGemini(_ text: String, _ past: [Exchange], _ search: Bool) async throws -> String {
        func turn(_ role: String, _ t: String) -> JSON { ["role": role, "parts": [["text": t]]] }
        let id = c.model.hasPrefix("models/") ? String(c.model.dropFirst(7)) : c.model
        let contents = past.flatMap { [turn("user", $0.asked), turn("model", $0.answer)] } + [turn("user", text)]
        let key = "gemini \(id)"
        func body(_ quick: Bool) -> JSON {
            var g: JSON = ["maxOutputTokens": Self.answer + Self.thinking]
            if quick { g["thinkingConfig"] = ["thinkingLevel": "low"] }
            var b: JSON = ["systemInstruction": ["parts": [["text": BotWords.system]]], "contents": contents, "generationConfig": g]
            if search { b["tools"] = [["googleSearch": JSON()]] }
            return b
        }
        let url = "\(base)/models/\(id):generateContent", headers = ["x-goog-api-key": c.secret]
        let quick = !id.hasPrefix("gemini-2") && !Self.isRefused(key)
        let a: JSON
        do { a = try await post(url, headers, body(quick)) } catch let e as BotError where quick && e.message.lowercased().contains("thinking") {
            Self.refuse(key)
            a = try await post(url, headers, body(false))
        }
        guard let first = a.list("candidates").first else { throw BotError(.failed, "the model gave no answer") }
        return (first.object("content") ?? [:]).list("parts").filter { !$0.yes("thought") }.map { $0.text("text") }.joined()
    }

    // MARK: Models

    /// The models on offer, newest first. Asking also proves the key.
    func models() async throws -> [BotModel] {
        func get(_ url: String, _ h: [String: String]) async throws -> JSON {
            try secured(url)
            let a = try await BotHTTP.shared.send(url, headers: h, timeout: 15)
            guard (200..<300).contains(a.code) else { throw a.code == 404 ? BotError(.notAnAgent, "HTTP 404") : refusal(a.code, a.data) }
            guard let o = botObject(a.data) else { throw BotError(.notAnAgent, "not JSON") }
            return o
        }
        var all: [BotModel] = []
        switch c.kind {
        case .anthropic:
            var after: String?
            repeat {
                let page = try await get("\(base)/models?limit=1000" + (after.map { "&after_id=\(pyQuote($0))" } ?? ""), claude)
                for m in page.list("data") {
                    let at = ISO8601DateFormatter().date(from: m.text("created_at"))?.timeIntervalSince1970 ?? 0
                    all.append(BotModel(id: m.text("id"), name: m.text("display_name").isEmpty ? m.text("id") : m.text("display_name"), created: at))
                }
                after = page.yes("has_more") && !page.text("last_id").isEmpty ? page.text("last_id") : nil
            } while after != nil
        case .gemini:
            for m in try await get("\(base)/models?pageSize=1000", ["x-goog-api-key": c.secret]).list("models")
            where (m["supportedGenerationMethods"] as? [String])?.contains("generateContent") == true {
                let id = m.text("name").replacingOccurrences(of: "models/", with: "")
                all.append(BotModel(id: id, name: m.text("displayName").isEmpty ? id : m.text("displayName")))
            }
            return all
        default:
            // OpenRouter lists its models to anyone, so the key is asked about by itself.
            if c.kind == .openrouter { _ = try await get("\(base)/key", bearer) }
            all = try await get("\(base)/models", bearer).list("data").map {
                BotModel(id: $0.text("id"), name: $0.text("name").isEmpty ? $0.text("id") : $0.text("name"), created: ($0["created"] as? NSNumber)?.doubleValue ?? 0)
            }
        }
        all = all.filter { !$0.id.isEmpty }
        if c.kind == .openai { all = all.filter { Self.talks($0.id) } }
        if all.isEmpty { throw BotError(.notAnAgent, "it offers no model") }
        return all.sorted { $0.created > $1.created }
    }

    /// OpenAI lists everything it has; these answer in words.
    static func talks(_ id: String) -> Bool {
        let t = id.lowercased()
        guard t.hasPrefix("gpt-") || t.hasPrefix("chatgpt") || t.range(of: "^o[0-9]", options: .regularExpression) != nil else { return false }
        return !["audio", "realtime", "image", "tts", "transcribe", "instruct", "search", "codex", "live"].contains { t.contains($0) }
    }

    /// The model to begin with.
    static func first(_ kind: BotKind, _ all: [BotModel]) -> BotModel? {
        func pick(_ test: (String) -> Bool) -> BotModel? { all.first { test($0.id.lowercased()) } }
        switch kind {
        case .anthropic: return pick { $0.contains("sonnet") } ?? all.first
        case .gemini: return pick { $0.hasPrefix("gemini") && $0.contains("flash") && !$0.contains("lite") && !$0.contains("image") && !$0.contains("tts") && !$0.contains("live") && !$0.contains("preview") }
            ?? pick { $0.contains("flash") } ?? all.first
        case .openai: return pick { $0.contains("mini") } ?? all.first
        case .openrouter: return pick { $0 == "openrouter/auto" } ?? all.first
        case .groq: return pick { $0.contains("gpt-oss-120b") } ?? pick { $0.contains("llama") } ?? all.first
        default: return all.first
        }
    }
}
