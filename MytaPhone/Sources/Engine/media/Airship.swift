import Foundation

/// svc20, airship: Meta's file transfer engine.
public let SVC_AIRSHIP: Int = 20

public let NAMESPACE_MEDIA = "namespace_media"
public let NAMESPACE_BUGREPORT = "bugreport"
public let NAMESPACE_SHARING = "Sharing"

private let ACCEPTED: Set<String> = [NAMESPACE_MEDIA, NAMESPACE_BUGREPORT]
private let QUIET: Set<String> = ["parfait", "telemetry"]

private let MT_OFFER = 1
private let MT_RESET = 3
private let MT_DATA = 4
private let MT_CHECK = 5
private let MT_COMPLETE = 6
private let MT_REMOVED = 8
private let MT_QUEUE_COMPLETE = 10
private let MT_STOPPED = 11
private let MT_OFFER_MULTISCOPE = 12

private let MT_CURSOR = 2
private let MT_DROP = 7

/// A file the glasses offered. `uuid` matches the capture list's asset id.
public struct Offer: Sendable {
    public let raw: Data
    public let size: Int64
    public let namespace: String
    public let uuid: String

    public init(raw: Data, size: Int64, namespace: String) {
        self.raw = raw
        self.size = size
        self.namespace = namespace
        self.uuid = formatUuid(raw)
    }
}

/// A whole file. `verified` is true when our adler32 matches the glasses'.
public struct Received: Sendable {
    public let offer: Offer
    public let file: URL
    public let verified: Bool

    public init(offer: Offer, file: URL, verified: Bool) {
        self.offer = offer
        self.file = file
        self.verified = verified
    }
}

/// A file in flight.
public struct Transfer: Equatable, Sendable {
    public let uuid: String
    public let received: Int64
    public let size: Int64
    public let bytesPerSecond: Int64

    public init(uuid: String, received: Int64, size: Int64, bytesPerSecond: Int64) {
        self.uuid = uuid
        self.received = received
        self.size = size
        self.bytesPerSecond = bytesPerSecond
    }
}

/// Files for someone other than the media import.
public protocol ExtraFiles: AnyObject, Sendable {
    func wants(namespace: String, size: Int64) -> Bool
    func take(received: Received)
    func peek(received: Received)
}

public extension ExtraFiles {
    func peek(received: Received) {}
}

/// Pure Swift Adler-32 checksum matching `java.util.zip.Adler32`.
struct Adler32 {
    private static let MOD: UInt32 = 65521
    private var s1: UInt32 = 1
    private var s2: UInt32 = 0

    var value: Int64 { Int64((s2 << 16) | s1) }

    mutating func reset() {
        s1 = 1
        s2 = 0
    }

    mutating func update(_ data: Data) {
        data.withUnsafeBytes { ptr in
            guard let bytes = ptr.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = ptr.count
            var i = 0
            while i < count {
                let end = min(i + 5552, count)
                while i < end {
                    s1 &+= UInt32(bytes[i])
                    s2 &+= s1
                    i += 1
                }
                s1 %= Self.MOD
                s2 %= Self.MOD
            }
        }
    }
}

/// Hosts svc20 and takes the media files the glasses offer, spooling each to `spool`.
public final class AirshipReceiver: Responder, @unchecked Sendable {
    private let spool: URL
    private let lock = NSLock()

    public var describe: @Sendable (String) -> String = { _ in "" }
    public var extra: ExtraFiles?

    private final class Live {
        let offer: Offer
        let file: URL
        var out: FileHandle
        var adler = Adler32()
        var received: Int64 = 0
        var startedAtNs: UInt64 = 0
        var percent: Int64 = -1

        init(offer: Offer, file: URL) throws {
            self.offer = offer
            self.file = file
            FileManager.default.createFile(atPath: file.path, contents: nil)
            self.out = try FileHandle(forWritingTo: file)
        }

        func append(_ chunk: Data) {
            if startedAtNs == 0 { startedAtNs = DispatchTime.now().uptimeNanoseconds }
            try? out.write(contentsOf: chunk)
            adler.update(chunk)
            received += Int64(chunk.count)
        }

        func restart() {
            try? out.close()
            FileManager.default.createFile(atPath: file.path, contents: nil)
            if let fresh = try? FileHandle(forWritingTo: file) {
                out = fresh
            }
            adler.reset()
            received = 0
        }

        func discard() {
            try? out.close()
            try? FileManager.default.removeItem(at: file)
        }
    }

    private var live: [Int: Live] = [:]
    private var _queueEmptyAt: Int64 = 0
    private var _lastActivity: Int64 = 0

    public var queueEmptyAt: Int64 { lock.withLock { _queueEmptyAt } }
    public var lastActivity: Int64 { lock.withLock { _lastActivity } }

    public let transfersBox = StateBox<[Transfer]>([])
    public var transfers: [Transfer] { transfersBox.value }
    public func transfersStream() -> AsyncStream<[Transfer]> { transfersBox.stream() }

    private let receivedBroadcast = Broadcast<Received>()
    public func receivedStream() -> AsyncStream<Received> { receivedBroadcast.stream() }

    private let notesBroadcast = Broadcast<String>()
    public func notesStream() -> AsyncStream<String> { notesBroadcast.stream() }

    public init(spool: URL) {
        self.spool = spool
    }

