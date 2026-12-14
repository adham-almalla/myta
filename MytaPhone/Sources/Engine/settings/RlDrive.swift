import Foundation

/// svc33, RLDrive: the replicated store the glasses keep their settings in.
public let SVC_RLDRIVE: Int = 33
public let MT_SYNC_MESSAGE: Int = 1

private let TYPE_SYNC_MESSAGE: Int64 = 1
private let TYPE_CHUNKED_SYNC_MESSAGE: Int64 = 5
private let API_VERSION: Int64 = 1

public let TYPE_KV = "kv"
private let ALL_TYPES = [TYPE_KV, "sync_metadata", "media"]

// Our writer id, shaped like the glasses' own (a uuid). Reads claim it at version 0; writes count it up.
public let LOCAL_WRITER = "5f1c0de0-7615-4a0e-9d1e-000000000001"

/// Writer id to version, per object type.
public typealias Versions = [String: [String: Int64]]

/// An object to hand the glasses as another replica of a namespace would.
public struct PushObject: Sendable {
    public let uri: String
    public let type: String
    public let data: Data
    public let deleted: Bool

    public init(uri: String, type: String, data: Data, deleted: Bool = false) {
        self.uri = uri
        self.type = type
        self.data = data
        self.deleted = deleted
    }
}

/// `raw` is the whole InternalObject as it came.
public struct DriveObject: Sendable {
    public let uri: String
    public let type: String
    public let data: String
    public let deleted: Bool
    public let raw: Data
    public let bytes: Data

    public init(uri: String, type: String, data: String, deleted: Bool, raw: Data = Data(), bytes: Data = Data()) {
        self.uri = uri
        self.type = type
        self.data = data
        self.deleted = deleted
        self.raw = raw
        self.bytes = bytes
    }
}

public struct SyncReply: Sendable {
    public let namespace: String
    public let round: Int64
    public let terminated: Bool
    public let requestId: String
    public let versions: Versions
    public let objects: [DriveObject]
}

/// One SYNC_MESSAGE.
public func buildSync(
    namespace: String,
    requestId: String,
    round: Int64,
    known: Versions = [:],
    types: [String]? = nil,
    push: [String: String] = [:],
    objects: [PushObject] = []
) -> Data {
    let baseTypes = types ?? Array(Set(ALL_TYPES + known.keys))
    let all = push.map { PushObject(uri: $0.key, type: TYPE_KV, data: Data($0.value.utf8)) } + objects
    var allTypes = baseTypes
    for o in all where !allTypes.contains(o.type) { allTypes.append(o.type) }

    var sync = Data()
    for type in allTypes {
        let theirs = known[type] ?? [:]
        let base = theirs[LOCAL_WRITER] ?? 0
        let mine = round == 0 ? [] : all.filter { $0.type == type }
        let own = base + Int64(mine.count)
        var writers = theirs
        writers[LOCAL_WRITER] = round == 0 ? 0 : own

        var typeData = Data()
        for (writer, version) in writers {
            typeData += Wire.fieldBytes(11, Wire.fieldBytes(1, Data(writer.utf8)) + Wire.fieldVarint(2, version))
        }
        typeData += Wire.fieldBytes(12, Data(type.utf8))
        for (i, o) in mine.enumerated() {
            var obj = Wire.fieldBytes(1, Data(o.uri.utf8)) +
                Wire.fieldBytes(2, Data(o.type.utf8)) +
                Wire.fieldBytes(3, o.data)
            if o.deleted { obj += Wire.fieldVarint(8, 1) }
            let version = Wire.fieldBytes(1, Data(LOCAL_WRITER.utf8)) + Wire.fieldVarint(2, base + Int64(i) + 1)
            typeData += Wire.fieldBytes(13, Wire.fieldBytes(6, obj) + Wire.fieldBytes(7, version))
        }
        sync += Wire.fieldBytes(16, typeData)
    }
    sync += Wire.fieldVarint(17, round) +
        Wire.fieldBytes(18, Data(requestId.utf8)) +
        Wire.fieldVarint(19, API_VERSION) +
        Wire.fieldBytes(20, Data(namespace.utf8)) +
        Wire.fieldBytes(21, Data(LOCAL_WRITER.utf8))
    return Wire.fieldVarint(1, TYPE_SYNC_MESSAGE) + Wire.fieldBytes(2, sync) + Wire.fieldBytes(6, Data(namespace.utf8))
}

