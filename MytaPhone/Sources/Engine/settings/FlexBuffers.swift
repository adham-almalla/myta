import Foundation

/// A FlexBuffers map of strings, ints and bools, the format the glasses keep contacts in.
/// Every field is 32 bits wide and aligned to 4, which any FlexBuffers reader takes.
public enum FlexValue: Sendable, Equatable {
    case string(String)
    case int(Int32)
    case bool(Bool)
}

public func flexMap(_ entries: [(String, FlexValue)]) -> Data {
    // Readers find keys by binary search: they must be sorted bytewise.
    let sorted = entries.sorted { Array($0.0.utf8).lexicographicallyPrecedes(Array($1.0.utf8)) }
    var buf = Data()
    func align() { while buf.count % 4 != 0 { buf.append(0) } }
    func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { buf.append(contentsOf: $0) } }

    var keyAt: [Int] = []
    for (key, _) in sorted {
        keyAt.append(buf.count)
        buf.append(contentsOf: Array(key.utf8) + [0])
    }
    var stringAt: [Int: Int] = [:]
    for (i, (_, value)) in sorted.enumerated() {
        guard case .string(let s) = value else { continue }
        align()
        let bytes = Array(s.utf8)
        u32(UInt32(bytes.count))
        stringAt[i] = buf.count
        buf.append(contentsOf: bytes + [0])
    }
    // The keys: a typed vector of keys, each an offset back to its bytes.
    align()
    u32(UInt32(sorted.count))
    let keysAt = buf.count
    for at in keyAt { u32(UInt32(buf.count - at)) }
    // The map: offset to the keys, their width, the count, the values, then a type byte per value.
    u32(UInt32(buf.count - keysAt))
    u32(4)
    u32(UInt32(sorted.count))
    let mapAt = buf.count
    var types: [UInt8] = []
    for (i, (_, value)) in sorted.enumerated() {
        switch value {
        case .string:
            u32(UInt32(buf.count - stringAt[i]!))
            types.append(5 << 2 | 2)
        case .int(let n):
            u32(UInt32(bitPattern: n))
            types.append(1 << 2 | 2)
        case .bool(let b):
            u32(b ? 1 : 0)
            types.append(26 << 2 | 2)
        }
    }
    buf.append(contentsOf: types)
    // The root: an offset to the map, its type and its width.
    align()
    u32(UInt32(buf.count - mapAt))
    buf.append(9 << 2 | 2)
    buf.append(4)
    return buf
}
