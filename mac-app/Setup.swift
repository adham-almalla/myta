import SwiftUI
import WebKit

/// Where `visor` keeps the owner key (identities.sealed) and the glasses' Bluetooth id (glasses.uuid).
let visorData = home.appendingPathComponent("Library/Application Support/VisorMac")

/// Whether this Mac owns glasses yet: set up here, or restored from a backup.
func ownsGlasses() -> Bool {
    let files = FileManager.default
    return files.fileExists(atPath: visorData.appendingPathComponent("identities.sealed").path)
        && files.fileExists(atPath: visorData.appendingPathComponent("glasses.uuid").path)
}

// MARK: Model

struct FoundGlasses: Identifiable, Equatable {
    let id: String
    let name: String
    let pairing: Bool
}

/**
 * First-time setup, two ways: a new setup (Meta login inside Myta, find the glasses, make this Mac the owner, forget
 * the login) or a restore from an ownership backup made on another Mac.
 */
@MainActor
final class SetupModel: ObservableObject {
    enum Step: Equatable { case choose, login, finding, pick, settingUp, restoring, done, failed }

    @Published var step: Step = .choose
    @Published var loginURL: URL?
    @Published var found: [FoundGlasses] = []
    @Published var status = ""
    @Published var problem = ""
    @Published var restored = false

    private var process: Process?
    private var input: FileHandle?
    private var lastError: String?
    private var cancelled = false

    // New setup, step 1: Meta's login, shown inside Myta. `visor login --gui` prints the address and waits for the
    // redirect Myta catches.
    func startNewSetup() {
        loginURL = nil
        status = "Opening Meta's login"
        step = .login
        run(["login", "--gui"], stdin: true) { line in
            if line.hasPrefix("@url "), let url = URL(string: String(line.dropFirst(5))) {
                self.loginURL = url
            } else if line.hasPrefix("Logged in to Meta") {
                self.status = "Logged in"
            }
        } done: { ok in
            if ok { self.findGlasses() } else { self.fail("The Meta login did not finish") }
        }
    }

    /// The login reached Meta's redirect: hand it to `visor login --gui`.
    func finishLogin(_ redirect: String) {
        guard let input else { return }
        status = "Checking the login"
        loginURL = nil
        try? input.write(contentsOf: Data((redirect.trimmingCharacters(in: .whitespacesAndNewlines) + "\n").utf8))
        try? input.close()
        self.input = nil
    }

    // Step 2: look for glasses over Bluetooth.
    func findGlasses() {
        found = []
        status = "Looking for your glasses"
        step = .finding
        run(["scan", "15"]) { line in
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard let first = parts.first, UUID(uuidString: String(first)) != nil else { return }
            let rest = parts.dropFirst().prefix { !$0.hasPrefix("rssi") && $0 != "held-by-macOS" }
            let name = rest.joined(separator: " ")
            self.found.append(FoundGlasses(id: String(first), name: name.isEmpty ? "Meta glasses" : name, pairing: line.contains("pairing=yes")))
        } done: { _ in
            let ready = self.found.filter(\.pairing)
            if self.found.isEmpty {
                self.fail("Did not find any glasses. Put them in pairing mode and try again.")
            } else if ready.count == 1 {
                self.setUp(ready[0])
            } else if self.found.count == 1 {
                self.setUp(self.found[0])
            } else {
                self.step = .pick
            }
        }
    }

    // Step 3: make this Mac the owner, then forget the Meta login.
    func setUp(_ glasses: FoundGlasses) {
        status = "Setting up \(glasses.name)"
        step = .settingUp
        run(["setup", glasses.id, "--forget-login"]) { line in
            let text = line.trimmingCharacters(in: .whitespaces)
            if text.hasPrefix("Waiting for the glasses") {
                self.status = "Connecting to your glasses"
            } else if line.hasPrefix("  "), !text.isEmpty, !text.hasPrefix("link:"), !text.hasPrefix("warning:") {
                self.status = text.prefix(1).uppercased() + text.dropFirst()
            } else if text.hasPrefix("Forgot the Meta login") {
                self.status = "Meta login erased"
            }
        } done: { ok in
            if ok {
                self.restored = false
                self.step = .done
            } else {
                self.fail("Setup did not finish")
            }
        }
    }

    // Or: ownership from a backup made on another Mac. No Meta login.
    func restore(from file: URL) {
        status = "Restoring ownership"
        step = .restoring
        run(["restore", file.path]) { line in
            if line.hasPrefix("Looking for your glasses") { self.status = "Looking for your glasses" }
        } done: { ok in
            if ok {
                self.restored = true
                self.step = .done
            } else {
                self.fail("Could not restore ownership")
            }
        }
    }

    func backUp(to file: URL) {
        status = "Saving ownership"
        run(["backup", file.path]) { _ in } done: { ok in
            self.status = ok ? "Ownership saved. Keep that file private." : (self.lastError ?? "Could not save the backup")
        }
    }

