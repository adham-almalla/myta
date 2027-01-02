import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

/// The connection `c` asks for. The dot runs in a page, so the app makes that one.
public func botLink(_ c: BotConfig, _ events: BotEvents = BotEvents()) -> BotLink? {
    switch c.kind {
    case .grokBot, .dot: return nil
    case .chatgpt: return ChatGPTBot(c, events)
    case .claude: return ClaudeBot(c, events)
    case .muse: return MuseBot(c, events)
    case .apple: return AppleBot()
    case .openclaw: return ClawBot(c, events)
    case .hermes: return HermesBot(c, events)
    case .manus: return ManusBot(c, events)
    case .openai, .anthropic, .gemini, .grok, .openrouter, .groq, .server: return ApiBot(c)
    }
}

/// What a connected bot has to choose from.
public func botModels(_ c: BotConfig, _ events: BotEvents = BotEvents()) async throws -> [BotModel] {
    c.kind == .chatgpt ? try await ChatGPTBot(c, events).models() : try await ApiBot(c).models()
}

/// Takes another model without a new connection, where a new one could lose a sign-in being renewed.
public func linkUse(_ l: BotLink?, model: String) -> Bool {
    guard let l = l as? ChatGPTBot else { return false }
    l.use(model)
    return true
}

public func linkModels(_ l: BotLink) async throws -> [BotModel] {
    if let l = l as? ChatGPTBot { return try await l.models() }
    return try await (l as? ApiBot)?.models() ?? []
}

public func firstModel(_ kind: BotKind, _ all: [BotModel]) -> BotModel? { ApiBot.first(kind, all) }

/// A login to Meta kept for Muse, as its connection.
public func museConfig(login: String) -> BotConfig {
    var c = BotConfig(kind: .muse)
    c.secret = login; c.host = MuseBot.node()
    return c
}

/// The phone's own model: nothing leaves the phone, and it answers offline.
public final class AppleBot: BotLink, Sendable {
    public static var available: Bool {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *), case .available = SystemLanguageModel.default.availability { return true }
        #endif
        return false
    }
    public func check() async throws { if !Self.available { throw BotError(.unreachable, "Apple Intelligence is off") } }
    public func ask(_ text: String, past: [Exchange]) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26, macOS 26, *), Self.available {
            let before = past.suffix(4).map { "Wearer: \($0.asked)\nYou: \($0.answer)" }.joined(separator: "\n")
            let session = LanguageModelSession(instructions: BotWords.system + (before.isEmpty ? "" : "\nWhat was said before:\n\(before)"))
            do { return try await session.respond(to: text).content } catch let e as CancellationError { throw e } catch { throw BotError(.failed, "Apple Intelligence: \(error)") }
        }
        #endif
        throw BotError(.unreachable, "Apple Intelligence is off")
    }
}
