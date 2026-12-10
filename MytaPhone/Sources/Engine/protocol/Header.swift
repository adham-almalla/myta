import Foundation

/// DataX 4-byte fixed header plus extension-tag codec (notes/66).
public enum Header {

    private static let TAG_SERVICE_ID = 1
    private static let TAG_MESSAGE_TYPE = 2
    private static let TAG_ERROR_ID = 3
    private static let TAG_MESSAGE_TYPE_CLOSED = 4
    private static let TAG_QOS = 5

    /// Parse a DataX wire header from `buf`.
    public static func parse(_ buf: Data) throws -> MessageInfo {
        if buf.count < 4 {
            throw ProtocolFormatException("Buffer too short for fixed header: \(buf.count) < 4")
        }
        let s = buf.startIndex
        let b0 = Int(buf[s])
        let b1 = Int(buf[s + 1])
        let b2 = Int(buf[s + 2])
        let b3 = Int(buf[s + 3])

        let hasExtension = (b0 >> 7) & 1
        let payloadLen = ((b0 & 0x3F) << 8) | b1
        let channelId = (b2 << 8) | b3

        var serviceId = 0
        var messageType = 0
        var errorId = 0
        var qosPriority = 0
        var qosExperienceTag = 0

        var valid = true
        let complete = (buf.count - 4) >= payloadLen
        var setService = false
        var setType = false
        var hasError = false
        var isClosed = false
        var hasQos = false

        var headerLen = 4

        if hasExtension == 1 {
            var offset = 4
            let available = min(buf.count, 4 + payloadLen)
            var sawLastTag = false
            while offset + 4 <= available {
                let tagByte = Int(buf[s + offset])
                let d1 = Int(buf[s + offset + 1])
                let d2 = Int(buf[s + offset + 2])
                let d3 = Int(buf[s + offset + 3])

                let continuation = (tagByte >> 7) & 1
                let tagId = tagByte & 0x7F
                let value16 = (d2 << 8) | d3

                switch tagId {
                case TAG_SERVICE_ID:
                    serviceId = value16
                    if value16 == 0 {
                        setService = true
                        setType = true
                        isClosed = true
                    } else {
                        setService = true
                        setType = true
                    }
                case TAG_MESSAGE_TYPE:
                    messageType = value16
                    setType = true
                case TAG_ERROR_ID:
                    errorId = value16
                    hasError = true
                case TAG_MESSAGE_TYPE_CLOSED:
                    messageType = value16
                    isClosed = true
                case TAG_QOS:
                    qosPriority = d1
                    qosExperienceTag = value16
                    hasQos = true
                default:
                    break
                }

                headerLen += 4
                offset += 4

                if continuation == 0 {
                    sawLastTag = true
                    break
                }
            }
            if !sawLastTag {
                valid = false
            }
        }

        return MessageInfo(
            flags: HeaderFlags(
                valid: valid,
                complete: complete,
                hasExtension: hasExtension == 1,
                setService: setService,
                setType: setType,
                hasError: hasError,
                isClosed: isClosed,
                hasQos: hasQos
            ),
            length: payloadLen,
            channelId: channelId,
            serviceId: serviceId,
            messageType: messageType,
            errorId: errorId,
            qosPriority: qosPriority,
            qosExperienceTag: qosExperienceTag,
            headerLen: headerLen
        )
    }

