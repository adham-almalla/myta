import Foundation

/// Thrift compact protocol reader and writer.
public enum Thrift {

    public static let STOP = 0
    public static let TRUE = 1
    public static let FALSE = 2
    public static let I8 = 3
    public static let I16 = 4
    public static let I32 = 5
    public static let I64 = 6
    public static let DOUBLE = 7
    public static let BIN = 8
    public static let LIST = 9
    public static let SET = 10
    public static let MAP = 11
    public static let STRUCT = 12
    /// fbthrift's compact protocol only: 4 bytes, big-endian.
    public static let FLOAT = 13

    private static let TYPE_NAME: [Int: String] = [
        0: "STOP", 1: "TRUE", 2: "FALSE", 3: "I8", 4: "I16", 5: "I32",
        6: "I64", 7: "DOUBLE", 8: "BIN", 9: "LIST", 10: "SET", 11: "MAP",
        12: "STRUCT", 13: "FLOAT",
    ]

    public static func typeName(_ code: Int) -> String {
        TYPE_NAME[code] ?? "type \(code)"
    }

    // MARK: - Read

    private static func uvarint(_ b: Data, _ start: Int) throws -> Wire.VarintResult {
        var r: UInt64 = 0
        var s = 0
        var i = start
        let base = b.startIndex
        let count = b.count
        while true {
            if i >= count { throw ProtocolFormatException("truncated varint") }
            let x = b[base + i]
            i += 1
            if s < 64 {
                r |= UInt64(x & 0x7F) << s
            }
            s += 7
            if (x & 0x80) == 0 {
                return Wire.VarintResult(value: Int64(bitPattern: r), offset: i)
            }
        }
    }

    /// Zigzag decode. The varint is unsigned, so the shift is logical, not arithmetic.
    private static func zz(_ n: Int64) -> Int64 {
        let u = UInt64(bitPattern: n)
        return Int64(bitPattern: (u >> 1) ^ (0 &- (u & 1)))
    }

    private struct CollectionHeader {
        let size: Int
        let etype: Int
        let offset: Int
    }

    private static func collectionHeader(_ b: Data, _ start: Int) throws -> CollectionHeader {
        var i = start
        if i >= b.count { throw ProtocolFormatException("truncated collection header") }
        let byte = Int(b[b.startIndex + i])
        var size = byte >> 4
        let etype = byte & 0x0F
        i += 1
        if size == 15 {
            let v = try uvarint(b, i)
            if v.value < 0 || v.value > Int64(Int32.max) {
                throw ProtocolFormatException("collection size \(v.value) out of range at \(v.offset)")
            }
            size = Int(v.value)
            i = v.offset
        }
        return CollectionHeader(size: size, etype: etype, offset: i)
    }

    private struct Read {
        let value: Any?
        let offset: Int
    }

    private static func readValue(_ b: Data, _ start: Int, _ t: Int) throws -> Read {
        var i = start
        let base = b.startIndex
        switch t {
        case TRUE:
            return Read(value: true, offset: i)
        case FALSE:
            return Read(value: false, offset: i)
        case I8:
            if i >= b.count { throw ProtocolFormatException("truncated I8") }
            return Read(value: Int(b[base + i]), offset: i + 1)
        case I16, I32, I64:
            let v = try uvarint(b, i)
            return Read(value: zz(v.value), offset: v.offset)
        case DOUBLE:
            if i + 8 > b.count { throw ProtocolFormatException("truncated DOUBLE") }
            let bits = b.subdata(in: (base + i)..<(base + i + 8)).withUnsafeBytes {
                $0.loadUnaligned(as: UInt64.self).littleEndian
            }
            return Read(value: Double(bitPattern: bits), offset: i + 8)
        case FLOAT:
            if i + 4 > b.count { throw ProtocolFormatException("truncated FLOAT") }
            let bits = b.subdata(in: (base + i)..<(base + i + 4)).withUnsafeBytes {
                $0.loadUnaligned(as: UInt32.self).bigEndian
            }
            return Read(value: Double(Float(bitPattern: bits)), offset: i + 4)
        case BIN:
            let len = try uvarint(b, i)
            i = len.offset
            let remaining = Int64(b.count - i)
            let fits = len.value >= 0 && len.value <= remaining
            let take = fits ? Int(len.value) : Int(remaining)
            let v = b.subdata(in: (base + i)..<(base + i + take))
            i = fits ? i + take : b.count
            if let s = String(data: v, encoding: .utf8) {
                return Read(value: s, offset: i)
            }
            return Read(value: v, offset: i)
        case LIST, SET:
            let header = try collectionHeader(b, i)
            i = header.offset
            var out: [Any?] = []
            for _ in 0..<header.size {
                let read = try readElement(b, i, header.etype)
                i = read.offset
                out.append(read.value)
            }
            return Read(value: out, offset: i)
        case MAP:
            let sizeRead = try uvarint(b, i)
            i = sizeRead.offset
            if sizeRead.value < 0 || sizeRead.value > Int64(Int32.max) {
                throw ProtocolFormatException("map size \(sizeRead.value) out of range at \(i)")
            }
            let size = Int(sizeRead.value)
            if size == 0 { return Read(value: [AnyHashable: Any?](), offset: i) }
            if i >= b.count { throw ProtocolFormatException("truncated map types") }
            let typeByte = Int(b[base + i])
            let ktype = typeByte >> 4
            let vtype = typeByte & 0x0F
            i += 1
            var out: [AnyHashable: Any?] = [:]
            for _ in 0..<size {
                let k = try readElement(b, i, ktype)
                i = k.offset
                let v = try readElement(b, i, vtype)
                i = v.offset
                out[mapKey(k.value)] = v.value
            }
            return Read(value: out, offset: i)
        case STRUCT:
            let read = try readStructUnguarded(b, i)
            return Read(value: read.fields, offset: read.offset)
        default:
            throw ProtocolFormatException("unknown thrift type \(t) at offset \(start)")
        }
    }

