import Foundation

/// The last thing the button assistant did, shown in the AI bot settings so a press can be followed.
@MainActor
final class AssistantStatus: ObservableObject {
    static let shared = AssistantStatus()
    @Published var line = ""
    @Published var at: Date?
    /// Notes saved on the phone, waiting for internet or a sign-in.
    @Published var waiting = 0
}

let assistantLog: @Sendable (String) -> Void = { message in
    print("Assistant: \(message)")
    Task { @MainActor in
        AssistantStatus.shared.line = message
        AssistantStatus.shared.at = Date()
    }
}

let sendToBot: @Sendable (String) async -> String = { words in
    let result = await GrokBot.send(words)
    assistantLog(result == "Sent" ? "Sent to your bot" : result)
    return result
}
