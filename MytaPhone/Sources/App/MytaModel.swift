import Develop
import Engine
import Foundation
import SwiftUI
import UIKit

public enum Phase {
    case idle, working, done, failed
}

struct IOSTransportFactory: TransportFactory {
    let store: IdentityStore

    func create(link: GlassesLink) -> Transport {
        switch link {
        case .bluetooth(let address):
            let uuid = UUID(uuidString: address)
            return BluetoothL2capTransport(targetUUID: uuid) { newUUID in
                if let bundles = try? store.all(), let first = bundles.first {
                    let updated = IdentityBundle(
                        privateKeyPem: first.privateKeyPem,
                        glassesAddress: newUUID.uuidString,
                        serial: first.serial,
                        createdAt: first.createdAt,
                        provenance: first.provenance,
                        state: first.state
                    )
                    try? store.save(updated)
                }
            }
        case .wifi(let host, let port):
            return TcpTransport(host: host, port: port)
        }
    }
}

struct IOSMediaFinisher: MediaFinishing {
    let onSaved: @Sendable (URL) -> Void

    func finish(captureDir: URL, outDir: URL, log: @escaping @Sendable (String) -> Void) async throws {
        let result = try await Develop.process(captureDir: captureDir, outDir: outDir, log: log)
        try await PhotoLibrarySaver.save(result)
        onSaved(result.primaryURL)
    }
}

@MainActor
final class MytaModel: ObservableObject {
    @Published var phase = Phase.idle
    @Published var message = "Ready"
    @Published var detail = ""
    @Published var progress: Double?
    @Published var battery: String?
    @Published var files: [URL] = []
    @Published var deleteAfter: Bool = UserDefaults.standard.object(forKey: "deleteAfter") as? Bool ?? true {
        didSet { UserDefaults.standard.set(deleteAfter, forKey: "deleteAfter") }
    }
    @Published var settingsOpen = false
    @Published var showWelcome: Bool
    /// The quiet check on open: nil when idle, else what to show in the battery chip.
    @Published var glassesStatus: String?

    private var quietTask: Task<Void, Never>?
    private var quietConn: GlassesConnection?
    /// New setup: Meta's login page while it is open.
    @Published var loginURL: URL?

    private let webLogin = WebLoginSource()
    private var loginRequest: AuthorizeRequest?

    let store: IdentityStore
    let appSupportDir: URL
    let recentDir: URL
    let spoolDir: URL
    let rawDir: URL
    let indexFile: URL

    private var activeTask: Task<Void, Never>?
    private var toImport = 0
    private var savedCount = 0
    private var receivedCount = 0
    private var deletedCount = 0

    var busy: Bool { phase == .working || settingsOpen }
    var light: Color { phase == .done ? Color.doneGreen : Color.notDoneRed }

    var ownsGlasses: Bool {
        ((try? store.all()) ?? []).isEmpty == false
    }

    init() {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Myta", isDirectory: true)
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        self.appSupportDir = support
        self.recentDir = support.appendingPathComponent("recent", isDirectory: true)
        self.spoolDir = support.appendingPathComponent("spool", isDirectory: true)
        self.rawDir = support.appendingPathComponent("raw", isDirectory: true)
        self.indexFile = support.appendingPathComponent("imported.txt")
        try? fm.createDirectory(at: recentDir, withIntermediateDirectories: true)

        let identityStore = IdentityStore(directory: support, sealer: makeKeychainSealer())
        self.store = identityStore
        self.showWelcome = ((try? identityStore.all()) ?? []).isEmpty
        refreshFiles()
    }

