import CoreML
import FluidAudio
import Foundation

/// NVIDIA Parakeet Unified 0.6B (English, with punctuation), on the phone's Neural Engine through FluidAudio.
@MainActor
final class PhoneHearing: ObservableObject {
    static let shared = PhoneHearing()

    enum Mode: String { case glasses, phone }

    @Published var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "hearingMode") }
    }
    /// Download or load in progress: 0…1, or nil when idle.
    @Published private(set) var progress: Double?
    @Published private(set) var ready = false
    @Published var problem = ""

    private var manager: UnifiedAsrManager?
    private var loading: Task<Void, Never>?

    private init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "hearingMode") ?? "") ?? .glasses
        if mode == .phone { prepare() }
    }

    /// Download (once) and load the model.
    func prepare() {
        guard manager == nil, loading == nil else { return }
        progress = 0
        problem = ""
        loading = Task {
            defer { loading = nil; progress = nil }
            // The small int8 encoder first; some chips (A16) can't load it, and take the fp16 one instead.
            let precisions: [UnifiedEncoderPrecision] = UserDefaults.standard.bool(forKey: "hearingFp16") ? [.fp16] : [.int8, .fp16]
            for precision in precisions {
                let m = UnifiedAsrManager(encoderPrecision: precision)
                do {
                    try await m.loadModels(progressHandler: { p in
                        Task { @MainActor in PhoneHearing.shared.progress = p.fractionCompleted }
                    })
                    if precision == .fp16 { UserDefaults.standard.set(true, forKey: "hearingFp16") }
                    manager = m
                    ready = true
                    return
                } catch {
                    problem = "Couldn't load the model"
                }
            }
        }
    }

    /// The words in [samples] (16 kHz mono), or nil when the phone can't hear them.
    nonisolated static func transcribe(_ samples: [Float]) async -> String? {
        guard samples.count > 1600 else { assistantLog("Too little audio to hear"); return nil }
        // Still loading (Myta was just woken by the glasses): wait for it rather than miss this note.
        if let pending = await MainActor.run(body: { shared.manager == nil ? shared.loading : nil }) {
            assistantLog("Waiting for the phone model to load")
            await pending.value
        }
        guard let m = await MainActor.run(body: { shared.mode == .phone ? shared.manager : nil }) else {
            assistantLog("Phone model isn't loaded yet; using the glasses' words")
            await MainActor.run { if shared.manager == nil { shared.prepare() } }
            return nil
        }
        do { return try await m.transcribe(samples) } catch { assistantLog("Phone hearing failed: \(error)"); return nil }
    }
}

/// The phone's transcription, for the assistant.
let hearOnPhone: @Sendable ([Float]) async -> String? = { samples in
    await PhoneHearing.transcribe(samples)
}
