import Foundation

/// Everyone who can answer a press of the glasses' button. Ported from Visor's Providers.kt and agents/Agent.kt.
public enum BotKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case chatgpt, claude, muse, dot, grokBot
    case apple
    case openclaw, hermes, manus
    case openai, anthropic, gemini, grok, openrouter, groq, server

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .chatgpt: return "ChatGPT"
        case .claude: return "Claude"
        case .muse: return "Muse"
        case .dot: return "ChatGPT dot"
        case .grokBot: return "Grok Bot"
        case .apple: return "Apple Intelligence"
        case .openclaw: return "OpenClaw"
        case .hermes: return "Hermes"
        case .manus: return "Manus"
        case .openai: return "OpenAI"
        case .anthropic: return "Claude API"
        case .gemini: return "Gemini"
        case .grok: return "Grok"
        case .openrouter: return "OpenRouter"
        case .groq: return "Groq"
        case .server: return "Other server"
        }
    }

    /// Where its API lives.
    var api: String {
        switch self {
        case .chatgpt, .openai: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com/v1"
        case .gemini: return "https://generativelanguage.googleapis.com/v1beta"
        case .grok: return "https://api.x.ai/v1"
        case .openrouter: return "https://openrouter.ai/api/v1"
        case .groq: return "https://api.groq.com/openai/v1"
        case .manus: return "https://api.manus.ai/v2"
        default: return ""
        }
    }

    /// The page where a key is made.
    public var keyPage: URL? {
        switch self {
        case .openai: return URL(string: "https://platform.openai.com/api-keys")
        case .anthropic: return URL(string: "https://console.anthropic.com/settings/keys")
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")
        case .grok: return URL(string: "https://console.x.ai")
        case .openrouter: return URL(string: "https://openrouter.ai/settings/keys")
        case .groq: return URL(string: "https://console.groq.com/keys")
        case .manus: return URL(string: "https://manus.im/app?show_settings=integrations&app_name=api")
        default: return nil
        }
    }

    /// It lists models to pick from.
    public var hasModels: Bool {
        switch self {
        case .chatgpt, .openai, .anthropic, .gemini, .grok, .openrouter, .groq, .server: return true
        default: return false
        }
    }
}

/// One connected bot. It holds the keys, so it's only ever kept in the Keychain.
public struct BotConfig: Codable, Sendable, Equatable {
    public var kind: BotKind
    /// The account or the bot's own name, for the settings.
    public var name = ""
    public var url = ""
    /// The key, token or cookie.
    public var secret = ""
    public var model = ""
    public var modelName = ""
    /// Claude's organization; the dot and the ChatGPT account it lives in.
    public var account = ""
    public var dot = ""
    /// OpenClaw knows this phone by the Ed25519 key made from this, in Base64.
    public var seed = ""
    /// The conversation to go on with, where the bot's side needs it named.
    public var session = ""
    /// What a sign-in has besides its token.
    public var refresh = ""
    public var expires: Double = 0
    public var client = ""
    public var host = ""

    public init(kind: BotKind) { self.kind = kind }

    /// What the glasses call it.
    public var spokenName: String { kind == .server || kind == .dot || kind == .muse ? (name.isEmpty ? kind.title : name) : kind.title }
}

/// Why a bot did not answer, sorted by what the person can do about it.
public struct BotError: Error, LocalizedError, Equatable {
    public enum Why: Sendable { case unreachable, refused, signIn, expired, notACode, notAnAgent, notSecure, credit, limit, model, plan, noMuse, failed }
    public let why: Why
    /// For the log: never a secret.
    public let message: String
    public init(_ why: Why, _ message: String = "") { self.why = why; self.message = message }
    public var errorDescription: String? { message }
    /// No internet.
    public var offline: Bool { why == .unreachable && ["network -1009", "network -1020"].contains(message) }
    /// The question never left the phone: no internet, no such host, or nobody there.
    public var unsent: Bool { offline || (why == .unreachable && ["network -1003", "network -1004"].contains(message)) }

    /// What the glasses say.
    public func spoken(_ name: String) -> String {
        switch why {
        case .unreachable, .notAnAgent, .notSecure: return "I can't reach \(name) right now."
        case .refused, .signIn, .expired, .plan, .noMuse, .notACode: return "\(name) needs you to connect again. Open Myta on your phone."
        case .credit: return "Your \(name) account is out of credit."
        case .limit: return "You've reached your \(name) limit for now."
        case .model: return "That model isn't available. Pick another in Myta."
        case .failed: return "\(name) couldn't answer that."
        }
    }

