// Myta: the Mac app for Myta glasses (Meta glasses owned by this Mac). A window and a menu bar icon over the `visor` command.
// One button imports everything over the glasses' own Wi-Fi; the glasses icon is red until it is done, then green.
import AppKit
import QuickLookThumbnailing
import SwiftUI

let home = FileManager.default.homeDirectoryForCurrentUser
/// The engine packed inside Myta.app (Contents/Resources/engine/visor); the project folder's copy while developing.
let visorCommand: URL = {
    if let packed = Bundle.main.url(forResource: "visor", withExtension: nil, subdirectory: "engine") { return packed }
    return home.appendingPathComponent("custom scripts/Myta/visor")
}()
let destination = home.appendingPathComponent("Pictures/Myta")

// Myta blue, from the logo.
let accent = Color(red: 0.33, green: 0.27, blue: 1.0)
let doneGreen = Color(red: 0.2, green: 0.8, blue: 0.4)
let notDoneRed = Color(red: 0.95, green: 0.27, blue: 0.27)

enum Phase { case idle, working, done, failed }

@MainActor
final class Model: ObservableObject {
    @Published var phase = Phase.idle
    @Published var message = "Ready"
    @Published var detail = ""
    @Published var progress: Double?
    @Published var battery: String?
    /// The chip's word while a quiet check runs ("Checking…"); nil shows the battery, or Not connected.
    @Published var glassesStatus: String?
    @Published var files: [URL] = []
    @Published var deleteAfter = UserDefaults.standard.object(forKey: "deleteAfter") as? Bool ?? true {
        didSet { UserDefaults.standard.set(deleteAfter, forKey: "deleteAfter") }
    }

    private var process: Process?
    private var toImport = 0
    private var saved = 0
    private var received = 0
    private var deleted = 0
    private var lastError: String?
    private var stopped = false
    /// What the running `visor` command is: import, check, backup or restore.
    private var job = "import"

    /// The settings sheet holds the glasses while it is open, so nothing else may connect.
    @Published var settingsOpen = false
    /// Setup on show: the first time (this Mac owns no glasses yet), or from the Ownership menu.
    @Published var showSetup = !ownsGlasses()
    var busy: Bool { phase == .working || settingsOpen }
    var light: Color { phase == .done ? doneGreen : notDoneRed }

    init() {
        try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        refreshFiles()
    }

    /// The one button: connect, bring everything new over the glasses' own Wi-Fi, and clear them if asked.
    func importAll() {
        job = "import"
        start(["import", "--softap"] + (deleteAfter ? ["--delete"] : []), "Looking for your glasses")
    }

