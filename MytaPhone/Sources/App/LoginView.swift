import SwiftUI
import WebKit

/// Meta's login in a private web view that keeps nothing (no cookies, no history). When Meta sends the browser to its
/// redirect address with the code, Myta takes the address instead of loading it. Port of the Mac's MetaLoginView.
struct LoginSheet: View {
    @EnvironmentObject var model: MytaModel
    let url: URL
    @State private var showInfo = false
    @State private var blocked = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if blocked {
                    LoginBlockedView {
                        Task {
                            // Meta remembers the account it refused and would send it straight back.
                            await eraseLoginData()
                            blocked = false
                        }
                    }
                } else {
                    MetaLoginView(url: url) { model.finishLogin($0) } blocked: { blocked = true }
                        // The web page moves itself above the keyboard; SwiftUI doing it too makes scrolling jump.
                        .ignoresSafeArea(.keyboard)
                }
            }
            .navigationTitle("Log in to Meta")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { model.cancelLogin() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button { showInfo = true } label: { Image(systemName: "info.circle") }
                        .popover(isPresented: $showInfo) {
                            Text("Passkeys don't work here. Use a password or an email code.")
                                .font(.myta(13))
                                .padding()
                                .presentationCompactAdaptation(.popover)
                        }
                }
            }
        }
    }
}

struct MetaLoginView: UIViewRepresentable {
    let url: URL
    let redirected: (String) -> Void
    let blocked: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(redirected, blocked) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // The normal store, so iOS offers saved passwords; Myta erases what Meta stored once the login ends.
        config.websiteDataStore = .default()
        let view = WKWebView(frame: .zero, configuration: config)
        view.scrollView.keyboardDismissMode = .interactive
        view.scrollView.contentInsetAdjustmentBehavior = .automatic
        // Meta's page treats unknown embedded browsers differently; look like Safari.
        view.customUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {}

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

        private func hand(_ url: URL) {
            guard !handed else { return }
            handed = true
            redirected(url.absoluteString)
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            if let url = action.request.url, isRedirect(url) {
                decisionHandler(.cancel)
                hand(url)
                return
            }
            decisionHandler(.allow)
        }

        /// A page that opens a new window ("Continue" in some flows): load it here instead.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url {
                if isRedirect(url) { hand(url) } else { webView.load(action.request) }
            }
            return nil
        }
    }
}

/// Forget everything Meta's login page stored: cookies, storage, cache.
@MainActor
func eraseLoginData() async {
    let store = WKWebsiteDataStore.default()
    await store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
}
