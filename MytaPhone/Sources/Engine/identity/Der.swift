import Foundation

public struct DerException: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }

    public init(_ message: String) {
        self.message = message
    }
}

/// Just enough DER to walk the two structures this module meets, and no more.
final class DerReader {
    static let INTEGER: UInt8 = 0x02
    static let OCTET_STRING: UInt8 = 0x04
    static let SEQUENCE: UInt8 = 0x30

    private let data: Data
    private var position: Int

    init(_ data: Data, position: Int = 0) {
        self.data = data
        self.position = position
    }

    var exhausted: Bool { position >= data.count }

    /// The contents of the next element, which must carry `expectedTag`.
    func read(_ expectedTag: UInt8) throws -> Data {
        let base = data.startIndex
        if position >= data.count { throw DerException("the encoding is truncated") }
        let tag = data[base + position]
        position += 1
        if tag != expectedTag { throw DerException("the encoding is not in the expected format") }
        var length = try nextByte()
        if (length & 0x80) != 0 {
            let count = length & 0x7F
            if count == 0 || count > 4 {
                throw DerException("the encoding is not in the expected format")
            }
            length = 0
            for _ in 0..<count {
                length = (length << 8) | (try nextByte())
            }
        }
        if length < 0 || position + length > data.count {
            throw DerException("the encoding is truncated")
        }
        let slice = data.subdata(in: (base + position)..<(base + position + length))
        position += length
        return slice
    }

    /// The next element as a big-endian unsigned integer's bytes.
    func readIntegerBytes() throws -> Data {
        try read(Self.INTEGER)
    }

    private func nextByte() throws -> Int {
        if position >= data.count { throw DerException("the encoding is truncated") }
        let b = Int(data[data.startIndex + position])
        position += 1
        return b
    }
}