    /// On opening: ask the glasses for their battery without taking over the window. Only the chip changes.
    func quietCheck() {
        guard process == nil, quiet == nil, !settingsOpen, ownsGlasses() else { return }
        glassesStatus = "Checking\u{2026}"
        let p = Process()
        p.executableURL = visorCommand
        p.arguments = ["status"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let reader = LineReader { line in
            Task { @MainActor in
                let l = line.trimmingCharacters(in: .whitespaces)
                if l.hasPrefix("battery ") { self.battery = String(l.dropFirst(8)) }
            }
        }
        pipe.fileHandleForReading.readabilityHandler = { reader.feed($0.availableData) }
        p.terminationHandler = { done in
            pipe.fileHandleForReading.readabilityHandler = nil
            reader.flush()
            let ok = done.terminationStatus == 0
            Task { @MainActor in
                self.quiet = nil
                self.glassesStatus = nil
                if !ok { self.battery = nil }
            }
        }
        if (try? p.run()) != nil {
            quiet = p
            // Glasses in the case or far away: give up quietly rather than say Checking… for minutes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 25) { if p.isRunning { p.terminate() } }
        } else {
            glassesStatus = nil
        }
    }
    private var quiet: Process?

    func checkBattery() {
        guard process == nil else { return }
        job = "check"
        start(["status"], "Checking your glasses")
    }

    /// Saves this Mac's ownership of the glasses (the owner key) to a file the user picks.
    func backUp(to file: URL) {
        guard process == nil else { return }
        job = "backup"
        start(["backup", file.path], "Saving ownership")
    }

    /// Takes ownership from a backup file, then finds the glasses over Bluetooth. No Meta login.
    func restore(from file: URL) {
        guard process == nil else { return }
        job = "restore"
        start(["restore", file.path], "Restoring ownership")
    }

    func stop() {
        stopped = true
        quiet?.terminate()
        process?.terminate()
    }

    func openFolder() {
        NSWorkspace.shared.open(destination)
    }

    func refreshFiles() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let found = (try? FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        files = found
            .filter { ["mp4", "mov", "heic", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
            .sorted { modified($0) > modified($1) }
    }

    private func modified(_ url: URL) -> Date {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
    }

    private func start(_ args: [String], _ first: String) {
        guard process == nil else { return }
        quiet?.terminate()
        phase = .working
        message = first
        detail = ""
        progress = nil
        toImport = 0
        saved = 0
        received = 0
        deleted = 0
        lastError = nil
        stopped = false

        let p = Process()
        p.executableURL = visorCommand
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        let reader = LineReader { line in Task { @MainActor in self.handle(line) } }
        pipe.fileHandleForReading.readabilityHandler = { reader.feed($0.availableData) }
        p.terminationHandler = { done in
            pipe.fileHandleForReading.readabilityHandler = nil
            reader.flush()
            let status = done.terminationStatus
            Task { @MainActor in self.finish(status) }
        }
        do {
            try p.run()
            process = p
        } catch {
            phase = .failed
            message = "Could not start: \(error.localizedDescription)"
        }
    }

    private func finish(_ status: Int32) {
        process = nil
        progress = nil
        refreshFiles()
        if stopped {
            phase = .idle
            message = "Stopped"
            detail = ""
        } else if status == 0 && job == "check" {
            phase = .idle
            message = "Glasses connected"
            detail = battery.map { "Battery \($0)" } ?? ""
        } else if status == 0 && job == "backup" {
            phase = .idle
            message = "Ownership saved"
            detail = "Keep that file private: whoever has it can control your glasses."
        } else if status == 0 && job == "restore" {
            phase = .idle
            message = "Ownership restored"
            detail = "This Mac now owns your glasses. Ready to import."
        } else if status == 0 {
            phase = .done
            message = saved > 0 ? "Imported \(saved) \(saved == 1 ? "file" : "files")" : "All done, nothing new"
            detail = deleted > 0 ? "Cleared \(deleted) from the glasses" : ""
        } else {
            phase = .failed
            if job == "check" { battery = nil }
            message = job == "check" ? "Not connected" : "Didn't finish"
            detail = lastError ?? "Take the glasses out of the case, keep them near the Mac and try again."
        }
    }

    private func handle(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.isEmpty { return }
        if line.hasPrefix("error:") {
            lastError = plain(String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces))
        } else if line.hasPrefix("Looking for your glasses over Bluetooth") {
            message = "Looking for your glasses"
        } else if line.hasPrefix("Did not see the glasses now") {
            detail = "Did not see the glasses just now; kept the ones this Mac knew."
        } else if line.hasPrefix("Waiting for the glasses") {
            message = "Looking for your glasses"
        } else if line.hasPrefix("Not reached yet") {
            detail = "Take them out of the case and keep them near the Mac"
        } else if line.hasPrefix("Connecting to") {
            message = "Connecting"
        } else if line.hasPrefix("battery ") {
            battery = String(line.dropFirst(8))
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
            received += 1
            message = "Copying"
            detail = "\(received) of \(max(toImport, received)) copied"
            progress = toImport > 0 ? Double(received) / Double(toImport) : nil
        } else if line.hasPrefix("Finishing ") {
            message = line.contains("steadying") ? "Steadying video" : "Finishing"
            progress = 0
        } else if line.range(of: #"^\d+% finished"#, options: .regularExpression) != nil, let pct = Double(line.prefix { $0.isNumber }) {
            progress = pct / 100
        } else if line.hasPrefix("saved ") {
            saved += 1
            message = "Saving"
            detail = "\(saved) of \(max(toImport, saved)) ready"
            progress = toImport > 0 ? Double(saved) / Double(toImport) : nil
            refreshFiles()
        } else if line.contains(" saved; "), let part = transferFraction(line) {
            progress = toImport > 0 ? (Double(received) + part) / Double(toImport) : part
        } else if line.range(of: #"^\d+% of "#, options: .regularExpression) != nil, let pct = Double(line.prefix { $0.isNumber }) {
            progress = toImport > 0 ? (Double(received) + pct / 100) / Double(toImport) : pct / 100
        } else if line.hasPrefix("Deleting ") {
            message = "Clearing the glasses"
            progress = nil
        } else if line.hasPrefix("deleted ") {
            deleted += 1
        } else if line.hasPrefix("The Wi-Fi link dropped") || line.hasPrefix("The glasses went away") {
            detail = "Connection dropped"
        }
    }

    /// The number just before [suffix], as in "3 captures on the glasses, 2 to import".
    private func number(in line: String, before suffix: String) -> Int? {
        guard line.hasSuffix(suffix) else { return nil }
        return Int(line.dropLast(suffix.count).split(separator: " ").last ?? "")
    }

    /// "1/2 saved; 71 KB of 7.1 MB at 23 KB/s": how far the file in flight is.
    private func transferFraction(_ line: String) -> Double? {
        guard let rest = line.components(separatedBy: " saved; ").last else { return nil }
        let sides = rest.components(separatedBy: " at ").first?.components(separatedBy: " of ") ?? []
        guard sides.count >= 2, let got = bytes(sides[0]), let all = bytes(sides[1].components(separatedBy: ",").first ?? ""), all > 0 else { return nil }
        return min(got / all, 1)
    }

    private func bytes(_ text: String) -> Double? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: " ")
        guard parts.count == 2, let value = Double(parts[0]) else { return nil }
        switch parts[1] {
        case "B": return value
        case "KB": return value * 1024
        case "MB": return value * 1024 * 1024
        case "GB": return value * 1024 * 1024 * 1024
        default: return nil
        }
    }

