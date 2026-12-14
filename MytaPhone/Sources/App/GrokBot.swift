import CryptoKit
import Foundation
import Security
import UIKit

/// Grok Bot over the private API its own apps use (as Pebble's plugin does): Cursor sign-in in the browser,
/// the user's bots from their box, and messages through Cursor's GrokBotService.
@MainActor
final class GrokBot: ObservableObject {
    static let shared = GrokBot()

    struct Bot: Identifiable, Hashable { let id: String; let name: String }

    @Published private(set) var signedIn = false
    @Published private(set) var bots: [Bot] = []
    @Published private(set) var busy = false
    @Published var problem = ""
    @Published var botId: String {
        didSet { UserDefaults.standard.set(botId, forKey: "grokBotId") }
    }
    @Published private(set) var botName: String {
        didSet { UserDefaults.standard.set(botName, forKey: "grokBotName") }
    }

    /// On: the assistant button sends what you say to the chosen bot.
    var enabled: Bool { signedIn && !botId.isEmpty }

    private var signInTask: Task<Void, Never>?

    private init() {
        botId = UserDefaults.standard.string(forKey: "grokBotId") ?? ""
        botName = UserDefaults.standard.string(forKey: "grokBotName") ?? ""
        signedIn = Keychain.read("grokbot.token") != nil
    }

    func choose(_ bot: Bot) {
        botId = bot.id
        botName = bot.name
    }

    // MARK: Sign-in

