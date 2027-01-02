import Engine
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
        /// The bot it was said to; none is Grok Bot.
        var kind: BotKind?
        init(text: String, kind: BotKind? = nil) { self.text = text; self.kind = kind }
    }

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Outbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()
    private var flushing = false, recovered = false
    private var asking = Set<BotKind>()
    /// Whether the phone has a network, as last heard.
    nonisolated(unsafe) private(set) static var online = true
    private var monitor: NWPathMonitor?

    /// Nothing waits for Grok Bot.
    var isEmpty: Bool { !notes().contains { ($0.kind ?? .grokBot) == .grokBot } }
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
            Outbox.online = path.status == .satisfied
            if path.status == .satisfied { Task { await Outbox.shared.flush() } }
        }
        m.start(queue: DispatchQueue(label: "outbox.network"))
        monitor = m
    }

    /// Send what waits. Each bot's notes go oldest first, and no bot waits for another.
    func flush() async {
        if !recovered {
            recovered = true
            for url in files("asking") {
                if let note = read(url) { await Bots.shared.interrupted(note) }
                try? FileManager.default.removeItem(at: url)
            }
        }
        for kind in Set(notes().compactMap { $0.kind }) where kind != .grokBot && !asking.contains(kind) {
            asking.insert(kind)
            Task { await askAll(kind) }
        }
        await flushGrok()
    }

    /// Questions for a bot that answers, which can take minutes. One that was asked is never asked twice.
    private func askAll(_ kind: BotKind) async {
        defer { asking.remove(kind) }
        while let note = notes().first(where: { $0.kind == kind }) {
            let busy = dir.appendingPathComponent("\(note.id).asking")
            guard (try? FileManager.default.moveItem(at: file(note.id), to: busy)) != nil else { return }
            StayAwake.hold(170)
            let went = await Bots.shared.deliver(note)
            StayAwake.hold(3)
            if went == .later || went == .signedOut || went == .noBot { try? FileManager.default.moveItem(at: busy, to: file(note.id)); return }
            try? FileManager.default.removeItem(at: busy)
            report(0)
        }
    }

    private func flushGrok() async {
        guard !flushing, !isEmpty else { return }
        flushing = true
        defer { flushing = false }
        StayAwake.hold(60)
        defer { StayAwake.hold(3) }
        var sent = 0
        for note in notes() where (note.kind ?? .grokBot) == .grokBot {
            let went = await GrokBot.deliver(note)
            guard went == .sent || went == .refused else { break }
            try? FileManager.default.removeItem(at: file(note.id))
            if went == .sent { sent += 1 }
        }
        report(sent)
    }

    private func report(_ sent: Int) {
        let left = count
        if sent > 0 { assistantLog(sent == 1 ? "Sent 1 saved note" : "Sent \(sent) saved notes") }
        Task { @MainActor in AssistantStatus.shared.waiting = left }
    }

    private func read(_ url: URL) -> Note? { (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode(Note.self, from: $0) } }

    /// The notes waiting, oldest first; a file that can't be read goes.
    private func notes() -> [Note] {
        files().compactMap { url in
            if let n = read(url) { return n }
            try? FileManager.default.removeItem(at: url)
            return nil
        }
    }

    private func file(_ id: String) -> URL { dir.appendingPathComponent("\(id).json") }

    /// Oldest first, by when they were saved.
    private func files(_ kind: String = "json") -> [URL] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.creationDateKey])) ?? []
        return urls.filter { $0.pathExtension == kind }.sorted {
            let a = (try? $0.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? .distantPast
            return a < b
        }
    }
}
