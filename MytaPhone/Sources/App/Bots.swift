import Engine
import Foundation
import UIKit
import UserNotifications

/// The bot that gets what you say, and the others you connected. Keys and sign-ins are only in the Keychain.
@MainActor
final class Bots: ObservableObject {
    static let shared = Bots()

    /// The bot the button talks to.
    @Published private(set) var kind: BotKind? {
        didSet { UserDefaults.standard.set(kind?.rawValue ?? "", forKey: "botKind") }
    }
    @Published private(set) var configs: [BotKind: BotConfig] = [:]
    /// What an agent may only do with your leave.
    @Published private(set) var approvals: [BotApproval] = []

    private var links: [BotKind: (id: UUID, link: BotLink)] = [:]
    /// Answers still on their way after the glasses stopped waiting.
    private(set) var late = 0

    private init() {
        for k in BotKind.allCases {
            guard let s = Keychain.read("bot.\(k.rawValue)"), let c = try? JSONDecoder().decode(BotConfig.self, from: Data(s.utf8)) else { continue }
            configs[k] = c
        }
        if let saved = UserDefaults.standard.string(forKey: "botKind") { kind = BotKind(rawValue: saved) }
        // Before there was a choice it was always Grok Bot.
        else if GrokBot.shared.enabled { kind = .grokBot; UserDefaults.standard.set(BotKind.grokBot.rawValue, forKey: "botKind") }
        talk = (try? JSONDecoder().decode(Talk.self, from: Data(contentsOf: Self.talkFile))) ?? Talk()
    }

    var enabled: Bool { kind.map(connected) ?? false }
    func connected(_ k: BotKind) -> Bool { k == .grokBot ? GrokBot.shared.enabled : configs[k] != nil }
    /// The name in the settings.
    var title: String {
        guard let kind, enabled else { return "Choose" }
        if kind == .grokBot { return GrokBot.shared.botName.isEmpty ? kind.title : GrokBot.shared.botName }
        return configs[kind]?.spokenName ?? kind.title
    }

    // MARK: Connecting

    func choose(_ k: BotKind) {
        guard connected(k) else { return }
        kind = k
        GlassesWaker.shared.refresh()
    }

