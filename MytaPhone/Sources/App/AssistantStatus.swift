import Foundation

/// The last thing the button assistant did, shown in the AI bot settings so a press can be followed.
@MainActor
final class AssistantStatus: ObservableObject {
    static let shared = AssistantStatus()
    @Published var line = ""
    @Published var at: Date?
    /// Notes saved on the phone, waiting for internet or a sign-in.
    @Published var waiting = 0
    /// Everything the button did, newest last, kept across launches so it can be shared.
    @Published private(set) var lines: [String] = []

    private let file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("button-log.txt")

    init() {
        lines = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    }

    func add(_ message: String) {
        // The status row shows what happened to the press, not the glasses' chatter.
        if !["Glasses sent", "Glasses event", "Wake signal", "BLE"].contains(where: message.hasPrefix) {
            line = message
            at = Date()
        }
        lines.append("\(Date().formatted(.iso8601)) \(message)")
        if lines.count > 1500 { lines.removeFirst(lines.count - 1500) }
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    var logText: String { lines.joined(separator: "\n") }
}

let assistantLog: @Sendable (String) -> Void = { message in
    print("Assistant: \(message)")
    Task { @MainActor in AssistantStatus.shared.add(message) }
}

let sendToBot: @Sendable (String) async -> String = { words in
    StayAwake.hold(25)
    let result = await Bots.shared.ask(words)
    if result == "Sent" { assistantLog("Sent to your bot") }
    // Time for the glasses to say it, or for an answer still on its way.
    StayAwake.hold(await Bots.shared.late > 0 ? 170 : 3)
    return result
}
