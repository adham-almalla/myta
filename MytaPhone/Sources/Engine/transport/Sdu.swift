import Foundation

/// How long the message starting at these bytes is.
public enum Sdu {

    /// The DataX fixed header: two bytes of flags and length, two of channel id.
    public static let DATAX_HEADER: Int = 4

    /// The AirShield DATA header: the frame byte, an 8 byte tag, and the block count.
    public static let AIRSHIELD_HEADER: Int = 10

    public static let AES_BLOCK: Int = 16

    /// Below this there is nothing to read the framing out of.
    public static let MIN_HEAD: Int = 2

    /// Set on the first byte of a DataX message, because it always carries a tag.
    public static let DATAX_BIT: Int = 0x80

    /// The AirShield DATA type bits, before the stream id is or-ed in.
    public static let AIRSHIELD_DATA_BITS: Int = 0x40

    public static let TYPE_MASK: Int = 0xC0

    private static let LENGTH_HIGH_MASK: Int = 0x3F

    /// The total length of the message starting at `head`, or nil if `head` is too short to say yet.
    public static func length(_ head: Data) throws -> Int? {
        if head.count < MIN_HEAD { return nil }
        let s = head.startIndex
        let first = Int(head[s])
        if (first & DATAX_BIT) != 0 {
            return DATAX_HEADER + (((first & LENGTH_HIGH_MASK) << 8) | Int(head[s + 1]))
        }
        if (first & TYPE_MASK) == AIRSHIELD_DATA_BITS {
            if head.count < AIRSHIELD_HEADER { return nil }
            return AIRSHIELD_HEADER + AES_BLOCK * (Int(head[s + 9]) + 1)
        }
        throw TransportUnframeableException(first)
    }
}
