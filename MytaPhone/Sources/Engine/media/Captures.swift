import Foundation

/// svc18, media management: lists the captures and re-queues one onto airship.
public let SVC_MEDIA: Int = 18

private let MT_ENUMERATE: Int = 1
public let MT_CAPTURE: Int = 6
public let MT_LIST_DONE: Int = 2
private let MT_DELETE: Int = 3
public let MT_DELETE_OK: Int = 4
public let MT_DELETE_FAIL: Int = 5
private let MT_ASSET_REQUEST: Int = 0x83
public let MT_ASSET_GONE: Int = 0x85
private let MT_LINK_CHANGE: Int = 0x86
public let MT_LINK_CHANGE_OK: Int = 0x87
public let MT_CAPTURE_GONE: Int = 0x82

/// Link type 1 is the Bluetooth link already up. The glasses accept 1, 3 and 7.
public let LINK_BLUETOOTH: Int = 1

public let KIND_VIDEO: Int = 1
public let KIND_STILL: Int = 2
public let KIND_IMU: Int = 3
public let KIND_FRAMES: Int = 4

private let CAPTURE_VIDEO: Int64 = 3074
private let ASSET_DELIVERED: Int64 = 0x100000

public struct Asset: Equatable, Sendable {
    public let id: String
    public let typeCode: Int64
    public let size: Int64

    public init(id: String, typeCode: Int64, size: Int64) {
        self.id = id
        self.typeCode = typeCode
        self.size = size
    }

    /// The low byte: 1 video, 2 still, 3 IMU log, 4 frame log. The rest are flags.
    public var kind: Int { Int(typeCode & 0xFF) }

    /// Set once the glasses have handed the asset to a phone.
    public var delivered: Bool { (typeCode & ASSET_DELIVERED) != 0 }
}

/// What a capture is, read from its kind and, where the kind says nothing, from its assets.
public enum CaptureType: String, Sendable {
    case photo = "PHOTO"
    case live = "LIVE"
    case video = "VIDEO"
    case other = "OTHER"
}

public struct Capture: Equatable, Sendable {
    public let handle: String
    public let kindCode: Int64
    public let assets: [Asset]
    public let timestampNs: Int64
    public let landscape: Bool
    public let steadiness: Int

    public init(
        handle: String,
        kindCode: Int64,
        assets: [Asset],
        timestampNs: Int64,
        landscape: Bool = false,
        steadiness: Int = 0
    ) {
        self.handle = handle
        self.kindCode = kindCode
        self.assets = assets
        self.timestampNs = timestampNs
        self.landscape = landscape
        self.steadiness = steadiness
    }

    private var stills: [Asset] {
        assets.filter { $0.kind == KIND_STILL }.sorted { $0.size < $1.size }
    }

    /// The full-resolution still. A video's only still is its poster, not a photo.
    public var still: Asset? {
        (kindCode == CAPTURE_VIDEO || stills.count < 2) ? nil : stills.last
    }

    public var type: CaptureType {
        if kindCode == CAPTURE_VIDEO { return .video }
        if still != nil {
            return assets.contains { $0.kind == KIND_VIDEO } ? .live : .photo
        }
        if assets.contains(where: { $0.kind == KIND_VIDEO }) { return .video }
        return .other
    }

    public var isVideo: Bool { type == .video }
    public var isMedia: Bool { type != .other }

    /// The video, or the photo's still.
    public var main: Asset? {
        switch type {
        case .video: return assets.filter { $0.kind == KIND_VIDEO }.max { $0.size < $1.size }
        case .photo, .live: return still
        case .other: return nil
        }
    }

    /// A live photo's clip.
    public var motion: Asset? {
        type == .live ? assets.filter { $0.kind == KIND_VIDEO }.max { $0.size < $1.size } : nil
    }

    public var imu: Asset? { assets.first { $0.kind == KIND_IMU } }
    public var frames: Asset? { assets.first { $0.kind == KIND_FRAMES } }

    /// Everything an import keeps: the photo or video, a live photo's clip, and the two sensor logs.
    public var wanted: [Asset] {
        isMedia ? [main, motion, imu, frames].compactMap { $0 } : []
    }

    /// The small JPEG the glasses make of every capture: a photo's thumbnail, a video's poster.
    public var preview: Asset? { stills.first }

    /// The main asset has not gone to any phone yet.
    public var isNew: Bool { main?.delivered == false }

    public var takenAtMillis: Int64? {
        let ms = timestampNs / 1_000_000
        return (1_577_836_800_000...4_102_444_800_000).contains(ms) ? ms : nil
    }
}

/// Ask for the capture list. Each capture comes back on its own as `MT_CAPTURE`.
public func enumerateCaptures(_ connection: DataXConnection) async throws {
    try await request(connection, MT_ENUMERATE, Data())
}

/// Put a whole capture back on the airship queue for `linkType`: payload `<handle>:<linkType>`.
public func requestCapture(_ connection: DataXConnection, handle: String, linkType: Int = LINK_BLUETOOTH) async throws {
    try await request(connection, MT_LINK_CHANGE, Data("\(handle):\(linkType)".utf8))
}

/// Queue one asset of a capture: payload `<handle>:<assetId>`.
public func requestAsset(_ connection: DataXConnection, handle: String, assetId: String) async throws {
    try await request(connection, MT_ASSET_REQUEST, Data("\(handle):\(assetId)".utf8))
}

/// Delete a capture from the glasses.
public func deleteCapture(_ connection: DataXConnection, handle: String) async throws {
    try await request(connection, MT_DELETE, Data(handle.utf8))
}