    private static func readElement(_ b: Data, _ start: Int, _ t: Int) throws -> Read {
        if t == TRUE || t == FALSE {
            if start >= b.count { throw ProtocolFormatException("truncated bool element") }
            return Read(value: Int(b[b.startIndex + start]) == TRUE, offset: start + 1)
        }
        return try readValue(b, start, t)
    }

    private static func mapKey(_ value: Any?) -> AnyHashable {
        if let s = value as? String { return s }
        if let i = value as? Int { return i }
        if let l = value as? Int64 { return l }
        if let d = value as? Data {
            return "b\"" + d.map { String(format: "%02x", $0) }.joined() + "\""
        }
        return String(describing: value)
    }

    /// A parsed struct and the index just past its STOP byte.
    public struct StructResult {
        public let fields: [Int: Any?]
        public let offset: Int
    }

    /// Read one struct, returning its fields by id and the index after STOP.
    public static func readStruct(_ b: Data, offset: Int = 0) throws -> StructResult {
        try readStructUnguarded(b, offset)
    }

    private static func readStructUnguarded(_ b: Data, _ offset: Int) throws -> StructResult {
        var out: [Int: Any?] = [:]
        var fid = 0
        var i = offset
        let base = b.startIndex
        while i < b.count {
            let h = Int(b[base + i])
            i += 1
            if h == 0 { return StructResult(fields: out, offset: i) }
            let delta = (h >> 4) & 0x0F
            let t = h & 0x0F
            if delta == 0 {
                let v = try uvarint(b, i)
                i = v.offset
                fid = Int(zz(v.value))
            } else {
                fid += delta
            }
            let read = try readValue(b, i, t)
            i = read.offset
            out[fid] = read.value
        }
        return StructResult(fields: out, offset: i)
    }

    public static func loads(_ b: Data) throws -> [Int: Any?] {
        try readStruct(b, offset: 0).fields
    }

    // MARK: - Write

    /// An unsigned varint.
    static func wvarint(_ n: Int64) -> Data {
        var out = Data()
        out.reserveCapacity(10)
        var remaining = UInt64(bitPattern: n)
        while true {
            let x = UInt8(remaining & 0x7F)
            remaining >>= 7
            if remaining != 0 {
                out.append(x | 0x80)
            } else {
                out.append(x)
                return out
            }
        }
    }

    /// Zigzag a 32-bit value and write it as a varint.
    public static func zigzagVarint32(_ value: Int32) -> Data {
        let v = Int64(value)
        return wvarint((v << 1) ^ (v >> 31))
    }

    /// Zigzag a 64-bit value and write it as a varint.
    public static func zigzagVarint64(_ value: Int64) -> Data {
        wvarint((value << 1) ^ (value >> 63))
    }

    /// Zigzag a 16-bit value, used only for the long-form field header.
    static func zigzagVarint16(_ value: Int) -> Data {
        let v = Int64(Int16(truncatingIfNeeded: value))
        return wvarint((v << 1) ^ (v >> 15))
    }