    func refreshFiles() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let found = (try? FileManager.default.contentsOfDirectory(
            at: recentDir,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        )) ?? []
        files = found
            .filter { ["mp4", "mov", "heic", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
            .sorted { modified($0) > modified($1) }
    }

    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    func stop() {
        activeTask?.cancel()
        activeTask = nil
        UIApplication.shared.isIdleTimerDisabled = false
        phase = .idle
        message = "Stopped"
        detail = ""
        progress = nil
    }

    // New setup, step 1: Meta's login, shown inside Myta. The login is held in memory and dropped after setup.
    func startNewSetup() {
        guard activeTask == nil else { return }
        let request = webLogin.begin()
        loginRequest = request
        phase = .idle
        detail = ""
        loginURL = URL(string: request.url)
    }

    func cancelLogin() {
        loginURL = nil
        loginRequest = nil
        Task { await eraseLoginData() }
    }

    // Step 2: the login page reached Meta's redirect. Exchange its code, then set up the glasses.
    func finishLogin(_ redirect: String) {
        guard let request = loginRequest, activeTask == nil else { return }
        loginURL = nil
        loginRequest = nil
        Task { await eraseLoginData() }
        phase = .working
        message = "Checking the login"
        detail = ""
        progress = nil
        activeTask = Task {
            await endQuietCheck()
            defer { activeTask = nil }
            do {
                try await webLogin.finish(redirect: redirect, request: request)
                try await setUpGlasses()
            } catch {
                webLogin.logOut()
                phase = .failed
                message = "Didn't finish"
                detail = setupProblem(error)
            }
        }
    }

    // Step 3: make this iPhone the glasses' owner, then forget the Meta login.
    private func setUpGlasses() async throws {
        message = "Looking for your glasses"
        detail = "Put them in pairing mode: case open, hold the case button until the light flashes blue."
        let found = UUIDBox()
        let transport = BluetoothL2capTransport(targetUUID: nil) { found.set($0) }
        // Reuse a key this phone already has, so a Mac sharing it keeps working.
        let existing = try? store.ownerKeyPem()
        let result = try await provision(transport: transport, source: webLogin, existingKeyPem: existing ?? nil) { step in
            Task { @MainActor in self.show(step) }
        }
        webLogin.logOut()
        try store.save(IdentityBundle(
            privateKeyPem: result.keyPem,
            glassesAddress: found.get()?.uuidString ?? "",
            serial: result.serial,
            createdAt: nowIso(),
            provenance: "change-owner",
            state: BundleState.UNVERIFIED
        ))
        showWelcome = false
        phase = .idle
        message = "Your glasses are set up"
        detail = "This iPhone is now their owner. Ready to import."
        Task { @MainActor in try? await Task.sleep(nanoseconds: 500_000_000); self.quietCheck() }
    }

    private func show(_ step: ProvisionStep) {
        switch step {
        case .token: message = "Checking the login"
        case .connect: message = "Connecting to your glasses"
        case .secureLink: message = "Securing the connection"; detail = "Keep the glasses close to your iPhone."
        case .identity, .skipChallenge: message = "Reading the glasses"
        case .pairRequest, .pair: message = "Registering with Meta"
        case .startChangeOwner, .finishChangeOwner: message = "Making this iPhone the owner"
        }
    }

    private func setupProblem(_ error: Error) -> String {
        if error is WrongOwnerError {
            return "These glasses belong to a different Meta account. Log in with the account they're set up with, or reset them."
        }
        if let e = error as? TransportConnectException {
            return "Couldn't open a link to the glasses. Close the Meta AI app, put the glasses in pairing mode next to the phone, and try again.\n\n" + e.description
        }
        let text = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        if text.contains("timed out") || text.contains("stopped answering") || text.contains("closed") {
            return "Lost the glasses. Put them in pairing mode, keep them next to your iPhone, close the Meta AI app, and try again."
        }
        return plain(text)
    }

    func restore(from url: URL) {
        guard activeTask == nil else { return }
        phase = .working
        message = "Restoring ownership"
        detail = ""
        progress = nil

        activeTask = Task {
            await endQuietCheck()
            defer { activeTask = nil }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }

            do {
                let text = try String(contentsOf: url, encoding: .utf8)
                let bundles = try bundlesFromJson(text)
                guard !bundles.isEmpty else {
                    phase = .failed
                    message = "Didn't finish"
                    detail = "The backup file is empty."
                    return
                }
                for b in bundles {
                    _ = try readPrivateKeyPem(b.privateKeyPem)
                }

                message = "Looking for your glasses"
                detail = "Keep them out of the case and near your iPhone"
                let discovered = await BluetoothScanner().scanFirstGlasses(timeoutSeconds: 15)

                for b in bundles {
                    let addr = discovered?.uuidString ?? b.glassesAddress
                    try store.save(IdentityBundle(
                        privateKeyPem: b.privateKeyPem,
                        glassesAddress: addr,
                        serial: b.serial,
                        createdAt: b.createdAt,
                        provenance: b.provenance,
                        state: BundleState.UNVERIFIED
                    ))
                }

                showWelcome = false
                phase = .idle
                message = "Ownership restored"
                Task { @MainActor in try? await Task.sleep(nanoseconds: 500_000_000); self.quietCheck() }
                if discovered != nil {
                    detail = "Found your glasses. Ready to import."
                } else {
                    detail = "Saved ownership. Take your glasses out of the case when you're ready to import."
                }
            } catch {
                phase = .failed
                message = "Didn't finish"
                detail = plain(error.localizedDescription)
            }
        }
    }

