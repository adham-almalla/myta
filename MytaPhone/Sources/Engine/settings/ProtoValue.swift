import Foundation

/// One field as it sits in the message: varints in `varint`, everything else as raw `bytes`.
public struct ProtoField: Sendable {
    public let number: Int
    public let wireType: Int
    public let varint: Int64
    public let bytes: Data

    public init(number: Int, wireType: Int, varint: Int64 = 0, bytes: Data = Data()) {
        self.number = number
        self.wireType = wireType
        self.varint = varint
        self.bytes = bytes
    }
}

/// A message read in field order, so whatever an edit does not touch is written back as it was. Nil if malformed.
public func parseProto(_ data: Data) -> [ProtoField]? {
    var out: [ProtoField] = []
    var at = 0
    let base = data.startIndex
    do {
        while at < data.count {
            let tag = try Wire.decodeVarint(data, offset: at)
            at = tag.offset
            let uTag = UInt64(bitPattern: tag.value)
            let number = Int(uTag >> 3)
            let type = Int(uTag & 7)
            if number <= 0 { return nil }
            switch type {
            case 0:
                let v = try Wire.decodeVarint(data, offset: at)
                out.append(ProtoField(number: number, wireType: 0, varint: v.value))
                at = v.offset
            case 1, 5:
                let size = type == 1 ? 8 : 4
                if at + size > data.count { return nil }
                out.append(ProtoField(number: number, wireType: type, bytes: data.subdata(in: (base + at)..<(base + at + size))))
                at += size
            case 2:
                let len = try Wire.decodeVarint(data, offset: at)
                at = len.offset
                if len.value < 0 || at + Int(len.value) > data.count { return nil }
                let end = at + Int(len.value)
                out.append(ProtoField(number: number, wireType: 2, bytes: data.subdata(in: (base + at)..<(base + end))))
                at = end
            default:
                return nil
            }
        }
    } catch {
        return nil
    }
    return out
}

public func encodeProto(_ fields: [ProtoField]) -> Data {
    var out = Data()
    for f in fields {
        out += Wire.encodeVarint((Int64(f.number) << 3) | Int64(f.wireType))
        switch f.wireType {
        case 0:
            out += Wire.encodeVarintUnsigned(f.varint)
        case 2:
            out += Wire.encodeVarint(Int64(f.bytes.count))
            out += f.bytes
        default:
            out += f.bytes
        }
    }
    return out
}
