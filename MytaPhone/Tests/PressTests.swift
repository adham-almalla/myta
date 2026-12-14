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

    private func make(phone: String?) -> (ButtonAssistant, DataXConnection, Box) {
        let box = Box()
        let a = ButtonAssistant(log: { m in if m.hasPrefix("Said") { box.lock.withLock { box.said.append(m) } } },
                                onWords: { w in box.lock.withLock { box.words.append(w) }; return "Sent" })
        a.setTranscriber { _ in phone }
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
}
