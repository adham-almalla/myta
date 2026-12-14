import UIKit

/// Asks iOS for background time while a press is under way, so Myta isn't paused between the glasses' messages
/// (the microphone stream doesn't wake a paused app on its own). Ends when the note is sent, or after `seconds`.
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
}
