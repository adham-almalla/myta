import Foundation

/// FRLA to ARAe. Port of token/Frla.kt.
public let DEFAULT_AR_HOST = "ar.graph.meta.com"

/// The Meta app's own token, so not a user secret. Built in from the Mac's tokens.properties.
private func arAppToken() throws -> String {
    guard !MetaTokens.ar.isEmpty else { throw TokenError("This build has no Meta app token (AR).") }
    return MetaTokens.ar
}

/// The FRLA to ARAe call itself.
public func exchangeFrla(_ frla: String, host: String = DEFAULT_AR_HOST, http: HttpPost = URLSessionPost()) async throws -> Token {
    let url = "https://\(host)/login"
    let fields: [(String, String)] = [
        ("access_token", try arAppToken()),
        ("frl_access_token", frla),
        ("logging_session_id", UUID().uuidString.lowercased()),
        ("device_id", UUID().uuidString.lowercased()),
        ("format", "json"),
        ("generate_session_cookies", "1"),
        ("generate_analytics_claim", "1"),
    ]
    let reply: HttpReply
    do {
        reply = try await http.post(url, headers: [
            "Content-Type": "application/x-www-form-urlencoded",
            "User-Agent": META_USER_AGENT,
        ], body: Data(pyUrlencode(fields).utf8))
    } catch {
        throw TokenError("\(url): \(error.localizedDescription)")
    }
    guard let payload = jsonObject(reply.body) else { throw TokenError("\(url): response was not JSON") }
    if let error = payload["error"] {
        let message: String
        if let obj = error as? [String: Any], let m = obj["message"] { message = "\(m)" } else { message = "\(error)" }
        throw TokenError("exchange refused: \(message)")
    }
    guard let value = jsonText(payload, "access_token"), !value.isEmpty else {
        throw TokenError("no access_token in the response; keys: \(sortedKeys(payload))")
    }
    return Token(value: value, universe: "ar")
}