    /// The command's errors name commands; the window has buttons instead.
    private func plain(_ text: String) -> String {
        if text.contains("pairing failed") {
            return "Your Mac and glasses need pairing again. In System Settings > Bluetooth, forget Meta Glasses, then try again."
        }
        if text.hasPrefix("the glasses did not connect") {
            return "Couldn't reach your glasses. Take them out of the case, unfold them, keep them near the Mac and try again."
        }
        if text.contains("could not join") || text.contains("did not start their network") || text.contains("did not answer the Wi-Fi") {
            return "The glasses' Wi-Fi didn't connect. Try again; keep the glasses near the Mac."
        }
        if text.hasPrefix("this Mac does not own any glasses") || text.hasPrefix("no glasses set up") {
            return "This Mac doesn't own your glasses yet. Use the key button to set up or restore."
        }
        let short = text.components(separatedBy: ". See bridge.log").first ?? text
        return short.prefix(1).uppercased() + short.dropFirst()
    }
}

/// Splits a pipe's bytes into lines.
final class LineReader: @unchecked Sendable {
    private var buffer = Data()
    private let lock = NSLock()
    private let emit: (String) -> Void

    init(_ emit: @escaping (String) -> Void) { self.emit = emit }

    func feed(_ data: Data) {
        lock.lock()
        buffer.append(data)
        var lines: [String] = []
        while let end = buffer.firstIndex(of: 0x0A) {
            lines.append(String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self))
            buffer.removeSubrange(buffer.startIndex...end)
        }
        lock.unlock()
        lines.forEach(emit)
    }

    func flush() {
        lock.lock()
        let rest = String(decoding: buffer, as: UTF8.self)
        buffer.removeAll()
        lock.unlock()
        if !rest.isEmpty { emit(rest) }
    }
}

// MARK: Window

