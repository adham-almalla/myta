import Foundation

/// The one HTTP call the Meta login and the pairing backend make: a POST, and whatever came back. Port of Http.kt.
public struct HttpReply: Sendable {
    public let status: Int
    public let body: Data
    public init(status: Int, body: Data) { self.status = status; self.body = body }
}

public protocol HttpPost: Sendable {
    func post(_ url: String, headers: [String: String], body: Data) async throws -> HttpReply
}

/// The real one. 30 seconds each way, the `timeout=30` every reference call passes.
public struct URLSessionPost: HttpPost {
    public init() {}

    public func post(_ url: String, headers: [String: String], body: Data) async throws -> HttpReply {
        guard let target = URL(string: url) else { throw URLError(.badURL) }
        var request = URLRequest(url: target, timeoutInterval: 30)
        request.httpMethod = "POST"
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.httpBody = body
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        return HttpReply(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
    }
}

/// Python's `urllib.parse.quote(value, safe='')`, byte for byte.
public func pyQuote(_ value: String) -> String { percentEncode(value, plusForSpace: false) }

/// Python's `urllib.parse.quote_plus`, which `urlencode` applies to every key and value.
public func pyQuotePlus(_ value: String) -> String { percentEncode(value, plusForSpace: true) }

/// Python's `urllib.parse.urlencode(fields)` for an ordered list of string pairs.
public func pyUrlencode(_ fields: [(String, String)]) -> String {
    fields.map { pyQuotePlus($0.0) + "=" + pyQuotePlus($0.1) }.joined(separator: "&")
}

private func percentEncode(_ value: String, plusForSpace: Bool) -> String {
    let hex = Array("0123456789ABCDEF")
    var out = ""
    for b in value.utf8 {
        switch b {
        case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
             UInt8(ascii: "_"), UInt8(ascii: "."), UInt8(ascii: "-"), UInt8(ascii: "~"):
            out.append(Character(UnicodeScalar(b)))
        case UInt8(ascii: " ") where plusForSpace:
            out.append("+")
        default:
            out.append("%"); out.append(hex[Int(b >> 4)]); out.append(hex[Int(b & 0x0F)])
        }
    }
    return out
}
