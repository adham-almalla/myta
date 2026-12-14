import UIKit

/// Background time for one press: iOS often gives only a few seconds when the glasses wake Myta over Bluetooth.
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
