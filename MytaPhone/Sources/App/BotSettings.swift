import AVFoundation
import Engine
import SwiftUI
import VisionKit
import WebKit

/// Every bot there is, by how it's connected.
struct BotList: View {
    @ObservedObject private var bots = Bots.shared
    @ObservedObject private var grok = GrokBot.shared

    private var groups: [(String, [BotKind])] {
        var all: [(String, [BotKind])] = [
            ("Sign in", [.chatgpt, .claude, .muse, .dot, .grokBot]),
            ("Your agents", [.openclaw, .hermes, .manus]),
            ("API key", [.openai, .anthropic, .gemini, .grok, .openrouter, .groq, .server]),
        ]
        if AppleBot.available || bots.connected(.apple) { all.insert(("On this iPhone", [.apple]), at: 1) }
        return all
    }

    var body: some View {
        Form {
            ForEach(groups, id: \.0) { title, kinds in
                Section(title) {
                    ForEach(kinds) { k in
                        NavigationLink { BotView(kind: k) } label: {
                            HStack {
                                Text(k.title)
                                Spacer()
                                if bots.enabled, bots.kind == k { Image(systemName: "checkmark").accessibilityLabel("In use") }
                                else if bots.connected(k) { Text("Connected").foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Bot")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// One bot: connect it, or what there is to choose once it's connected.
struct BotView: View {
    let kind: BotKind
    @ObservedObject private var bots = Bots.shared
    @ObservedObject private var grok = GrokBot.shared
    @State private var address = ""
    @State private var key = ""
    @State private var problem = ""
    @State private var approve = ""
    @State private var work: Task<Void, Never>?
    @State private var models: [BotModel] = []
    @State private var dots: [(id: String, name: String, account: String)] = []
    @State private var sheet: Sheet?
    @State private var confirmDisconnect = false
    @State private var showInfo = false
    @State private var cameBack = false
    @State private var ended = false

    private enum Sheet: Identifiable {
        case safari(URL), claude, dot, muse(AuthorizeRequest), scan
        var id: String { switch self { case .safari(let u): return u.absoluteString; case .claude: return "claude"; case .dot: return "dot"; case .muse(let r): return r.state; case .scan: return "scan" } }
    }

    private var config: BotConfig? { bots.configs[kind] }
    private var connected: Bool { kind == .grokBot ? grok.signedIn : config != nil }
    /// These have no official way in for an app like this.
    private var unofficial: Bool { [.claude, .muse, .dot, .grokBot].contains(kind) }

    var body: some View {
        Form {
            if connected { chosen } else { connect }
            if connected, ended {
                Button { start() } label: { HStack { Text("Sign in again"); Spacer(); if work != nil { ProgressView() } } }.disabled(work != nil)
            }
            if (!problem.isEmpty && !(connected && ended)) || (kind == .grokBot && !grok.problem.isEmpty) {
                Text(problem.isEmpty ? grok.problem : problem).font(.myta(13)).foregroundStyle(.red)
            }
        }
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if unofficial {
                Button { showInfo = true } label: { Image(systemName: "info.circle") }
                    .popover(isPresented: $showInfo) {
                        Text("This isn't an official connection, so it can stop working when \(maker) changes something.")
                            .font(.myta(13)).padding().frame(maxWidth: 280).presentationCompactAdaptation(.popover)
                    }
            }
        }
        .sheet(item: $sheet, onDismiss: dismissed) { page($0) }
        .task(id: connected) { if connected { await load() } }
        .onChange(of: grok.enabled) { _, on in if on, kind == .grokBot { bots.choose(.grokBot) } }
        .onDisappear { if sheet == nil { work?.cancel() } }
    }

    private var maker: String { kind == .claude ? "Anthropic" : kind == .muse ? "Meta" : kind == .dot ? "OpenAI" : "xAI" }

    // MARK: Connected

    @ViewBuilder private var chosen: some View {
        Section {
            if bots.kind != kind, bots.connected(kind) { Button("Use \(kind.title)") { bots.choose(kind) } }
            if kind == .grokBot {
                Picker("Bot", selection: Binding(get: { grok.botId }, set: { id in
                    if let b = grok.bots.first(where: { $0.id == id }) { grok.choose(b); bots.choose(.grokBot) }
                })) {
                    if grok.botId.isEmpty { Text("Choose").tag("") }
                    if !grok.botId.isEmpty, !grok.bots.contains(where: { $0.id == grok.botId }) { Text(grok.botName).tag(grok.botId) }
                    ForEach(grok.bots) { Text($0.name).tag($0.id) }
                }
            }
            if let c = config {
                if !c.name.isEmpty, kind != .dot { LabeledContent(kind == .muse ? "Name" : "Account", value: c.name) }
                if !c.url.isEmpty { LabeledContent("Address", value: c.url) }
                if kind == .dot, !dots.isEmpty {
                    Picker("Dot", selection: Binding(get: { c.dot }, set: { id in
                        if let d = dots.first(where: { $0.id == id }) { var n = c; n.dot = d.id; n.name = d.name; n.account = d.account; bots.connect(n) }
                    })) { ForEach(dots, id: \.id) { Text($0.name).tag($0.id) } }
                }
                if kind.hasModels {
                    NavigationLink {
                        ModelList(models: models, chosen: c.model) { bots.setModel(kind, $0) }
                    } label: { LabeledContent("Model", value: c.modelName.isEmpty ? c.model : c.modelName) }
                    .disabled(models.isEmpty)
                }
                if bots.kind == kind, bots.hasConversation { Button("New conversation") { bots.newConversation() } }
            }
        }
        Section {
            Button("Disconnect", role: .destructive) { confirmDisconnect = true }
                .confirmationDialog("Disconnect \(kind.title)?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                    Button("Disconnect", role: .destructive) { models = []; dots = []; problem = ""; bots.disconnect(kind) }
                    Button("Cancel", role: .cancel) {}
                }
        }
    }

    private func load() async {
        if kind == .grokBot { if grok.bots.isEmpty { await grok.loadBots() }; return }
        guard let c = config else { return }
        do {
            if kind == .dot { dots = try await DotBot.list { try await DotPage.shared.run($0) } }
            // Through the connection in use: renewing ChatGPT's sign-in twice at once would end it.
            if kind.hasModels { models = try await bots.models(kind) }
            problem = ""
        } catch is CancellationError {} catch { ended = (error as? BotError)?.why == .signIn && [.chatgpt, .claude, .dot, .muse].contains(kind); problem = (error as? BotError)?.shown(c.spokenName) ?? "That didn't work" }
    }

    // MARK: Connecting

    private var ready: Bool {
        let a = address.trimmingCharacters(in: .whitespaces), k = key.trimmingCharacters(in: .whitespaces)
        switch kind {
        case .server: return !a.isEmpty
        case .hermes: return !a.isEmpty && !k.isEmpty
        case .openclaw: return !a.isEmpty
        case .chatgpt, .claude, .muse, .dot, .grokBot, .apple: return true
        default: return !k.isEmpty
        }
    }

    @ViewBuilder private var connect: some View {
        Section {
            if kind == .server || kind == .hermes {
                TextField("Address", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
            }
            if kind == .openclaw {
                HStack {
                    TextField("Setup code", text: $address).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if DataScannerViewController.isSupported {
                        Button { scan() } label: { Image(systemName: "qrcode.viewfinder") }.buttonStyle(.borderless).accessibilityLabel("Scan")
                    }
                }
            }
            if kind == .server || kind == .hermes || kind.keyPage != nil {
                SecureField(kind == .server ? "Key (optional)" : "API key", text: $key)
            }
            if let page = kind.keyPage { Link("Get a key", destination: page) }
        } footer: {
            if kind == .openclaw { Text("Run `openclaw qr` on its computer.") }
            if kind == .hermes { Text("Turn on the API server in Hermes, and use its address and key.") }
        }
        Section {
            Button { start() } label: {
                HStack {
                    Text(kind == .apple ? "Use" : [.chatgpt, .claude, .muse, .dot, .grokBot].contains(kind) ? "Sign in" : "Connect")
                    Spacer()
                    if work != nil || (kind == .grokBot && grok.busy) { ProgressView() }
                }
            }
            .disabled(!ready || work != nil)
            if !approve.isEmpty {
                LabeledContent("Approve it there") { Text(approve).font(.system(size: 13, design: .monospaced)).textSelection(.enabled) }
                Button("Copy command") { UIPasteboard.general.string = approve }
            }
        } footer: {
            Text(kind == .apple ? "What you say stays on this iPhone." : "What you say to your glasses' assistant is sent to \(kind == .server ? "this server" : kind.title).")
        }
    }

    private func start() {
        problem = ""
        let a = address, k = key.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .grokBot: grok.signIn()
        case .apple: bots.connect(BotConfig(kind: .apple))
        case .claude: sheet = .claude
        case .dot: sheet = .dot
        case .muse: sheet = .muse(museLogin.begin())
        case .chatgpt:
            StayAwake.hold(60)
            go {
                defer { if case .safari = sheet { sheet = nil } }
                var c = try await ChatGPTSignIn.run { url in Task { @MainActor in cameBack = false; sheet = .safari(url) } } back: {
                    Task { @MainActor in cameBack = true; sheet = nil }
                }
                let first = try await botModels(c).first
                c.model = first?.id ?? ""; c.modelName = first?.name ?? ""
                bots.connect(c)
            }
        case .openclaw:
            go {
                defer { approve = "" }
                bots.connect(try await ClawBot.pair(a) { cmd in Task { @MainActor in approve = cmd } })
            }
        case .hermes, .manus:
            go {
                var c = BotConfig(kind: kind)
                c.url = kind == .hermes ? a.trimmingCharacters(in: .whitespaces) : ""; c.secret = k
                try await botLink(c)?.check()
                bots.connect(c)
            }
        default:
            go {
                var c = BotConfig(kind: kind)
                c.url = a.trimmingCharacters(in: .whitespaces); c.secret = k
                models = try await botModels(c)
                let first = firstModel(kind, models)
                c.model = first?.id ?? ""; c.modelName = first?.name ?? ""
                bots.connect(c)
            }
        }
    }

    private func go(_ f: @escaping @MainActor () async throws -> Void) {
        work?.cancel()
        work = Task { @MainActor in
            defer { work = nil }
            do { try await f(); key = ""; address = ""; ended = false } catch is CancellationError {} catch {
                problem = (error as? BotError)?.shown(kind.title) ?? "That didn't work"
                assistantLog("\(kind.title): \((error as? BotError)?.message ?? "\(type(of: error))")")
            }
        }
    }

    private func scan() {
        Task { @MainActor in
            if await AVCaptureDevice.requestAccess(for: .video) { sheet = .scan } else { problem = "Allow the camera in Settings, or paste the code" }
        }
    }

    /// Closing ChatGPT's page gives the sign-in up.
    private func dismissed() { if kind == .chatgpt, sheet == nil, !cameBack { work?.cancel() } }

    private var museLogin: WebLoginSource { Self.museLogin }
    private static let museLogin = WebLoginSource()
    /// Claude's page keeps nothing once its sign-in is in the Keychain.
    private static let claudeStore = WKWebsiteDataStore.nonPersistent()

    @ViewBuilder private func page(_ s: Sheet) -> some View {
        switch s {
        case .safari(let url): SafariPage(url: url).ignoresSafeArea()
        case .claude:
            SiteSignIn(title: "Sign in to Claude", url: URL(string: ClaudeBot.login)!, store: Self.claudeStore) { view in
                let all = await view.configuration.websiteDataStore.httpCookieStore.allCookies()
                guard let found = all.first(where: { $0.name == "sessionKey" && ($0.domain == "claude.ai" || $0.domain.hasSuffix(".claude.ai")) }), !found.value.isEmpty else { return false }
                go {
                    var c = BotConfig(kind: .claude)
                    c.secret = found.value
                    let org = try await ClaudeBot(c).organization()
                    c.account = org.id; c.name = org.name
                    bots.connect(c)
                    await Self.claudeStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
                }
                return true
            }
        case .dot:
            SiteSignIn(title: "Sign in to ChatGPT", url: URL(string: DotBot.login)!, store: DotPage.store) { view in
                guard let out = try? await DotPage.call(DotBot.signedIn, on: view), out.contains("true") else { return false }
                go {
                    dots = try await DotBot.list { try await DotPage.shared.run($0) }
                    guard let d = dots.first else { throw BotError(.failed, "This account has no dot") }
                    var c = BotConfig(kind: .dot)
                    c.dot = d.id; c.name = d.name; c.account = d.account
                    bots.connect(c)
                }
                return true
            }
        case .muse(let request):
            NavigationStack {
                MetaLoginView(url: URL(string: request.url)!) { redirect in
                    sheet = nil
                    go {
                        defer { Task { await eraseLoginData() } }
                        try await museLogin.finish(redirect: redirect, request: request)
                        guard let login = museLogin.take() else { throw BotError(.signIn) }
                        let c = museConfig(login: login)
                        try await botLink(c)?.check()
                        bots.connect(c)
                    }
                } blocked: { sheet = nil; problem = "Meta refused this login" }
                    .ignoresSafeArea(.keyboard)
                    .navigationTitle("Log in to Meta")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil; Task { await eraseLoginData() } } } }
            }
        case .scan:
            NavigationStack {
                CodeScanner { text in if ClawCode(text) != nil { address = text; sheet = nil; start() } }
                    .ignoresSafeArea()
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { sheet = nil } } }
            }
        }
    }
}

private struct ModelList: View {
    let models: [BotModel], chosen: String, pick: (BotModel) -> Void
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss
    private var shown: [BotModel] { search.isEmpty ? models : models.filter { $0.name.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search) } }

    var body: some View {
        List(shown) { m in
            Button { pick(m); dismiss() } label: {
                HStack { Text(m.name); Spacer(); if m.id == chosen { Image(systemName: "checkmark") } }
            }
            .foregroundStyle(.primary)
        }
        .searchable(text: $search)
        .navigationTitle("Model")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CodeScanner: UIViewControllerRepresentable {
    let found: (String) -> Void
    func makeCoordinator() -> Coordinator { Coordinator(found) }
    func makeUIViewController(context: Context) -> DataScannerViewController {
        let v = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
        v.delegate = context.coordinator
        try? v.startScanning()
        return v
    }
    func updateUIViewController(_ v: DataScannerViewController, context: Context) { if !v.isScanning { try? v.startScanning() } }
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let found: (String) -> Void
        init(_ f: @escaping (String) -> Void) { found = f }
        func dataScanner(_ s: DataScannerViewController, didAdd items: [RecognizedItem], allItems: [RecognizedItem]) {
            for case .barcode(let b) in items { if let t = b.payloadStringValue { found(t) } }
        }
    }
}

extension View {
    /// Asks for what an agent may only do with your leave.
    func botApprovals(_ on: Bool = true) -> some View { modifier(BotApprovals(on: on)) }
}

private struct BotApprovals: ViewModifier {
    let on: Bool
    @ObservedObject private var bots = Bots.shared
    @State private var shown: BotApproval?
    func body(content: Content) -> some View {
        content.task(id: on ? bots.approvals.first : nil) {
            // One alert at a time, each with its own words: the last one closes before the next opens.
            shown = nil
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled, on { shown = bots.approvals.first }
        }
        .alert("\(shown.map { $0.kind.title } ?? "") wants to do this", isPresented: Binding(get: { shown != nil }, set: { if !$0 { shown = nil } }), presenting: shown) { a in
            Button("Allow once") { Task { await bots.resolve(a, allow: true) } }
            Button("Deny", role: .cancel) { Task { await bots.resolve(a, allow: false) } }
        } message: { Text($0.what) }
    }
}
