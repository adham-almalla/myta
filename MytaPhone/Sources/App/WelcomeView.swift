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
                if model.ownsGlasses, model.phase != .working {
                    Button { model.showWelcome = false } label: {
                        Image(systemName: "xmark")
                            .font(.myta(15, .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 32, height: 32)
                            .background(.white.opacity(0.08), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 16)

            Spacer()

            GlassesMark()
                .frame(width: 200)

            Text("Welcome to Myta")
                .font(.myta(26, .bold))
                .foregroundStyle(.white)

            if model.phase == .working {
                VStack(spacing: 10) {
                    ProgressView()
                    Text(model.message)
                        .font(.myta(15, .medium))
                        .foregroundStyle(.white)
                    if !model.detail.isEmpty {
                        Text(model.detail)
                            .font(.myta(13))
                            .foregroundStyle(.white.opacity(0.6))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                }
            } else {
                VStack(spacing: 12) {
                    choice(title: "New setup", icon: "sparkles") { model.startNewSetup() }
                    choice(title: "Restore from backup", icon: "key") { showPicker = true }
                    Button("Try without glasses") { model.startDemo() }
                        .buttonStyle(.plain)
                        .font(.myta(15, .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .padding(.top, 8)
                }
                .padding(.horizontal, 20)
            }

            if model.phase == .failed, !model.detail.isEmpty {
                Text(model.detail)
                    .font(.myta(13))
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
}