/// Whole up to a kilobyte of SyncMessage, beyond that CHUNKED_SYNC_MESSAGE slices.
public func chunks(_ message: Data, max: Int = 1024) throws -> [Data] {
    let outer = try Wire.parse(message)
    let data = outer.bytes(2)
    if data.count <= max { return [message] }
    let id = Data(UUID().uuidString.utf8)
    var slices: [Data] = []
    var offset = 0
    while offset < data.count {
        let end = min(offset + max, data.count)
        slices.append(data.subdata(in: (data.startIndex + offset)..<(data.startIndex + end)))
        offset = end
    }
    return slices.enumerated().map { i, slice in
        Wire.fieldVarint(1, TYPE_CHUNKED_SYNC_MESSAGE) +
            Wire.fieldBytes(2, slice) +
            Wire.fieldBytes(5, id) +
            Wire.fieldBytes(6, outer.bytes(6)) +
            Wire.fieldVarint(7, Int64(slices.count)) +
            Wire.fieldVarint(8, Int64(i))
    }
}

private func text(_ bytes: Data) -> String {
    String(decoding: bytes, as: UTF8.self)
}

public func decodeSync(_ payload: Data) throws -> SyncReply {
    let outer = try Wire.parse(payload)
    let sync = try Wire.parse(outer.bytes(2))
    var versions: Versions = [:]
    var objects: [DriveObject] = []
    for blob in sync.repeatedBytes(16) {
        let typeData = try Wire.parse(blob)
        let type = text(typeData.bytes(12))
        var vMap: [String: Int64] = [:]
        for item in typeData.repeatedBytes(11) {
            let e = try Wire.parse(item)
            vMap[text(e.bytes(1))] = e.varint(2)
        }
        versions[type] = vMap
        for internalBytes in typeData.repeatedBytes(13) {
            let obj = try Wire.parse(try Wire.parse(internalBytes).bytes(6))
            if !obj.has(1) { continue }
            objects.append(DriveObject(
                uri: text(obj.bytes(1)),
                type: text(obj.bytes(2)),
                data: text(obj.bytes(3)),
                deleted: obj.varint(8) != 0,
                raw: internalBytes,
                bytes: obj.bytes(3)
            ))
        }
    }
    return SyncReply(
        namespace: text(outer.bytes(6)),
        round: sync.varint(17),
        terminated: sync.varint(22) != 0,
        requestId: text(sync.bytes(18)),
        versions: versions,
        objects: objects
    )
}

/// Reassembles chunked replies and hands each whole one to `handler`.
public final class RlDriveResponder: Responder, @unchecked Sendable {
    private let lock = NSLock()
    private var _handler: (@Sendable (SyncReply, DataXConnection) async throws -> Void)?
    private var parts: [String: [Int64: Data]] = [:]

    public var handler: (@Sendable (SyncReply, DataXConnection) async throws -> Void)? {
        get { lock.withLock { _handler } }
        set { lock.withLock { _handler = newValue } }
    }

    public init() {}

    private var routes: [String: @Sendable (SyncReply, DataXConnection) async -> Void] = [:]

    /// Replies to `requestId` go to `handler` instead of the settings' one, until `unroute`.
    public func route(_ requestId: String, _ handler: @escaping @Sendable (SyncReply, DataXConnection) async -> Void) {
        lock.withLock { routes[requestId] = handler }
    }
    public func unroute(_ requestId: String) { _ = lock.withLock { routes.removeValue(forKey: requestId) } }

    public func respond(message: DataXMessage, connection: DataXConnection) async throws {
        if message.info.messageType != MT_SYNC_MESSAGE { return }
        guard let whole = try assemble(message.payload) else { return }
        let reply = try decodeSync(whole)
        if let r = lock.withLock({ routes[reply.requestId] }) { return await r(reply, connection) }
        let h = handler
        try await h?(reply, connection)
    }

    private func assemble(_ payload: Data) throws -> Data? {
        let f = try Wire.parse(payload)
        let total = f.varint(7)
        if f.varint(1) != TYPE_CHUNKED_SYNC_MESSAGE || total <= 1 { return payload }
        let id = text(f.bytes(5))
        let chunkIdx = f.varint(8)
        let chunkBytes = f.bytes(2)
        let assembled: Data? = lock.withLock {
            var chunks = parts[id] ?? [:]
            chunks[chunkIdx] = chunkBytes
            if Int64(chunks.count) < total {
                parts[id] = chunks
                return nil
            }
            parts.removeValue(forKey: id)
            var data = Data()
            for key in chunks.keys.sorted() {
                if let part = chunks[key] { data.append(part) }
            }
            return Wire.fieldVarint(1, TYPE_SYNC_MESSAGE) +
                Wire.fieldBytes(2, data) +
                Wire.fieldBytes(6, f.bytes(6))
        }
        return assembled
    }
}
