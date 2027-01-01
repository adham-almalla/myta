import SwiftUI
import WebKit

// Shared with the Mac app (mac-app/build.sh compiles this file too).

/// A Meta account made with Facebook is logged in through a second Meta page, which picks its own return address and
/// then refuses it: "Invalid Uri". Nothing Myta sends changes that, so Myta shows the way around it instead.
/// https://github.com/macedonga/visor/issues/236
enum LoginBlocked {
    static let accountsCenter = URL(string: "https://accountscenter.meta.com/")!

    static func isErrorPage(host: String?, text: String) -> Bool {
        guard let host = host?.lowercased(),
              ["meta.com", "facebook.com"].contains(where: { host == $0 || host.hasSuffix("." + $0) }) else { return false }
        let text = text.lowercased()
        return text.contains("redirect uri provided is invalid")
            || text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("invalid uri")
    }

    /// Call when a page finished loading.
    @MainActor
    static func check(_ webView: WKWebView, found: @escaping () -> Void) {
        let host = webView.url?.host
        webView.evaluateJavaScript("document.body ? document.body.innerText.slice(0, 2000) : ''") { result, _ in
            if isErrorPage(host: host, text: result as? String ?? "") { found() }
        }
    }
}

struct LoginBlockedView: View {
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Meta blocked this login")
                .font(.myta(24, .bold))
            Text("This usually happens when a Meta account was made with Facebook.")
                .font(.myta(16))
                .foregroundStyle(.white.opacity(0.6))
            VStack(alignment: .leading, spacing: 14) {
                step(1, "Add a password in Accounts Center.")
                step(2, "Try again with your email and that password.")
                step(3, "Still blocked? Remove Facebook from Accounts Center. This unlinks the two accounts.")
            }
            VStack(spacing: 12) {
                Link(destination: LoginBlocked.accountsCenter) {
                    label("Open Accounts Center", fill: .white, ink: .black)
                }
                Button(action: retry) { label("Try again", fill: .white.opacity(0.12), ink: .white) }
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: 420, alignment: .leading)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)").font(.myta(16, .bold)).foregroundStyle(.white.opacity(0.5))
                .frame(width: 12, alignment: .leading)
            Text(text).font(.myta(16)).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func label(_ text: String, fill: Color, ink: Color) -> some View {
        Text(text)
            .font(.myta(17, .semibold))
            .foregroundStyle(ink)
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(fill, in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
    }
}
