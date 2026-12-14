import CoreML
import FluidAudio
import Foundation
import UIKit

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
        // Only load while Myta is open: the model is big, and holding it in the background gets Myta closed by
        // iOS, which then can't answer the glasses. In the background it loads when a press starts.
        if mode == .phone, UIApplication.shared.applicationState == .active { prepare() }
        NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if PhoneHearing.shared.mode == .phone { PhoneHearing.shared.prepare() } }
        }
        NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PhoneHearing.shared.unloadSoon() }
        }
        // Low on memory in the background: let the model go rather than have iOS close Myta.
        NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PhoneHearing.shared.unloadSoon(after: 0, evenIfAwake: true) }
        }
    }

    private var busy = 0
    private var unloadTask: Task<Void, Never>?

    /// A press started: get the model ready while the user is still talking.
    nonisolated static func warm() {
        Task { @MainActor in
            shared.unloadTask?.cancel()
            if shared.mode == .phone { shared.prepare() }
        }
    }

    /// In the background, let the model go once it's idle (kept while Always ready holds Myta awake).
    func unloadSoon(after seconds: Double = 20, evenIfAwake: Bool = false) {
        unloadTask?.cancel()
        unloadTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, busy == 0, loading == nil, evenIfAwake || !StayAwake.awake,
                  UIApplication.shared.applicationState == .background, let m = manager else { return }
            manager = nil
            ready = false
            await m.cleanup()
        }
    }

    /// Download (once) and load the model.
    func prepare() {
        guard manager == nil, loading == nil else { return }
        progress = 0
        problem = ""
        let started = Date()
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
                    if UIApplication.shared.applicationState != .active {
                        assistantLog("Phone model loaded in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                        if !StayAwake.awake { unloadSoon() }
                    }
                    return
                } catch {
                    problem = "Couldn't load the model"
                }
            }
        }
    }

    /// The words in [samples] (16 kHz mono): "" when there are none, nil when phone hearing is off or failed
    /// (the glasses' words are used then).
    nonisolated static func transcribe(_ samples: [Float]) async -> String? {
        guard await MainActor.run(body: { shared.mode == .phone }) else { return nil }
        guard samples.count > 1600 else { assistantLog("Too little audio to hear"); return "" }
        // Not loaded (Myta is in the background): load now and wait rather than miss this note.
        await MainActor.run { shared.busy += 1; shared.unloadTask?.cancel(); if shared.mode == .phone { shared.prepare() } }
        defer { Task { @MainActor in shared.busy -= 1; if UIApplication.shared.applicationState == .background { shared.unloadSoon() } } }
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