    // MARK: - Patching

    private struct Span {
        let lengthStart: Int
        let dataStart: Int
        let dataEnd: Int
        let value: Data
    }

    private static func scanStrings(_ b: Data, _ start: Int, _ out: inout [Span], _ startFid: Int = 0) throws -> Int {
        var i = start
        var fid = startFid
        let base = b.startIndex
        while i < b.count {
            let h = Int(b[base + i])
            i += 1
            if h == 0 { return i }
            let delta = (h >> 4) & 0x0F
            let t = h & 0x0F
            if delta == 0 {
                let v = try uvarint(b, i)
                i = v.offset
                fid = Int(zz(v.value))
            } else {
                fid += delta
            }
            i = try scanValue(b, i, t, &out)
        }
        return i
    }

    private static func scanElement(_ b: Data, _ start: Int, _ t: Int, _ out: inout [Span]) throws -> Int {
        if t == TRUE || t == FALSE { return start + 1 }
        return try scanValue(b, start, t, &out)
    }

    private static func scanValue(_ b: Data, _ start: Int, _ t: Int, _ out: inout [Span]) throws -> Int {
        var i = start
        let base = b.startIndex
        switch t {
        case TRUE, FALSE:
            return i
        case I8:
            return i + 1
        case I16, I32, I64:
            return try uvarint(b, i).offset
        case DOUBLE:
            return i + 8
        case FLOAT:
            return i + 4
        case BIN:
            let lengthStart = i
            let len = try uvarint(b, i)
            i = len.offset
            let remaining = Int64(b.count - i)
            let fits = len.value >= 0 && len.value <= remaining
            let take = fits ? Int(len.value) : Int(remaining)
            let end = i + take
            out.append(Span(lengthStart: lengthStart, dataStart: i, dataEnd: end, value: b.subdata(in: (base + i)..<(base + end))))
            return end
        case LIST, SET:
            let header = try collectionHeader(b, i)
            i = header.offset
            for _ in 0..<header.size {
                i = try scanElement(b, i, header.etype, &out)
            }
            return i
        case MAP:
            let sizeRead = try uvarint(b, i)
            i = sizeRead.offset
            let size = Int(sizeRead.value)
            if size != 0 {
                if i >= b.count { throw ProtocolFormatException("truncated map") }
                let kt = Int(b[base + i]) >> 4
                let vt = Int(b[base + i]) & 0x0F
                i += 1
                for _ in 0..<size {
                    i = try scanElement(b, i, kt, &out)
                    i = try scanElement(b, i, vt, &out)
                }
            }
            return i
        case STRUCT:
            return try scanStrings(b, i, &out)
        default:
            throw ProtocolFormatException("bad element type \(t) at \(start)")
        }
    }

    /// Return `raw` with every BIN field whose exact value is a key of `mapping` replaced by the
    /// corresponding value, with the length varints fixed up.
    public static func replaceStrings(_ raw: Data, mapping: [String: Data]) throws -> Data {
        var spans: [Span] = []
        _ = try scanStrings(raw, 0, &spans)
        var out = raw
        for span in spans.sorted(by: { $0.lengthStart > $1.lengthStart }) {
            guard let key = String(data: span.value, encoding: .utf8),
                  let replacement = mapping[key] else { continue }
            let prefix = out.prefix(span.lengthStart)
            let suffix = out.dropFirst(min(span.dataEnd, out.count))
            out = prefix + wvarint(Int64(replacement.count)) + replacement + suffix
        }
        return out
    }

    /// Flip a top-level boolean field in place.
    public static func setBool(_ raw: Data, fid: Int, value: Bool) throws -> Data {
        var i = 0
        var cur = 0
        let base = raw.startIndex
        while i < raw.count {
            let h = Int(raw[base + i])
            if h == 0 { break }
            let start = i
            i += 1
            let delta = (h >> 4) & 0x0F
            let t = h & 0x0F
            if delta == 0 {
                let v = try uvarint(raw, i)
                i = v.offset
                cur = Int(zz(v.value))
            } else {
                cur += delta
            }
            if cur == fid && (t == TRUE || t == FALSE) {
                let want = value ? TRUE : FALSE
                if t == want { return raw }
                var copy = raw
                copy[base + start] = UInt8((h & 0xF0) | want)
                return copy
            }
            i = try readValue(raw, i, t).offset
        }
        return raw
    }