private func request(_ connection: DataXConnection, _ type: Int, _ payload: Data) async throws {
    try await connection.sendOnService(SVC_MEDIA, messageType: type, payload: payload)
}

/// One `MT_CAPTURE` flatbuffer.
public func parseCapture(_ payload: Data) -> Capture? {
    if payload.count < 4 { return nil }
    let f = Flat(payload)
    let root = f.u32(0)
    if !f.isTable(root) { return nil }
    guard let info = f.field(Int(root), 4).flatMap({ f.target($0) }),
          f.isTable(Int64(info)) else { return nil }
    guard let handle = f.field(info, 4).flatMap({ f.string($0) }), !handle.isEmpty else { return nil }

    var assets: [Asset] = []
    if let assetsFp = f.field(info, 10) {
        for pos in f.tables(assetsFp) {
            guard let id = f.field(pos, 4).flatMap({ f.string($0) }), !id.isEmpty else { continue }
            assets.append(Asset(id: id, typeCode: f.number(f.field(pos, 6)), size: f.number(f.field(pos, 12))))
        }
    }

    let meta = f.field(info, 12).flatMap { f.target($0) }.flatMap { f.isTable(Int64($0)) ? $0 : nil }
    let timestamp = meta.map { f.number(f.field($0, 4), wide: true) } ?? 0
    let landscape = meta.map { f.byte(f.field($0, 34)) } == 1
    let video = meta.flatMap { f.field($0, 32) }.flatMap { f.target($0) }.flatMap { f.isTable(Int64($0)) ? $0 : nil }
    let steadiness = video.map { f.byte(f.field($0, 4)) } ?? 0
    return Capture(
        handle: handle,
        kindCode: f.number(f.field(info, 8)),
        assets: assets,
        timestampNs: timestamp,
        landscape: landscape,
        steadiness: steadiness
    )
}

/// A flatbuffer read by its own vtables.
private final class Flat {
    private let b: Data
    private let base: Int

    init(_ b: Data) {
        self.b = b
        self.base = b.startIndex
    }

    private func fits(_ o: Int64, _ need: Int = 0) -> Bool {
        o >= 0 && o + Int64(need) <= Int64(b.count)
    }

    private func u16(_ o: Int) -> Int {
        b.withUnsafeBytes {
            Int($0.loadUnaligned(fromByteOffset: o, as: UInt16.self).littleEndian)
        }
    }

    private func i32(_ o: Int) -> Int32 {
        b.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: o, as: Int32.self).littleEndian
        }
    }

    func u32(_ o: Int) -> Int64 {
        b.withUnsafeBytes {
            Int64($0.loadUnaligned(fromByteOffset: o, as: UInt32.self).littleEndian)
        }
    }

    private func i64(_ o: Int) -> Int64 {
        b.withUnsafeBytes {
            $0.loadUnaligned(fromByteOffset: o, as: Int64.self).littleEndian
        }
    }

    private func vtable(_ pos: Int64) -> (Int, Int)? {
        if !fits(pos, 4) { return nil }
        let vt = pos - Int64(i32(Int(pos)))
        if !fits(vt, 4) { return nil }
        let vtSize = u16(Int(vt))
        let tableSize = u16(Int(vt) + 2)
        if vtSize < 4 || vtSize % 2 != 0 || !fits(vt, vtSize) { return nil }
        if tableSize < 4 || !fits(pos, tableSize) { return nil }
        return (Int(vt), vtSize)
    }

    func isTable(_ pos: Int64) -> Bool { vtable(pos) != nil }

    func field(_ pos: Int, _ slot: Int) -> Int? {
        guard let (vt, vtSize) = vtable(Int64(pos)) else { return nil }
        let index = (slot - 4) / 2
        if index < 0 || 4 + index * 2 + 2 > vtSize { return nil }
        let offset = u16(vt + 4 + index * 2)
        if offset == 0 || !fits(Int64(pos) + Int64(offset)) { return nil }
        return pos + offset
    }

    func target(_ fp: Int) -> Int? {
        if !fits(Int64(fp), 4) { return nil }
        let o = Int64(fp) + u32(fp)
        return fits(o, 4) ? Int(o) : nil
    }

    func string(_ fp: Int) -> String? {
        guard let o = target(fp) else { return nil }
        let n = u32(o)
        if n > 8192 || !fits(Int64(o) + 4, Int(n) + 1) || b[base + o + 4 + Int(n)] != 0 { return nil }
        let slice = b.subdata(in: (base + o + 4)..<(base + o + 4 + Int(n)))
        return String(data: slice, encoding: .utf8)
    }

    func tables(_ fp: Int) -> [Int] {
        guard let o = target(fp) else { return [] }
        let n = u32(o)
        if n == 0 || n > 4096 || !fits(Int64(o) + 4, Int(n) * 4) { return [] }
        var result: [Int] = []
        result.reserveCapacity(Int(n))
        for k in 0..<Int(n) {
            let element = o + 4 + k * 4
            let table = Int64(element) + u32(element)
            if !isTable(table) { return [] }
            result.append(Int(table))
        }
        return result
    }

    func byte(_ fp: Int?) -> Int {
        guard let fp, fits(Int64(fp), 1) else { return 0 }
        return Int(b[base + fp])
    }

    func number(_ fp: Int?, wide: Bool = false) -> Int64 {
        guard let fp else { return 0 }
        if wide && fits(Int64(fp), 8) { return i64(fp) }
        if fits(Int64(fp), 4) { return u32(fp) }
        return 0
    }
}
