import Foundation

public protocol HotspotJoining: Sendable {
    func join(ssid: String, password: String) async throws
    func forget(ssid: String) async
}

public protocol MediaFinishing: Sendable {
    func finish(captureDir: URL, outDir: URL, log: @escaping @Sendable (String) -> Void) async throws
}

public struct ImporterError: Error, CustomStringConvertible, LocalizedError, Sendable {
    public let message: String
    public var description: String { message }
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

/// One import, as `mac-glue/Importer.kt` does it.
public final class Importer: @unchecked Sendable {
    private let connection: GlassesConnection
    private let receiver: AirshipReceiver
    private let hosts: SessionHostFactory
    private let store: IdentityStore
    private let hotspot: HotspotJoining?
    private let finisher: MediaFinishing
    private let rawRoot: URL
    private let indexFile: URL
    private let outDir: URL
    private let say: @Sendable (String) -> Void

    private let lock = NSLock()
    private var captures: [String: Capture] = [:]
    private var softApSsid = ""
    private var softApPassword = ""

    private var awaited: Set<String> = []
    private var received: [String] = []
    private var saved: [String] = []
    private var chosen: [Capture] = []

    private var listedContinuation: CheckedContinuation<Void, Never>?
    private var isListed = false
    private var softApContinuation: CheckedContinuation<SoftApInfo, Never>?
    private var softApResult: SoftApInfo?
    private var listenerTasks: [Task<Void, Never>] = []
    private var lastProgressMs: Int64 = 0

    private static let HEIF_BRANDS: Set<String> = ["heic", "heix", "hevc", "mif1", "msf1", "heim", "heis"]

    public init(
        connection: GlassesConnection,
        receiver: AirshipReceiver,
        hosts: SessionHostFactory,
        store: IdentityStore,
        hotspot: HotspotJoining?,
        finisher: MediaFinishing,
        rawRoot: URL,
        indexFile: URL,
        outDir: URL,
        say: @escaping @Sendable (String) -> Void
    ) {
        self.connection = connection
        self.receiver = receiver
        self.hosts = hosts
        self.store = store
        self.hotspot = hotspot
        self.finisher = finisher
        self.rawRoot = rawRoot
        self.indexFile = indexFile
        self.outDir = outDir
        self.say = say
    }

    public func run(useSoftAp: Bool = true, deleteAfter: Bool = true, all: Bool = false) async throws {
        guard let bundle = try store.load() else {
            throw ImporterError("no glasses set up yet")
        }
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rawRoot, withIntermediateDirectories: true)

        startListeners()
        defer { stopListeners() }

        say("Connecting to \(bundle.serial)")
        try await connectAndWaitReady()

        connection.submit { conn in
            try await enumerateCaptures(conn)
        }
        let gotList = await waitForList(timeoutSeconds: 30)
        if !gotList {
            throw ImporterError("the glasses did not send their capture list")
        }

        let done = loadIndex()
        let allCaptures = lock.withLock { Array(captures.values) }
        let selected = allCaptures
            .filter { $0.isMedia && (all || $0.isNew) && !done.contains($0.handle) }
            .sorted { $0.timestampNs < $1.timestampNs }
        lock.withLock { chosen = selected }
        say("\(allCaptures.count) captures on the glasses, \(selected.count) to import")

        let alreadyImported = allCaptures.map(\.handle).filter { done.contains($0) }
        if selected.isEmpty {
            if deleteAfter {
                await deleteHandles(alreadyImported)
            }
            await connection.stop()
            return
        }

        for c in selected {
            say("  \(c.type.rawValue.lowercased()) \(name(c))  \(sizeWords(c.main?.size ?? 0))")
        }
        lock.withLock {
            for c in selected {
                for a in c.wanted { awaited.insert(a.id) }
            }
        }

        let ok: Bool
        if useSoftAp, let hotspot {
            ok = await overSoftAp(bundle: bundle, hotspot: hotspot)
        } else {
            ok = await overBluetooth()
        }

        await developAll()
        let savedCount = lock.withLock { saved.count }
        if ok {
            say("Imported \(savedCount) into \(outDir.lastPathComponent)")
        } else {
            say("Imported \(savedCount) of \(selected.count); run it again for the rest")
        }

        if deleteAfter {
            let toDelete = alreadyImported + lock.withLock { saved }
            await deleteHandles(toDelete)
        }
        await connection.stop()
    }

