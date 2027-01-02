import CoreML
import FluidAudio
import Foundation
import UIKit

/// Hearing on the phone: Telegram's TinyASR, small and in many languages, or NVIDIA's Parakeet Unified 0.6B, big and English
/// only but with fewer mistakes, on the Neural Engine through FluidAudio.
@MainActor
final class PhoneHearing: ObservableObject {
    static let shared = PhoneHearing()

    enum Mode: String { case glasses, phone, english }

    @Published var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "hearingMode") }
    }
    /// What TinyASR listens for: it hears one language at a time.
    @Published var language: String {
        didSet { UserDefaults.standard.set(language, forKey: "hearingLanguage") }
    }
    /// Download or load in progress: 0…1, or nil when idle.
    @Published private(set) var progress: Double?
    @Published private(set) var ready = false
    @Published var problem = ""

    private enum Ear { case tiny(TinyEar, SpeechPack), parakeet(UnifiedAsrManager) }
    private var ear: Ear?
    /// Whether what's loaded is what the settings ask for.
    private var fits: Bool {
        switch ear {
        case .tiny(_, let pack): return mode == .phone && pack.languages.contains(language)
        case .parakeet: return mode == .english
        case nil: return false
        }
    }
    private var loading: Task<Void, Never>?

    private init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "hearingMode") ?? "") ?? .glasses
        // Until there was a choice, hearing on the phone was English only.
        let usual = UserDefaults.standard.string(forKey: "hearingMode") == "phone" ? "en" : SpeechPack.usual
        let spoken = UserDefaults.standard.string(forKey: "hearingLanguage") ?? usual
        language = spoken
        UserDefaults.standard.set(spoken, forKey: "hearingLanguage")
        // Only load while Myta is open: the model is big, and holding it in the background gets Myta closed by
        // iOS, which then can't answer the glasses. In the background it loads when a press starts.
        if mode != .glasses, UIApplication.shared.applicationState == .active { prepare() }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if PhoneHearing.shared.mode != .glasses { PhoneHearing.shared.prepare() } }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PhoneHearing.shared.unloadSoon() }
        }
        // Low on memory in the background: let the model go rather than have iOS close Myta.
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PhoneHearing.shared.unloadSoon(after: 0) }
        }
    }

    private var busy = 0
    private var unloadTask: Task<Void, Never>?

    /// A press started: get the model ready while the user is still talking.
    nonisolated static func warm() {
        Task { @MainActor in
            shared.unloadTask?.cancel()
            shared.prepare()
        }
    }

    /// In the background, let the model go once it's idle.
    func unloadSoon(after seconds: Double = 20) {
        unloadTask?.cancel()
        unloadTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, busy == 0, loading == nil,
                  UIApplication.shared.applicationState == .background else { return }
            await unload()
        }
    }

    private func unload() async {
        let old = ear
        ear = nil
        ready = false
        if case .parakeet(let m) = old { await m.cleanup() }
    }

    /// Download (once) and load the model the settings ask for.
    func prepare() {
        guard mode != .glasses, !fits, loading == nil else { return }
        progress = 0
        problem = ""
        let started = Date(), mode = mode, language = language
        loading = Task {
            await unload()
            do {
                ear = mode == .english ? .parakeet(try await Self.parakeet()) : try await Self.tiny(language)
                ready = true
                if self.mode == .phone { await Self.forgetParakeet() }
                if UIApplication.shared.applicationState != .active {
                    assistantLog("Phone model loaded in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                    unloadSoon()
                }
            } catch {
                problem = "Couldn't load the model"
                assistantLog("Phone model: \(error.localizedDescription)")
            }
            loading = nil
            progress = nil
            // The settings changed while this one loaded.
            if problem.isEmpty, self.mode != .glasses, !fits { prepare() }
        }
    }

    private nonisolated static func show(_ p: Double) { Task { @MainActor in if shared.loading != nil { shared.progress = p } } }

    private nonisolated static func tiny(_ language: String) async throws -> Ear {
        let pack = SpeechPack.holding(language)
        try await SpeechPack.vad.fetch { _ in }
        try await pack.fetch { show($0) }
        do { return .tiny(try TinyEar(pack), pack) } catch {
            // A file that doesn't load is downloaded again next time.
            try? FileManager.default.removeItem(at: pack.local)
            throw error
        }
    }

    private nonisolated static func parakeet() async throws -> UnifiedAsrManager {
        // The small int8 encoder first; some chips (A16) can't load it, and take the fp16 one instead.
        let precisions: [UnifiedEncoderPrecision] = UserDefaults.standard.bool(forKey: "hearingFp16") ? [.fp16] : [.int8, .fp16]
        var last: Error = URLError(.unknown)
        for precision in precisions {
            let m = UnifiedAsrManager(encoderPrecision: precision)
            do {
                try await m.loadModels(progressHandler: { show($0.fractionCompleted) })
                if precision == .fp16 { UserDefaults.standard.set(true, forKey: "hearingFp16") }
                return m
            } catch { last = error }
        }
        throw last
    }

    /// The big model takes hundreds of megabytes, so it goes once the small one works; choosing it again downloads it.
    private nonisolated static func forgetParakeet() async {
        await Task.detached {
            let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("FluidAudio")
            try? FileManager.default.removeItem(at: d)
        }.value
    }

    /// The words in [samples] (16 kHz mono): "" when there are none, nil when phone hearing is off or failed
    /// (the glasses' words are used then).
    nonisolated static func transcribe(_ samples: [Float]) async -> String? {
        guard await MainActor.run(body: { shared.mode != .glasses }) else { return nil }
        guard samples.count > 1600 else { assistantLog("Too little audio to hear"); return "" }
        // Not loaded (Myta is in the background): load now and wait rather than miss this note.
        await MainActor.run { shared.busy += 1; shared.unloadTask?.cancel(); shared.prepare() }
        defer { Task { @MainActor in shared.busy -= 1; if UIApplication.shared.applicationState == .background { shared.unloadSoon() } } }
        if await MainActor.run(body: { !shared.fits && shared.loading != nil }) {
            assistantLog("Waiting for the phone model to load")
            // A first download can take longer than the glasses wait.
            let until = Date().addingTimeInterval(6)
            while Date() < until, await MainActor.run(body: { !shared.fits && shared.loading != nil }) { try? await Task.sleep(nanoseconds: 50_000_000) }
        }
        guard let (ear, language) = await MainActor.run(body: { shared.fits ? shared.ear.map { ($0, shared.language) } : nil }) else {
            assistantLog("Phone model isn't loaded yet; using the glasses' words")
            return nil
        }
        do {
            switch ear {
            case .tiny(let t, _): return try await t.transcribe(samples, language: language)
            case .parakeet(let m): return try await m.transcribe(samples)
            }
        } catch { assistantLog("Phone hearing failed: \(error)"); return nil }
    }
}

/// The phone's transcription, for the assistant.
let hearOnPhone: @Sendable ([Float]) async -> String? = { samples in
    await PhoneHearing.transcribe(samples)
}