    /// Set a string at a nested field path, for instance `[28, 2]`, splicing in place.
    public static func setPathString(_ raw: Data, path: [Int], value: String) throws -> Data {
        guard let span = try walkPath(raw, 0, path, 0) else { return raw }
        let replacement = Data(value.utf8)
        return raw.prefix(span.0) + wvarint(Int64(replacement.count)) + replacement + raw.dropFirst(span.1)
    }

    private static func walkPath(_ b: Data, _ start: Int, _ path: [Int], _ depth: Int) throws -> (Int, Int)? {
        var i = start
        var fid = 0
        let base = b.startIndex
        while i < b.count {
            let h = Int(b[base + i])
            if h == 0 { return nil }
            i += 1
            let delta = (h >> 4) & 0x0F
            let t = h & 0x0F
            if delta == 0 {
                let v = try uvarint(b, i)
                i = v.offset
                fid = Int(zz(v.value))
            } else {
                fid += delta
            }
            if fid == path[depth] {
                if depth == path.count - 1 {
                    if t != BIN { return nil }
                    let lengthStart = i
                    let len = try uvarint(b, i)
                    return (lengthStart, len.offset + Int(len.value))
                }
                if t != STRUCT { return nil }
                return try walkPath(b, i, path, depth + 1)
            }
            i = try readValue(b, i, t).offset
        }
        return nil
    }
}

/// A minimal compact-protocol struct writer.
public final class ThriftWriter {
    private var buf = Data()
    private var last = 0

    public init() {}

    private func header(_ fid: Int, _ t: Int) {
        let delta = fid - last
        if (1...15).contains(delta) {
            buf.append(UInt8((delta << 4) | t))
        } else {
            buf.append(UInt8(t))
            buf.append(Thrift.zigzagVarint16(fid))
        }
        last = fid
    }

    @discardableResult
    public func bool(_ fid: Int, _ v: Bool) -> ThriftWriter {
        header(fid, v ? Thrift.TRUE : Thrift.FALSE)
        return self
    }

    @discardableResult
    public func i8(_ fid: Int, _ v: Int) -> ThriftWriter {
        header(fid, Thrift.I8)
        buf.append(UInt8(v & 0xFF))
        return self
    }

    @discardableResult
    public func i32(_ fid: Int, _ v: Int32) -> ThriftWriter {
        header(fid, Thrift.I32)
        buf.append(Thrift.zigzagVarint32(v))
        return self
    }

    @discardableResult
    public func i64(_ fid: Int, _ v: Int64) -> ThriftWriter {
        header(fid, Thrift.I64)
        buf.append(Thrift.zigzagVarint64(v))
        return self
    }

    @discardableResult
    public func str(_ fid: Int, _ v: String) -> ThriftWriter {
        str(fid, Data(v.utf8))
    }

    @discardableResult
    public func str(_ fid: Int, _ v: Data) -> ThriftWriter {
        header(fid, Thrift.BIN)
        buf.append(Thrift.wvarint(Int64(v.count)))
        buf.append(v)
        return self
    }

    /// Append a nested struct whose body was produced by another writer.
    @discardableResult
    public func `struct`(_ fid: Int, _ body: Data) -> ThriftWriter {
        header(fid, Thrift.STRUCT)
        buf.append(body)
        return self
    }

    @discardableResult
    public func listOfStructs(_ fid: Int, _ bodies: [Data]) -> ThriftWriter {
        header(fid, Thrift.LIST)
        let n = bodies.count
        if n < 15 {
            buf.append(UInt8((n << 4) | Thrift.STRUCT))
        } else {
            buf.append(UInt8(0xF0 | Thrift.STRUCT))
            buf.append(Thrift.wvarint(Int64(n)))
        }
        for b in bodies { buf.append(b) }
        return self
    }

    @discardableResult
    public func listOfBinaries(_ fid: Int, _ items: [Data]) -> ThriftWriter {
        header(fid, Thrift.LIST)
        let n = items.count
        if n < 15 {
            buf.append(UInt8((n << 4) | Thrift.BIN))
        } else {
            buf.append(UInt8(0xF0 | Thrift.BIN))
            buf.append(Thrift.wvarint(Int64(n)))
        }
        for item in items {
            buf.append(Thrift.wvarint(Int64(item.count)))
            buf.append(item)
        }
        return self
    }

    public func done() -> Data {
        var out = buf
        out.append(0)
        return out
    }
}
