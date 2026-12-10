import Foundation

/// AirShield substream framing: the one-byte outer header on each CoC frame.
public enum Framing {

    public static let STREAM_MASK: Int = 0x3F
    public static let TYPE_MASK: Int = 0xC0

    public static func pack(frameType: FrameType, streamId: Int, body: Data) -> Data {
        precondition((0...STREAM_MASK).contains(streamId), "stream_id \(streamId) out of range 0..\(STREAM_MASK)")
        let header = UInt8((frameType.rawValue & TYPE_MASK) | (streamId & STREAM_MASK))
        var out = Data(capacity: 1 + body.count)
        out.append(header)
        out.append(body)
        return out
    }

    public static func unpack(_ data: Data) throws -> Frame {
        guard let headerByte = data.first else {
            throw ProtocolFormatException("empty frame")
        }
        let header = Int(headerByte)
        return Frame(
            type: header & TYPE_MASK,
            streamId: header & STREAM_MASK,
            body: Data(data.dropFirst())
        )
    }
}

/// One unpacked substream frame.
public struct Frame: Equatable, Hashable, Sendable, CustomStringConvertible {
    public let type: Int
    public let streamId: Int
    public let body: Data

    public init(type: Int, streamId: Int, body: Data) {
        self.type = type
        self.streamId = streamId
        self.body = body
    }

    /// The enum for DATA and COMMAND, nil for the two type-bit patterns nothing has pinned.
    public var frameType: FrameType? {
        FrameType.from(type)
    }

    public var description: String {
        "Frame(type=0x\(String(type, radix: 16)), streamId=\(streamId), body=\(body.count) bytes)"
    }
}
