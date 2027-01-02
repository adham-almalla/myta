import Foundation
import Security

/// A token from a browser login. Port of token/WebLogin.kt. On the phone the FRLA is kept in memory only and
/// dropped after setup: the glasses need only the owner key afterwards.

// All three values belong to one flow and cannot be mixed.
private let APP_ID = "934401142814369"
public let META_REDIRECT_URI = "https://accounts.meta.com/native/oidc/redirect/metaai"
private let AUTHORIZE_URL = "https://accounts.meta.com/oidc/"
private let EXCHANGE_URL = "https://api.accounts.meta.com/native/oidc/token-exchange/"

/// The URL to open, and the state it carries so the redirect can be matched.
public struct AuthorizeRequest: Sendable {
    public let url: String
    public let state: String
}

/// `secrets.token_urlsafe(16)`: 16 random bytes, base64url, no padding.
private func tokenUrlsafe(_ count: Int) -> String {
    var bytes = [UInt8](repeating: 0, count: count)
    _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
    return Data(bytes).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

public func authorizeUrl() -> AuthorizeRequest {
    let state = tokenUrlsafe(16)
    let query = pyUrlencode([
        ("app_id", APP_ID),
        ("scope", "openid"),
        ("response_type", "code"),
        ("redirect_uri", META_REDIRECT_URI),
        ("state", state),
    ])
    return AuthorizeRequest(url: "\(AUTHORIZE_URL)?\(query)", state: state)
}

/// The auth code for an FRLA. Returns the token; throws `TokenError` otherwise.
public func exchangeCode(_ code: String, http: HttpPost = URLSessionPost()) async throws -> String {
    let body = [("mt_app_id", APP_ID), ("oidc_auth_code", code), ("redirect_uri", META_REDIRECT_URI)]
        .map { "\($0.0)=\(pyQuote($0.1))" }.joined(separator: "&")
    let reply: HttpReply
    do {
        reply = try await http.post(EXCHANGE_URL, headers: [
            "Content-Type": "application/x-www-form-urlencoded",
            "User-Agent": META_USER_AGENT,
        ], body: Data(body.utf8))
    } catch {
        throw TokenError("token-exchange: \(error.localizedDescription)")
    }
    guard let payload = jsonObject(reply.body) else {
        throw TokenError("token-exchange answered HTTP \(reply.status) with a non-JSON body. A 500 here " +
            "means the code belongs to a different flow, not that the endpoint is closed.")
    }
    let token = jsonText(payload, "access_token") ?? ""
    let userId = jsonText(payload, "user_id") ?? ""
    // The Meta app's own guard: it refuses the response unless both are present.
    if token.isEmpty || userId.isEmpty {
        let problem = ["title", "status", "detail"].compactMap { key in jsonText(payload, key).map { "\(key)=\($0)" } }
        throw TokenError(problem.isEmpty
            ? "token-exchange returned no access_token/user_id pair; keys: \(sortedKeys(payload))"
            : "token-exchange refused the code: \(problem.joined(separator: ", "))")
    }
    return token
}

/// Browser login to FRLA to ARAe, the FRLA held in memory.
public final class WebLoginSource: TokenSource, @unchecked Sendable {
    private let http: HttpPost
    private let lock = NSLock()
    private var frla: String?

    public init(http: HttpPost = URLSessionPost()) { self.http = http }

    public var hasLogin: Bool { lock.withLock { frla != nil } }

    public func get() async throws -> Token {
        guard let cached = lock.withLock({ frla }) else { throw TokenError("not logged in to Meta") }
        do {
            return try await exchangeFrla(cached, http: http)
        } catch let error as TokenError {
            throw TokenError("the Meta login no longer works (\(error.message)); log in again")
        }
    }

    public func begin() -> AuthorizeRequest { authorizeUrl() }

    /// Take the redirect the web view caught, exchange its code, and keep the FRLA.
    public func finish(redirect: String, request: AuthorizeRequest) async throws {
        let params = parseQs(URLComponents(string: redirect)?.percentEncodedQuery ?? "")
        guard let code = params["code"]?.first else {
            throw TokenError("the redirect carried no code; parameters: [" +
                params.keys.sorted().map { "'\($0)'" }.joined(separator: ", ") + "]")
        }
        if params["state"]?.first != request.state {
            throw TokenError("state mismatch: that redirect belongs to another login")
        }
        let value = try await exchangeCode(code, http: http)
        lock.withLock { frla = value }
    }

    /// The login itself, for the one thing that keeps it (Muse), and forgotten here.
    public func take() -> String? { lock.withLock { defer { frla = nil }; return frla } }

    /// Forget the login.
    public func logOut() { lock.withLock { frla = nil } }
}

/// `urllib.parse.parse_qs`: blank values dropped, as its default does.
func parseQs(_ query: String) -> [String: [String]] {
    var out: [String: [String]] = [:]
    for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
        guard let eq = pair.firstIndex(of: "=") else { continue }
        let decode = { (s: Substring) in s.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? String(s) }
        let value = decode(pair[pair.index(after: eq)...])
        if value.isEmpty { continue }
        out[decode(pair[..<eq]), default: []].append(value)
    }
    return out
}
