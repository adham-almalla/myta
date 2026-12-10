import Foundation

/// The blob is not one of ours, or it is damaged.
public struct SealingException: Error, CustomStringConvertible, Sendable {
    public let message: String
    public let cause: Error?
    public var description: String { message }

    public init(_ message: String, cause: Error? = nil) {
        self.message = message
        self.cause = cause
    }
}

/// Sealing the store at rest.
public protocol Sealer: Sendable {
    func seal(_ data: Data) throws -> Data
    func unseal(_ blob: Data) throws -> Data
}

extension Data {
    func startsWithMagic(_ magic: Data) -> Bool {
        count >= magic.count && prefix(magic.count) == magic
    }
}
