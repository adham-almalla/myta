import XCTest
@testable import Engine

/// Replays a press the way the glasses send it, and checks which words reach the bot.
final class PressTests: XCTestCase {
    private struct NullLink: PlaintextLink {
        func send(_ plaintext: Data) async throws {}
        func receive() async throws -> Data { try await Task.sleep(nanoseconds: 60_000_000_000); return Data() }
    }

    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var words: [String] = []
        var said: [String] = []
    }

    private func make(phone: String?) -> (ButtonAssistant, DataXConnection, Box) { make(phones: [phone]) }

    private func make(phones: [String?], both: Bool = false) -> (ButtonAssistant, DataXConnection, Box) {
        let box = Box()
        let queue = Box()
        let a = ButtonAssistant(log: { m in if m.hasPrefix("Said") { box.lock.withLock { box.said.append(m) } } },
                                onWords: { w in box.lock.withLock { box.words.append(w) }; return "Sent" })
        let answers = phones
        a.setTranscriber { _ in
            queue.lock.withLock {
                let i = queue.words.count
                queue.words.append("")
                return answers[min(i, answers.count - 1)]
            }
        }
        a.setBothVersions { both }
        a.continueWindow = 0.6
        let mux = DataXConnection(link: NullLink(), registry: ChannelRegistry())
        a.attachForTesting(mux)
        return (a, mux, box)
    }

    private func msg(_ type: Int, _ payload: Data) -> DataXMessage {
        DataXMessage(info: MessageInfo(flags: HeaderFlags(), length: payload.count, channelId: 1, serviceId: SVC_ASSISTANT, messageType: type), payload: payload)
    }

    private func heard(_ interaction: String, _ words: String) -> Data {
        let inner = ThriftWriter().str(1, words).done()
        let mid = ThriftWriter().struct(1, inner).done()
        return netEvent(EV_FULFILLMENT_REQUEST, ThriftWriter().str(1, interaction).struct(2, mid).done())
    }

    private func heard(_ interaction: String, _ words: String, intent: String) -> Data {
        let inner = ThriftWriter().str(1, words).done()
        let mid = ThriftWriter().struct(1, inner).done()
        return netEvent(EV_FULFILLMENT_REQUEST, ThriftWriter().str(1, interaction).struct(2, mid).str(23, intent).done())
    }

    /// ev59 with the glasses' own words for what they did.
    private func closed(_ interaction: String, did words: String) -> Data {
        let log = ThriftWriter().str(3, words).done()
        return netEvent(EV_MWA_VOICE_INTERACTION_CLOSE_REQUEST, ThriftWriter().str(1, interaction).struct(2, log).done())
    }

    private func press(_ a: ButtonAssistant, _ mux: DataXConnection, _ steps: [DataXMessage]) async throws {
        for m in steps { try await a.respond(message: m, connection: mux) }
    }

    private let open = Wire.fieldBytes(1, Data("s1".utf8)) + Wire.fieldBytes(2, Data("i1".utf8))

    private func waitFor(_ box: Box, _ seconds: Double = 3) async {
        let until = Date().addingTimeInterval(seconds)
        while box.lock.withLock({ box.said.isEmpty }) && Date() < until { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    /// The glasses' early guess comes mid-press, the full words after the microphone closes: the full words win.
    func testGlassesFinalWordsWinOverEarlyGuess() async throws {
        let (a, mux, box) = make(phone: "")
        try await press(a, mux, [msg(MT_STREAM_HEADER, open), msg(MT_NET_EVENT, heard("i1", "i received my")), msg(MT_STREAM_END, Data())])
        try await Task.sleep(nanoseconds: 300_000_000)
        try await press(a, mux, [msg(MT_NET_EVENT, heard("i1", "i received my brake lines"))])
        await waitFor(box)
        XCTAssertEqual(box.words, ["i received my brake lines"])
    }

    /// Phone hearing off (nil): same, the glasses' full words.
    func testGlassesModeWaitsForFullWords() async throws {
        let (a, mux, box) = make(phone: nil)
        try await press(a, mux, [msg(MT_STREAM_HEADER, open), msg(MT_NET_EVENT, heard("i1", "remind me")), msg(MT_STREAM_END, Data())])
        try await Task.sleep(nanoseconds: 300_000_000)
        try await press(a, mux, [msg(MT_NET_EVENT, heard("i1", "remind me to call nour"))])
        await waitFor(box)
        XCTAssertEqual(box.words, ["remind me to call nour"])
    }

    /// The phone heard words: they're used, whatever the glasses guessed.
    func testPhoneWordsWin() async throws {
        let (a, mux, box) = make(phone: "Remind me to call Nour.")
        // Half a second of empty 20 ms Opus frames, each behind the glasses' 4-byte prefix.
        var audio = Data()
        for _ in 0..<25 { audio += Data([0, 0, 0, 5, 0, 0, 0, 0, 0x48]) }
        try await press(a, mux, [msg(MT_STREAM_HEADER, open), msg(MT_STREAM_AUDIO, audio),
                                 msg(MT_NET_EVENT, heard("i1", "remind me")), msg(MT_STREAM_END, Data())])
        await waitFor(box)
        XCTAssertEqual(box.words, ["Remind me to call Nour."])
    }

    /// Nobody heard anything and the glasses closed the press: answer at once, don't wait 8 seconds.
    func testGlassesGaveUpAnswersQuickly() async throws {
        let (a, mux, box) = make(phone: "")
        let started = Date()
        try await press(a, mux, [msg(MT_STREAM_HEADER, open), msg(MT_STREAM_END, Data()),
                                 msg(MT_NET_EVENT, netEvent(EV_MWA_VOICE_INTERACTION_CLOSE_REQUEST, ThriftWriter().str(1, "i1").done()))])
        await waitFor(box)
        XCTAssertTrue(box.words.isEmpty)
        XCTAssertEqual(box.said, ["Said \"I didn't catch that.\""])
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    /// "Hey Meta, take a photo": the glasses do it themselves (ev55), so nothing goes to the bot and Myta stays quiet.
    func testGlassesOwnCommandIsLeftAlone() async throws {
        let (a, mux, box) = make(phone: "Take a photo.")
        var audio = Data()
        for _ in 0..<25 { audio += Data([0, 0, 0, 5, 0, 0, 0, 0, 0x48]) }
        let action = netEvent(EV_ACTION_FULFILLMENT_REQUEST, ThriftWriter().struct(1, ThriftWriter().str(1, "a1").done()).done())
        try await press(a, mux, [msg(MT_STREAM_HEADER, open), msg(MT_STREAM_AUDIO, audio), msg(MT_STREAM_END, Data()), msg(MT_NET_EVENT, action)])
        await waitFor(box, 1.5)
        XCTAssertTrue(box.words.isEmpty)
        XCTAssertTrue(box.said.isEmpty)
    }

    private func audio(seconds: Double) -> Data {
        var d = Data()
        for _ in 0..<Int(seconds * 50) { d += Data([0, 0, 0, 5, 0, 0, 0, 0, 0x48]) }
        return d
    }

    private func open(_ i: String) -> Data { Wire.fieldBytes(1, Data("s\(i)".utf8)) + Wire.fieldBytes(2, Data(i.utf8)) }

    private func waitWords(_ box: Box, _ n: Int, _ seconds: Double = 4) async {
        let until = Date().addingTimeInterval(seconds)
        while box.lock.withLock({ box.words.count < n }) && Date() < until { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    /// Cut at the glasses' 20 s limit: "Go on", then the next press's words join the first.
    func testLimitCutJoinsNextPress() async throws {
        let (a, mux, box) = make(phones: ["By the way I ordered the X2D and", "remind me twice a day."])
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 20)), msg(MT_STREAM_END, Data())])
        await waitFor(box)
        XCTAssertEqual(box.said, ["Said \"Go on\""])
        XCTAssertTrue(box.words.isEmpty)
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p2")), msg(MT_STREAM_AUDIO, audio(seconds: 2)), msg(MT_STREAM_END, Data())])
        await waitWords(box, 1)
        XCTAssertEqual(box.words, ["By the way I ordered the X2D and remind me twice a day."])
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(box.words.count, 1, "the timer must not send it again")
    }

    /// Cut mid-sentence by a pause ("within"), and no second press: sent on its own once the window passes.
    func testUnfinishedSendsAfterWindow() async throws {
        let (a, mux, box) = make(phones: ["If it isn't shipped within"])
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 3)), msg(MT_STREAM_END, Data())])
        await waitFor(box)
        XCTAssertEqual(box.said, ["Said \"Go on\""])
        await waitWords(box, 1)
        XCTAssertEqual(box.words, ["If it isn't shipped within"])
    }

    /// A finished sentence, even without a full stop, is sent at once.
    func testFinishedSentenceSendsNow() async throws {
        let (a, mux, box) = make(phones: ["Because my hands are freezing"])
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 3)), msg(MT_STREAM_END, Data())])
        await waitFor(box)
        XCTAssertEqual(box.said, ["Said \"Sent\""])
        XCTAssertEqual(box.words, ["Because my hands are freezing"])
    }

    /// Both versions on: the glasses' words are added when they differ, and left out when they match.
    func testBothVersions() async throws {
        let (a, mux, box) = make(phones: ["Sorry, I'm not uh delivered before my flight.", "How much money are the AI videos making?"], both: true)
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 3)), msg(MT_STREAM_END, Data()),
                                 msg(MT_NET_EVENT, heard("p1", "sorry i meant delivered before my flight"))])
        await waitWords(box, 1)
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p2")), msg(MT_STREAM_AUDIO, audio(seconds: 3)), msg(MT_STREAM_END, Data()),
                                 msg(MT_NET_EVENT, heard("p2", "how much money are the ai videos making"))])
        await waitWords(box, 2)
        XCTAssertEqual(box.words, ["Sorry, I'm not uh delivered before my flight.\n(glasses heard: sorry i meant delivered before my flight)",
                                   "How much money are the AI videos making?"])
    }

    /// Both versions off (the default): only the phone's words.
    func testBothVersionsOff() async throws {
        let (a, mux, box) = make(phones: ["Sorry, I'm not uh delivered before my flight."])
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 3)), msg(MT_STREAM_END, Data()),
                                 msg(MT_NET_EVENT, heard("p1", "sorry i meant delivered before my flight"))])
        await waitWords(box, 1)
        XCTAssertEqual(box.words, ["Sorry, I'm not uh delivered before my flight."])
    }

    /// Nothing follows "Go on": the message goes out with no press left to answer, so its reply isn't dropped.
    func testReplyWithNoPressLeftIsPassedOn() async throws {
        let (a, mux, box) = make(phone: nil)
        let missed = Box()
        a.setUnheard { r in missed.lock.withLock { missed.words.append(r) } }
        try await press(a, mux, [msg(MT_STREAM_HEADER, open), msg(MT_STREAM_END, Data()), msg(MT_NET_EVENT, heard("i1", "remind me to"))])
        let until = Date().addingTimeInterval(6)
        while missed.lock.withLock({ missed.words.isEmpty }), Date() < until { try? await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(box.said, ["Said \"Go on\""])
        XCTAssertEqual(box.words, ["remind me to"])
        XCTAssertEqual(missed.words, ["Sent"])
    }

    /// After "Go on", a "Hey Meta, take a photo" the glasses do themselves still lets the waiting message go out.
    func testGlassesCommandAfterGoOnSendsWaitingMessage() async throws {
        let (a, mux, box) = make(phones: ["Remind me to call", "Take a photo."])
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 3)), msg(MT_STREAM_END, Data())])
        await waitFor(box)
        let action = netEvent(EV_ACTION_FULFILLMENT_REQUEST, ThriftWriter().struct(1, ThriftWriter().str(1, "a1").done()).done())
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p2")), msg(MT_STREAM_AUDIO, audio(seconds: 1)), msg(MT_STREAM_END, Data()), msg(MT_NET_EVENT, action)])
        await waitWords(box, 1)
        XCTAssertEqual(box.words, ["Remind me to call"])
    }

    func testLooksCut() {
        XCTAssertTrue(ButtonAssistant.looksCut("so I can like uh", seconds: 5))
        XCTAssertTrue(ButtonAssistant.looksCut("If it isn't shipped within", seconds: 5))
        XCTAssertTrue(ButtonAssistant.looksCut("Anything at all.", seconds: 20))
        XCTAssertFalse(ButtonAssistant.looksCut("Because my hands are freezing", seconds: 7))
        XCTAssertFalse(ButtonAssistant.looksCut("how much money are the ai videos making", seconds: 3))
        XCTAssertFalse(ButtonAssistant.looksCut("Is that what you want to?", seconds: 3))
    }

    /// "Hey Meta, take a photo": the glasses close the turn with their own words before the mic ends. Nothing to the bot.
    func testHeyMetaPhotoNotSent() async throws {
        let (a, mux, box) = make(phones: ["Hela Hi Mata Take a photo"])
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 3)),
                                 msg(MT_NET_EVENT, closed("p1", did: "hey meta take a photo")), msg(MT_STREAM_END, Data())])
        try await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertEqual(box.words, [])
        XCTAssertEqual(box.said, [])
    }

    /// "Play music": the close comes just after the mic ends, while the phone is still listening. Nothing to the bot.
    func testHeyMetaMusicNotSent() async throws {
        let (a, mux, box) = make(phones: ["Camera, play music"])
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 3)), msg(MT_STREAM_END, Data())])
        try await Task.sleep(nanoseconds: 150_000_000)
        try await press(a, mux, [msg(MT_NET_EVENT, closed("p1", did: "hey meta play music"))])
        try await Task.sleep(nanoseconds: 2_000_000_000)
        XCTAssertEqual(box.words, [])
    }

    /// "Hey Meta, call Nico": the glasses ask the phone to call. Not sent to the bot; the name goes to the call handler.
    func testHeyMetaCallNotSent() async throws {
        let (a, mux, box) = make(phones: ["Hey Maro called Nico"])
        let asked = NSLockedBox<[String]>([])
        a.setCallHandler { names, _, _ in asked.mutate { $0 = names }; return "Tap your phone to call Nico." }
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 3)), msg(MT_STREAM_END, Data()),
                                 msg(MT_NET_EVENT, heard("p1", "hey meta call nico", intent: "IN:CREATE_CALL"))])
        await waitFor(box)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(box.words, [])
        XCTAssertTrue(asked.value.contains("nico"))
        XCTAssertEqual(box.said, ["Said \"Tap your phone to call Nico.\""])
    }

    /// A question asked with "Hey Meta" still goes to the bot, without the wake word.
    func testHeyMetaQuestionSent() async throws {
        let (a, mux, box) = make(phones: ["Hey Meta, what's the weather in Dubai?"])
        try await press(a, mux, [msg(MT_STREAM_HEADER, open("p1")), msg(MT_STREAM_AUDIO, audio(seconds: 3)), msg(MT_STREAM_END, Data()),
                                 msg(MT_NET_EVENT, heard("p1", "hey meta what's the weather in dubai", intent: "IN:GET_WEATHER"))])
        await waitWords(box, 1)
        XCTAssertEqual(box.words, ["What's the weather in Dubai?"])
    }

    func testWakeWord() {
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("Hey Meta, what's up"), "What's up")
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("Meta stock fell"), "Meta stock fell")
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("hey there meta"), "hey there meta")
        XCTAssertTrue(ButtonAssistant.wakeWordOnly("Hey Meta."))
        XCTAssertFalse(ButtonAssistant.wakeWordOnly("Hey Meta, call mum"))
        XCTAssertTrue(ButtonAssistant.isGlassesCommand("IN:CREATE_CALL"))
        XCTAssertTrue(ButtonAssistant.isGlassesCommand("IN:PLAY_MUSIC"))
        XCTAssertTrue(ButtonAssistant.isGlassesCommand("IN:TAKE_PHOTO"))
        XCTAssertFalse(ButtonAssistant.isGlassesCommand("IN:GET_WEATHER"))
        XCTAssertFalse(ButtonAssistant.isGlassesCommand("IN:CREATE_REMINDER"))
        XCTAssertFalse(ButtonAssistant.isGlassesCommand(""))
    }
}