    /// What the settings show.
    public func shown(_ name: String) -> String {
        switch why {
        case .unreachable: return "Couldn't reach \(name)"
        case .refused: return "\(name) didn't accept that"
        case .signIn: return "Sign in again"
        case .expired: return "That code has expired. Make a new one."
        case .notACode: return "That isn't a setup code"
        case .notAnAgent: return "Nothing there answers like \(name)"
        case .notSecure: return "Use an https address"
        case .credit: return "Out of credit"
        case .limit: return "Limit reached for now"
        case .model: return "Pick another model"
        case .plan: return "ChatGPT isn't sharing your plan with Myta. Check its usage settings."
        case .noMuse: return "This Meta account has no Muse"
        case .failed: return message.isEmpty ? "That didn't work" : message
        }
    }
}

/// Something an agent may only do with the wearer's leave. `what` is the exact command or action.
public struct BotApproval: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let kind: BotKind
    public let what: String
    var type = ""
    var run = ""
    var generation: Int64 = 0
    var expiresAt: Int64 = 0
}

/// What a bot tells the app while it works.
public struct BotEvents: Sendable {
    public var asks: @Sendable (BotApproval) -> Void
    public var settled: @Sendable (String) -> Void
    /// Something to keep changed (a renewed token, a conversation to go on with).
    public var keep: @Sendable (@Sendable @escaping (inout BotConfig) -> Void) -> Void
    public var note: @Sendable (String) -> Void
    public init(asks: @escaping @Sendable (BotApproval) -> Void = { _ in }, settled: @escaping @Sendable (String) -> Void = { _ in },
                keep: @escaping @Sendable (@Sendable @escaping (inout BotConfig) -> Void) -> Void = { _ in },
                note: @escaping @Sendable (String) -> Void = { _ in }) {
        self.asks = asks; self.settled = settled; self.keep = keep; self.note = note
    }
}

public struct Exchange: Codable, Sendable, Equatable {
    public let asked: String
    public let answer: String
    public init(asked: String, answer: String) { self.asked = asked; self.answer = answer }
}

/// A connection to one bot.
public protocol BotLink: Sendable {
    /// Hands over `text` and waits for the whole answer. `past` is what was said before, oldest first.
    func ask(_ text: String, past: [Exchange]) async throws -> String
    /// Throws when it cannot be asked now.
    func check() async throws
    func resolve(_ approval: BotApproval, allow: Bool) async throws
    func close()
}

public extension BotLink {
    func resolve(_ approval: BotApproval, allow: Bool) async throws {}
    func close() {}
}

public struct BotModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public var created: Double = 0
}

enum BotWords {
    /// How to answer, for a model.
    static let system = "You are the voice assistant in a pair of Meta smart glasses, run by the wearer's own app, Myta. " +
        "Everything you write is spoken aloud through the glasses' speakers, so answer in one to three short, natural sentences " +
        "unless asked for more. No lists, markdown, emoji, URLs or citations. Never promise to do something later: you can only " +
        "answer now. Reply in the language the wearer speaks."
    /// The same for an agent, which can act.
    static let agent = "[Spoken through the wearer's smart glasses with the Myta app. The answer is read aloud: one to three short, " +
        "natural sentences, no lists, markdown, emoji or links, in the wearer's language.]"

    /// An answer as words to say: citations, links, addresses and markdown marks go, the words stay.
    public static func spoken(_ text: String, limit: Int = 1500) -> String {
        var t = text
        func cut(_ pattern: String, _ with: String) { t = t.replacingOccurrences(of: pattern, with: with, options: .regularExpression) }
        cut("(?s)<think>.*?</think>", "")
        cut(#"\s*\(\s*\[[^\]]*\]\([^)]*\)\s*\)|\s*\[\[?\d+\]?\]\([^)]*\)"#, "")
        cut(#"\[([^\]]+)\]\(https?://[^)]*\)"#, "$1")
        cut(#"\s*\(?https?://[^\s)]+\)?"#, "")
        cut(#"(\*\*|__|`+)"#, "")
        cut(#"(?m)^\s{0,3}(#{1,6}|[-*•])\s+"#, "")
        cut(#"\s*\n\s*"#, " ")
        cut(#"[ \t]{2,}"#, " ")
        cut(#" +([.,;:!?])"#, "$1")
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > limit else { return t }
        // Too long to listen to: up to the last whole sentence.
        let head = String(t.prefix(limit))
        if let end = head.lastIndex(where: { ".!?。؟".contains($0) }), head.distance(from: head.startIndex, to: end) > limit / 2 { return String(head[...end]) }
        return head + "…"
    }
}

public func spokenAnswer(_ text: String) -> String { BotWords.spoken(text) }
