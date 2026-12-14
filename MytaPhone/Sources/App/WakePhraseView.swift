import Engine
import SwiftUI

/// Your own wake phrase, learned by the glasses themselves: type it, say it three times, and they wake on it
/// like "Hey Meta". What you say after it goes to your bot.
struct WakePhraseView: View {
    static let key = "wakePhrase"
    @ObservedObject var model: GlassesSettingsModel
    @AppStorage(WakePhraseView.key) private var enrolled = ""
    @State private var phrase = "Hey Ltl"
    @State private var step = Step.phrase
    @State private var clips: [Data] = []
    @State private var session: String?
    @State private var missed = false
    @State private var confirmRemove = false
    @Environment(\.dismiss) private var dismiss

    enum Step: Equatable { case phrase, take(Int), recording(Int), learning, done(String), failed(String) }

    private var assistant: ButtonAssistant { MytaModel.shared.buttonAssistant() }

    var body: some View {
        Form {
            switch step {
            case .phrase:
                Section {
                    TextField("Phrase", text: $phrase)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                } footer: {
                    Text("Two or three syllables that sound unlike everyday words work best.")
                }
                Section {
                    Button("Start") { Task { await begin() } }
                        .disabled(phrase.trimmingCharacters(in: .whitespaces).count < 4)
                }
                if !enrolled.isEmpty {
                    Section {
                        Button("Remove “\(enrolled)”", role: .destructive) { confirmRemove = true }
                    }
                }
            case .take(let n), .recording(let n):
                Section {
                    LabeledContent("Say “\(phrase)”", value: "\(n + 1) of 3")
                    if missed { Text("Didn't hear it. Try again, a little louder.").foregroundStyle(.secondary) }
                    Button {
                        Task { await record(n) }
                    } label: {
                        HStack {
                            Text(step == .recording(n) ? "Listening…" : "Record")
                            Spacer()
                            if step == .recording(n) { ProgressView() }
                        }
                    }
                    .disabled(step == .recording(n))
                }
            case .learning:
                Section {
                    HStack { Text("The glasses are learning it…"); Spacer(); ProgressView() }
                }
            case .done(let name):
                Section {
                    Label("Say “\(name)” to talk to your bot", systemImage: "checkmark.circle.fill")
                    Button("Done") { dismiss() }
                }
            case .failed(let why):
                Section {
                    Text(why)
                    Button("Try again") { step = .phrase }
                }
            }
        }
        .navigationTitle("Wake phrase")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if !enrolled.isEmpty { phrase = enrolled } }
        .onDisappear {
            if session != nil { assistantLog("Wake phrase: screen closed before the glasses answered") }
            close()
        }
        .confirmationDialog("Remove the wake phrase from your glasses?", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { Task { await remove() } }
        }
    }

    private func begin() async {
        let text = phrase.trimmingCharacters(in: .whitespaces)
        phrase = text
        clips = []
        missed = false
        guard let id = await assistant.wakeBegin(text) else {
            step = .failed("Your glasses aren't connected, or your AI bot isn't set up.")
            return
        }
        session = id
        step = .take(0)
    }

    private func record(_ n: Int) async {
        step = .recording(n)
        // Under a quarter second is no phrase.
        guard let clip = await assistant.wakeRecord(), clip.count >= 8_000 else {
            assistantLog("Wake phrase: take \(n + 1) not usable, asked again")
            missed = true
            step = .take(n)
            return
        }
        missed = false
        clips.append(clip)
        assistantLog("Wake phrase: take \(clips.count) of 3 kept")
        if clips.count < 3 { step = .take(clips.count); return }
        step = .learning
        let result = await assistant.wakeEnroll(phrase, clips: clips)
        if result == nil { assistantLog("Wake phrase: no answer from the glasses") }
        close()
        if let result, result.success {
            let name = result.wakeword.isEmpty ? phrase : result.wakeword
            enrolled = name
            assistant.setCustomPhrase(name)
            // The glasses wake on their own phrase only with it switched on; newer firmware also wants Muse on.
            model.set("custom_wake_word_enabled", value: "true")
            model.set("hatch_enabled", value: "true")
            step = .done(name)
        } else {
            step = .failed(result.map { $0.error.isEmpty ? "The glasses didn't take it. Try a different phrase." : $0.error }
                           ?? "The glasses didn't answer. Try again.")
        }
    }

    private func remove() async {
        guard await assistant.wakeClear() else {
            step = .failed("Your glasses aren't connected.")
            return
        }
        model.set("custom_wake_word_enabled", value: "false")
        enrolled = ""
        assistant.setCustomPhrase(nil)
        phrase = "Hey Ltl"
    }

    /// An enrolment left open keeps the glasses from waking on "Hey Meta": always close it.
    private func close() {
        guard let id = session else { return }
        session = nil
        Task { await assistant.wakeEnd(id) }
    }
}
