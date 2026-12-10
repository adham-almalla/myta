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
                Text("Restore ownership")
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(.white)
                Text("The .mytakey file comes from the Myta Mac app (Ownership button \u{2192} Back up ownership\u{2026}).")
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
                    }
                }
            } else {
                Button {
                    showPicker = true
                } label: {
                    Text("Restore ownership\u{2026}")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: 240)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(Color.mytaAccent)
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
}
