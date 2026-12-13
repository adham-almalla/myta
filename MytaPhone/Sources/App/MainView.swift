import AVFoundation
import SwiftUI
import UIKit

struct MainView: View {
    @EnvironmentObject var model: MytaModel
    @State private var pulse = false
    @State private var showSettings = false
    @State private var showRestorePicker = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 16)
            bigButton
            Group {
                if model.busy {
                    VStack(spacing: 6) {
                        Text(model.message)
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                        if !model.settingsOpen {
                            Button("Stop") { model.stop() }
                                .buttonStyle(.plain)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(.white.opacity(0.55))
                        }
                    }
                } else {
                    importButton
                }
            }
            .frame(height: 54)
            .padding(.top, 18)

            let note = (model.busy || model.phase == .idle)
                ? model.detail
                : [model.message, model.detail].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
            Text(note.isEmpty ? " " : note)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.top, 6)
                .padding(.horizontal, 32)

            progressBar.padding(.top, 14)

            Toggle("Delete from glasses after import", isOn: $model.deleteAfter)
                .tint(Color.mytaAccent)
                .font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.7))
                .disabled(model.busy)
                .padding(.horizontal, 40)
                .padding(.top, 18)

            Spacer(minLength: 20)
            gallery
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onAppear { model.quietCheck() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.quietCheck() } else if phase == .background { model.cancelQuietCheck() }
        }
        .onChange(of: showSettings) { _, open in if open { model.cancelQuietCheck() } }
        .sheet(isPresented: $showSettings) {
            SettingsSheet(store: model.store, busy: $model.settingsOpen)
        }
        .fileImporter(
            isPresented: $showRestorePicker,
            allowedContentTypes: [.mytakey, .json, .item],
            allowsMultipleSelection: false
        ) { result in
            if case .success(let urls) = result, let url = urls.first {
                model.restore(from: url)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            MytaLogo().frame(height: 36)
            Spacer()
            Button { model.checkBattery() } label: {
                HStack(spacing: 5) {
                    if model.glassesStatus == "Checking\u{2026}" {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: model.glassesStatus == nil ? batterySymbol : "antenna.radiowaves.left.and.right.slash")
                    }
                    if let status = model.glassesStatus {
                        Text(status)
                    } else if let battery = model.battery {
                        Text(battery).monospacedDigit()
                    }
                }
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 11)
                .frame(height: 32)
                .background(.white.opacity(0.08), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.85))
            .disabled(model.busy)
            .accessibilityLabel("Check glasses")

            Button { showSettings = true } label: { roundIcon("gearshape") }
                .buttonStyle(.plain)
                .disabled(model.busy)
                .accessibilityLabel("Settings")

            Menu {
                Button("Restore ownership\u{2026}") { showRestorePicker = true }
            } label: {
                roundIcon("key.fill")
            }
            .disabled(model.busy)
            .accessibilityLabel("Ownership")
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
    }

    private var batterySymbol: String {
        guard let level = model.battery.flatMap({ Int($0.filter(\.isNumber)) }) else { return "battery.75percent" }
        switch level {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }

    private func roundIcon(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 32, height: 32)
            .background(.white.opacity(0.08), in: Circle())
    }

    private var importButton: some View {
        Button { model.importAll() } label: {
            Text("Import")
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 160, height: 48)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .tint(model.light)
    }

    private var bigButton: some View {
        Button {
            if !model.busy { model.importAll() }
        } label: {
            ZStack {
                if let glasses = UIImage(named: "glasses"), let halo = UIImage(named: "glasses-halo") {
                    let width: CGFloat = 240
                    Image(uiImage: halo)
                        .resizable()
                        .renderingMode(.template)
                        .scaledToFit()
                        .frame(width: width)
                        .foregroundStyle(model.light)
                        .opacity(model.phase == .working && pulse ? 0.4 : 1)
                    Image(uiImage: glasses)
                        .resizable()
                        .scaledToFit()
                        .frame(width: width)
                } else {
                    Circle()
                        .fill(model.light.opacity(model.phase == .working && pulse ? 0.18 : 0.35))
                        .frame(width: 170, height: 170)
                        .blur(radius: 26)
                    Image(systemName: "eyeglasses")
                        .font(.system(size: 76, weight: .medium))
                        .foregroundStyle(.white)
                }
                if model.phase == .done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(.white, Color.doneGreen)
                        .offset(y: 78)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(height: 190)
            .animation(.easeInOut(duration: 0.35), value: model.phase)
        }
        .buttonStyle(.plain)
        .onAppear {
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }

    @ViewBuilder private var progressBar: some View {
        if let progress = model.progress {
            ProgressView(value: progress)
                .tint(model.light)
                .frame(width: 260)
        } else if model.busy {
            ProgressView().controlSize(.small)
        } else {
            Color.clear.frame(height: 6)
        }
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Imported")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Text("\(model.files.count)")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.4))
                    .monospacedDigit()
                Spacer()
            }
            if model.files.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 22))
                        .foregroundStyle(.white.opacity(0.25))
                    Text("Your photos and videos show up here")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.35))
                }
                .frame(maxWidth: .infinity, minHeight: 110)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(model.files, id: \.self) { Thumb(url: $0) }
                    }
                }
                .frame(height: 110)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .background(Color.white.opacity(0.05))
        .overlay(alignment: .top) { Color.white.opacity(0.08).frame(height: 1) }
    }
}

struct Thumb: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.white.opacity(0.08)
                }
            }
            .frame(width: 84, height: 110)
            .clipped()
            if ["mp4", "mov"].contains(url.pathExtension.lowercased()) {
                Image(systemName: "play.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.white)
                    .padding(6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: url) {
            image = await loadThumb(url)
        }
    }

    private func loadThumb(_ url: URL) async -> UIImage? {
        if ["mp4", "mov"].contains(url.pathExtension.lowercased()) {
            let asset = AVURLAsset(url: url)
            let gen = AVAssetImageGenerator(asset: asset)
            gen.appliesPreferredTrackTransform = true
            if let cg = try? await gen.image(at: .zero).image {
                return UIImage(cgImage: cg)
            }
            return nil
        }
        return UIImage(contentsOfFile: url.path)
    }
}

struct MytaLogo: View {
    var body: some View {
        if let image = UIImage(named: "myta-logo-dark") {
            Image(uiImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        } else {
            Text("myta").font(.system(size: 22, weight: .bold)).foregroundStyle(.white)
        }
    }
}
