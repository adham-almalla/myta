import Foundation

/// Thrown when bytes that came off the link cannot be read as the format claims.
public struct ProtocolFormatException: Error, CustomStringConvertible, Sendable {
    public let message: String
    public var description: String { message }

    public init(_ message: String) {
        self.message = message
    }
}

/// Minimal protobuf-lite primitives: enough to build and parse the link-setup and service messages
/// without a generated stub.
public enum Wire {

    // MARK: - Encode

    public static func encodeVarint(_ value: Int64) -> Data {
        precondition(value >= 0, "varint must be non-negative, got \(value)")
        return encodeVarintUnsigned(value)
    }

    private static func tag(fieldNumber: Int, wireType: Int) -> Data {
        encodeVarint((Int64(fieldNumber) << 3) | Int64(wireType))
    }

    /// A varint whose `value` is read as UNSIGNED, so an `Int64` with the high bit set means 2^63 or
    /// more rather than a negative number.
    public static func encodeVarintUnsigned(_ value: Int64) -> Data {
        var out = Data()
        out.reserveCapacity(10)
        var remaining = UInt64(bitPattern: value)
        while true {
            let b = UInt8(remaining & 0x7F)
            remaining >>= 7
            out.append(b | (remaining != 0 ? 0x80 : 0))
            if remaining == 0 { return out }
        }
    }

    public static func fieldVarint(_ fieldNumber: Int, _ value: Int64) -> Data {
        tag(fieldNumber: fieldNumber, wireType: 0) + encodeVarint(value)
    }

    /// As `fieldVarint`, but `value` is read as unsigned.
    public static func fieldVarintUnsigned(_ fieldNumber: Int, _ value: Int64) -> Data {
        tag(fieldNumber: fieldNumber, wireType: 0) + encodeVarintUnsigned(value)
    }

    public static func fieldBytes(_ fieldNumber: Int, _ value: Data) -> Data {
        tag(fieldNumber: fieldNumber, wireType: 2) + encodeVarint(Int64(value.count)) + value
    }

    // MARK: - Decode

    /// A varint and the offset just past it.
    public struct VarintResult: Sendable, Equatable {
        public let value: Int64
        public let offset: Int

        public init(value: Int64, offset: Int) {
            self.value = value
            self.offset = offset
        }
    }

    public static func decodeVarint(_ data: Data, offset: Int) throws -> VarintResult {
        var result: UInt64 = 0
        var shift = 0
        var at = offset
        let start = data.startIndex
        let count = data.count
        while true {
            if at >= count { throw ProtocolFormatException("truncated varint") }
            let b = data[start + at]
            at += 1
            if shift < 64 {
                result |= UInt64(b & 0x7F) << shift
            }
            if (b & 0x80) == 0 {
                return VarintResult(value: Int64(bitPattern: result), offset: at)
            }
            shift += 7
        }
    }

    /// A parsed protobuf message: field number to the list of values read for it, in wire order.
    public final class Fields {
        private enum Entry {
            case varint(Int64)
            case bytes(Data)
        }

        private var byField: [Int: [Entry]] = [:]

        fileprivate func add(fieldNumber: Int, varint: Int64) {
            byField[fieldNumber, default: []].append(.varint(varint))
        }

        fileprivate func add(fieldNumber: Int, bytes: Data) {
            byField[fieldNumber, default: []].append(.bytes(bytes))
        }

        /// The first length-delimited value for `fn`, or `defaultValue`.
        public func bytes(_ fn: Int, default defaultValue: Data = Data()) -> Data {
            for entry in byField[fn] ?? [] {
                if case .bytes(let data) = entry { return data }
            }
            return defaultValue
        }

        /// The first varint value for `fn`, or `defaultValue`.
        public func varint(_ fn: Int, default defaultValue: Int64 = 0) -> Int64 {
            for entry in byField[fn] ?? [] {
                if case .varint(let v) = entry { return v }
            }
            return defaultValue
        }

        public func repeatedBytes(_ fn: Int) -> [Data] {
            (byField[fn] ?? []).compactMap {
                if case .bytes(let data) = $0 { return data }
                return nil
            }
        }

        public func has(_ fn: Int) -> Bool {
            byField[fn] != nil
        }

        /// Sorted, which is what the reference returns, not wire order.
        public func fieldNumbers() -> [Int] {
            byField.keys.sorted()
        }
    }

    /// Parse a flat protobuf message: varint and length-delimited fields.
    public static func parse(_ data: Data) throws -> Fields {
        let fields = Fields()
        var offset = 0
        let n = data.count
        let start = data.startIndex
        while offset < n {
            let key = try decodeVarint(data, offset: offset)
            offset = key.offset
            let ukey = UInt64(bitPattern: key.value)
            let fieldNumberLong = ukey >> 3
            if fieldNumberLong > UInt64(Int32.max) {
                throw ProtocolFormatException("field number \(fieldNumberLong) out of range")
            }
            let fieldNumber = Int(fieldNumberLong)
            let wireType = Int(ukey & 0x07)
            switch wireType {
            case 0:
                let value = try decodeVarint(data, offset: offset)
                offset = value.offset
                fields.add(fieldNumber: fieldNumber, varint: value.value)
            case 2:
                let length = try decodeVarint(data, offset: offset)
                offset = length.offset
                let remaining = Int64(n - offset)
                let fits = length.value >= 0 && length.value <= remaining
                let take = fits ? Int(length.value) : Int(remaining)
                let slice = data.subdata(in: (start + offset)..<(start + offset + take))
                fields.add(fieldNumber: fieldNumber, bytes: slice)
                offset = fits ? offset + take : n
            case 5:
                offset += 4
            case 1:
                offset += 8
            default:
                throw ProtocolFormatException("unsupported wire type \(wireType) for field \(fieldNumber)")
            }
        }
        return fields
    }
}
