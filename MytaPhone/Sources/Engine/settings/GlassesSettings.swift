import Foundation

public let SVC_SETTINGS: Int = 31
private let MT_SYNC_DATA: Int = 2
private let MT_ACK: Int = 3

public enum Kind: Sendable, Equatable {
    case bool, int, str, float, other
}

/// One setting from the tables: svc31 field number, kind, firmware default and RLDrive namespace.
public struct SettingInfo: Sendable {
    public let key: String
    public let field: Int?
    public let kind: Kind
    public let `default`: String?
    public let namespace: String?
    public let parsed: Bool

    public var viaDrive: Bool { field == nil || !parsed }
    public var driveNamespace: String { namespace ?? "individual_device_settings" }
    public var writable: Bool { WRITABLE.contains(kind) && (field != nil || viaDrive) && PROTECTED[key] == nil }
}

private let WRITABLE: Set<Kind> = [.bool, .int, .str, .float]

private let PROTECTED: [String: String] = [
    "sg_disable_thermal_shutdown": "It turns off the shutdown that stops the glasses getting hot enough to burn skin.",
]

public func protectedReason(_ key: String) -> String? { PROTECTED[key] }

public struct SettingsState: Equatable, Sendable {
    public var stored: [String: String]
    public var reading: Bool
    public var readAt: Int64?
    public var pending: [String: String]
    public var kept: Set<String>
    public var quiet: Set<String>
    public var problem: String
    public var product: Int?

    public init(
        stored: [String: String] = [:],
        reading: Bool = false,
        readAt: Int64? = nil,
        pending: [String: String] = [:],
        kept: Set<String> = [],
        quiet: Set<String> = [],
        problem: String = "",
        product: Int? = nil
    ) {
        self.stored = stored
        self.reading = reading
        self.readAt = readAt
        self.pending = pending
        self.kept = kept
        self.quiet = quiet
        self.problem = problem
        self.product = product
    }
}

/// Reads the glasses' settings over RLDrive and writes them on svc31.
public final class GlassesSettings: @unchecked Sendable {
    public let catalogue: [String: SettingInfo]
    public let specs: [String: SettingSpec]

    private let connection: GlassesConnection
    public let stateBox = StateBox(SettingsState())
    public var state: SettingsState { stateBox.value }
    public func stateStream() -> AsyncStream<SettingsState> { stateBox.stream() }

    private let notesBroadcast = Broadcast<String>()
    public func notesStream() -> AsyncStream<String> { notesBroadcast.stream() }

    private let readLock = AsyncMutex()
    private let lock = NSLock()
    private var versions: [String: Versions] = [:]
    private var byNamespace: [String: [String: String]] = [:]
    private var activeSync: Sync?
    private var writtenAt: [String: Int64] = [:]
    private var retried: Set<String> = []
    private var raw: [String: (String, Data)] = [:]
    private var tasks: [Task<Void, Never>] = []

    private static let READ_TIMEOUT_MILLIS: Int64 = 8_000
    private static let SETTLE_MILLIS: Int64 = 3_000
    private static let ASSISTANT_ENABLED = "assistant_enabled"
    private static let TWO_STAGE_EIS = "two_stage_eis"
    private static let TWO_STAGE_EIS_PRODUCTS: Set<Int> = [262, 263, 264, 265, 266]
    private static let SCOPED_NAMESPACES = ["individual_device_settings", "individual_device_sensitive_settings"]
    private static let DEVICE_NAMESPACES = ["local_device_settings", "shared_settings_namespace_1"]

    private final class Sync: @unchecked Sendable {
        let lock = NSLock()
        var waiting: [String: String]
        let push: [String: [String: String]]
        let pushObjects: [String: [PushObject]]
        var objects: [String: [DriveObject]] = [:]
        var versions: [String: Versions] = [:]
        private var done = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        init(
            waiting: [String: String],
            push: [String: [String: String]] = [:],
            pushObjects: [String: [PushObject]] = [:]
        ) {
            self.waiting = waiting
            self.push = push
            self.pushObjects = pushObjects
        }

        func complete() {
            let list: [CheckedContinuation<Void, Never>] = lock.withLock {
                if done { return [] }
                done = true
                let w = waiters
                waiters.removeAll()
                return w
            }
            list.forEach { $0.resume() }
        }