struct MainView: View {
    @EnvironmentObject var model: Model
    @State private var pulse = false
    @State private var showSettings = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Spacer(minLength: 16)
            bigButton.zIndex(-1)
            Group {
                if model.busy {
                    VStack(spacing: 6) {
                        Text(model.message)
                            .font(.myta(20, .semibold))
                            .foregroundStyle(.white)
                        if !model.settingsOpen {
                            Button("Stop") { model.stop() }
                                .buttonStyle(.plain)
                                .font(.myta(12, .medium))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                    }
                } else {
                    importButton
                }
            }
            .frame(height: 52)
            .padding(.top, 18)
            // Once a run ends, how it went shows under the Import button.
            let note = model.busy || model.phase == .idle ? model.detail : [model.message, model.detail].filter { !$0.isEmpty }.joined(separator: " · ")
            Text(note.isEmpty ? " " : note)
                .font(.myta(13))
                .foregroundStyle(.white.opacity(0.55))
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(.top, 6)
                .padding(.horizontal, 48)
            progressBar.padding(.top, 14)
            Toggle("Delete from glasses after import", isOn: $model.deleteAfter)
                .toggleStyle(.switch)
                .controlSize(.small)
                .font(.myta(12))
                .foregroundStyle(.white.opacity(0.6))
                .disabled(model.busy)
                .padding(.top, 18)
            Spacer(minLength: 20)
            gallery
        }
        // Files moved or deleted in Finder drop off the strip when the window comes back.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in model.refreshFiles() }
        .frame(minWidth: 520, minHeight: 660)
        .sheet(isPresented: $showSettings) { SettingsSheet(busy: $model.settingsOpen) }
        .background(Color.black.overlay(GrainOverlay(opacity: 0.12)))
        .preferredColorScheme(.dark)
        .onAppear { model.quietCheck() }
    }

    /// The logo, then the glasses' battery (press to check), settings and ownership as small round buttons.
    private var header: some View {
        HStack(spacing: 8) {
            MytaLogo().frame(height: 40)
            Spacer()
            Button { model.checkBattery() } label: {
                HStack(spacing: 5) {
                    if model.glassesStatus != nil {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: model.battery != nil ? batterySymbol : "antenna.radiowaves.left.and.right.slash")
                    }
                    if let status = model.glassesStatus {
                        Text(status)
                    } else if let battery = model.battery {
                        Text(battery).monospacedDigit()
                    } else {
                        Text("Not connected")
                    }
                }
                .font(.myta(13, .medium))
                .padding(.horizontal, 11)
                .frame(height: 30)
                .background(.white.opacity(0.08), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.white.opacity(0.8))
            .disabled(model.busy)
            .help("Check the glasses")
            .accessibilityLabel("Check glasses")
            Button { showSettings = true } label: { roundIcon("gearshape") }
                .buttonStyle(.plain)
                .disabled(model.busy)
                .help("Glasses settings")
                .accessibilityLabel("Settings")
            Menu {
                Button("Set up glasses") { model.showSetup = true }
                Button("Restore ownership…") { restore() }
                Button("Back up ownership…") { backUp() }
            } label: {
                roundIcon("key.fill")
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(model.busy)
            .help("Ownership")
            .accessibilityLabel("Ownership")
        }
        .padding(.leading, 24)
        .padding(.trailing, 18)
        // Under the window's own close buttons (the title bar is hidden).
        .padding(.top, 34)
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
            .font(.myta(13, .medium))
            .foregroundStyle(.white.opacity(0.8))
            .frame(width: 30, height: 30)
            .background(.white.opacity(0.08), in: Circle())
            .contentShape(Circle())
    }

    /// Apple's Liquid Glass button, tinted red or green like the glow.
    @ViewBuilder private var importButton: some View {
        let button = Button { model.importAll() } label: {
            Text("Import")
                .font(.myta(17, .semibold))
                .frame(width: 150)
        }
        .buttonBorderShape(.capsule)
        .controlSize(.extraLarge)
        .tint(model.light)
        .keyboardShortcut(.defaultAction)
        .help("Bring everything new from your glasses (Return)")
        if #available(macOS 26, *) {
            button.buttonStyle(.glassProminent)
        } else {
            button.buttonStyle(.borderedProminent)
        }
    }

    private var bigButton: some View {
        Button {
            if !model.busy { model.importAll() }
        } label: {
            ZStack {
                // The iPhone's look: a grainy colour glow, red until done then green, under the glasses as liquid glass.
                GrainGlow(palette: model.phase == .done ? GrainGlow.fresh : GrainGlow.ember,
                          busy: model.busy || model.glassesStatus != nil)
                    .frame(width: 400, height: 330)
                    .allowsHitTesting(false)
                GlassGlassesMark()
                    .frame(width: 200)
                if model.phase == .done {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.myta(30, .semibold))
                        .foregroundStyle(.white, doneGreen)
                        .offset(y: 82)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(height: 200)
            .contentShape(Rectangle())
            .animation(.easeInOut(duration: 0.35), value: model.phase)
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .help(model.busy ? "Working…" : "Import everything new from your glasses")
        .onAppear {
            withAnimation(.easeOut(duration: 1.4).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    @ViewBuilder private var progressBar: some View {
        if let progress = model.progress {
            ProgressView(value: progress)
                .tint(model.light)
                .frame(width: 280)
        } else if model.busy {
            ProgressView().controlSize(.small)
        } else {
            Color.clear.frame(height: 6)
        }
    }

    private func backUp() {
        let panel = NSSavePanel()
        panel.title = "Back up ownership"
        panel.message = "This file lets any Mac use your glasses without a Meta login. Keep it private, like a password."
        panel.nameFieldStringValue = "Myta Ownership.mytakey"
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.backUp(to: url)
    }

    private func restore() {
        let panel = NSOpenPanel()
        panel.title = "Restore ownership"
        panel.message = "Pick your Myta ownership backup. Keep the glasses out of the case and near this Mac."
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.restore(from: url)
    }

    private var gallery: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Imported").font(.myta(13, .semibold)).foregroundStyle(.white.opacity(0.7))
                Text("\(model.files.count)").font(.myta(13)).foregroundStyle(.white.opacity(0.35)).monospacedDigit()
                Spacer()
                Button { model.openFolder() } label: {
                    Label("Show in Finder", systemImage: "folder")
                }
                .buttonStyle(.plain)
                .font(.myta(12, .medium))
                .foregroundStyle(.white.opacity(0.6))
                .help(destination.path)
            }
            if model.files.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "photo.on.rectangle.angled").font(.myta(22)).foregroundStyle(.white.opacity(0.25))
                    Text("Your photos and videos show up here").font(.myta(12)).foregroundStyle(.white.opacity(0.35))
                }
                .frame(maxWidth: .infinity, minHeight: 120)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 10) {
                        ForEach(model.files, id: \.self) { Thumb(url: $0) }
                    }
                }
                .frame(height: 120)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(Color.white.opacity(0.05))
        .overlay(alignment: .top) { Color.white.opacity(0.08).frame(height: 1) }
    }
}

