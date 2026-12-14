import Foundation
import Network
import UIKit

/// Notes said into the glasses that haven't reached the bot yet (no internet, signed out). Kept on disk, sent in
/// order as soon as the phone is online again, even if that's days later.
actor Outbox {
    static let shared = Outbox()

    struct Note: Codable, Sendable {
        var id = UUID().uuidString.lowercased()
        var text: String
        var saidAtMs = Int64(Date().timeIntervalSince1970 * 1000)
        init(text: String) { self.text = text }
    }

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private var flushing = false
    private var monitor: NWPathMonitor?

    var isEmpty: Bool { files().isEmpty }
    var count: Int { files().count }
    func contains(_ id: String) -> Bool { FileManager.default.fileExists(atPath: file(id).path) }

    func add(_ note: Note) {
        guard let data = try? JSONEncoder().encode(note) else { return }
        try? data.write(to: file(note.id), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        Task { @MainActor in AssistantStatus.shared.waiting = await Outbox.shared.count }
    }

    /// Start watching the network; whenever it comes back, send what's waiting.
    func watch() {
        guard monitor == nil else { return }
        let m = NWPathMonitor()
        m.pathUpdateHandler = { path in
            if path.status == .satisfied { Task { await Outbox.shared.flush() } }
        }
        m.start(queue: DispatchQueue(label: "outbox.network"))
        monitor = m
    }

    /// Send waiting notes oldest first; stop at the first one that can't go yet.
    func flush() async {
        guard !flushing, !files().isEmpty else { return }
        flushing = true
        defer { flushing = false }
        let bg = await MainActor.run { UIApplication.shared.beginBackgroundTask(withName: "outbox") }
        defer { Task { @MainActor in UIApplication.shared.endBackgroundTask(bg) } }
        var sent = 0
        for url in files() {
            guard let data = try? Data(contentsOf: url), let note = try? JSONDecoder().decode(Note.self, from: data) else {
                try? FileManager.default.removeItem(at: url); continue
            }
            switch await GrokBot.deliver(note) {
            case .sent:
                try? FileManager.default.removeItem(at: url); sent += 1
            case .refused:
                try? FileManager.default.removeItem(at: url)
            case .later, .signedOut, .noBot:
                break
            }
            if contains(note.id) { break }
        }
        let left = files().count
        if sent > 0 { assistantLog(sent == 1 ? "Sent 1 saved note" : "Sent \(sent) saved notes") }
        Task { @MainActor in AssistantStatus.shared.waiting = left }
    }

    private func file(_ id: String) -> URL { dir.appendingPathComponent("\(id).json") }

    /// Oldest first, by when they were saved.
    private func files() -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return urls.filter { $0.pathExtension == "json" }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return a < b
        }
    }
}
