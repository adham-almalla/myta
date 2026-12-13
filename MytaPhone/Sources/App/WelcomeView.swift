import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let mytakey = UTType(exportedAs: "com.myta.mytakey", conformingTo: .json)
}

struct WelcomeView: View {
    @EnvironmentObject var model: MytaModel
    @State private var showPicker = false

    var body: some View {
        VStack(spacing: 24) {
            HStack {
                MytaLogo().frame(height: 36)
                Spacer()
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)

            Spacer()

            Image(systemName: "eyeglasses")
                .font(.system(size: 72, weight: .medium))
                .foregroundStyle(.white)
                .shadow(color: Color.notDoneRed.opacity(0.6), radius: 24)

            VStack(spacing: 10) {
                Text("Welcome to Myta")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                Text("Make this iPhone the owner of your glasses.")
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.65))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            if model.phase == .working {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(model.message)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(.white)
                    if !model.detail.isEmpty {
                        Text(model.detail)
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    choice(
                        title: "New setup",
                        detail: "First time, or after a reset. Log in to Meta once; Myta forgets the login afterwards.",
                        icon: "sparkles"
                    ) { model.startNewSetup() }
                    choice(
                        title: "I have an ownership backup",
                        detail: "Already set up on a Mac. Pick your .mytakey file. No Meta login.",
                        icon: "key"
                    ) { showPicker = true }
                }
                .padding(.horizontal, 20)
            }

            if model.phase == .failed, !model.detail.isEmpty {
                Text(model.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Color.notDoneRed)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
            }

            Spacer()
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        // Full screen, not a sheet: a sheet's swipe-to-close fights the page's own scrolling.
        .fullScreenCover(isPresented: Binding(get: { model.loginURL != nil }, set: { if !$0 { model.cancelLogin() } })) {
            if let url = model.loginURL { LoginSheet(url: url).environmentObject(model) }
        }
        .fileImporter(
            isPresented: $showPicker,
            allowedContentTypes: [.mytakey, .json, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.restore(from: url)
            }
        }
    }

    private func choice(title: String, detail: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 16) {
                Image(systemName: icon)
                    .font(.system(size: 22))
                    .frame(width: 36)
                    .foregroundStyle(Color.mytaAccent)
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                    Text(detail)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.6))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.white.opacity(0.4))
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
    }
}
