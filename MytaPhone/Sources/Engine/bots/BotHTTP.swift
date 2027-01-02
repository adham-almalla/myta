import Foundation

typealias JSON = [String: Any]

/// The bots' requests. No redirect is followed: an address that sends elsewhere would get the key there.
final class BotHTTP: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = BotHTTP()
    private let session: URLSession
    private let guardian: NoRedirects

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? { nil }
    }

    override init() {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.urlCache = nil
        c.httpShouldSetCookies = false
        c.waitsForConnectivity = false
        guardian = NoRedirects()
        session = URLSession(configuration: c, delegate: guardian, delegateQueue: nil)
    }

    private func request(_ url: String, _ headers: [String: String], _ body: Data?, _ timeout: Double, _ method: String?) throws -> URLRequest {
        guard let u = URL(string: url), u.host != nil else { throw BotError(.unreachable, "not an address") }
        var r = URLRequest(url: u, timeoutInterval: timeout)
        r.httpMethod = method ?? (body == nil ? "GET" : "POST")
        r.httpBody = body
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        return r
    }

    func send(_ url: String, headers: [String: String] = [:], body: Data? = nil, timeout: Double = 30, method: String? = nil) async throws -> (code: Int, data: Data) {
        let r = try request(url, headers, body, timeout, method)
        do {
            let (data, response) = try await session.data(for: r)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        } catch { throw Self.lost(error) }
    }

    /// An event stream, one `data:` object at a time, until `each` says it has enough. A refusal throws what `refused` makes of it.
    func events(_ url: String, headers: [String: String], body: Data, timeout: Double = 60,
                refused: (Int, Data) -> BotError, each: (JSON) throws -> Bool) async throws {
        let r = try request(url, headers.merging(["accept": "text/event-stream"]) { a, _ in a }, body, timeout, "POST")
        do {
            let (bytes, response) = try await session.bytes(for: r)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200..<300).contains(code) else {
                var data = Data()
                for try await b in bytes { data.append(b); if data.count > 65_536 { break } }
                throw refused(code, data)
            }
            // Each event of these services is one data line.
            for try await line in bytes.lines where line.hasPrefix("data:") {
                let text = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if text == "[DONE]" { return }
                guard let o = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? JSON else { continue }
                if try each(o) { return }
            }
        } catch { throw Self.lost(error) }
    }

    static func lost(_ error: Error) -> Error {
        if error is BotError || error is CancellationException { return error }
        if (error as? URLError)?.code == .cancelled { return CancellationException() }
        if error is URLError { return BotError(.unreachable, (error as? URLError).map { "network \($0.code.rawValue)" } ?? "") }
        return error
    }
}

typealias CancellationException = CancellationError

func botJson(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8) }
func botObject(_ d: Data) -> JSON? { (try? JSONSerialization.jsonObject(with: d)) as? JSON }

extension Dictionary where Key == String, Value == Any {
    /// The text at a key; "" when there is none.
    func text(_ k: String) -> String { self[k] as? String ?? "" }
    func object(_ k: String) -> JSON? { self[k] as? JSON }
    func list(_ k: String) -> [JSON] { (self[k] as? [Any])?.compactMap { $0 as? JSON } ?? [] }
    func whole(_ k: String) -> Int64 { (self[k] as? NSNumber)?.int64Value ?? 0 }
    func yes(_ k: String) -> Bool { self[k] as? Bool ?? false }
}

func base64Url(_ d: Data) -> String {
    d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

func base64UrlDecode(_ s: String) -> Data? {
    var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").trimmingCharacters(in: CharacterSet(charactersIn: "="))
    t += String(repeating: "=", count: (4 - t.count % 4) % 4)
    return Data(base64Encoded: t)
}

func randomBytes(_ n: Int) -> Data {
    var d = Data(count: n)
    _ = d.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, n, $0.baseAddress!) }
    return d
}

/// Whether `url`'s host is the phone, its own network or its VPN, where an address without encryption will do.
func isNear(_ url: String) -> Bool {
    guard let raw = URLComponents(string: url)?.host?.lowercased() else { return false }
    let host = raw.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
    if host.isEmpty { return false }
    if host == "localhost" || host == "::1" || host.hasSuffix(".local") || host.hasSuffix(".lan") { return true }
    if host.contains(":") { return host.hasPrefix("fe80:") || host.hasPrefix("fd") || host.hasPrefix("fc") }
    if !host.contains(".") { return true }
    let parts = host.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
    guard parts.count == 4, !parts.contains(where: { $0 == nil || !(0...255 ~= $0!) }) else { return host.hasSuffix(".ts.net") }
    let a = parts[0]!, b = parts[1]!
    return a == 10 || a == 127 || (a == 192 && b == 168) || (a == 172 && 16...31 ~= b) || (a == 169 && b == 254) || (a == 100 && 64...127 ~= b)
}

func secured(_ url: String) throws {
    if !url.hasPrefix("https://"), !url.hasPrefix("wss://"), !isNear(url) { throw BotError(.notSecure, "the address has no encryption") }
}

/// An address as typed, with its scheme and without a slash at the end.
func addressOf(_ typed: String) -> String {
    var t = typed.trimmingCharacters(in: .whitespacesAndNewlines)
    while t.hasSuffix("/") { t.removeLast() }
    if t.contains("://") || t.isEmpty { return t }
    return isNear("http://\(t)") ? "http://\(t)" : "https://\(t)"
}

/// What a refusal means, from the providers' own wording (Visor's Refusals.kt).
func refusal(_ code: Int, _ body: Data) -> BotError {
    let raw = String(decoding: body.prefix(4000), as: UTF8.self), t = raw.lowercased()
    let o = botObject(body)
    let said = o?.object("error")?.text("message") ?? o?.text("error") ?? ""
    let words = "the model answered \(code): " + String((said.isEmpty ? raw : said).prefix(200))
    // A refused key may be quoted back, so those words stay out of the log.
    let plain = "the model answered \(code)"
    if code == 401 || (t.contains("api key") && ["invalid", "not valid", "incorrect"].contains { t.contains($0) }) { return BotError(.refused, plain) }
    if code == 402 || ["insufficient_quota", "credit balance", "insufficient credits", "any credits"].contains(where: { t.contains($0) }) { return BotError(.credit, words) }
    if code == 429 { return BotError(.limit, words) }
    if code == 403 { return BotError(.refused, plain) }
    if code == 404, t.contains("model") { return BotError(.model, words) }
    if code == 408 || code >= 500 { return BotError(.unreachable, words) }
    return BotError(.failed, words)
}

/// `call`, tried again after a moment when it failed in passing.
func patiently<T>(_ waits: [Double] = [0.5, 1.5], _ call: () async throws -> T) async throws -> T {
    for w in waits {
        do { return try await call() } catch let e as BotError where e.why == .unreachable && !e.message.contains("network -1001") && !e.message.contains("network -1009") {}
        try await Task.sleep(nanoseconds: UInt64(w * 1e9))
    }
    return try await call()
}