    func connect(_ c: BotConfig) {
        drop(c.kind)
        configs[c.kind] = c
        save(c.kind)
        choose(c.kind)
        // Answers that take longer than the glasses wait come as notifications.
        Task { _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) }
    }

    func disconnect(_ k: BotKind) {
        if k == .grokBot { GrokBot.shared.signOut() }
        drop(k)
        configs[k] = nil
        Keychain.delete("bot.\(k.rawValue)")
        approvals.removeAll { $0.kind == k }
        if talk.kind == k { talk = Talk(); saveTalk() }
        if k == .dot { Task { await DotPage.shared.erase() } }
        if kind == k { kind = nil }
    }

    func change(_ k: BotKind, _ f: (inout BotConfig) -> Void) {
        guard var c = configs[k] else { return }
        f(&c)
        configs[k] = c
        save(k)
    }

    /// Another model, or another dot: the connection is made anew.
    func setModel(_ k: BotKind, _ m: BotModel) { change(k) { $0.model = m.id; $0.modelName = m.name }; if !linkUse(links[k]?.link, model: m.id) { drop(k) } }

    /// What `k` has to choose from, asked over the connection in use.
    func models(_ k: BotKind) async throws -> [BotModel] {
        guard let l = link(k) else { return [] }
        return try await linkModels(l)
    }

    private func save(_ k: BotKind) {
        guard let c = configs[k], let d = try? JSONEncoder().encode(c) else { return }
        Keychain.write("bot.\(k.rawValue)", String(decoding: d, as: UTF8.self))
    }

    private func drop(_ k: BotKind) { links.removeValue(forKey: k)?.link.close() }

    private func link(_ k: BotKind) -> BotLink? {
        if let l = links[k] { return l.link }
        guard let c = configs[k] else { return nil }
        let id = UUID()
        let made = k == .dot ? DotBot(c) { js in try await DotPage.shared.run(js) } : botLink(c, events(k, id))
        if let made { links[k] = (id, made) }
        return made
    }

    private func events(_ k: BotKind, _ id: UUID) -> BotEvents {
        BotEvents(
            asks: { a in Task { @MainActor in Bots.shared.asked(a) } },
            settled: { i in Task { @MainActor in Bots.shared.settle(i) } },
            // A connection since replaced must not write its old token over the new one.
            keep: { f in Task { @MainActor in if Bots.shared.links[k]?.id == id { Bots.shared.change(k, f) } } },
            note: { n in assistantLog("\(k.title): \(n)") }
        )
    }

    // MARK: The conversation

    private struct Talk: Codable { var kind: BotKind?; var said: [Exchange] = []; var at = Date.distantPast }
    private var talk = Talk()
    private static let talkFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("conversation.json")

    private func saveTalk() {
        guard let d = try? JSONEncoder().encode(talk) else { return }
        try? d.write(to: Self.talkFile, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    var hasConversation: Bool { !talk.said.isEmpty }

    func newConversation() {
        let k = talk.kind ?? kind
        objectWillChange.send()
        talk = Talk()
        saveTalk()
        guard let k, configs[k]?.session.isEmpty == false else { return }
        drop(k)
        change(k) { $0.session = "" }
    }

    private func run(_ k: BotKind, _ words: String) async throws -> String {
        // What was said to one bot isn't told to another, and an hour later it's about something else.
        if talk.kind != k { talk = Talk(kind: k) } else if Date().timeIntervalSince(talk.at) > 3600, late == 0 { newConversation(); talk.kind = k }
        talk.at = Date()
        guard let l = link(k) else { throw BotError(.signIn) }
        let said = spokenAnswer(try await l.ask(words, past: talk.said))
        guard !said.isEmpty else { throw BotError(.failed, "it answered without words") }
        if talk.kind == k {
            talk.said = Array((talk.said + [Exchange(asked: words, answer: said)]).suffix(12))
            talk.at = Date()
            saveTalk()
        }
        return said
    }

    // MARK: Asking

    /// The glasses drop an answer that comes 20 seconds after you spoke, and hearing it took some of that.
    private static let patience = 13.0, limit = 16.0
    /// The last answer given to the glasses, to show it if they couldn't say it.
    private var spoken: (name: String, text: String)?
    @MainActor private final class Turn { var result: Result<String, Error>?; var held = false; var late = false }
    private var turns: [Turn] = []

    /// What the glasses say to `words`.
    func ask(_ words: String) async -> String {
        guard let kind, connected(kind) else { return "No bot connected" }
        if kind == .grokBot { return await GrokBot.send(words) }
        let name = configs[kind]?.spokenName ?? kind.title
        if kind != .apple, !Outbox.online { return await keep(words, kind) }
        let turn = Turn()
        turns.append(turn)
        Task {
            do { turn.result = .success(try await run(kind, words)) } catch { turn.result = .failure(error) }
            turns.removeAll { $0 === turn }
            guard turn.late, let r = turn.result else { return }
            late -= 1
            switch r {
            case .success(let said): assistantLog("\(name) answered late"); await notify(name, said)
            case .failure(let e): await notify(name, explain(e, name))
            }
            if late == 0 { StayAwake.hold(3) }
        }
        var until = Date().addingTimeInterval(Self.patience)
        let closed = ButtonAssistant.lastClosed
        if Date().timeIntervalSince(closed) < 30 { until = min(until, closed.addingTimeInterval(Self.limit)) }
        while turn.result == nil, !turn.held, Date() < until { try? await Task.sleep(nanoseconds: 50_000_000) }
        switch turn.result {
        case .success(let said):
            assistantLog("\(name) answered")
            spoken = (name, said)
            return said
        case .failure(let e):
            if (e as? BotError)?.offline == true { return await keep(words, kind) }
            let why = explain(e, name)
            spoken = (name, why)
            return why
        case nil:
            turn.late = true
            late += 1
            return turn.held ? "\(name) needs your approval. Check your phone." : "\(name) is on it. A notification will tell you when it's done."
        }
    }

    private func keep(_ words: String, _ k: BotKind) async -> String {
        await Outbox.shared.add(Outbox.Note(text: words, kind: k))
        return "Saved. I'll ask when you're online"
    }

    /// The glasses couldn't say this: an answer isn't lost for that.
    func unheard(_ reply: String) async {
        guard let s = spoken, s.text == reply else { return }
        spoken = nil
        await notify(s.name, s.text)
    }

    /// Myta was closed while a saved question was being answered. It may have been acted on, so it isn't asked again.
    func interrupted(_ note: Outbox.Note) async {
        await notify(note.kind?.title ?? "Myta", "Myta closed before this was answered: \u{201C}\(note.text)\u{201D}")
    }

    private func explain(_ e: Error, _ name: String) -> String {
        let b = e as? BotError ?? BotError(.failed, "\(type(of: e))")
        assistantLog("\(name): \(b.shown(name))" + (b.message.isEmpty ? "" : " (\(b.message))"))
        return b.spoken(name)
    }

    /// Something said while the phone was offline; its answer comes as a notification.
    func deliver(_ note: Outbox.Note) async -> GrokBot.Delivery {
        guard let k = note.kind, k != .grokBot else { return await GrokBot.deliver(note) }
        guard let name = configs[k]?.spokenName else { return .refused }
        do { await notify(name, try await run(k, note.text)); return .sent } catch {
            if (error as? BotError)?.unsent == true { return .later }
            await notify(name, explain(error, name))
            return .refused
        }
    }

    // MARK: Notifications and approvals

    private func notify(_ title: String, _ body: String) async {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        c.sound = .default
        try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    private func asked(_ a: BotApproval) {
        guard !approvals.contains(where: { $0.id == a.id }) else { return }
        approvals.append(a)
        turns.forEach { $0.held = true }
        let c = UNMutableNotificationContent()
        c.title = "\(configs[a.kind]?.spokenName ?? a.kind.title) needs your approval"
        c.body = a.what
        c.sound = .default
        // A notification cuts long text, and nobody should allow what they can't read: those open Myta.
        if a.what.count <= 120, !a.what.contains("\n"), let d = try? JSONEncoder().encode(a) {
            c.categoryIdentifier = "approval"
            c.userInfo = ["approval": String(decoding: d, as: UTF8.self)]
        }
        let center = UNUserNotificationCenter.current()
        center.setNotificationCategories([UNNotificationCategory(identifier: "approval", actions: [
            UNNotificationAction(identifier: "allow", title: "Allow once", options: [.authenticationRequired]),
            UNNotificationAction(identifier: "deny", title: "Deny", options: [.destructive]),
        ], intentIdentifiers: [])])
        center.add(UNNotificationRequest(identifier: "approval-\(a.id)", content: c, trigger: nil))
    }

    private func settle(_ id: String) {
        approvals.removeAll { $0.id == id }
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["approval-\(id)"])
    }

    func resolve(_ a: BotApproval, allow: Bool) async {
        settle(a.id)
        StayAwake.hold(30)
        do {
            try await link(a.kind)?.resolve(a, allow: allow)
            assistantLog(allow ? "Allowed once" : "Denied")
        } catch {
            _ = explain(error, a.kind.title)
            // Still waiting there, so it can be answered again in Myta.
            if (error as? BotError)?.why == .unreachable, !approvals.contains(a) { approvals.append(a) }
            await notify(a.kind.title, "Your answer didn't get through.")
        }
    }

    /// A button on an approval's notification.
    func answered(_ action: String, _ carried: String) async {
        guard ["allow", "deny"].contains(action), let a = try? JSONDecoder().decode(BotApproval.self, from: Data(carried.utf8)) else { return }
        await resolve(a, allow: action == "allow")
    }
}