    private func connectAndWaitReady() async throws {
        // Already connected (the app keeps one connection open while it is on screen): use it as it is.
        if connection.state.link == .ready { return }
        let stateStream = connection.stateStream()
        connection.start()
        let ready = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await st in stateStream {
                    if st.link == .ready { return true }
                }
                return false
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 90_000_000_000)
                return false
            }
            let res = await group.next() ?? false
            group.cancelAll()
            return res
        }
        if !ready {
            await connection.stop()
            throw ImporterError("the glasses did not connect. Are they out of the case and near the phone?")
        }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
    }

    private func deleteHandles(_ handles: [String]) async {
        if handles.isEmpty { return }
        _ = await waitForReady(timeoutSeconds: 60)
        say("Deleting \(handles.count) from the glasses")
        connection.submit { link in
            for h in handles {
                try await deleteCapture(link, handle: h)
            }
        }
        try? await Task.sleep(nanoseconds: 5_000_000_000)
    }

    private func startListeners() {
        let svcStream = connection.serviceDataStream()
        let t1 = Task { [weak self] in
            for await d in svcStream {
                guard let self, !Task.isCancelled else { break }
                if d.serviceId == SVC_MEDIA {
                    switch d.messageType {
                    case MT_CAPTURE:
                        if let c = parseCapture(d.payload) {
                            self.lock.withLock { self.captures[c.handle] = c }
                        }
                    case MT_LIST_DONE:
                        self.completeList()
                    case MT_LINK_CHANGE_OK:
                        break
                    case MT_DELETE_OK:
                        let s = String(decoding: d.payload, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                        self.say("  deleted \(s.prefix(8)) from the glasses")
                    case MT_DELETE_FAIL:
                        let s = String(decoding: d.payload, as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
                        self.say("  the glasses kept one: \(s)")
                    default:
                        if d.messageType >= 0x8000 {
                            self.say(String(format: "  the glasses refused a request (0x%04x)", d.messageType))
                        }
                    }
                } else if d.serviceId == SVC_ATC {
                    switch d.messageType {
                    case MT_SOFT_AP_INFO:
                        let (ssid, pass) = self.lock.withLock { (self.softApSsid, self.softApPassword) }
                        self.completeSoftAp(parseSoftApInfo(d.payload, ssid: ssid, password: pass))
                    default:
                        break
                    }
                }
            }
        }

        let notesStream = receiver.notesStream()
        let t2 = Task { [weak self] in
            for await note in notesStream {
                guard let self, !Task.isCancelled else { break }
                self.say("  \(note)")
            }
        }

        let recStream = receiver.receivedStream()
        let t3 = Task { [weak self] in
            for await file in recStream {
                guard let self, !Task.isCancelled else { break }
                self.keep(file)
            }
        }

        listenerTasks = [t1, t2, t3]
    }

    private func stopListeners() {
        listenerTasks.forEach { $0.cancel() }
        listenerTasks.removeAll()
    }

    private func queue(_ link: DataXConnection, linkType: Int) async throws {
        let items = lock.withLock { chosen }
        for c in items {
            if linkType == LINK_WIFI {
                for asset in c.wanted where asset.delivered {
                    try await requestAsset(link, handle: c.handle, assetId: asset.id)
                }
            }
            try await requestCapture(link, handle: c.handle, linkType: linkType)
        }
    }

    /// One hotspot name and password for this phone, made once and kept, so the phone remembers the network.
    private func softApCredentials() -> (String, String) {
        let defaults = UserDefaults.standard
        if let ssid = defaults.string(forKey: "softApSsid"), let pass = defaults.string(forKey: "softApPassword"),
           ssid.hasPrefix("Myta-") {
            return (ssid, pass)
        }
        let ssidChars = Array("abcdefghjkmnpqrstuvwxyz23456789")
        let passChars = Array("abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789")
        let ssid = "Myta-" + String((0..<4).map { _ in ssidChars.randomElement()! })
        let pass = String((0..<16).map { _ in passChars.randomElement()! })
        defaults.set(ssid, forKey: "softApSsid")
        defaults.set(pass, forKey: "softApPassword")
        return (ssid, pass)
    }

    private func overSoftAp(bundle: IdentityBundle, hotspot: HotspotJoining) async -> Bool {
        let (ssid, password) = softApCredentials()
        lock.withLock {
            softApSsid = ssid
            softApPassword = password
        }
        let country = Locale.current.region?.identifier.count == 2 ? Locale.current.region!.identifier : "US"

        say("Asking the glasses to start their own network")
        connection.submit { [weak self] link in
            guard let self else { return }
            try await self.queue(link, linkType: LINK_WIFI)
            try await createSoftAp(link, ssid: ssid, password: password, country: country)
        }

        guard let info = await waitForSoftAp(timeoutSeconds: 45), info.ok, let addr = info.address else {
            say("The glasses did not start their network; falling back to Bluetooth")
            return await overBluetooth()
        }

        say("Joining \(info.ssid)")
        do {
            try await hotspot.join(ssid: info.ssid, password: info.password)
        } catch {
            say("Could not join \(info.ssid): \(error.localizedDescription); falling back to Bluetooth")
            await hotspot.forget(ssid: info.ssid)
            connection.submit { link in
                try await link.sendOnService(SVC_ATC, messageType: MT_DESTROY_SOFT_AP, payload: Data())
            }
            return await overBluetooth()
        }

        let target = GlassesTarget(link: .wifi(host: addr, port: info.port), serial: bundle.serial)
        let ok = await receiveOverWifi(target: target, bundle: bundle)
        // The network is kept on the phone (same name and password every time), so iOS asks to join it only once.
        connection.resume()
        _ = await waitForReady(timeoutSeconds: 60)
        connection.submit { link in
            try await link.sendOnService(SVC_ATC, messageType: MT_DESTROY_SOFT_AP, payload: Data())
        }
        return ok
    }

    private func receiveOverWifi(target: GlassesTarget, bundle: IdentityBundle) async -> Bool {
        let host = hosts.create(target: target, bundle: bundle)
        let readyFlag = StateBox(false)
        let lostFlag = StateBox(false)

        host.start()
        let watcher = Task { [weak self] in
            for await event in host.events {
                if Task.isCancelled { break }
                if let e = event as? LinkStateChanged {
                    if e.state == .ready { readyFlag.value = true }
                    if (e.state == .lost || e.state == .disconnected) && readyFlag.value { lostFlag.value = true }
                } else if let e = event as? ProtocolError {
                    self?.say("  Wi-Fi: \(e.detail)")
                }
            }
        }
        defer {
            watcher.cancel()
        }

        await connection.pause(why: "paused while media comes over Wi-Fi")
        receiver.abandon()

        let stream = readyFlag.stream()
        let isReady = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await v in stream where v { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: 45_000_000_000)
                return false
            }
            let r = await group.next() ?? false
            group.cancelAll()
            return r
        }

        if !isReady {
            say("The glasses did not open a session over Wi-Fi")
            await host.stop()
            return false
        }

        say("Connected over Wi-Fi")
        let readyAt = nowMs()
        while !lostFlag.value && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 250_000_000)
            reportProgress()
            let idle = receiver.transfers.isEmpty
            let doneAwaiting = lock.withLock { awaited.isEmpty }
            if idle && doneAwaiting { break }
            let lastAct = max(receiver.lastActivity, readyAt)
            if nowMs() - lastAct > 12_000 || nowMs() - readyAt > 30 * 60_000 { break }
        }
        if lostFlag.value { say("The Wi-Fi link dropped") }
        await host.stop()
        return lock.withLock { awaited.isEmpty }
    }

    private func overBluetooth() async -> Bool {
        say("Over Bluetooth. This is slow; Wi-Fi is much faster.")
        connection.submit { [weak self] link in
            try await self?.queue(link, linkType: LINK_BLUETOOTH)
        }
        var awaySince: Int64 = 0
        let started = nowMs()
        while !lock.withLock({ awaited.isEmpty }) && (nowMs() - started) < 60 * 60_000 && !Task.isCancelled {
            try? await Task.sleep(nanoseconds: 500_000_000)
            reportProgress()
            if connection.state.link != .ready {
                if awaySince == 0 { awaySince = nowMs() }
                if nowMs() - awaySince > 30_000 {
                    say("The glasses went away")
                    break
                }
            } else {
                awaySince = 0
            }
        }
        return lock.withLock { awaited.isEmpty }
    }

    private func reportProgress() {
        let now = nowMs()
        if now - lastProgressMs < 2_000 { return }
        lastProgressMs = now
        let moving = receiver.transfers
        if moving.isEmpty { return }
        let rate = moving.reduce(0) { $0 + $1.bytesPerSecond }
        let recCount = lock.withLock { received.count }
        let totalCount = lock.withLock { chosen.count }
        let parts = moving.map { "\(sizeWords($0.received)) of \(sizeWords($0.size))" }.joined(separator: ", ")
        say("  \(recCount)/\(totalCount) saved; \(parts) at \(sizeWords(rate))/s")
    }

    private func keep(_ file: Received) {
        let id = file.offer.uuid
        defer {
            try? FileManager.default.removeItem(at: file.file)
            _ = lock.withLock { awaited.remove(id) }
        }
        let items = lock.withLock { chosen }
        guard let capture = items.first(where: { c in c.assets.contains { $0.id == id } }),
              let asset = capture.assets.first(where: { $0.id == id }),
              capture.wanted.contains(asset) else {
            return
        }
        if !file.verified {
            say("  a file arrived damaged and was not saved (\(name(capture))); run again to retry")
            return
        }
        do {
            let dir = try rawDir(capture)
            let target: String
            if asset == capture.main {
                target = "main." + (Self.extension(of: file.file) ?? "bin")
            } else if asset == capture.motion {
                target = "motion.mp4"
            } else if asset == capture.imu {
                target = "imu.bin"
            } else {
                target = "frames.bin"
            }
            let dest = dir.appendingPathComponent(target)
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: file.file, to: dest)
            if asset == capture.main {
                lock.withLock { received.append(capture.handle) }
                let size = Int64((try? FileManager.default.attributesOfItem(atPath: dest.path)[.size] as? Int) ?? 0)
                say("  received \(name(capture)) (\(sizeWords(size)))")
            }
        } catch {
            say("  could not save a file: \(error.localizedDescription)")
        }
    }

    private func rawDir(_ c: Capture) throws -> URL {
        let dir = rawRoot.appendingPathComponent(c.handle)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let meta = dir.appendingPathComponent("meta.json")
        if !FileManager.default.fileExists(atPath: meta.path) {
            let takenAtStr = c.takenAtMillis.map(String.init) ?? "null"
            let json = """
            {"type":"\(c.type.rawValue)","takenAt":\(takenAtStr),"landscape":\(c.landscape),"steadiness":\(c.steadiness),"name":"\(name(c))"}
            """
            try Data(json.utf8).write(to: meta)
        }
        return dir
    }

    private func developAll() async {
        let items = lock.withLock { chosen }
        for c in items {
            let dir = rawRoot.appendingPathComponent(c.handle)
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            guard files.contains(where: { $0.deletingPathExtension().lastPathComponent == "main" }) else { continue }
            do {
                try await finisher.finish(captureDir: dir, outDir: outDir) { [say] line in
                    say(line.hasPrefix("  ") ? line : "  \(line)")
                }
                lock.withLock { saved.append(c.handle) }
                appendIndex(c.handle)
            } catch {
                say("  could not finish \(name(c)): \(error.localizedDescription)")
            }
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func name(_ c: Capture) -> String {
        let date = Date(timeIntervalSince1970: Double(c.takenAtMillis ?? Int64(Date().timeIntervalSince1970 * 1000)) / 1000.0)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd_HHmmss"
        return "Myta_\(fmt.string(from: date))"
    }

    private func loadIndex() -> Set<String> {
        guard let text = try? String(contentsOf: indexFile, encoding: .utf8) else { return [] }
        return Set(text.split(whereSeparator: \.isNewline).map { String($0).trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    private func appendIndex(_ handle: String) {
        let line = Data((handle + "\n").utf8)
        if FileManager.default.fileExists(atPath: indexFile.path),
           let fh = try? FileHandle(forWritingTo: indexFile) {
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: line)
            try? fh.close()
        } else {
            try? line.write(to: indexFile)
        }
    }

    private func nowMs() -> Int64 {
        Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000)
    }

    private func completeList() {
        let cont = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            isListed = true
            let c = listedContinuation
            listedContinuation = nil
            return c
        }
        cont?.resume()
    }

    private func waitForList(timeoutSeconds: UInt64) async -> Bool {
        await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                await withCheckedContinuation { cont in
                    self.lock.withLock {
                        if self.isListed { cont.resume() } else { self.listedContinuation = cont }
                    }
                }
                return true
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                return false
            }
            let res = await group.next() ?? false
            group.cancelAll()
            return res
        }
    }

    private func completeSoftAp(_ info: SoftApInfo) {
        let cont = lock.withLock { () -> CheckedContinuation<SoftApInfo, Never>? in
            softApResult = info
            let c = softApContinuation
            softApContinuation = nil
            return c
        }
        cont?.resume(returning: info)
    }

    private func waitForSoftAp(timeoutSeconds: UInt64) async -> SoftApInfo? {
        await withTaskGroup(of: SoftApInfo?.self) { group in
            group.addTask {
                await withCheckedContinuation { cont in
                    self.lock.withLock {
                        if let res = self.softApResult {
                            cont.resume(returning: res)
                        } else {
                            self.softApContinuation = cont
                        }
                    }
                }
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                return nil
            }
            let res = await group.next() ?? nil
            group.cancelAll()
            return res
        }
    }

    private func waitForReady(timeoutSeconds: UInt64) async -> Bool {
        let stream = connection.stateStream()
        return await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await st in stream where st.link == .ready { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(nanoseconds: timeoutSeconds * 1_000_000_000)
                return false
            }
            let res = await group.next() ?? false
            group.cancelAll()
            return res
        }
    }

    static func `extension`(of file: URL) -> String? {
        guard let fh = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? fh.close() }
        let head = (try? fh.read(upToCount: 12)) ?? Data()
        if head.count >= 3 && head[0] == 0xFF && head[1] == 0xD8 && head[2] == 0xFF { return "jpg" }
        if head.count >= 12 && String(data: head.subdata(in: 4..<8), encoding: .ascii) == "ftyp" {
            let brand = String(data: head.subdata(in: 8..<12), encoding: .ascii) ?? ""
            return HEIF_BRANDS.contains(brand) ? "heic" : "mp4"
        }
        return nil
    }
}