        func awaitDone(timeoutMillis: Int64) async -> Bool {
            await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    await withCheckedContinuation { cont in
                        self.lock.withLock {
                            if self.done {
                                cont.resume()
                            } else {
                                self.waiters.append(cont)
                            }
                        }
                    }
                    return true
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: UInt64(timeoutMillis) * 1_000_000)
                    return false
                }
                let res = await group.next() ?? false
                group.cancelAll()
                return res
            }
        }
    }

    public init(
        connection: GlassesConnection,
        drive: RlDriveResponder,
        catalogueURL: URL? = nil,
        specsURL: URL? = nil,
        bundle: Bundle = .main
    ) {
        self.connection = connection
        self.catalogue = loadCatalogue(from: catalogueURL, bundle: bundle)
        self.specs = loadSpecs(from: specsURL, bundle: bundle)

        drive.handler = { [weak self] reply, link in
            await self?.onReply(reply, link: link)
        }

        let t1 = Task { [weak self] in
            guard let self else { return }
            var lastBuild: String?
            for await st in connection.stateStream() {
                let build = st.info?.build
                if build != lastBuild {
                    lastBuild = build
                    if let id = productId(build: build) {
                        var s = self.stateBox.value
                        s.product = id
                        self.stateBox.value = s
                    }
                }
            }
        }

        let t2 = Task { [weak self] in
            guard let self else { return }
            var lastReady = false
            for await st in connection.stateStream() {
                let ready = st.link == .ready && st.info != nil
                if ready != lastReady {
                    lastReady = ready
                    if ready {
                        self.read(full: true)
                    } else {
                        var s = self.stateBox.value
                        s.pending = [:]
                        self.stateBox.value = s
                    }
                }
            }
        }

        let t3 = Task { [weak self] in
            guard let self else { return }
            for await d in connection.serviceDataStream() {
                if d.serviceId == SVC_SETTINGS && d.messageType == MT_ACK {
                    self.read()
                }
            }
        }

        tasks = [t1, t2, t3]
    }

    /// Stop following the connection (it may outlive these settings).
    public func close() {
        tasks.forEach { $0.cancel() }
        tasks = []
    }

    deinit {
        tasks.forEach { $0.cancel() }
    }

    public func value(_ key: String) -> String? {
        stateBox.value.stored[key] ?? catalogue[key]?.default
    }

    public func read(full: Bool = false) {
        Task { [weak self] in
            guard let self else { return }
            await self.readLock.withLock {
                await self.readNow(full: full)
            }
        }
    }

    @discardableResult
    public func write(_ key: String, _ value: String) -> Bool {
        guard let info = catalogue[key], info.writable else { return false }
        if info.viaDrive { return writeDrive(key: key, value: value) }
        guard let payload = encodeWrite(info, value) else { return false }
        if connection.state.link != .ready { return false }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        lock.withLock {
            writtenAt[key] = nowMs
            retried.remove(key)
        }
        var s = stateBox.value
        s.pending[key] = value
        s.kept.remove(key)
        s.quiet.remove(key)
        stateBox.value = s

        connection.submit { conn in
            try await conn.sendOnService(SVC_SETTINGS, messageType: MT_SYNC_DATA, payload: payload)
        }
        say("Wrote \(key) = \(value)")
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.SETTLE_MILLIS + 500) * 1_000_000)
            self?.read()
        }
        return true
    }

    @discardableResult
    public func writeQuietly(_ key: String, _ value: String) -> Bool {
        let sent = write(key, value)
        if sent {
            var s = stateBox.value
            s.quiet.insert(key)
            stateBox.value = s
        }
        return sent
    }

    @discardableResult
    public func writeDrive(key: String, value: String, namespaceName: String? = nil) -> Bool {
        guard let base = namespaceName ?? catalogue[key]?.driveNamespace else { return false }
        let uuid = connection.state.info?.deviceUuid ?? ""
        if connection.state.link != .ready { return false }
        let namespace = (Self.SCOPED_NAMESPACES.contains(base) && !uuid.isEmpty) ? "\(uuid)@\(base)" : base

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        lock.withLock { writtenAt[key] = nowMs }
        var s = stateBox.value
        s.pending[key] = value
        s.kept.remove(key)
        s.quiet.remove(key)
        stateBox.value = s

        say("Writing \(key) = \(value) into \(namespace)")
        Task { [weak self] in
            guard let self else { return }
            await self.readLock.withLock {
                await self.readNow(full: false, push: [namespace: [key: value]])
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            self.read()
        }
        return true
    }

    private func readNow(full: Bool, push: [String: [String: String]] = [:]) async {
        let glasses = connection.state
        if glasses.link != .ready { return }
        let uuid = glasses.info?.deviceUuid ?? ""
        let namespaces: [String] = uuid.isEmpty
            ? Self.DEVICE_NAMESPACES
            : (Self.SCOPED_NAMESPACES.map { "\(uuid)@\($0)" } + Self.DEVICE_NAMESPACES)

        let known = full ? [:] : lock.withLock { versions }
        var mutRequests: [String: String] = [:]
        for ns in namespaces { mutRequests[UUID().uuidString] = ns }
        let requests = mutRequests

        let s = Sync(waiting: requests, push: push)
        lock.withLock { activeSync = s }
        var st0 = stateBox.value
        st0.reading = true
        stateBox.value = st0

        connection.submit { link in
            for (id, ns) in requests {
                try await link.sendOnService(
                    SVC_RLDRIVE,
                    messageType: MT_SYNC_MESSAGE,
                    payload: buildSync(namespace: ns, requestId: id, round: 0, known: known[ns] ?? [:])
                )
            }
        }
        let finished = await s.awaitDone(timeoutMillis: Self.READ_TIMEOUT_MILLIS)
        lock.withLock { activeSync = nil }

        let (syncObjects, syncVersions) = s.lock.withLock { (s.objects, s.versions) }
        var stores = lock.withLock { byNamespace }
        for (ns, objects) in syncObjects {
            var current = full ? [:] : (stores[ns] ?? [:])
            for o in objects {
                lock.withLock { raw[o.uri] = (ns, o.raw) }
                if o.type != TYPE_KV { continue }
                if o.deleted { current.removeValue(forKey: o.uri) } else { current[o.uri] = o.data }
            }
            stores[ns] = current
        }
        lock.withLock {
            byNamespace = stores
            for (k, v) in syncVersions { versions[k] = v }
        }

        var stored: [String: String] = [:]
        for m in stores.values {
            for (k, v) in m { stored[k] = v }
        }
        let changed = syncObjects.values.reduce(0) { $0 + $1.count }

        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let pending = stateBox.value.pending
        let settled = pending.filter { key, want in
            same(catalogue[key]?.kind, stored[key] ?? catalogue[key]?.default, want)
        }
        let kept = pending.keys.filter { key in
            settled[key] == nil && (nowMs - (lock.withLock { writtenAt[key] } ?? nowMs)) > Self.SETTLE_MILLIS
        }
        for (key, want) in settled { say("\(key) is now \(want)") }
        for key in kept { say("The glasses kept \(key) at \(stored[key] ?? catalogue[key]?.default ?? "?")") }

        var retry: [String: String] = [:]
        for key in kept {
            if catalogue[key]?.viaDrive == false {
                let inserted = lock.withLock { retried.insert(key).inserted }
                if inserted, let want = pending[key] { retry[key] = want }
            }
        }

        var st = stateBox.value
        st.stored = stored
        st.reading = false
        if finished || changed > 0 { st.readAt = nowMs }
        for k in settled.keys { st.pending.removeValue(forKey: k) }
        for k in kept {
            st.pending.removeValue(forKey: k)
            st.kept.insert(k)
        }
        if !finished && syncObjects.isEmpty {
            st.problem = "The glasses did not answer the settings read."
        } else if uuid.isEmpty {
            st.problem = "The glasses did not give their device id, so most settings show their defaults."
        } else {
            st.problem = ""
        }
        stateBox.value = st

        say("\(full ? "Read" : "Re-read") settings: \(changed) objects from \(syncObjects.count) of \(namespaces.count) namespaces\(finished ? "" : ", timed out")")

        for (key, want) in retry {
            writeDrive(key: key, value: want)
        }
        if full && finished && !uuid.isEmpty && stored[Self.ASSISTANT_ENABLED] == nil {
            say("Meta AI was never turned on on these glasses; turning it on")
            writeDrive(key: Self.ASSISTANT_ENABLED, value: "true")
        }
        let twoStage = stored[Self.TWO_STAGE_EIS] ?? catalogue[Self.TWO_STAGE_EIS]?.default
        if full && finished, let prod = stateBox.value.product,
           Self.TWO_STAGE_EIS_PRODUCTS.contains(prod),
           !same(.bool, twoStage, "true") {
            say("Turning on two-stage video stabilization, as the Meta app does")
            writeQuietly(Self.TWO_STAGE_EIS, "true")
        }
    }

    private func onReply(_ reply: SyncReply, link: DataXConnection) async {
        guard let s = lock.withLock({ activeSync }) else { return }
        guard let namespace = s.lock.withLock({ s.waiting[reply.requestId] }) else { return }
        if reply.round == 1 {
            s.lock.withLock {
                s.objects[namespace, default: []].append(contentsOf: reply.objects)
                s.versions[namespace] = reply.versions
            }
            let typeList = Array(Set(Array(reply.versions.keys) + [TYPE_KV]))
            let round2 = buildSync(
                namespace: namespace,
                requestId: reply.requestId,
                round: 2,
                known: reply.versions,
                types: typeList,
                push: s.push[namespace] ?? [:],
                objects: s.pushObjects[namespace] ?? []
            )
            if let sliceList = try? chunks(round2) {
                for slice in sliceList {
                    try? await link.sendOnService(SVC_RLDRIVE, messageType: MT_SYNC_MESSAGE, payload: slice)
                }
            }
        } else if reply.terminated && !reply.versions.isEmpty {
            s.lock.withLock { s.versions[namespace] = reply.versions }
        }
        if reply.terminated {
            let empty = s.lock.withLock { () -> Bool in
                s.waiting.removeValue(forKey: reply.requestId)
                return s.waiting.isEmpty
            }
            if empty { s.complete() }
        }
    }

    private func say(_ text: String) {
        notesBroadcast.send(text)
    }
}