final class WakePhraseTests: XCTestCase {
    override func tearDown() { ButtonAssistant.customPhrase.withLock { $0 = nil } }

    func testOwnPhraseLeftOut() {
        ButtonAssistant.customPhrase.withLock { $0 = "Hey Ltl" }
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("Hey Ltl, what's up"), "What's up")
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("hey little what's the weather"), "What's the weather")
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("Hi Lytle. Remind me at 5"), "Remind me at 5")
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("How little did we pay"), "How little did we pay")
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("Little by little"), "Little by little")
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("Hey littleton is far"), "Hey littleton is far")
        XCTAssertTrue(ButtonAssistant.wakeWordOnly("Hey little."))
        // Hey Meta still works beside it.
        XCTAssertEqual(ButtonAssistant.withoutWakeWord("Hey Meta, what's up"), "What's up")
    }

    func testSpeechCut() {
        var s = [Float](repeating: 0.001, count: 16000)
        for i in 6000..<9000 { s[i] = sin(Float(i) * 0.3) * 0.3 }
        let pcm = speechOf(s)!
        XCTAssertLessThan(pcm.count, 16000 * 2)
        XCTAssertGreaterThan(pcm.count, 3000 * 2)
        XCTAssertNil(speechOf([Float](repeating: 0.001, count: 16000)))
    }

    private struct NullLink: PlaintextLink {
        func send(_ plaintext: Data) async throws {}
        func receive() async throws -> Data { try await Task.sleep(nanoseconds: 60_000_000_000); return Data() }
    }

    /// The glasses' answer to the phrase and its three recordings reaches the screen.
    func testEnrolAnswer() async throws {
        let a = ButtonAssistant(log: { _ in }, onWords: { _ in "Sent" })
        let mux = DataXConnection(link: NullLink(), registry: ChannelRegistry())
        a.attachForTesting(mux)
        let answer = Task { await a.wakeEnroll("Hey Ltl", clips: [Data(count: 9000), Data(count: 9000), Data(count: 9000)]) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let body = ThriftWriter().bool(1, true).str(2, "").str(3, "hey ltl").str(4, "hey little").done()
        let ev = netEvent(EV_WAKE_RESULT, body)
        try await a.respond(message: DataXMessage(info: MessageInfo(flags: HeaderFlags(), length: ev.count, channelId: 1, serviceId: SVC_ASSISTANT, messageType: MT_NET_EVENT), payload: ev), connection: mux)
        let r = await answer.value
        XCTAssertEqual(r?.success, true)
        XCTAssertEqual(r?.wakeword, "hey ltl")
    }

    /// A recording ends when the glasses end their stream after audio, not at the empty end that opens it.
    func testRecordingEnds() async throws {
        let a = ButtonAssistant(log: { _ in }, onWords: { _ in "Sent" })
        let mux = DataXConnection(link: NullLink(), registry: ChannelRegistry())
        a.attachForTesting(mux)
        let started = Date()
        let rec = Task { await a.wakeRecord(seconds: 3) }
        func send(_ type: Int, _ p: Data) async throws {
            try await a.respond(message: DataXMessage(info: MessageInfo(flags: HeaderFlags(), length: p.count, channelId: 1, serviceId: SVC_ASSISTANT, messageType: type), payload: p), connection: mux)
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        try await send(MT_ENROLL_END, Data())
        var chunk = Data()
        for _ in 0..<20 { chunk += Data([0, 0, 0, 5, 0, 0, 0, 0, 0x48]) }
        try await send(MT_ENROLL_DATA, chunk)
        try await send(MT_ENROLL_END, Data())
        _ = await rec.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 2.5)
    }
}
