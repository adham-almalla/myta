import Foundation

/// Asynchronous byte source and sink used by `SduStream` (backed by L2CAP streams or `NWConnection`).
public protocol AsyncByteChannel: Sendable {
    func readExactly(_ count: Int) async throws -> Data
    func writeAll(_ data: Data) async throws
    func close()
}

/// Whole messages over an async byte stream.
public final class SduStream: Sendable {
    private let channel: AsyncByteChannel
    private let wireLog: WireLog?

    public init(channel: AsyncByteChannel, wireLog: WireLog? = nil) {
        self.channel = channel
        self.wireLog = wireLog
    }

    public func send(_ frame: Data) async throws {
        wireLog?.trace(outbound: true, frame: frame)
        try await channel.writeAll(frame)
    }

    /// Exactly one SDU.
    public func receive() async throws -> Data {
        var head = try await channel.readExactly(Sdu.MIN_HEAD)
        var total = try Sdu.length(head)
        if total == nil {
            let more = try await channel.readExactly(Sdu.AIRSHIELD_HEADER - head.count)
            head.append(more)
            total = try Sdu.length(head)
            guard total != nil else {
                throw TransportClosedException("an \(Sdu.AIRSHIELD_HEADER) byte head still could not be measured")
            }
        }
        let body = try await channel.readExactly(total! - head.count)
        let frame = head + body
        wireLog?.trace(outbound: false, frame: frame)
        return frame
    }
}