public func same(_ kind: Kind?, _ have: String?, _ want: String) -> Bool {
    guard let have else { return false }
    switch kind {
    case .bool: return asBool(have) == asBool(want)
    case .int: return Int64(have.trimmingCharacters(in: .whitespaces)) == Int64(want.trimmingCharacters(in: .whitespaces))
    case .float: return Double(have.trimmingCharacters(in: .whitespaces)) == Double(want.trimmingCharacters(in: .whitespaces))
    default: return have == want
    }
}

public func asBool(_ text: String?) -> Bool {
    guard let t = text?.trimmingCharacters(in: .whitespaces).lowercased() else { return false }
    return t == "true" || t == "1"
}

public func encodeWrite(_ info: SettingInfo, _ value: String) -> Data? {
    guard let field = info.field else { return nil }
    let trimmed = value.trimmingCharacters(in: .whitespaces)
    switch info.kind {
    case .bool:
        return Wire.fieldVarint(field, asBool(value) ? 1 : 0)
    case .int:
        guard let v = Int64(trimmed) else { return nil }
        return Wire.fieldVarintUnsigned(field, v)
    case .str:
        return Wire.fieldBytes(field, Data(value.utf8))
    case .float:
        guard let d = Double(trimmed) else { return nil }
        var bits = d.bitPattern.littleEndian
        return Wire.encodeVarint((Int64(field) << 3) | 1) + withUnsafeBytes(of: &bits) { Data($0) }
    case .other:
        return nil
    }
}

public func loadCatalogue(from url: URL? = nil, bundle: Bundle = .main) -> [String: SettingInfo] {
    let targetUrl = url ?? bundle.url(forResource: "settings", withExtension: "tsv")
    guard let targetUrl, let text = try? String(contentsOf: targetUrl, encoding: .utf8) else {
        return [:]
    }
    var out: [String: SettingInfo] = [:]
    for line in text.split(whereSeparator: \.isNewline) {
        let s = String(line)
        if s.trimmingCharacters(in: .whitespaces).isEmpty || s.hasPrefix("#") { continue }
        let c = s.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard c.count >= 6 else { continue }
        let namespace = c[4].isEmpty ? nil : c[4]
        let kind: Kind = switch c[2] {
        case "bool": .bool
        case "int": .int
        case "str": .str
        case "float": .float
        default: .other
        }
        out[c[0]] = SettingInfo(
            key: c[0],
            field: Int(c[1]),
            kind: kind,
            default: namespace == nil ? nil : c[3],
            namespace: namespace,
            parsed: c[5] == "1"
        )
    }
    return out
}
