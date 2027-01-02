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
    /// Try without glasses: sample imports and settings, for App Review and the curious.
    @Published var demo = UserDefaults.standard.bool(forKey: "demoMode") {
        didSet { UserDefaults.standard.set(demo, forKey: "demoMode") }
    }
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

    var activeTask: Task<Void, Never>?
    private var toImport = 0
    private var savedCount = 0
    private var receivedCount = 0
    private var deletedCount = 0

    var busy: Bool { phase == .working || settingsOpen }
    var light: Color { phase == .done ? Color.doneGreen : Color.notDoneRed }

    /// One model for the app, so a background wake-up (no screen) and the UI share the same connection.
    static let shared = MytaModel()

    /// The glasses connected while Myta may be in the background: take the link and register the button.
    func glassesNearby() {
        guard Bots.shared.enabled, !demo else { return }
        // Woken by the glasses: stay up long enough to set up the button and catch a press.
        StayAwake.hold(25)
        if let l = live, l.conn.state.link == .ready { return }
        if quietTask == nil, activeTask == nil, !settingsOpen { assistantLog("Button link is down; reconnecting") }
        quietCheck()
    }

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
        defer {
            NotificationCenter.default.addObserver(forName: .glassesForgotPhone, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { MytaModel.shared.forgotPhone = true }
            }
        }
        self.showWelcome = ((try? identityStore.all()) ?? []).isEmpty && !UserDefaults.standard.bool(forKey: "demoMode")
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
            await releaseGlasses()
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
        detail = "Put them in pairing mode"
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
        case .secureLink: message = "Securing the connection"; detail = ""
        case .identity, .skipChallenge: message = "Reading the glasses"
        case .pairRequest, .pair: message = "Registering with Meta"
        case .startChangeOwner, .finishChangeOwner: message = "Making this iPhone the owner"
        }
    }

    private func setupProblem(_ error: Error) -> String {
        if error is WrongOwnerError {
            return "These glasses belong to a different Meta account. Log in with the account they're set up with, or reset them."
        }
        if let e = error as? TransportConnectException, e.description.contains(FORGET_GLASSES) { return FORGET_GLASSES }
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
            await releaseGlasses()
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

    /// The one connection to the glasses while the app is on screen; the check, the battery chip and Import share it.
    private struct Live {
        let conn: GlassesConnection
        let receiver: AirshipReceiver
        let hosts: RealSessionHostFactory
        let assistant: ButtonAssistant
        let drive: RlDriveResponder
        let watch: Task<Void, Never>
    }
    private var live: Live?
    /// The glasses dropped their pairing with this phone, by the last try to connect.
    private var forgotPhone = false

    private func liveConnection() -> Live {
        if let live { return live }
        let receiver = AirshipReceiver(spool: spoolDir)
        // The assistant button: what you say goes to your bot, and the glasses say its answer.
        let assistant = ButtonAssistant(log: assistantLog, onWords: sendToBot)
        let drive = RlDriveResponder()
        // "Hey Meta, call Nico": the glasses ask for the call here.
        let calls = CallControl(log: assistantLog,
                                place: { await PhoneCalls.shared.place(provider: $0, callee: $1) },
                                state: { PhoneCalls.shared.callState() })
        let hosts = RealSessionHostFactory(
            transports: IOSTransportFactory(store: store),
            responders: [SVC_AIRSHIP: receiver, SVC_RLDRIVE: drive, SVC_ASSISTANT: assistant, SVC_CALLS: calls]
        )
        let conn = GlassesConnection(store: store, hosts: hosts)
        // Register as the glasses' assistant each time the link comes up, while a bot is connected.
        let watch = Task<Void, Never> { [weak self] in
            await Self.registerWhenReady(conn, assistant, drive, back: { [weak self] in
                // They took longer than the check waits: show that they're connected after all.
                guard let self, self.glassesStatus == "Not connected" else { return }
                self.quietCheck()
            }) { [weak self] in
                // The glasses went away: the battery shown is no longer true.
                guard let self, self.activeTask == nil else { return }
                self.battery = nil
                self.glassesStatus = "Not connected"
            }
        }
        let made = Live(conn: conn, receiver: receiver, hosts: hosts, assistant: assistant, drive: drive, watch: watch)
        live = made
        return made
    }

    /// Register as the glasses' assistant each time the link comes up, while the AI bot is on.
    private static func registerWhenReady(_ conn: GlassesConnection, _ assistant: ButtonAssistant, _ drive: RlDriveResponder,
                                          back: @escaping () -> Void, lost: @escaping () -> Void) async {
        var wasReady = false
        for await st in conn.stateStream() {
            let ready = st.link == .ready
            // The phone's contacts, for the glasses to call by name.
            if ready, !wasReady {
                PhoneCalls.shared.attach(drive: drive) { payload in
                    conn.submit { try await $0.sendOnService(SVC_RLDRIVE, messageType: MT_SYNC_MESSAGE, payload: payload) }
                }
            }
            if !ready, wasReady { PhoneCalls.shared.detach() }
            if ready, !wasReady, !Bots.shared.enabled { assistantLog("No AI bot chosen") }
            if ready, !wasReady, Bots.shared.enabled {
                // Both check the Transcription setting at each press, so changing it needs no reconnect.
                assistant.setTranscriber(hearOnPhone)
                assistant.setWarmUp { StayAwake.hold(25); PhoneHearing.warm() }
                assistant.setUnheard { await Bots.shared.unheard($0) }
                assistant.setBothVersions { UserDefaults.standard.bool(forKey: "sendBothVersions") }
                assistant.setCallHandler { names, whatsApp, kind in await PhoneCalls.shared.callByName(names, whatsApp: whatsApp, kind: kind) }
                assistant.setCustomPhrase(UserDefaults.standard.string(forKey: WakePhraseView.key))
                assistantLog("Glasses connected, setting up the button")
                conn.submit { mux in assistant.registerSoon(on: mux) }
            }
            if !ready { assistant.forget() }
            if wasReady, !ready { lost() }
            if ready, !wasReady { back() }
            wasReady = ready
        }
    }

    /// On open, on coming back, or on a tap of the battery chip: connect (or reuse the connection) and read the battery.
    func quietCheck() {
        forgotPhone = false
        if demo { battery = "80%"; glassesStatus = nil; return }
        guard activeTask == nil, quietTask == nil, !showWelcome, !settingsOpen, ownsGlasses else { return }
        let l = liveConnection()
        if l.conn.state.link != .ready { glassesStatus = "Checking\u{2026}" }
        quietTask = Task {
            defer { quietTask = nil }
            if l.conn.state.link != .ready {
                let stream = l.conn.stateStream()
                if !l.conn.running { l.conn.start() }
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
                if Task.isCancelled { return }
                guard connected else {
                    glassesStatus = "Not connected"
                    if phase == .idle {
                        // Two reasons waiting doesn't fix.
                        if l.conn.state.diagnosis == .evicted { message = "Your glasses didn't accept this iPhone"; detail = "The Meta AI app may have taken them back. Delete it, then set up your glasses here again." }
                        else if forgotPhone { message = "Your glasses forgot this iPhone"; detail = FORGET_GLASSES }
                        else if message == "Your glasses are set up" { detail = "Still waiting for them to connect. Open them, keep them close, and close the Meta AI app if you have it." }
                    }
                    return
                }
            }
            l.conn.refreshDeviceState()
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if Task.isCancelled { return }
            glassesStatus = nil
            if let b = l.conn.state.device?.battery {
                battery = "\(b.percent)%"
            }
            if phase == .idle { message = ""; detail = "" }
        }
    }

    /// Stop the check but keep the connection, for Import to use.
    func endQuietCheck() async {
        if let task = quietTask {
            task.cancel()
            _ = await task.value
        }
        if glassesStatus == "Checking\u{2026}" { glassesStatus = nil }
    }

    /// Let go of the glasses entirely, for setup, restore, settings or going to the background.
    func releaseGlasses() async {
        await endQuietCheck()
        if let l = live {
            live = nil
            l.watch.cancel()
            await l.conn.stop()
        }
    }

    /// Going to the background: with Grok Bot on, stay connected so the button keeps working.
    func enterBackground() {
        if Bots.shared.enabled, live != nil, activeTask == nil {
            Task { await endQuietCheck() }
        } else {
            cancelQuietCheck()
        }
    }

    func cancelQuietCheck() {
        Task { await releaseGlasses() }
    }

    /// Settings uses the same link as the button, so the button keeps working while Settings is open
    /// (a second link of its own couldn't answer the button, and the glasses said "not responding").
    func settingsLink() -> (GlassesConnection, RlDriveResponder) {
        if let q = quietTask { q.cancel() }
        let l = liveConnection()
        if !l.conn.running { l.conn.start() }
        return (l.conn, l.drive)
    }

    /// The button's assistant, for Settings' wake phrase recording.
    func buttonAssistant() -> ButtonAssistant { liveConnection().assistant }

    func checkBattery() { quietCheck() }

    /// Settings closed: make sure the button's link is up and refresh the battery.
    func settingsClosed() {
        Task { @MainActor in
            for _ in 0..<20 where settingsOpen { try? await Task.sleep(nanoseconds: 100_000_000) }
            try? await Task.sleep(nanoseconds: 500_000_000)
            self.quietCheck()
        }
    }

    func importAll() {
        guard activeTask == nil else { return }
        if demo { demoImport(); return }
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
            // Reuse the connection the app already holds; the importer lets go of it when done.
            let l = liveConnection()
            live = nil
            l.watch.cancel()
            let receiver = l.receiver
            let hosts = l.hosts
            let conn = l.conn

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
                detail = ""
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
                message = plain(error.localizedDescription)
                detail = ""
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
        if text.contains("did not connect") || text.contains("noAnswer") || text.contains("capture list") {
            return "Glasses not found. Unfold them and try again."
        }
        if text.contains("could not join") || text.contains("did not start their network") || text.contains("did not answer the Wi-Fi") {
            return "Glasses Wi-Fi didn't connect. Try again."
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