struct Thumb: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Group {
                if let image {
                    Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                } else {
                    Color.white.opacity(0.08)
                }
            }
            .frame(width: 90, height: 120)
            .clipped()
            if ["mp4", "mov"].contains(url.pathExtension.lowercased()) {
                Image(systemName: "play.fill").font(.myta(11)).foregroundStyle(.white).padding(6)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .onTapGesture { NSWorkspace.shared.open(url) }
        .help(url.lastPathComponent)
        .task(id: url) {
            let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 180, height: 240), scale: 2, representationTypes: .thumbnail)
            if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
                image = rep.nsImage
            }
        }
    }
}

/// The Myta logo with "GLASSES" under it, white on dark (brand/myta-logo-dark.png in the app's resources).
struct MytaLogo: View {
    var body: some View {
        if let image = NSImage(named: "myta-logo-dark") {
            Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        } else {
            Text("myta").font(.myta(22, .bold)).foregroundStyle(.white)
        }
    }
}

// MARK: Settings

struct SettingOption: Decodable, Hashable { let value: String; let label: String }

struct SettingItem: Decodable, Identifiable {
    let key: String
    let label: String
    let note: String?
    let group: String
    let pending: Bool
    let kept: Bool
    let type: String
    let on: Bool?
    let value: StringOrNumber?
    let options: [SettingOption]?
    let min: Double?
    let max: Double?
    let step: Double?
    let unit: String?
    var id: String { key }
}

