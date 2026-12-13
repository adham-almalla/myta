import Foundation

/// Port of token/Token.kt.
public struct TokenError: Error, CustomStringConvertible, LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

public struct Token: Sendable, CustomStringConvertible {
    public let value: String
    /// "ar" or "fb".
    public let universe: String
    public init(value: String, universe: String) { self.value = value; self.universe = universe }
    /// Never the value. This ends up in logs.
    public var description: String { "Token(universe=\(universe))" }
}

public protocol TokenSource: Sendable {
    func get() async throws -> Token
}

/// The user agent both Meta auth calls send.
let META_USER_AGENT = "Dalvik/2.1.0 (Linux; U; Android 15) " +
    "[FBAN/Stella;FBAV/289.0.0.25.162;FBSN/Android;FBSV/15;FBLC/en_US]"

/// A JSON string or number as Python's `str()` would show it, or nil when absent.
func jsonText(_ object: [String: Any], _ key: String) -> String? {
    switch object[key] {
    case let s as String: return s
    case let n as NSNumber: return n.stringValue
    default: return nil
    }
}

/// `sorted(payload)` as Python prints it in an error message: `['a', 'b']`.
func sortedKeys(_ object: [String: Any]) -> String {
    "[" + object.keys.sorted().map { "'\($0)'" }.joined(separator: ", ") + "]"
}

func jsonObject(_ data: Data) -> [String: Any]? {
    (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
}