    /// On open and on coming back to the app: connect quietly and show battery and firmware, without blocking Import.
    func quietCheck() {
        guard activeTask == nil, quietTask == nil, !showWelcome, !settingsOpen, ownsGlasses else { return }
        glassesStatus = "Checking\u{2026}"
        quietTask = Task {
            defer { quietTask = nil; quietConn = nil }
            let receiver = AirshipReceiver(spool: spoolDir)
            let drive = RlDriveResponder()
            let hosts = RealSessionHostFactory(
                transports: IOSTransportFactory(store: store),
                responders: [SVC_AIRSHIP: receiver, SVC_RLDRIVE: drive]
            )
            let conn = GlassesConnection(store: store, hosts: hosts)
            quietConn = conn
            conn.start()
            let stream = conn.stateStream()
            let connected = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await st in stream where st.link == .ready { return true }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 20_000_000_000)
                    return false
                }
                let ok = await group.next() ?? false
                group.cancelAll()
                return ok
            }
            if Task.isCancelled { await conn.stop(); return }
            guard connected else {
                await conn.stop()
                glassesStatus = "Not nearby"
                return
            }
            conn.refreshDeviceState()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            let st = conn.state
            await conn.stop()
            if Task.isCancelled { return }
            glassesStatus = nil
            if let b = st.device?.battery {
                battery = "\(b.percent)%"
                if phase == .idle {
                    message = "Glasses connected"
                    detail = "Battery \(b.percent)%" + (b.charging ? " (charging)" : "") + (st.info.map { " \u{00B7} Firmware \($0.build)" } ?? "")
                }
            } else if phase == .idle {
                message = "Glasses connected"
                detail = st.info.map { "Firmware \($0.build)" } ?? ""
            }
        }
    }

    /// Stop the quiet check so something else can use the glasses.
    func endQuietCheck() async {
        guard let task = quietTask else { return }
        task.cancel()
        if let conn = quietConn { await conn.stop() }
        _ = await task.value
        glassesStatus = nil
    }

    func cancelQuietCheck() {
        Task { await endQuietCheck() }
    }

    func checkBattery() {
        guard activeTask == nil else { return }
        phase = .working
        message = "Checking your glasses"
        detail = ""
        progress = nil

        activeTask = Task {
            await endQuietCheck()
            defer { activeTask = nil }
            let receiver = AirshipReceiver(spool: spoolDir)
            let drive = RlDriveResponder()
            let hosts = RealSessionHostFactory(
                transports: IOSTransportFactory(store: store),
                responders: [SVC_AIRSHIP: receiver, SVC_RLDRIVE: drive]
            )
            let conn = GlassesConnection(store: store, hosts: hosts)
            conn.start()

            let stream = conn.stateStream()
            let connected = await withTaskGroup(of: Bool.self) { group in
                group.addTask {
                    for await st in stream {
                        if st.link == .ready { return true }
                    }
                    return false
                }
                group.addTask {
                    try? await Task.sleep(nanoseconds: 25_000_000_000)
                    return false
                }
                let ok = await group.next() ?? false
                group.cancelAll()
                return ok
            }

            if !connected {
                await conn.stop()
                phase = .failed
                message = "Not connected"
                detail = "Couldn't reach your glasses. Take them out of the case, unfold them, keep them near the phone and try again."
                return
            }

            conn.refreshDeviceState()
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            let st = conn.state
            await conn.stop()

            if let b = st.device?.battery {
                battery = "\(b.percent)%"
                phase = .idle
                message = "Glasses connected"
                detail = "Battery \(b.percent)%" + (b.charging ? " (charging)" : "")
            } else {
                phase = .idle
                message = "Glasses connected"
                detail = st.info.map { "Firmware \($0.build)" } ?? ""
            }
        }
    }

    func importAll() {
        guard activeTask == nil else { return }
        phase = .working
        message = "Looking for your glasses"
        detail = ""
        progress = nil
        toImport = 0
        savedCount = 0
        receivedCount = 0
        deletedCount = 0

        UIApplication.shared.isIdleTimerDisabled = true

        activeTask = Task {
            await endQuietCheck()
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                activeTask = nil
            }
            let receiver = AirshipReceiver(spool: spoolDir)
            let drive = RlDriveResponder()
            let hosts = RealSessionHostFactory(
                transports: IOSTransportFactory(store: store),
                responders: [SVC_AIRSHIP: receiver, SVC_RLDRIVE: drive]
            )
            let conn = GlassesConnection(store: store, hosts: hosts)

            let finisher = IOSMediaFinisher { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.refreshFiles()
                }
            }

            let importer = Importer(
                connection: conn,
                receiver: receiver,
                hosts: hosts,
                store: store,
                hotspot: HotspotManager(),
                finisher: finisher,
                rawRoot: rawDir,
                indexFile: indexFile,
                outDir: recentDir
            ) { [weak self] line in
                Task { @MainActor [weak self] in
                    self?.handle(line)
                }
            }

            do {
                try await importer.run(useSoftAp: true, deleteAfter: deleteAfter, all: false)
                refreshFiles()
                phase = .done
                message = savedCount > 0 ? "Imported \(savedCount) \(savedCount == 1 ? "file" : "files")" : "All done, nothing new"
                detail = deletedCount > 0 ? "Cleared \(deletedCount) from the glasses" : ""
                progress = nil
            } catch is CancellationError {
                phase = .idle
                message = "Stopped"
                detail = ""
                progress = nil
            } catch {
                await conn.stop()
                refreshFiles()
                phase = .failed
                message = "Didn't finish"
                detail = plain(error.localizedDescription)
                progress = nil
            }
        }
    }

    private func handle(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if line.isEmpty { return }
        if line.hasPrefix("Connecting to") {
            message = "Connecting"
        } else if let n = number(in: line, before: " to import") {
            toImport = n
            message = n == 0 ? "Nothing new on your glasses" : "\(n) new \(n == 1 ? "capture" : "captures") to bring over"
        } else if line.hasPrefix("Asking the glasses to start") {
            message = "Turning on the glasses' Wi-Fi"
        } else if line.hasPrefix("Joining ") {
            message = "Joining the glasses' Wi-Fi"
        } else if line.hasPrefix("Connected over Wi-Fi") {
            message = "Copying"
            progress = 0
        } else if line.hasPrefix("Over Bluetooth") {
            message = "Copying over Bluetooth (slow)"
            progress = 0
        } else if line.hasPrefix("received ") {
            receivedCount += 1
            message = "Copying"
            detail = "\(receivedCount) of \(max(toImport, receivedCount)) copied"
            progress = toImport > 0 ? Double(receivedCount) / Double(toImport) : nil
        } else if line.hasPrefix("Finishing ") {
            message = line.contains("steadying") ? "Steadying video" : "Finishing"
            progress = 0
        } else if let pctRange = line.range(of: #"^\d+% finished"#, options: .regularExpression),
                  let pct = Double(line[pctRange].prefix(while: \.isNumber)) {
            progress = pct / 100.0
        } else if line.hasPrefix("saved ") {
            savedCount += 1
            message = "Saving"
            detail = "\(savedCount) of \(max(toImport, savedCount)) ready"
            progress = toImport > 0 ? Double(savedCount) / Double(toImport) : nil
            refreshFiles()
        } else if line.hasPrefix("Deleting ") {
            message = "Clearing the glasses"
            progress = nil
        } else if line.hasPrefix("deleted ") {
            deletedCount += 1
        } else if line.hasPrefix("The Wi-Fi link dropped") || line.hasPrefix("The glasses went away") {
            detail = "Connection dropped"
        }
    }

    private func number(in line: String, before suffix: String) -> Int? {
        guard line.hasSuffix(suffix) else { return nil }
        return Int(line.dropLast(suffix.count).split(separator: " ").last ?? "")
    }

    func plain(_ text: String) -> String {
        if text.contains("did not connect") || text.contains("noAnswer") {
            return "Couldn't reach your glasses. Take them out of the case, unfold them, keep them near the phone and try again."
        }
        if text.contains("could not join") || text.contains("did not start their network") || text.contains("did not answer the Wi-Fi") {
            return "The glasses' Wi-Fi didn't connect. Try again; keep the glasses near the phone."
        }
        if text.contains("no glasses set up") {
            return "This iPhone doesn't own your glasses yet. Use the key button to restore ownership."
        }
        return text.prefix(1).uppercased() + text.dropFirst()
    }
}

extension Color {
    static let mytaAccent = Color(red: 0.33, green: 0.27, blue: 1.0)
    static let doneGreen = Color(red: 0.2, green: 0.8, blue: 0.4)
    static let notDoneRed = Color(red: 0.95, green: 0.27, blue: 0.27)
}

/// The Bluetooth id the transport found, handed back from its callback.
private final class UUIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: UUID?
    func set(_ uuid: UUID) { lock.withLock { value = uuid } }
    func get() -> UUID? { lock.withLock { value } }
}