    func signIn() {
        signInTask?.cancel()
        let verifierBytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        let verifier = base64Url(Data(verifierBytes))
        let challenge = base64Url(Data(SHA256.hash(data: Data(verifier.utf8))))
        let uuid = UUID().uuidString.lowercased()
        guard let url = URL(string: "https://cursor.com/loginDeepControl?challenge=\(challenge)&uuid=\(uuid)&mode=login&redirectTarget=sand&supportsSelectedTeamLogin=true") else { return }
        UIApplication.shared.open(url)
        busy = true
        problem = ""
        signInTask = Task {
            defer { busy = false }
            let deadline = Date().addingTimeInterval(300)
            while Date() < deadline, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let poll = URL(string: "https://api2.cursor.sh/auth/poll?uuid=\(uuid)&verifier=\(verifier)"),
                      let (data, response) = try? await URLSession.shared.data(from: poll),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let token = body["accessToken"] as? String else { continue }
                Keychain.write("grokbot.token", token)
                if let team = body["selectedTeamId"] as? Int, team > 0 { UserDefaults.standard.set(team, forKey: "grokBotTeam") }
                else { UserDefaults.standard.removeObject(forKey: "grokBotTeam") }
                signedIn = true
                await loadBots()
                return
            }
            if !Task.isCancelled { problem = "Connecting timed out" }
        }
    }

    func signOut() {
        signInTask?.cancel()
        Keychain.delete("grokbot.token")
        UserDefaults.standard.removeObject(forKey: "grokBotTeam")
        signedIn = false
        bots = []
        StayAwake.settingChanged()
    }

    // MARK: Bots

    func loadBots() async {
        guard signedIn else { return }
        busy = true
        defer { busy = false }
        do {
            let call = try await Self.box()
            let data = try await call("listAgents")
            let raw = (data as? [[String: Any]]) ?? ((data as? [String: Any])?["agents"] as? [[String: Any]]) ?? []
            bots = raw.compactMap { a in
                guard let id = (a["id"] ?? a["agentId"]).map({ "\($0)" }) else { return nil }
                return Bot(id: id, name: (a["name"] as? String) ?? (a["title"] as? String) ?? "Untitled bot")
            }
            if botId.isEmpty, bots.count == 1 { choose(bots[0]) }
            problem = ""
        } catch {
            problem = Self.describe(error)
        }
    }

    // MARK: Sending (called from the assistant, off the main actor)

    /// Send [text] to the chosen bot, or keep it to send later. Returns what the glasses say.
    nonisolated static func send(_ text: String) async -> String {
        let note = Outbox.Note(text: text)
        // Older notes go first, so the bot gets them in the order they were said.
        if await Outbox.shared.isEmpty {
            switch await deliver(note) {
            case .sent: return "Sent"
            case .refused: return "Not sent"
            case .noBot: return "No bot connected"
            case .signedOut: await Outbox.shared.add(note); return "Saved. Connect your bot again"
            case .later: await Outbox.shared.add(note); return "Saved. I'll send it when you're online"
            }
        }
        await Outbox.shared.add(note)
        await Outbox.shared.flush()
        return await Outbox.shared.contains(note.id) ? "Saved. I'll send it when you're online" : "Sent"
    }

    enum Delivery { case sent, refused, noBot, signedOut, later }

    /// One try at delivering [note]. Its id travels as the message id, so a retry is the same message.
    nonisolated static func deliver(_ note: Outbox.Note) async -> Delivery {
        let (botId, token) = await MainActor.run { (GrokBot.shared.botId, Keychain.read("grokbot.token")) }
        guard !botId.isEmpty else { return .noBot }
        guard let token else { return .signedOut }
        let body: [String: Any] = [
            "agentId": botId, "messageId": note.id, "text": note.text,
            "sentAtMs": String(note.saidAtMs), "isFork": false, "sessionId": "",
            "source": 2, "initiator": 1,
        ]
        do {
            let reply = try await post("https://api2.cursor.sh/aiserver.v1.GrokBotService/SendGrokBotUserMessage",
                                       headers: apiHeaders(token), body: body)
            if let r = reply as? [String: Any], r["refusal"] != nil, !(r["refusal"] is NSNull) { return .refused }
            return .sent
        } catch HttpFailure.status(let code) where code == 401 {
            return .signedOut
        } catch HttpFailure.status(let code) where (400..<500).contains(code) && code != 408 && code != 429 {
            return .refused
        } catch {
            return .later
        }
    }

    // MARK: HTTP

    enum HttpFailure: Error { case status(Int), noBox, bad }

    nonisolated private static func describe(_ error: Error) -> String {
        switch error {
        case HttpFailure.status(401): return "Connect again"
        case HttpFailure.noBox: return "Your bot isn't available"
        default: return "Couldn't reach your bot"
        }
    }

    nonisolated private static func apiHeaders(_ token: String) -> [String: String] {
        var h = [
            "content-type": "application/json",
            "connect-protocol-version": "1",
            "authorization": "Bearer \(token)",
            "user-agent": "Mozilla/5.0 (compatible; android) AppleWebKit/537.36 (KHTML, like Gecko) Sand/1.0.1 Safari/537.36",
            "x-cursor-client-type": "sand",
            "x-cursor-client-version": "1.0.1",
            "x-sand-box-namespace": "prod",
            "x-ghost-mode": "true",
        ]
        let team = UserDefaults.standard.integer(forKey: "grokBotTeam")
        if team > 0 { h["x-cursor-team-id"] = String(team) }
        return h
    }

    nonisolated private static func post(_ url: String, headers: [String: String], body: [String: Any]) async throws -> Any {
        guard let u = URL(string: url) else { throw HttpFailure.bad }
        var req = URLRequest(url: u, timeoutInterval: 20)
        req.httpMethod = "POST"
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else { throw HttpFailure.status(code) }
        return data.isEmpty ? [String: Any]() : try JSONSerialization.jsonObject(with: data)
    }

    /// The user's box: a function calling `POST {box}/api/<method>`.
    nonisolated private static func box() async throws -> (String) async throws -> Any {
        guard let token = await MainActor.run(body: { Keychain.read("grokbot.token") }) else { throw HttpFailure.status(401) }
        let any = try await post("https://api2.cursor.sh/aiserver.v1.GrokBotService/EnsureSandBox", headers: apiHeaders(token), body: [:])
        guard let b = any as? [String: Any] else { throw HttpFailure.noBox }
        let url = ((b["gatewayUrl"] ?? b["gateway_url"]) as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard url.hasPrefix("https://"), url.hasSuffix(".cursorvm.com"),
              let gateway = (b["gatewayToken"] ?? b["gateway_token"]) as? String, !gateway.isEmpty else { throw HttpFailure.noBox }
        var headers: [String: String] = [:]
        if let extra = (b["gatewayHeaders"] ?? b["gateway_headers"]) as? [String: String] {
            for (k, v) in extra where !v.contains("\n") { headers[k.lowercased()] = v }
        }
        if headers.isEmpty {
            if let n = (b["anyrunNetworkToken"] ?? b["anyrun_network_token"] ?? b["networkToken"]) as? String, !n.isEmpty {
                headers["x-anyrun-network-token"] = n
            } else if let p = (b["gatewayPortToken"] ?? b["gateway_port_token"]) as? String {
                headers["x-anyrun-port-token"] = p
            }
        }
        headers["content-type"] = "application/json"
        headers["authorization"] = "Bearer \(gateway)"
        let fixed = headers
        return { method in try await post("\(url)/api/\(method)", headers: fixed, body: [:]) }
    }

    private func base64Url(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// A tiny generic-password Keychain store, this device only.
enum Keychain {
    static func read(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    static func write(_ key: String, _ value: String) {
        delete(key)
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key,
                                kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
    }
    static func delete(_ key: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: key] as CFDictionary)
    }
}
