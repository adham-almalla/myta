import Foundation

/// Which DataX channel is talking to which service, right now.
public final class ChannelRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var local: [Int: Int] = [:]
    private var peer: [Int: Int] = [:]
    private var nextChannel = FIRST_LOCAL_CHANNEL

    private static let ORIGINATOR_BIT = 0x8000
    // The counter starts at 2, not 1. Channel 0x8001 is the link setup channel, so
    // starting at 1 would hand it out as the first service channel and break the link.
    private static let FIRST_LOCAL_CHANNEL = 0x0002

    public init() {}

    /// Allocate the next channel id for a channel this side opens, with the originator bit.
    public func nextLocalChannel() -> Int {
        lock.withLock {
            let channel = nextChannel
            nextChannel += 1
            return Self.ORIGINATOR_BIT | channel
        }
    }

    /// Record the service of a channel this side opened.
    public func bindLocal(channelId: Int, serviceId: Int) {
        lock.withLock {
            local[channelId & 0x7FFF] = serviceId
        }
    }

    /// Record the service named on an inbound frame, whichever side opened the channel.
    public func bindInbound(channelId: Int, serviceId: Int) {
        lock.withLock {
            if (channelId & Self.ORIGINATOR_BIT) != 0 {
                peer[channelId & 0x7FFF] = serviceId
            } else {
                local[channelId & 0x7FFF] = serviceId
            }
        }
    }

    /// The service on `channelId`, or 0 when nothing has named one.
    public func serviceForInbound(channelId: Int) -> Int {
        lock.withLock {
            let dict = (channelId & Self.ORIGINATOR_BIT) != 0 ? peer : local
            return dict[channelId & 0x7FFF] ?? 0
        }
    }

    public func closeInbound(channelId: Int) {
        lock.withLock {
            if (channelId & Self.ORIGINATOR_BIT) != 0 {
                peer.removeValue(forKey: channelId & 0x7FFF)
            } else {
                local.removeValue(forKey: channelId & 0x7FFF)
            }
        }
    }
}
