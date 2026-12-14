import AVFoundation
import UIKit

/// Keeps Myta running in the background so the glasses' button always gets an answer.
///
/// iOS pauses Myta a few seconds after it goes to the background, and the glasses' microphone stream doesn't wake it,
/// so presses stalled ("Meta AI not responding") or sent minutes late. Two layers:
/// - `hold(_:)`: background time for one press (iOS often gives only a few seconds when woken by Bluetooth).
/// - Always ready: plays silence, mixed with other audio, while the glasses are connected. iOS doesn't pause an app
///   that is playing audio, so every press is answered at once. Calls and Siri stop it; it starts again after.
@MainActor
enum StayAwake {
    private static var task: UIBackgroundTaskIdentifier = .invalid
    private static var timer: Task<Void, Never>?

    nonisolated static func hold(_ seconds: Double) {
        Task { @MainActor in
            if task == .invalid {
                task = UIApplication.shared.beginBackgroundTask(withName: "press") { MainActor.assumeIsolated { release() } }
            }
            timer?.cancel()
            timer = Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                if !Task.isCancelled { release() }
            }
        }
    }

    nonisolated static func done() { Task { @MainActor in release() } }

    private static func release() {
        timer?.cancel(); timer = nil
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }

    // MARK: Always ready (silent audio)

    static let settingKey = "alwaysReady"
    static var enabled: Bool {
        UserDefaults.standard.object(forKey: settingKey) as? Bool ?? true
    }

    /// Silence is playing, so iOS keeps Myta running.
    private(set) static var awake = false
    private static var engine: AVAudioEngine?
    private static var wanted = false
    private static var stopTask: Task<Void, Never>?
    private static var observing = false

    /// The glasses connected (or Myta opened with them connected): start keeping Myta awake.
    nonisolated static func glassesConnected() {
        Task { @MainActor in
            stopTask?.cancel(); stopTask = nil
            wanted = true
            start()
            // Awake for good: load the phone's speech model now, not on the first press.
            if awake, PhoneHearing.shared.mode == .phone { PhoneHearing.shared.prepare() }
        }
    }

    /// The glasses went away: stop after a while (they often drop for a moment), so no battery is spent without them.
    nonisolated static func glassesGone() {
        Task { @MainActor in
            stopTask?.cancel()
            stopTask = Task {
                try? await Task.sleep(nanoseconds: 120_000_000_000)
                guard !Task.isCancelled else { return }
                wanted = false
                stop(reason: "glasses away")
            }
        }
    }

    /// The setting changed, or the AI bot was connected or disconnected.
    static func settingChanged() {
        if enabled, GrokBot.shared.enabled { if wanted { start() } } else { stop(reason: "turned off") }
    }

    private static func start() {
        observe()
        guard enabled, wanted, GrokBot.shared.enabled else { return }
        if let e = engine, e.isRunning { return }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let e = engine ?? AVAudioEngine()
            if engine == nil {
                let format = AVAudioFormat(standardFormatWithSampleRate: 8000, channels: 1)!
                let silence = AVAudioSourceNode(format: format) { isSilence, _, frames, buffers in
                    for b in UnsafeMutableAudioBufferListPointer(buffers) {
                        if let d = b.mData { memset(d, 0, Int(b.mDataByteSize)) }
                    }
                    isSilence.pointee = true
                    return noErr
                }
                e.attach(silence)
                e.connect(silence, to: e.mainMixerNode, format: format)
                e.mainMixerNode.outputVolume = 0
                engine = e
            }
            e.prepare()
            try e.start()
            if !awake { assistantLog("Always ready on") }
            awake = true
        } catch {
            awake = false
            assistantLog("Couldn't stay awake: \(error.localizedDescription)")
        }
    }

    private static func stop(reason: String) {
        guard engine != nil else { return }
        engine?.stop()
        engine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        if awake { assistantLog("Always ready off (\(reason))") }
        awake = false
    }

    private static func observe() {
        guard !observing else { return }
        observing = true
        let nc = NotificationCenter.default
        // A call or Siri stopped the audio: start again once it's over.
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { n in
            let type = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            MainActor.assumeIsolated {
                if type == .began { awake = false } else { restartSoon() }
            }
        }
        nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { engine = nil; awake = false; restartSoon() }
        }
        // Headphones or the glasses' audio came or went: the engine stops itself.
        nc.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { restartSoon() }
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { restartSoon() }
        }
    }

    private static func restartSoon() {
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if wanted, enabled, !(engine?.isRunning ?? false) { start() }
        }
    }
}
