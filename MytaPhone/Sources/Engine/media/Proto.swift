import Foundation

/// Just enough protobuf for airship and svc10. A zero varint is not written, as the firmware does.
final class ProtoWriter {
    private var out = Data()

    @discardableResult
    func varint(_ field: Int, _ value: Int64) -> ProtoWriter {
        if value != 0 {
            raw(Int64(field << 3))
            raw(value)
        }
        return self
    }

    @discardableResult
    func bytes(_ field: Int, _ value: Data) -> ProtoWriter {
        raw(Int64((field << 3) | 2))
        raw(Int64(value.count))
        out.append(value)
        return self
    }

    @discardableResult
    func string(_ field: Int, _ value: String) -> ProtoWriter {
        bytes(field, Data(value.utf8))
    }

    func build() -> Data { out }

    private func raw(_ value: Int64) {
        var v = UInt64(bitPattern: value)
        while true {
            let b = UInt8(v & 0x7F)
            v >>= 7
            if v == 0 {
                out.append(b)
                return
            }
            out.append(b | 0x80)
        }
    }
}

/// A protobuf read flat: field number to its values, each an Int64 or Data.
func protoFields(_ buf: Data) -> [Int: [Any]] {
    var out: [Int: [Any]] = [:]
    var i = 0
    let base = buf.startIndex
    func varint() -> Int64 {
        var v: UInt64 = 0
        var shift = 0
        while i < buf.count {
            let b = buf[base + i]
            i += 1
            if shift < 64 {
                v |= UInt64(b & 0x7F) << shift
            }
            shift += 7
            if (b & 0x80) == 0 { return Int64(bitPattern: v) }
        }
        return Int64(bitPattern: v)
    }
    while i < buf.count {
        let tag = UInt64(bitPattern: varint())
        let wireType = Int(tag & 7)
        let fieldNum = Int(tag >> 3)
        switch wireType {
        case 0:
            out[fieldNum, default: []].append(varint())
        case 2:
            let n = Int(varint())
            let end = min(i + max(0, n), buf.count)
            let slice = buf.subdata(in: (base + i)..<(base + end))
            i = end
            out[fieldNum, default: []].append(slice)
        case 1:
            i += 8
        case 5:
            i += 4
        default:
            return out
        }
    }
    return out
}

extension Dictionary where Key == Int, Value == [Any] {
    func long(_ field: Int) -> Int64 {
        self[field]?.first as? Int64 ?? 0
    }

    func bytes(_ field: Int) -> Data {
        self[field]?.first as? Data ?? Data()
    }
}