/// Choices come as text, ranges as numbers.
enum StringOrNumber: Decodable {
    case text(String), number(Double)
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) { self = .number(d) } else { self = .text(try c.decode(String.self)) }
    }
    var text: String { if case .text(let t) = self { return t }; if case .number(let d) = self { return String(d) }; return "" }
    var number: Double { if case .number(let d) = self { return d }; return Double(text) ?? 0 }
}

struct SettingsSnapshot: Decodable { let reading: Bool; let problem: String; let items: [SettingItem] }

/// Runs `visor settings` while the sheet is open: its `@settings` lines are the list, and changes go to its stdin.
@MainActor
final class GlassesSettingsModel: ObservableObject {
    @Published var items: [SettingItem] = []
    @Published var status = "Connecting to your glasses…"
    @Published var loaded = false
    @Published var failed = false
    private var process: Process?
    private var input: FileHandle?

    func start() {
        guard process == nil else { return }
        let p = Process()
        p.executableURL = visorCommand
        p.arguments = ["settings"]
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = inp
        let reader = LineReader { line in Task { @MainActor in self.handle(line) } }
        out.fileHandleForReading.readabilityHandler = { reader.feed($0.availableData) }
        p.terminationHandler = { done in
            out.fileHandleForReading.readabilityHandler = nil
            let ok = done.terminationStatus == 0
            Task { @MainActor in
                self.process = nil
                if !self.loaded || !ok {
                    self.failed = true
                    self.status = "Could not reach your glasses. Take them out of the case and try again."
                }
            }
        }
        do {
            try p.run()
            process = p
            input = inp.fileHandleForWriting
        } catch {
            failed = true
            status = "Could not start: \(error.localizedDescription)"
        }
    }

    func stop() {
        try? input?.close()
        input = nil
        let p = process
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if p?.isRunning == true { p?.terminate() } }
    }

    func send(_ line: String) {
        input?.write((line + "\n").data(using: .utf8)!)
    }

    private func handle(_ line: String) {
        if line.hasPrefix("@settings "), let data = line.dropFirst(10).data(using: .utf8),
           let snapshot = try? JSONDecoder().decode(SettingsSnapshot.self, from: data) {
            items = snapshot.items
            loaded = true
            status = snapshot.problem.isEmpty ? "" : snapshot.problem
        } else if line.hasPrefix("error:") {
            status = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        } else if !loaded, line.contains("link: ready") {
            status = "Reading settings…"
        }
    }
}