    public func respond(message: DataXMessage, connection: DataXConnection) async throws {
        let channel = message.info.channelId
        let nowMs = Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
        lock.withLock { _lastActivity = nowMs }

        let reply: (Int, Data)? = lock.withLock {
            handle(channel: channel, type: message.info.messageType, payload: message.payload)
        }
        guard let reply else { return }
        try await connection.send(DataXConnection.mirror(channel), payload: reply.1, messageType: reply.0)
    }

    /// Let go of every half-received file. Called when the link drops.
    public func abandon() {
        lock.withLock {
            live.values.forEach { $0.discard() }
            live.removeAll()
            publishLocked()
        }
    }

    private func handle(channel: Int, type: Int, payload: Data) -> (Int, Data)? {
        switch type {
        case MT_OFFER, MT_OFFER_MULTISCOPE:
            let f = protoFields(payload)
            let offer = Offer(
                raw: f.bytes(1),
                size: f.long(2),
                namespace: String(decoding: f.bytes(3), as: UTF8.self)
            )
            live.removeValue(forKey: channel)?.discard()
            if !ACCEPTED.contains(offer.namespace) && extra?.wants(namespace: offer.namespace, size: offer.size) != true {
                if !QUIET.contains(offer.namespace) {
                    notesBroadcast.send("Refused \(sizeWords(offer.size)) in namespace \"\(offer.namespace)\"")
                }
                return (MT_DROP, fileId(offer.raw))
            }
            try? FileManager.default.createDirectory(at: spool, withIntermediateDirectories: true)
            let dest = spool.appendingPathComponent(offer.uuid)
            guard let item = try? Live(offer: offer, file: dest) else {
                return (MT_DROP, fileId(offer.raw))
            }
            live[channel] = item
            notesBroadcast.send("Receiving \(sizeWords(offer.size))\(describe(offer.uuid))")
            publishLocked()
            return (MT_CURSOR, cursor(0, 1))

        case MT_DATA:
            if let t = live[channel] {
                t.append(payload)
                let percent = t.offer.size > 0 ? (t.received * 100 / t.offer.size) : 0
                if percent != t.percent {
                    t.percent = percent
                    publishLocked()
                    if t.offer.size > 5_000_000 && percent % 25 == 0 && (1...99).contains(percent) {
                        notesBroadcast.send("\(percent)% of \(sizeWords(t.offer.size))")
                    }
                }
            }

        case MT_RESET:
            live[channel]?.restart()

        case MT_CHECK:
            if let t = live[channel] {
                return (MT_CURSOR, cursor(t.received, t.adler.value))
            }

        case MT_COMPLETE:
            guard let t = live.removeValue(forKey: channel) else { return nil }
            try? t.out.close()
            let f = protoFields(payload)
            let verified = f.long(1) == t.received && f.long(2) == t.adler.value
            let whole = Received(offer: t.offer, file: t.file, verified: verified)
            if ACCEPTED.contains(t.offer.namespace) {
                extra?.peek(received: whole)
                receivedBroadcast.send(whole)
            } else {
                extra?.take(received: whole)
                try? FileManager.default.removeItem(at: t.file)
            }
            publishLocked()
            return (MT_DROP, fileId(t.offer.raw))

        case MT_REMOVED:
            if let t = live.removeValue(forKey: channel) {
                t.discard()
                notesBroadcast.send("The glasses withdrew a file of \(sizeWords(t.offer.size))")
                publishLocked()
            }

        case MT_STOPPED:
            let reason = protoFields(payload).long(2)
            if let t = live.removeValue(forKey: channel) {
                t.discard()
                notesBroadcast.send(
                    "The glasses paused a file of \(sizeWords(t.offer.size)) (reason \(reason)). " +
                        "Over Bluetooth they usually send it again in about five minutes."
                )
                publishLocked()
            }

        case MT_QUEUE_COMPLETE:
            _queueEmptyAt = Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
            notesBroadcast.send("The glasses have nothing more queued")

        default:
            break
        }
        return nil
    }

    private func publishLocked() {
        let now = DispatchTime.now().uptimeNanoseconds
        transfersBox.value = live.values.map { t in
            let seconds = Double(now &- t.startedAtNs) / 1e9
            let rate: Int64 = (t.startedAtNs == 0 || seconds <= 0) ? 0 : Int64(Double(t.received) / seconds)
            return Transfer(uuid: t.offer.uuid, received: t.received, size: t.offer.size, bytesPerSecond: rate)
        }
    }
}

private func cursor(_ offset: Int64, _ adler: Int64) -> Data {
    ProtoWriter().varint(1, offset).varint(2, adler).build()
}

private func fileId(_ uuid: Data) -> Data {
    ProtoWriter().bytes(1, uuid).build()
}

private func formatUuid(_ raw: Data) -> String {
    let h = raw.hexString
    if raw.count != 16 { return h }
    let i0 = h.startIndex
    let i8 = h.index(i0, offsetBy: 8)
    let i12 = h.index(i8, offsetBy: 4)
    let i16 = h.index(i12, offsetBy: 4)
    let i20 = h.index(i16, offsetBy: 4)
    return "\(h[i0..<i8])-\(h[i8..<i12])-\(h[i12..<i16])-\(h[i16..<i20])-\(h[i20...])"
}

/// 14.9 MB, 380 KB, 22 B.
public func sizeWords(_ bytes: Int64) -> String {
    if bytes >= 1_000_000 {
        return String(format: "%.1f MB", Double(bytes) / 1_000_000.0)
    }
    if bytes >= 1_000 {
        return "\(bytes / 1_000) KB"
    }
    return "\(bytes) B"
}