    func cancel() {
        cancelled = true
        process?.terminate()
        process = nil
        input = nil
        loginURL = nil
        step = .choose
    }

    private func fail(_ what: String) {
        guard !cancelled else { return }
        problem = lastError.map { "\(what): \($0)" } ?? what
        step = .failed
    }

    private func run(_ args: [String], stdin: Bool = false, line: @escaping (String) -> Void, done: @escaping (Bool) -> Void) {
        process?.terminate()
        cancelled = false
        lastError = nil
        problem = ""
        let p = Process()
        p.executableURL = visorCommand
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        if stdin {
            let pipe = Pipe()
            p.standardInput = pipe
            input = pipe.fileHandleForWriting
        }
        let reader = LineReader { text in
            Task { @MainActor in
                if text.hasPrefix("error:") {
                    self.lastError = String(text.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                } else {
                    line(text)
                }
            }
        }
        out.fileHandleForReading.readabilityHandler = { reader.feed($0.availableData) }
        p.terminationHandler = { finished in
            out.fileHandleForReading.readabilityHandler = nil
            reader.flush()
            let ok = finished.terminationStatus == 0
            Task { @MainActor in
                guard self.process === finished else { return }
                self.process = nil
                self.input = nil
                done(ok)
            }
        }
        do {
            try p.run()
            process = p
        } catch {
            lastError = error.localizedDescription
            fail("Could not start")
        }
    }
}

// MARK: Views

struct SetupView: View {
    @StateObject private var setup = SetupModel()
    /// Called once this Mac owns the glasses, or when setup is dismissed from the main window.
    let finish: () -> Void
    /// Whether there is a main window to go back to (setup opened from the Ownership menu).
    var canClose = false
    @State private var showInfo = false
    @State private var loginBlocked = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                MytaLogo().frame(height: 46)
                Spacer()
                if canClose && setup.step != .settingUp {
                    Button { setup.cancel(); finish() } label: {
                        Image(systemName: "xmark")
                            .font(.myta(14, .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 30, height: 30)
                            .background(.white.opacity(0.08), in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .keyboardShortcut(.cancelAction)
                    .help("Close")
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 34)

            Group {
                switch setup.step {
                case .choose: choose
                case .login: login
                case .finding, .settingUp, .restoring: working
                case .pick: pick
                case .done: done
                case .failed: failed
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 560, minHeight: 680)
        .background(Color.black.overlay(GrainOverlay(opacity: 0.12)))
        .preferredColorScheme(.dark)
    }

    private var choose: some View {
        VStack(spacing: 24) {
            Spacer()
            GlassesMark().frame(width: 200)
            Text("Welcome to Myta")
                .font(.myta(28, .bold))
            VStack(spacing: 12) {
                choice(title: "New setup", icon: "sparkles") { setup.startNewSetup() }
                choice(title: "Restore from backup", icon: "key") { pickBackup() }
            }
            .frame(maxWidth: 420)
            .padding(.horizontal, 40)
            Spacer()
        }
    }

    private func choice(title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon)
                    .font(.myta(20))
                    .frame(width: 30)
                    .foregroundStyle(.white)
                Text(title).font(.myta(17, .semibold)).foregroundStyle(.white)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.4))
            }
            .padding(.horizontal, 18)
            .frame(height: 60)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }

    private var login: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                Text("Log in to Meta")
                    .font(.myta(20, .semibold))
                Button { showInfo = true } label: { Image(systemName: "info.circle") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.6))
                    .popover(isPresented: $showInfo) {
                        Text("Passkeys don't work here. Use a password or an email code.")
                            .font(.myta(13))
                            .padding(14)
                            .frame(width: 260)
                    }
            }
            .padding(.top, 14)
            if let url = setup.loginURL {
                if loginBlocked {
                    LoginBlockedView { loginBlocked = false }
                } else {
                    MetaLoginView(url: url) { setup.finishLogin($0) } blocked: { loginBlocked = true }
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .padding(.horizontal, 20)
                    PasteRedirect { setup.finishLogin($0) }
                        .padding(.horizontal, 20)
                }
            } else {
                Spacer()
                ProgressView()
                Text(setup.status).foregroundStyle(.white.opacity(0.7))
                Spacer()
            }
            Button("Cancel") { setup.cancel() }
                .padding(.bottom, 16)
        }
        .onDisappear { loginBlocked = false }
    }

    private var working: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView().controlSize(.large)
            Text(setup.status).font(.myta(18, .semibold))
            if setup.step == .finding {
                Text("Put the glasses in pairing mode: open them, then hold the capture button for about 5 seconds.")
                    .font(.myta(13))
                    .foregroundStyle(.white.opacity(0.6))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 60)
            } else {
                Text("Keep the glasses open and near the Mac.")
                    .font(.myta(13))
                    .foregroundStyle(.white.opacity(0.6))
            }
            Spacer()
        }
    }

    private var pick: some View {
        VStack(spacing: 14) {
            Spacer()
            Text("Which glasses are yours?").font(.myta(20, .semibold))
            ForEach(setup.found) { glasses in
                Button { setup.setUp(glasses) } label: {
                    HStack {
                        Image(systemName: "eyeglasses")
                        Text(glasses.name)
                        Spacer()
                        if glasses.pairing { Text("in pairing mode").foregroundStyle(.white.opacity(0.5)) }
                    }
                    .padding(14)
                    .background(.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 60)
            Button("Look again") { setup.findGlasses() }
            Spacer()
        }
    }

    private var done: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "checkmark.circle.fill")
                .font(.myta(64))
                .foregroundStyle(doneGreen)
            Text(setup.restored ? "Ownership restored" : "Your glasses are set up")
                .font(.myta(24, .bold))
            Text(setup.restored ? "This Mac now owns your glasses." : "This Mac owns your glasses, and the Meta login is erased.")
                .foregroundStyle(.white.opacity(0.6))
            if !setup.restored {
                Button("Back up ownership…") { saveBackup() }
                    .controlSize(.large)
                if !setup.status.isEmpty && setup.status.hasPrefix("Ownership") {
                    Text(setup.status).font(.myta(12)).foregroundStyle(.white.opacity(0.5))
                }
            }
            Button("Start using Myta") { finish() }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .controlSize(.large)
                .padding(.top, 8)
            Spacer()
        }
    }

    private var failed: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.myta(48))
                .foregroundStyle(notDoneRed)
            Text("That did not work").font(.myta(22, .bold))
            Text(setup.problem)
                .font(.myta(13))
                .foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 50)
                .textSelection(.enabled)
            Button("Start over") { setup.cancel() }
                .controlSize(.large)
            Spacer()
        }
    }

    private func pickBackup() {
        let panel = NSOpenPanel()
        panel.title = "Restore ownership"
        panel.message = "Pick your Myta ownership backup. Keep the glasses out of the case and near this Mac."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setup.restore(from: url)
    }

    private func saveBackup() {
        let panel = NSSavePanel()
        panel.title = "Back up ownership"
        panel.message = "This file lets any Mac use your glasses without a Meta login. Keep it private, like a password."
        panel.nameFieldStringValue = "Myta Ownership.mytakey"
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setup.backUp(to: url)
    }
}

/// If the login page does not move on by itself: paste the address Meta ends on.
private struct PasteRedirect: View {
    let submit: (String) -> Void
    @State private var open = false
    @State private var text = ""

    var body: some View {
        DisclosureGroup("Stuck after logging in?", isExpanded: $open) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Paste the address that starts with accounts.meta.com/native/oidc/redirect, or just its code.")
                    .font(.myta(11))
                    .foregroundStyle(.white.opacity(0.6))
                HStack {
                    TextField("https://accounts.meta.com/native/oidc/redirect/metaai?code=…", text: $text)
                        .textFieldStyle(.roundedBorder)
                    Button("Continue") { submit(text) }.disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(.top, 4)
        }
        .font(.myta(12))
    }
}

/**
 * Meta's login in a private web view that keeps nothing (no cookies, no history). When Meta sends the browser to its
 * redirect address with the code, Myta takes the address instead of loading it.
 */
struct MetaLoginView: NSViewRepresentable {
    let url: URL
    let redirected: (String) -> Void
    let blocked: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(redirected, blocked) }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        // Meta's page treats unknown embedded browsers differently; look like Safari.
        view.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let redirected: (String) -> Void
        private let blocked: () -> Void
        private var handed = false

        init(_ redirected: @escaping (String) -> Void, _ blocked: @escaping () -> Void) {
            self.redirected = redirected
            self.blocked = blocked
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            LoginBlocked.check(webView, found: blocked)
        }

        /// Meta's redirect with the code, on its web address or an app scheme.
        private func isRedirect(_ url: URL) -> Bool {
            let hasCode = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.contains { $0.name == "code" } == true
            guard hasCode else { return false }
            if url.host == "accounts.meta.com" && url.path.contains("/native/oidc/redirect") { return true }
            return url.scheme != "https" && url.scheme != "http"
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if let url = action.request.url, isRedirect(url) {
                decisionHandler(.cancel)
                if !handed {
                    handed = true
                    redirected(url.absoluteString)
                }
                return
            }
            decisionHandler(.allow)
        }

        /// A page that opens a new window ("Continue" in some flows): load it here instead.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if isRedirect(url) {
                    if !handed {
                        handed = true
                        redirected(url.absoluteString)
                    }
                } else {
                    webView.load(action.request)
                }
            }
            return nil
        }
    }
}