struct SettingsSheet: View {
    @Binding var busy: Bool
    @StateObject private var settings = GlassesSettingsModel()
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    private var groups: [(String, [SettingItem])] {
        let shown = search.isEmpty ? settings.items : settings.items.filter { $0.label.localizedCaseInsensitiveContains(search) || $0.group.localizedCaseInsensitiveContains(search) }
        var order: [String] = []
        var byGroup: [String: [SettingItem]] = [:]
        for item in shown {
            if byGroup[item.group] == nil { order.append(item.group) }
            byGroup[item.group, default: []].append(item)
        }
        return order.map { ($0, byGroup[$0]!) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Settings").font(.myta(17, .semibold))
                Spacer()
                if settings.loaded { TextField("Search", text: $search).textFieldStyle(.roundedBorder).frame(width: 180) }
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(16)
            Divider()
            if !settings.loaded {
                VStack(spacing: 14) {
                    if !settings.failed { ProgressView() }
                    Text(settings.status).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(30)
            } else {
                Form {
                    ForEach(groups, id: \.0) { group, items in
                        Section(group) {
                            ForEach(items) { SettingRow(item: $0, send: settings.send) }
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .frame(width: 560, height: 640)
        .preferredColorScheme(.dark)
        .onAppear { busy = true; settings.start() }
        .onDisappear { settings.stop(); busy = false }
    }
}

/// A few setting notes come from the engine's source, written for developers; say them plainly.
func plain(_ note: String?) -> String? {
    guard var note, !note.isEmpty else { return nil }
    note = note.replacingOccurrences(of: "Nothing on the glasses acts on this switch; it is stored and synced only.", with: "Has no effect on these glasses.")
    note = note.replacingOccurrences(of: "Stored and synced only. Nothing on the glasses reads it.", with: "Has no effect on these glasses.")
    note = note.replacingOccurrences(of: "Android's bold text: it adds this much to every font weight (Settings.Secure.FONT_WEIGHT_ADJUSTMENT).", with: "Makes text on the glasses bolder.")
    note = note.components(separatedBy: ". ").filter { !$0.contains("Java") }.joined(separator: ". ")
    note = note.trimmingCharacters(in: .whitespaces)
    if !note.isEmpty && !note.hasSuffix(".") { note += "." }
    return note.isEmpty ? nil : note
}

struct SettingRow: View {
    let item: SettingItem
    let send: (String) -> Void
    @State private var slider: Double = 0
    @State private var choice: String = ""

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.label)
                if let note = plain(item.note) { Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer(minLength: 12)
            if item.pending { ProgressView().controlSize(.small) }
            if item.kept { Image(systemName: "exclamationmark.triangle").foregroundStyle(.yellow).help("The glasses kept their old value") }
            control
        }
    }

    @ViewBuilder private var control: some View {
        switch item.type {
        case "toggle":
            Toggle("", isOn: Binding(get: { item.on ?? false }, set: { send("toggle \(item.key) \($0 ? "on" : "off")") }))
                .labelsHidden().toggleStyle(.switch)
        case "choice":
            let options = item.options ?? []
            let current = item.value?.text ?? ""
            Picker("", selection: Binding(get: { current }, set: { send("set \(item.key) \($0)") })) {
                if !options.contains(where: { $0.value == current }) { Text("Default").tag(current) }
                ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
            }
            .labelsHidden()
            .frame(maxWidth: 220)
        case "range":
            HStack {
                Slider(value: $slider, in: (item.min ?? 0)...(item.max ?? 100), step: item.step ?? 1) { editing in
                    if !editing { send("set \(item.key) \(clean(slider))") }
                }
                .frame(width: 150)
                Text(clean(slider) + (item.unit.map { $0.isEmpty ? "" : " \($0)" } ?? "")).monospacedDigit().frame(width: 50, alignment: .trailing)
            }
            .onAppear { slider = item.value?.number ?? 0 }
            .onChange(of: item.value?.number) { _, v in slider = v ?? slider }
        default:
            EmptyView()
        }
    }

    private func clean(_ v: Double) -> String { v == v.rounded() ? String(Int(v)) : String(format: "%.1f", v) }
}

// MARK: Menu bar

struct MenuContent: View {
    @EnvironmentObject var model: Model
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(model.message)
        if !model.detail.isEmpty { Text(model.detail) }
        Divider()
        Button("Import everything") { model.importAll() }.disabled(model.busy)
        Button("Open folder") { model.openFolder() }
        Button("Open Myta") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Quit Myta") { NSApp.terminate(nil) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: Model?
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { model?.stop() }
    }
}

/// Setup until this Mac owns glasses, then the main window.
struct RootView: View {
    @EnvironmentObject var model: Model

    var body: some View {
        if model.showSetup {
            SetupView(finish: {
                model.showSetup = !ownsGlasses()
                model.message = "Ready"
                model.detail = ""
            }, canClose: ownsGlasses())
        } else {
            MainView()
        }
    }
}

/// Root content runs up under the hidden title bar; each screen leaves room for the window buttons itself.
struct FullWindow: ViewModifier {
    func body(content: Content) -> some View { content.ignoresSafeArea(.container, edges: .top) }
}

@main
struct MytaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = Model()

    var body: some Scene {
        Window("Myta", id: "main") {
            RootView()
                .modifier(FullWindow())
                .environmentObject(model)
                .onAppear { delegate.model = model }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 540, height: 720)

        MenuBarExtra {
            MenuContent().environmentObject(model)
        } label: {
            Image(nsImage: glassesIcon(model.phase == .done ? NSColor(doneGreen) : NSColor(notDoneRed)))
        }
    }
}
