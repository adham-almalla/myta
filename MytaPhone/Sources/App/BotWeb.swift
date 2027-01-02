import Engine
import SafariServices
import SwiftUI
import WebKit

private let safariAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

/// The chatgpt.com page a dot is spoken to through, kept out of sight, with a store of its own.
@MainActor
final class DotPage: NSObject, WKNavigationDelegate {
    static let shared = DotPage()
    static let storeId = UUID(uuidString: "6E0B7C5A-0F0E-4C55-9C5D-2F7B1D0A7E11")!
    static var store: WKWebsiteDataStore { WKWebsiteDataStore(forIdentifier: storeId) }
    private var view: WKWebView?
    private var loading: [CheckedContinuation<Void, Error>] = []
    private var closing: Task<Void, Never>?

    /// Runs the body of an async function on the page: the JSON of what it returned.
    func run(_ js: String) async throws -> String {
        closing?.cancel()
        defer {
            closing = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 180_000_000_000)
                if !Task.isCancelled { self?.view = nil }
            }
        }
        return try await Self.call(js, on: try await page())
    }

    static func call(_ js: String, on page: WKWebView) async throws -> String {
        // A page that never answers can't be cancelled, so whichever comes first counts.
        try await withCheckedThrowingContinuation { (k: CheckedContinuation<String, Error>) in
            var waiting: CheckedContinuation<String, Error>? = k
            func done(_ r: Result<String, Error>) { waiting?.resume(with: r); waiting = nil }
            let limit = Task { @MainActor in
                try await Task.sleep(nanoseconds: 60_000_000_000)
                done(.failure(BotError(.unreachable, "the page took too long")))
            }
            page.callAsyncJavaScript("return JSON.stringify(await (async () => { \(js)\n })());", arguments: [:], in: nil, in: .defaultClient) { r in
                limit.cancel()
                done(r.map { $0 as? String ?? "{}" })
            }
        }
    }

    private func page() async throws -> WKWebView {
        if let view, !view.isLoading { return view }
        if view == nil {
            let c = WKWebViewConfiguration()
            c.websiteDataStore = Self.store
            let v = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 800), configuration: c)
            v.customUserAgent = safariAgent
            v.navigationDelegate = self
            view = v
            v.load(URLRequest(url: URL(string: DotBot.home)!))
        }
        let limit = Task { [weak self] in
            try await Task.sleep(nanoseconds: 40_000_000_000)
            self?.loaded(.failure(BotError(.unreachable, "the page took too long")))
        }
        defer { limit.cancel() }
        try await withCheckedThrowingContinuation { loading.append($0) }
        guard let view else { throw BotError(.unreachable, "ChatGPT's page did not load") }
        return view
    }

    private func loaded(_ r: Result<Void, Error>) {
        let all = loading
        loading = []
        if case .failure = r { view = nil }
        all.forEach { $0.resume(with: r) }
    }
    func webView(_ v: WKWebView, didFinish n: WKNavigation!) { loaded(.success(())) }
    func webView(_ v: WKWebView, didFail n: WKNavigation!, withError e: Error) { loaded(.failure(e)) }
    func webView(_ v: WKWebView, didFailProvisionalNavigation n: WKNavigation!, withError e: Error) { loaded(.failure(e)) }
    func webViewWebContentProcessDidTerminate(_ v: WKWebView) { loaded(.failure(BotError(.unreachable, "the page ended"))); view = nil }

    func erase() async {
        loaded(.failure(BotError(.signIn, "disconnected")))
        await Self.store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

/// A site's own sign-in page. `look` says when it's done, asked every second and a half.
struct SiteSignIn: View {
    let title: String, url: URL, store: WKWebsiteDataStore
    let look: @MainActor (WKWebView) async -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var showInfo = false

    var body: some View {
        NavigationStack {
            SitePage(url: url, store: store, look: look) { dismiss() }
                .ignoresSafeArea(.keyboard)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) {
                        Button { showInfo = true } label: { Image(systemName: "info.circle") }
                            .popover(isPresented: $showInfo) {
                                Text("Use your email. Google and passkeys may not work here.").font(.myta(13)).padding().presentationCompactAdaptation(.popover)
                            }
                    }
                }
        }
    }
}

private struct SitePage: UIViewRepresentable {
    let url: URL, store: WKWebsiteDataStore
    let look: @MainActor (WKWebView) async -> Bool
    let done: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> WKWebView {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store
        let v = WKWebView(frame: .zero, configuration: c)
        v.customUserAgent = safariAgent
        v.uiDelegate = context.coordinator
        v.scrollView.keyboardDismissMode = .interactive
        v.load(URLRequest(url: url))
        context.coordinator.task = Task { @MainActor [weak v] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let v, !Task.isCancelled else { return }
                if await look(v) { return done() }
            }
        }
        return v
    }
    func updateUIView(_ v: WKWebView, context: Context) {}
    static func dismantleUIView(_ v: WKWebView, coordinator: Coordinator) { coordinator.task?.cancel() }

    final class Coordinator: NSObject, WKUIDelegate {
        var task: Task<Void, Never>?
        /// A page that opens a window: here instead.
        func webView(_ v: WKWebView, createWebViewWith c: WKWebViewConfiguration, for a: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if a.request.url != nil { v.load(a.request) }
            return nil
        }
    }
}

/// Safari inside Myta, for a sign-in that comes back to an address on this phone.
struct SafariPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController { SFSafariViewController(url: url) }
    func updateUIViewController(_ v: SFSafariViewController, context: Context) {}
}