    /// Serialise a DataX header: the fixed 4 bytes plus extension tags.
    public static func build(
        channelId: Int,
        dataLen: Int,
        serviceId: Int? = nil,
        messageType: Int? = nil,
        errorId: Int? = nil,
        qosPriority: Int? = nil,
        qosExperienceTag: Int? = nil
    ) -> Data {
        var tags: [(Int, Int, Int)] = []
        tags.reserveCapacity(4)

        if let serviceId { tags.append((TAG_SERVICE_ID, 0, serviceId & 0xFFFF)) }
        if let messageType { tags.append((TAG_MESSAGE_TYPE, 0, messageType & 0xFFFF)) }
        if let errorId { tags.append((TAG_ERROR_ID, 0, errorId & 0xFFFF)) }
        if qosPriority != nil || qosExperienceTag != nil {
            tags.append((TAG_QOS, (qosPriority ?? 0) & 0xFF, (qosExperienceTag ?? 0) & 0xFFFF))
        }

        let extLen = tags.count * 4
        let payloadLen = extLen + dataLen

        precondition(payloadLen <= DATAX_MAX_MESSAGE, "payload_len \(payloadLen) exceeds 14-bit max (\(DATAX_MAX_MESSAGE))")

        let hasExtension = tags.isEmpty ? 0 : 1

        var out = Data(capacity: 4 + extLen)
        out.append(UInt8((hasExtension << 7) | ((payloadLen >> 8) & 0x3F)))
        out.append(UInt8(payloadLen & 0xFF))
        out.append(UInt8((channelId >> 8) & 0xFF))
        out.append(UInt8(channelId & 0xFF))

        for (i, tag) in tags.enumerated() {
            let continuation = i < tags.count - 1 ? 1 : 0
            out.append(UInt8((continuation << 7) | (tag.0 & 0x7F)))
            out.append(UInt8(tag.1 & 0xFF))
            out.append(UInt8((tag.2 >> 8) & 0xFF))
            out.append(UInt8(tag.2 & 0xFF))
        }

        return out
    }
}

/// Per-message flag set mirroring the native MessageInfo bitfield.
public struct HeaderFlags: Equatable, Sendable {
    public let valid: Bool
    public let complete: Bool
    public let hasExtension: Bool
    public let setService: Bool
    public let setType: Bool
    public let hasError: Bool
    public let isClosed: Bool
    public let hasQos: Bool

    public init(
        valid: Bool = true,
        complete: Bool = true,
        hasExtension: Bool = false,
        setService: Bool = false,
        setType: Bool = false,
        hasError: Bool = false,
        isClosed: Bool = false,
        hasQos: Bool = false
    ) {
        self.valid = valid
        self.complete = complete
        self.hasExtension = hasExtension
        self.setService = setService
        self.setType = setType
        self.hasError = hasError
        self.isClosed = isClosed
        self.hasQos = hasQos
    }
}

/// A parsed DataX message header (notes/66).
public struct MessageInfo: Equatable, Sendable {
    public let flags: HeaderFlags
    /// The 14-bit payload length. It includes the extension tags.
    public let length: Int
    /// The 16-bit channel id. Its high bit says who opened the channel.
    public let channelId: Int
    public let serviceId: Int
    public let messageType: Int
    public let errorId: Int
    public let qosPriority: Int
    public let qosExperienceTag: Int
    /// 4 plus four per extension tag.
    public let headerLen: Int

    public init(
        flags: HeaderFlags,
        length: Int,
        channelId: Int,
        serviceId: Int = 0,
        messageType: Int = 0,
        errorId: Int = 0,
        qosPriority: Int = 0,
        qosExperienceTag: Int = 0,
        headerLen: Int = 4
    ) {
        self.flags = flags
        self.length = length
        self.channelId = channelId
        self.serviceId = serviceId
        self.messageType = messageType
        self.errorId = errorId
        self.qosPriority = qosPriority
        self.qosExperienceTag = qosExperienceTag
        self.headerLen = headerLen
    }

    /// Bytes this message occupies on the wire. It is `4 + length`, never `headerLen + length`.
    public var wireTotal: Int { 4 + length }

    /// Application payload bytes, with the extension tags taken out of `length`.
    public var dataLength: Int { length - (headerLen - 4) }

    public func withMessageType(_ newType: Int) -> MessageInfo {
        MessageInfo(
            flags: flags,
            length: length,
            channelId: channelId,
            serviceId: serviceId,
            messageType: newType,
            errorId: errorId,
            qosPriority: qosPriority,
            qosExperienceTag: qosExperienceTag,
            headerLen: headerLen
        )
    }
}
