import Compression
import Foundation

/// svc15, the glasses' assistant. Ported from Visor's Assistant.kt, cut down to one job: take what the wearer says after
/// pressing the assistant button, hand the words to `onWords`, and have the glasses say the short reply it returns.
public let SVC_ASSISTANT = 15

public final class ButtonAssistant: Responder, @unchecked Sendable {
    /// The words heard; returns what the glasses should say ("Sent").
    private let onWords: @Sendable (String) async -> String
    private let log: @Sendable (String) -> Void
    private var unheard: @Sendable (String) async -> Void = { _ in }
    /// Called with a reply the glasses couldn't say: they went away, or their press was long over.
    public func setUnheard(_ f: @escaping @Sendable (String) async -> Void) { lock.withLock { unheard = f } }
    private func missed(_ reply: String) async { await lock.withLock { unheard }(reply) }
    /// When the microphone last closed: the glasses wait for a reply from then on.
    nonisolated(unsafe) public static var lastClosed = Date.distantPast
    /// The last press's audio (16 kHz mono), so it can be shared and listened to.
    nonisolated(unsafe) public static var lastAudio: [Float] = []
    /// The last press's packets before decoding, for sharing.
    nonisolated(unsafe) public static var lastPackets = Data()
    private let lock = NSLock()
    private var link: Link?
    /// The phone's own transcription of the glasses' microphone. Returns nil when phone hearing is off or not
    /// available (the glasses' words are used), "" when it heard nothing.
    private var transcriber: (@Sendable ([Float]) async -> String?)?

    public func setTranscriber(_ t: (@Sendable ([Float]) async -> String?)?) { lock.withLock { transcriber = t } }
    private var warmUp: (@Sendable () -> Void)?
    /// Called as the microphone opens, so the transcriber can get ready while the user talks.
    public func setWarmUp(_ w: (@Sendable () -> Void)?) { lock.withLock { warmUp = w } }
    private var bothVersions: @Sendable () -> Bool = { false }
    private var callHandler: (@Sendable (_ names: [String], _ whatsApp: Bool, _ kind: Int?) async -> String)?

    /// "Hey Meta, call Nico": the glasses hand the call to the phone. `f` gets the names it may be (the glasses'
    /// understanding first, then the words), WhatsApp or not, and the number asked for ("at work": 0, home 1,
    /// mobile 2, nil any), and returns what to say.
    public func setCallHandler(_ f: @escaping @Sendable (_ names: [String], _ whatsApp: Bool, _ kind: Int?) async -> String) {
        lock.withLock { callHandler = f }
    }
    /// Whether to add the glasses' own words when they differ from the phone's, for the bot to compare.
    public func setBothVersions(_ f: @escaping @Sendable () -> Bool) { lock.withLock { bothVersions = f } }

    /// A message the glasses cut off, waiting for the next press to carry on. One at a time, across presses.
    private struct Pending {
        var parts: [(main: String, glasses: String)]
        var deadline: Date
        var claimed = false
        let id = UUID()
    }
    private var pending: Pending?
    /// How long after "Go on" a press still carries the message on.
    var continueWindow: TimeInterval = 10
    /// The glasses stop the microphone at 20 seconds, wherever you are.
    static let glassesLimit = 19.5
    static let maxParts = 5

    public init(log: @escaping @Sendable (String) -> Void = { _ in }, onWords: @escaping @Sendable (String) async -> String) {
        self.onWords = onWords
        self.log = log
    }

    private final class Link: @unchecked Sendable {
        let mux: DataXConnection
        let lock = NSLock()
        var m0: Int?
        var s0: Int?
        var proto = 0
        var simplified = true
        var m0Answered = false
        var s0Answered = false
        var confirmed = Set<String>()
        var taken = Set<String>()
        /// The glasses' own words for the current press (ev57). They send early guesses while you're still talking
        /// ("i received my") and the full words after the microphone closes, so only the latest one counts.
        var glassesHeard: (interaction: String, words: String)?
        /// The glasses sent their words after the microphone closed: these are final.
        var glassesFinal = false
        /// The glasses closed the press without words (ev59): they heard nothing.
        var glassesGaveUp = false
        /// The glasses carried out a command themselves (ev55, "Hey Meta, take a photo"): not one for the bot.
        var glassesActed = false
        /// A request the glasses understood as one of their own commands (a call, music), not a question: (interaction, intent).
        var glassesCommand: (interaction: String, intent: String, hints: [String])?
        var segments: [String: (Int, Int, Data)] = [:]
        var mic: MicAudio?
        var closed = Set<String>()
        init(mux: DataXConnection) { self.mux = mux }
    }

    // MARK: - Bring-up

    /// Register as the glasses' assistant on this connection. Call once the link is ready, off the session loop.
    public func register(on mux: DataXConnection) async {
        let l = Link(mux: mux)
        lock.withLock { link = l }
        do {
            let client = UUID().uuidString.lowercased()
            let session = "\(nowMs())-\(UUID().uuidString.lowercased())"
            func registration(_ endpoint: String) -> Data {
                Wire.fieldBytes(1, Data(session.utf8)) + Wire.fieldBytes(2, Data(client.utf8)) +
                    Wire.fieldBytes(3, Data(endpoint.utf8)) + Wire.fieldVarint(4, 2)
            }
            let m0 = mux.openChannel(serviceId: SVC_ASSISTANT)
            l.lock.withLock { l.m0 = m0 }
            try await mux.send(m0, payload: registration("\(client)-m0"), messageType: MT_INIT_MESSAGE_REQUEST, serviceId: SVC_ASSISTANT)
            await waitFor(4) { l.lock.withLock { l.m0Answered } }
            let s0 = mux.openChannel(serviceId: SVC_ASSISTANT)
            l.lock.withLock { l.s0 = s0 }
            try await mux.send(s0, payload: registration("\(client)-s0"), messageType: MT_INIT_STREAM_REQUEST, serviceId: SVC_ASSISTANT)
            await waitFor(4) { l.lock.withLock { l.s0Answered } }

            func id() -> Data { Wire.fieldBytes(1, Data(UUID().uuidString.lowercased().utf8)) }
            let resources: [(Int, Data)] = [
                (MT_PAIRED_DEVICE_ANDROID, Wire.fieldBytes(1, Data("\(nowMs())-\(UUID().uuidString.lowercased())".utf8))),
                (MT_AIR_RESOURCES_UNAVAILABLE, id()),
                (MT_LIVE_MODE_AIR_RESOURCES_UNAVAILABLE, id()),
                (MT_DEVICE_ACTIVE, Data()),
                (MT_NUM_OF_DEVICES_PAIRED, Data("1".utf8)),
                (MT_LIVE_MODE_AIR_RESOURCES_AVAILABLE, id()),
                (MT_AIR_RESOURCES_AVAILABLE, id()),
            ]
            for (type, payload) in resources {
                try await mux.send(m0, payload: payload, messageType: type)
                try await Task.sleep(nanoseconds: 30_000_000)
            }
            try await announceSession(mux, m0)
            let (m0ok, s0ok, proto) = l.lock.withLock { (l.m0Answered, l.s0Answered, l.proto) }
            log(m0ok && s0ok ? "Ready (protocol \(proto))" : "Glasses didn't answer the button setup (message \(m0ok), stream \(s0ok))")
        } catch {
            log("Couldn't set up the button: \(error)")
        }
    }

    /// Register without holding up the session loop, which carries the answers registration waits for.
    public func registerSoon(on mux: DataXConnection) {
        Task.detached { await self.register(on: mux) }
    }

    public func forget() { lock.withLock { link = nil } }

    /// Tests: take a connection as if registration had finished.
    func attachForTesting(_ mux: DataXConnection) {
        let l = Link(mux: mux)
        l.m0 = mux.openChannel(serviceId: SVC_ASSISTANT)
        l.m0Answered = true
        lock.withLock { link = l }
    }

    private func announceSession(_ mux: DataXConnection, _ m0: Int) async throws {
        let sid = UUID().uuidString.lowercased()
        let sessionString = "\(nowMs())-\(UUID().uuidString.lowercased())"
        let open = ThriftWriter().str(1, sid).bool(2, true).bool(3, false)
            .str(4, UUID().uuidString.uppercased()).str(5, "prod.facebookvirtualassistant.com")
            .str(6, "ble").str(10, sessionString).bool(11, false).bool(13, true).bool(14, false).done()
        let stepA = ThriftWriter().str(1, sid).bool(2, false).bool(3, false).i32(4, 1).bool(7, false).done()
        let stepB = ThriftWriter().str(1, sid).bool(2, true).bool(3, false).i32(4, 2).done()
        let close = ThriftWriter().str(1, sid).i32(2, 1).i32(3, 0).done()
        for (event, body) in [(EV_MWA_INTERACTION_CREATION_SUCCESS, open), (EV_SERVER_CONNECTION_STATUS, stepA),
                              (EV_SERVER_CONNECTION_STATUS, stepB), (EV_LIVE_AI_CLIENT_RECEIVED_FIRST_FRAME, close)] {
            try await mux.send(m0, payload: netEvent(event, body), messageType: MT_NET_EVENT)
            try await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    // MARK: - Responder

    public func respond(message: DataXMessage, connection: DataXConnection) async throws {
        guard let l = lock.withLock({ link }), l.mux === connection else {
            log("Ignored assistant message \(message.info.messageType): not registered on this link")
            return
        }
        let payload = message.payload
        let type = message.info.messageType
        // Net events (1010) and audio are logged by what they carry, not one line each.
        if type != MT_STREAM_AUDIO, type != 0, type != MT_NET_EVENT, type != MT_ENROLL_DATA { log("Glasses sent \(type)") }
        switch message.info.messageType {
        case MT_INIT_MESSAGE_RESPONSE:
            var p = 0
            if payload.count > 4 { p = Int((try? Wire.parse(payload).varint(1)) ?? 0) }
            else if payload.count == 4 { p = Int(payload.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian }) }
            l.lock.withLock { l.proto = p; l.m0Answered = true }
        case MT_INIT_STREAM_RESPONSE:
            l.lock.withLock { l.s0Answered = true }
        case MT_ENVELOPE:
            guard let m0 = l.lock.withLock({ l.m0 }), let env = try? Wire.parse(payload) else { return }
            if env.has(1) { try await l.mux.send(m0, payload: Wire.fieldVarint(1, env.varint(1)), messageType: MT_ENVELOPE_ACK) }
            try await inner(l, Int(env.varint(2)), env.bytes(3))
        case MT_STREAM_HEADER:
            // The microphone opens for an interaction: {1 stream id, 2 interaction id}.
            guard let h = try? Wire.parse(payload) else { return }
            let mic = MicAudio(interaction: String(decoding: h.bytes(2), as: UTF8.self))
            log("Microphone open")
            lock.withLock { warmUp }?()
            // A press soon after "Go on" carries the cut-off message on.
            lock.withLock {
                if var p = pending, !p.claimed, Date() < p.deadline.addingTimeInterval(3) { p.claimed = true; pending = p }
            }
            l.lock.withLock { l.mic = mic; l.glassesHeard = nil; l.glassesFinal = false; l.glassesGaveUp = false; l.glassesActed = false; l.glassesCommand = nil }
            Task { await self.finishPress(l, mic) }
        case MT_STREAM_AUDIO, 0:
            l.lock.withLock { l.mic }?.hear(payload)
        case MT_STREAM_END:
            l.lock.withLock { l.mic }?.end()
        case MT_ENROLL_DATA:
            lock.withLock { take }?.hear(payload)
        case MT_ENROLL_END:
            // An empty one comes as the stream opens; only one after audio ends the recording.
            if let t = lock.withLock({ take }), t.packetCount > 0 { t.end() }
        case MT_NET_EVENT, MT_START_INTERACTION, MT_SEGMENTED_HEADER, MT_SEGMENTED_BUFFER:
            try await inner(l, message.info.messageType, payload)
        default:
            return
        }
    }

    private func inner(_ l: Link, _ type: Int, _ blob: Data) async throws {
        guard let m0 = l.lock.withLock({ l.m0 }) else { return }
        if type == MT_SEGMENTED_HEADER || type == MT_SEGMENTED_BUFFER { return try await segment(l, type, blob) }
        guard type == MT_NET_EVENT, let event = try? parseNetEvent(blob) else { return }
        let fields = (try? Thrift.loads(event.body)) ?? [:]
        // 63, 307 and 323 come every second or so during a press and say nothing new.
        if ![63, 307, 323].contains(event.id) { log("Glasses event \(event.id)") }
        switch event.id {
        case EV_WAKE_RESULT:
            let result = WakePhraseResult(success: (fields[1] as? Bool) == true, error: text(fields[2]),
                                          wakeword: text(fields[3]), transcript: text(fields[4]))
            log(result.success ? "The glasses learned \"\(result.wakeword)\"" : "The glasses refused the phrase: \(result.error)")
            let c: CheckedContinuation<WakePhraseResult?, Never>? = lock.withLock { defer { wakeAnswer = nil }; return wakeAnswer }
            c?.resume(returning: result)
        case EV_SESSION_MODE_UPDATE_RESPONSE:
            let id = text(fields[1])
            if int(fields[2]) == 2 { return } // Live AI: not ours
            // The glasses wait for this before they hand over the words.
            if !id.isEmpty, l.lock.withLock({ l.confirmed.insert(id).inserted }) {
                log("Listening")
                try await l.mux.send(m0, payload: netEvent(EV_START_OF_USER_SPEECH, ThriftWriter().str(1, id).done()), messageType: MT_NET_EVENT)
            }
        case EV_SESSION_STATE_UPDATE:
            let w = ThriftWriter()
            for f in fields.keys.sorted() { if let v = fields[f] as? Int64 { w.i32(f, Int32(truncatingIfNeeded: v)) } }
            try await l.mux.send(m0, payload: netEvent(EV_SESSION_STATE_BROADCAST, w.done()), messageType: MT_NET_EVENT)
        case EV_ACTION_FULFILLMENT_REQUEST:
            l.lock.withLock { if l.mic != nil { l.glassesActed = true } }
            let id = text(strct(fields[1])[1])
            try await l.mux.send(m0, payload: netEvent(EV_ACTION_FULFILLMENT_RESPONSE, ThriftWriter().str(1, id).bool(2, true).done()), messageType: MT_NET_EVENT)
        case EV_MWA_VOICE_INTERACTION_CLOSE_REQUEST:
            // The glasses ended a turn, maybe one they handled themselves ("volume up").
            let id = text(fields[1])
            l.lock.withLock {
                if !id.isEmpty { l.closed.insert(id) }
                if l.mic != nil, l.glassesHeard == nil { l.glassesGaveUp = true }
            }
            // Their own words for what they did ("take a photo", "play music"): that turn was theirs, not the bot's.
            let did = text(strct(fields[2])[3]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !did.isEmpty, !Self.wakeWordOnly(did) {
                log("The glasses did \"\(did)\" themselves")
                l.lock.withLock { if l.mic != nil, l.glassesHeard == nil { l.glassesActed = true } }
            }
        case EV_FULFILLMENT_REQUEST:
            let interaction = text(fields[1])
            let words = text(strct(strct(fields[2])[1])[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            l.lock.withLock { l.simplified = (fields[30] as? Bool) != false }
            // What the glasses understood it as: field 23, else the intent in 55 or in the understanding.
            let nlu = strct(fields[55]).isEmpty ? strct(strct(strct(fields[2])[2])[2]) : strct(fields[55])
            let intent = text(fields[23]).isEmpty ? text(nlu[1]) : text(fields[23])
            let woken = text(strct(fields[59])[4]).trimmingCharacters(in: .whitespaces)
            log("Glasses heard \"\(words)\"" + (intent.isEmpty ? "" : " (\(intent))") + (woken.isEmpty ? "" : ", woken by \"\(woken)\""))
            let command = Self.isGlassesCommand(intent) || Self.wakeWordOnly(words)
            // For a call, the name the glasses understood sits somewhere in their understanding.
            let hints = intent.uppercased().contains("CALL") ? allText(nlu).filter { $0 != intent } : []
            if !hints.isEmpty { log("Call details from the glasses: \(hints.prefix(8).joined(separator: " | "))") }
            if let m = l.lock.withLock({ l.mic }), !l.lock.withLock({ l.taken.contains("mic:" + m.interaction) }) {
                // A press is under way: finishPress picks the words once the microphone closes.
                l.lock.withLock {
                    l.glassesHeard = (interaction, words)
                    l.glassesCommand = command ? (interaction, intent, hints) : nil
                    if m.isEnded { l.glassesFinal = true }
                }
                return
            }
            guard !interaction.isEmpty, l.lock.withLock({ l.taken.insert(interaction).inserted }) else { return }
            if command {
                Task { await self.declineCommand(l, interaction: interaction, intent: intent, words: words, hints: hints) }
                return
            }
            let mic = l.lock.withLock { l.mic }
            mic.map { m in l.lock.withLock { _ = l.taken.insert("mic:" + m.interaction) } }
            Task { await self.handle(l, interaction: interaction, words: words, mic: mic) }
        default:
            return
        }
    }

    private func handle(_ l: Link, interaction: String, words: String, mic: MicAudio?) async {
        let reply = words.isEmpty ? "I didn't catch that." : await onWords(words)
        do { try await speak(l, interaction: interaction, transcript: words, text: reply) }
        catch { log("Couldn't answer on the glasses: \(error)"); await missed(reply) }
    }

    /// One press, once the microphone closes: the phone's words when it hears any, else the glasses' final words,
    /// else "I didn't catch that".
    private func finishPress(_ l: Link, _ mic: MicAudio) async {
        let until = Date().addingTimeInterval(60)
        while !mic.isEnded && Date() < until { try? await Task.sleep(nanoseconds: 50_000_000) }
        Self.lastClosed = Date()
        let samples = mic.samples()
        log("Microphone closed: \(mic.packetCount) packets, \(String(format: "%.1f", Double(samples.count) / 16000)) s of audio")
        if samples.isEmpty { log("Couldn't decode the audio: \(mic.problem); first packet \(mic.firstBytes)") }
        else {
            let rms = (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
            let peak = samples.reduce(0) { max($0, abs($1)) }
            log(String(format: "Audio level %.3f, peak %.2f", rms, peak))
            if !mic.problem.isEmpty { log("Decoder note: \(mic.problem)") }
        }
        ButtonAssistant.lastAudio = samples
        ButtonAssistant.lastPackets = mic.rawPackets()

        // Give a command the glasses carry out themselves a moment to show up, so it isn't also sent to the bot.
        try? await Task.sleep(nanoseconds: 300_000_000)
        if await glassesCommandDone(l, mic) { return }
        if l.lock.withLock({ l.glassesActed }) {
            l.lock.withLock { _ = l.taken.insert("mic:" + mic.interaction) }
            log("The glasses did that themselves")
            await sendClaimed()
            return
        }
        var own = ""
        if let t = lock.withLock({ transcriber }), !samples.isEmpty {
            let started = Date()
            if let heard = await t(samples) {
                own = heard.trimmingCharacters(in: .whitespacesAndNewlines)
                let ms = Int(Date().timeIntervalSince(started) * 1000)
                log(own.isEmpty ? "Phone heard nothing in \(ms) ms" : "Phone heard \"\(own)\" in \(ms) ms")
            }
        }
        // The glasses tell what they made of it as the microphone closes: wait a moment for that before sending.
        let verdict = Date().addingTimeInterval(1)
        while Date() < verdict {
            let (final, gaveUp, acted) = l.lock.withLock { (l.glassesFinal, l.glassesGaveUp, l.glassesActed) }
            if final || gaveUp || acted { break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        if l.lock.withLock({ l.glassesActed }) {
            l.lock.withLock { _ = l.taken.insert("mic:" + mic.interaction) }
            log("The glasses did that themselves")
            await sendClaimed()
            return
        }
        if await glassesCommandDone(l, mic) { return }
        let both = lock.withLock { bothVersions }()
        if own.isEmpty || both {
            // The glasses' full words come a moment after the microphone closes; an early guess may already be here.
            let wait = Date().addingTimeInterval(own.isEmpty ? 8 : 2)
            while Date() < wait {
                let (final, gaveUp) = l.lock.withLock { (l.glassesFinal, l.glassesGaveUp) }
                if final || gaveUp { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        if await glassesCommandDone(l, mic) { return }
        let g = l.lock.withLock { l.glassesHeard }
        let words = Self.withoutWakeWord(own.isEmpty ? (g?.words ?? "") : own)
        let interaction = (g?.interaction).flatMap { $0.isEmpty ? nil : $0 } ?? mic.interaction
        guard !l.lock.withLock({ l.glassesActed }), !interaction.isEmpty,
              l.lock.withLock({ l.taken.insert("mic:" + mic.interaction).inserted && l.taken.insert(interaction).inserted })
        else { return await sendClaimed() }
        l.lock.withLock { l.glassesHeard = nil; l.glassesFinal = false; l.glassesGaveUp = false }
        if own.isEmpty, !words.isEmpty { log("Using the glasses' words") }

        // Carry on a message the glasses cut off, if this press came in time.
        var parts: [(main: String, glasses: String)] = []
        let earlier: Pending? = lock.withLock {
            guard let p = pending, p.claimed else { return nil }
            pending = nil
            return p
        }
        if let earlier { parts = earlier.parts; log("Carrying on the message") }
        if !words.isEmpty { parts.append((words, g?.words ?? "")) }
        guard !parts.isEmpty else { return await handle(l, interaction: interaction, words: "", mic: nil) }

        let seconds = Double(samples.count) / 16000
        if !words.isEmpty, parts.count < Self.maxParts, Self.looksCut(words, seconds: seconds) {
            let p = Pending(parts: parts, deadline: Date().addingTimeInterval(continueWindow + 2))
            lock.withLock { pending = p }
            lock.withLock { warmUp }?() // stay awake for the next press
            log(seconds >= Self.glassesLimit ? "Cut off at the glasses' 20 s limit; press again to go on" : "Sounds unfinished; press again to go on")
            do { try await speak(l, interaction: interaction, transcript: words, text: "Go on") }
            catch { log("Couldn't answer on the glasses: \(error)") }
            Task { await self.sendIfNotCarriedOn(p.id) }
            return
        }
        let message = compose(parts, both: both)
        let reply = await onWords(message)
        do { try await speak(l, interaction: interaction, transcript: words.isEmpty ? message : words, text: reply) }
        catch { log("Couldn't answer on the glasses: \(error)"); await missed(reply) }
    }

    /// The glasses took this press as one of their own commands: answer it briefly, and don't send it to the bot.
    private func glassesCommandDone(_ l: Link, _ mic: MicAudio) async -> Bool {
        guard let c = l.lock.withLock({ l.glassesCommand }),
              l.lock.withLock({ l.taken.insert("mic:" + mic.interaction).inserted && l.taken.insert(c.interaction).inserted })
        else { return false }
        let words = l.lock.withLock { l.glassesHeard?.words ?? "" }
        l.lock.withLock { l.glassesHeard = nil; l.glassesFinal = false; l.glassesGaveUp = false; l.glassesCommand = nil }
        await sendClaimed()
        await declineCommand(l, interaction: c.interaction, intent: c.intent, words: words, hints: c.hints)
        return true
    }

    private func declineCommand(_ l: Link, interaction: String, intent: String, words: String, hints: [String] = []) async {
        if Self.wakeWordOnly(words) || intent == "IN:WAKE_WORD" { log("Just \"Hey Meta\"; nothing to send"); return }
        log("A glasses command (\(intent)); not sent to your bot")
        var reply = "I can't do that one yet."
        if intent.uppercased().contains("CALL") {
            let named = Self.calleeOf(words)
            let whatsApp = (intent + " " + words).lowercased().contains("whatsapp")
            if let handler = lock.withLock({ callHandler }) {
                reply = await handler(hints + (named.map { [$0] } ?? []), whatsApp, Self.numberKind(words))
            } else {
                reply = "Turn on Call by name in Myta first."
            }
        }
        do { try await speak(l, interaction: interaction, transcript: words, text: reply) }
        catch { log("Couldn't answer on the glasses: \(error)") }
    }

    /// "hey meta call nico on whatsapp" → "nico".
    static func calleeOf(_ words: String) -> String? {
        let w = withoutWakeWord(words).lowercased()
        guard let re = try? NSRegularExpression(pattern: "\\b(?:call|dial|ring|phone|facetime)\\s+(.+)$"),
              let m = re.firstMatch(in: w, range: NSRange(w.startIndex..., in: w)),
              let r = Range(m.range(at: 1), in: w) else { return nil }
        var name = String(w[r]).trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        // Trailing asides, longest first, until none is left: "nico at work please" → "nico".
        let tails = [" on whatsapp", " via whatsapp", " on facetime", " please", " now", " for me", " on speaker"]
            + ["his", "her", "their", "the"].flatMap { p in ["work", "home", "mobile", "cell", "office"].flatMap { k in
                [" on \(p) \(k) phone", " on \(p) \(k) number", " on \(p) \(k)"] } }
            + ["work", "home", "mobile", "cell", "office"].flatMap { k in
                [" at \(k)", " on \(k)", " on \(k) phone", " \(k) phone", " \(k) number", " \(k)"] }
        var trimmed = true
        while trimmed {
            trimmed = false
            for tail in tails.sorted(by: { $0.count > $1.count }) where name.hasSuffix(tail) && name.count > tail.count {
                name = String(name.dropLast(tail.count)).trimmingCharacters(in: .whitespaces)
                trimmed = true
                break
            }
        }
        name = name.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        return name.isEmpty ? nil : name
    }

    /// Which number was asked for: work 0, home 1, mobile 2, nil when none was.
    static func numberKind(_ words: String) -> Int? {
        let w = " " + withoutWakeWord(words).lowercased().filter { $0.isLetter || $0 == " " } + " "
        if w.contains(" work ") || w.contains(" office ") { return 0 }
        if w.contains(" home ") { return 1 }
        if w.contains(" mobile ") || w.contains(" cell ") { return 2 }
        return nil
    }

    /// Intents for the glasses' own features, not questions: calls, music and media, the camera, volume and the like.
    static func isGlassesCommand(_ intent: String) -> Bool {
        let parts = Set(intent.uppercased().replacingOccurrences(of: "IN:", with: "").split(separator: "_").map(String.init))
        return !parts.isDisjoint(with: commandWords) || ["IN:STOP", "IN:CANCEL", "IN:NEVER_MIND", "IN:NEGATE_INTENT"].contains(intent.uppercased())
    }
    static let commandWords: Set<String> = ["CALL", "CALLS", "DIAL", "MUSIC", "MEDIA", "PODCAST", "AUDIOBOOK", "TRACK", "SONG",
                                             "PLAYLIST", "RADIO", "VOLUME", "PHOTO", "PICTURE", "VIDEO", "CAPTURE", "RECORDING", "BATTERY",
                                             "FOCUS", "LIVE", "WAKE", "MUTE", "UNMUTE", "HANGUP", "ANSWER"]

    static let wakeWord = try! NSRegularExpression(
        pattern: "^\\s*(hey|hi|hay|ey|ok|okay|hello)?[\\s,]*(meta|mata|metta|matta|meda|mehta|meta's)\\b[\\s,.!?]*", options: [.caseInsensitive])
    static func wakeWordOnly(_ words: String) -> Bool {
        let t = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && withoutWakeWord(t).isEmpty && t != withoutWakeWord(t)
    }
    /// "Hey Meta, what's the weather" → "What's the weather": the wake word isn't part of the message.
    static func withoutWakeWord(_ words: String) -> String {
        if let re = customPattern(), let m = re.firstMatch(in: words, range: NSRange(words.startIndex..., in: words)) {
            let rest = (words as NSString).substring(from: m.range.upperBound)
            return rest.prefix(1).uppercased() + rest.dropFirst()
        }
        let r = NSRange(words.startIndex..., in: words)
        // Only with the greeting in front: "Meta stock fell" stays as it is.
        guard let m = wakeWord.firstMatch(in: words, range: r), m.range(at: 1).location != NSNotFound else { return words }
        let rest = (words as NSString).substring(from: m.range.upperBound)
        return rest.prefix(1).uppercased() + rest.dropFirst()
    }

    // MARK: - Your own wake phrase

    /// The glasses' own custom wake phrase enrolment, as the Meta app runs it on the device: a session (390) that keeps
    /// them from waking meanwhile, each recording asked for (394) and streamed back (6106 header, 6100 audio, 6101 end),
    /// the phrase with three recordings (386), the glasses' answer (368), and the session closed (391).
    private var take: MicAudio?
    private var wakeAnswer: CheckedContinuation<WakePhraseResult?, Never>?

    private func sendEvent(_ id: Int, _ body: Data) async -> Bool {
        guard let l = lock.withLock({ link }), let m0 = l.lock.withLock({ l.m0 }) else { return false }
        do { try await sendNetEvent(l, m0, netEvent(id, body), type: MT_NET_EVENT); return true }
        catch { log("Wake phrase: event \(id) didn't go: \(error)"); return false }
    }

    /// Opens an enrolment for `phrase`; the id closes it again. Nil without the glasses.
    public func wakeBegin(_ phrase: String) async -> String? {
        let session = UUID().uuidString.lowercased()
        return await sendEvent(390, ThriftWriter().str(1, session).str(2, phrase).done()) ? session : nil
    }

    /// One recording on the glasses' microphone, up to `seconds`, as 16 kHz 16-bit mono PCM cut to the voice.
    /// Nil when nothing came or nothing was said.
    public func wakeRecord(seconds: Double = 3) async -> Data? {
        let t = MicAudio(interaction: "enrolment", streamer: true)
        lock.withLock { take = t }
        defer { lock.withLock { take = nil } }
        let request = UUID().uuidString.lowercased()
        guard await sendEvent(394, ThriftWriter().bool(1, true).str(2, request).done()) else { return nil }
        let until = Date().addingTimeInterval(seconds)
        while !t.isEnded, Date() < until { try? await Task.sleep(nanoseconds: 50_000_000) }
        _ = await sendEvent(394, ThriftWriter().bool(1, false).str(2, request).done())
        let end = Date().addingTimeInterval(2)
        while !t.isEnded, Date() < end { try? await Task.sleep(nanoseconds: 50_000_000) }
        let samples = t.samples()
        let peak = samples.reduce(Float(0)) { max($0, abs($1)) }
        log("Wake phrase: recorded \(String(format: "%.1f", Double(samples.count) / 16000)) s in \(t.packetCount) packets, peak "
            + String(format: "%.2f", peak) + (t.problem.isEmpty ? "" : ", \(t.problem)") + ", first \(t.firstBytes)")
        guard samples.count >= 8000 else { log("Wake phrase: too little audio in that take"); return nil }
        // Cut to the voice, unless that leaves under half a second (a click at the very end, say): then the glasses
        // judge the whole take rather than have it thrown away.
        if let voice = speechOf(samples), voice.count >= 16_000 {
            log("Wake phrase: kept \(String(format: "%.1f", Double(voice.count) / 32000)) s of voice")
            return voice
        }
        log("Wake phrase: no clear voice found, keeping the whole take")
        return pcm16(samples[...])
    }

    /// The phrase and its recordings; the glasses' answer, or nil after three minutes.
    public func wakeEnroll(_ phrase: String, clips: [Data]) async -> WakePhraseResult? {
        let id = UUID().uuidString.lowercased()
        return await withCheckedContinuation { (c: CheckedContinuation<WakePhraseResult?, Never>) in
            lock.withLock { wakeAnswer?.resume(returning: nil); wakeAnswer = c }
            Task {
                log("Wake phrase: sending \"\(phrase)\" with \(clips.count) recordings (\(clips.reduce(0) { $0 + $1.count } / 1000) KB)")
                guard await sendEvent(386, ThriftWriter().str(1, phrase).listOfBinaries(2, clips).str(3, id).done()) else {
                    let w: CheckedContinuation<WakePhraseResult?, Never>? = lock.withLock { defer { wakeAnswer = nil }; return wakeAnswer }
                    w?.resume(returning: nil)
                    return
                }
                log("Wake phrase: sent \"\(phrase)\" with \(clips.count) recordings")
                // The Meta app waits a minute; some glasses take longer.
                try? await Task.sleep(nanoseconds: 180_000_000_000)
                let w: CheckedContinuation<WakePhraseResult?, Never>? = lock.withLock { defer { wakeAnswer = nil }; return wakeAnswer }
                w?.resume(returning: nil)
            }
        }
    }

    /// Closes the enrolment, so the glasses wake on their phrases again.
    @discardableResult
    public func wakeEnd(_ session: String) async -> Bool {
        await sendEvent(391, ThriftWriter().str(1, session).i32(2, 0).done())
    }

    /// Deletes the enrolled phrase, as the Meta app does: an empty utterance under a new id.
    public func wakeClear() async -> Bool {
        await sendEvent(365, ThriftWriter().i32(1, 0).i32(2, 1).str(3, "").str(4, Data()).str(5, UUID().uuidString.lowercased()).done())
    }

    /// The phrase enrolled on the glasses, heard like "Hey Meta": left out of the message.
    public func setCustomPhrase(_ phrase: String?) { Self.customPhrase.withLock { $0 = phrase?.trimmingCharacters(in: .whitespaces) } }
    static let customPhrase = NSLockedValue<String?>(nil)

    /// The enrolled phrase as speech models write it: "Hey Ltl" also matches "hey little", "hi lytle".
    /// A greeting is any common one; other words keep their consonants, with any vowels between.
    static func customPattern() -> NSRegularExpression? {
        guard let phrase = customPhrase.withLock({ $0 }), !phrase.isEmpty else { return nil }
        let greetings: Set<String> = ["hey", "hi", "hay", "hei", "ey", "ok", "okay", "yo", "hello"]
        let vowels = Set("aeiouy")
        let words = phrase.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        guard !words.isEmpty else { return nil }
        let parts = words.map { w -> String in
            if greetings.contains(w) { return "(?:hey|hi|hay|hei|ey|ok|okay|yo|hello)" }
            let skeleton = w.filter { !vowels.contains($0) }
            if skeleton.isEmpty { return NSRegularExpression.escapedPattern(for: w) }
            return "[aeiouy]*" + skeleton.map { NSRegularExpression.escapedPattern(for: String($0)) + "+[aeiouy]*" }.joined()
        }
        return try? NSRegularExpression(pattern: "^\\s*" + parts.joined(separator: "[\\s,.!?-]+") + "\\b[\\s,.!?]*", options: [.caseInsensitive])
    }

    /// This press didn't carry the message on after all (the glasses handled it): send the waiting message as it is.
    private func sendClaimed() async {
        let p: Pending? = lock.withLock {
            guard let p = pending, p.claimed else { return nil }
            pending = nil
            return p
        }
        if let p { await missed(await onWords(compose(p.parts, both: lock.withLock { bothVersions }()))) }
    }

    /// No press came after "Go on": send what there is.
    private func sendIfNotCarriedOn(_ id: UUID) async {
        guard let deadline = lock.withLock({ pending?.id == id ? pending?.deadline : nil }) else { return }
        while Date() < deadline { try? await Task.sleep(nanoseconds: 200_000_000) }
        // Woken late (iOS paused Myta)? A press may be on its way in: give it a moment to claim the message.
        if Date().timeIntervalSince(deadline) > 3 { try? await Task.sleep(nanoseconds: 1_500_000_000) }
        let p: Pending? = lock.withLock {
            guard let p = pending, p.id == id, !p.claimed else { return nil }
            pending = nil
            return p
        }
        guard let p else { return }
        log("No more after \"Go on\"; sending")
        await missed(await onWords(compose(p.parts, both: lock.withLock { bothVersions }())))
    }

    /// The parts as one message; with both versions on, the glasses' words underneath when they differ.
    func compose(_ parts: [(main: String, glasses: String)], both: Bool) -> String {
        let main = parts.map(\.main).joined(separator: " ")
        guard both else { return main }
        let glasses = parts.map { $0.glasses.isEmpty ? $0.main : $0.glasses }.joined(separator: " ")
        func plain(_ t: String) -> String {
            t.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
                .filter { !$0.isEmpty && !["uh", "um", "er", "ah"].contains($0) }.joined(separator: " ")
        }
        guard parts.contains(where: { !$0.glasses.isEmpty }), plain(main) != plain(glasses) else { return main }
        return main + "\n(glasses heard: \(glasses))"
    }

    /// Cut off by the glasses: at their 20 s limit, or mid-sentence, ending on a word nothing ends on.
    static func looksCut(_ words: String, seconds: Double) -> Bool {
        if seconds >= glassesLimit { return true }
        let t = words.trimmingCharacters(in: .whitespacesAndNewlines)
        if let last = t.last, ".?!".contains(last) { return false }
        let lastWord = t.lowercased().components(separatedBy: CharacterSet.letters.inverted).last { !$0.isEmpty } ?? ""
        return danglingWords.contains(lastWord)
    }
    static let danglingWords: Set<String> = [
        "a", "an", "the", "to", "of", "for", "in", "on", "at", "by", "with", "within", "without", "from", "into", "about",
        "and", "or", "but", "so", "because", "if", "than", "when", "while", "whether",
        "my", "your", "his", "our", "their", "uh", "um", "like", "can", "could", "would", "should",
    ]

    private func segment(_ l: Link, _ type: Int, _ blob: Data) async throws {
        guard let f = try? Wire.parse(blob) else { return }
        let id = String(decoding: f.bytes(type == MT_SEGMENTED_HEADER ? 3 : 2), as: UTF8.self)
        if type == MT_SEGMENTED_HEADER {
            l.lock.withLock { l.segments[id] = (Int(f.varint(1)), Int(f.varint(2)), Data()) }
            return
        }
        let done: (Int, Data)? = l.lock.withLock {
            guard var s = l.segments[id] else { return nil }
            s.2.append(f.bytes(1))
            if f.varint(3) == 0 { l.segments[id] = s; return nil }
            l.segments[id] = nil
            return s.2.count == s.1 ? (s.0, s.2) : nil
        }
        if let (kind, bytes) = done { try await inner(l, kind, bytes) }
    }

    // MARK: - Speaking

    /// The reply in the glasses' own voice: ev71, ev52, ev342, then a VARM that streams nothing and ev60 with the text.
    private func speak(_ l: Link, interaction: String, transcript: String, text: String) async throws {
        guard let m0 = l.lock.withLock({ l.m0 }) else { throw TransportClosedException("the glasses are gone") }
        let e71 = ThriftWriter().str(1, interaction).done()
        let e52 = ThriftWriter().str(1, transcript.isEmpty ? text : transcript).i32(2, 0).str(4, "").bool(7, false).str(8, interaction).done()
        let e342 = ThriftWriter().str(1, interaction).bool(2, false).str(3, REPLY_INTENT).bool(4, false).done()
        try await sendNetEvent(l, m0, netEvent(EV_START_OF_USER_SPEECH, e71), type: MT_NET_EVENT)
        try await Task.sleep(nanoseconds: 20_000_000)
        try await sendNetEvent(l, m0, netEvent(EV_FINAL_TRANSCRIPTION, e52), type: 0)
        try await Task.sleep(nanoseconds: 20_000_000)
        try await sendNetEvent(l, m0, netEvent(EV_ON_PHONE_UNDERSTANDING, e342), type: 0)
        try await Task.sleep(nanoseconds: 20_000_000)

        let answer = netEvent(EV_VOICE_ACTION_RESPONSE, try varm(interactionId: interaction, transcript: transcript, text: text))
        let result = ThriftWriter().str(1, text).i32(2, 1).bool(3, false).bool(4, false).bool(7, false).bool(8, false).bool(11, false).done()
        let complete = netEvent(EV_MWA_VOICE_INTERACTION_COMPLETE,
                                ThriftWriter().str(1, interaction).i32(2, 1000).str(3, "").struct(4, result).done())
        let simplified = l.lock.withLock { l.simplified }
        for event in simplified ? [answer, complete] : [complete, answer] {
            try await sendNetEvent(l, m0, event, type: MT_NET_EVENT)
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let mono = Int32(truncatingIfNeeded: nowMs() & 0xFFFF)
        let e392 = ThriftWriter().str(1, "VoiceActionResponseMessage").i32(2, mono).i32(3, 1).done()
        try await l.mux.send(m0, payload: netEvent(EV_KEEP_AIR_SESSION_ALIVE, e392), messageType: MT_NET_EVENT)
        log("Said \"\(text)\"")
    }

    /// Over 1 KB, to glasses of assistant protocol 1 or later, as a segmented message.
    private func sendNetEvent(_ l: Link, _ m0: Int, _ event: Data, type: Int) async throws {
        let proto = l.lock.withLock { l.proto }
        // Whole when the glasses take no pieces, unless it can't fit one message (a wake phrase's recordings).
        if event.count <= 1024 || (proto == 0 && event.count <= 16_000) { return try await l.mux.send(m0, payload: event, messageType: type) }
        let id = Data(UUID().uuidString.lowercased().utf8)
        try await l.mux.send(m0, payload: Wire.fieldVarint(1, Int64(MT_NET_EVENT)) + Wire.fieldVarint(2, Int64(event.count)) + Wire.fieldBytes(3, id),
                             messageType: MT_SEGMENTED_HEADER)
        var at = 0
        while at < event.count {
            let end = min(event.count, at + 1024)
            let piece = Wire.fieldBytes(1, event.subdata(in: at..<end)) + Wire.fieldBytes(2, id) + Wire.fieldVarint(3, end == event.count ? 1 : 0)
            try await l.mux.send(m0, payload: piece, messageType: MT_SEGMENTED_BUFFER)
            at = end
        }
    }

    private func waitFor(_ seconds: Double, _ done: () -> Bool) async {
        let until = Date().addingTimeInterval(seconds)
        while !done() && Date() < until { try? await Task.sleep(nanoseconds: 50_000_000) }
    }
}

// MARK: - Wire constants and helpers (from Visor's Oxide.kt)

let MT_PAIRED_DEVICE_ANDROID = 11
let MT_INIT_MESSAGE_REQUEST = 1000
let MT_INIT_MESSAGE_RESPONSE = 1001
let MT_SEGMENTED_HEADER = 1002
let MT_SEGMENTED_BUFFER = 1003
let MT_NET_EVENT = 1010
let MT_DEVICE_ACTIVE = 1016
let MT_START_INTERACTION = 1023
let MT_NUM_OF_DEVICES_PAIRED = 1029
let MT_AIR_RESOURCES_UNAVAILABLE = 1031
let MT_AIR_RESOURCES_AVAILABLE = 1032
let MT_LIVE_MODE_AIR_RESOURCES_UNAVAILABLE = 1038
let MT_LIVE_MODE_AIR_RESOURCES_AVAILABLE = 1039
let MT_INIT_STREAM_REQUEST = 5000
let MT_INIT_STREAM_RESPONSE = 5001
let MT_STREAM_HEADER = 5002
let MT_STREAM_AUDIO = 5003
let MT_STREAM_END = 6000
let MT_ENVELOPE = 9000
let MT_ENVELOPE_ACK = 9001

let EV_FINAL_TRANSCRIPTION = 52
let EV_VOICE_ACTION_RESPONSE = 53
let EV_ACTION_FULFILLMENT_REQUEST = 55
let EV_FULFILLMENT_REQUEST = 57
let EV_WAKE_RESULT = 368
let MT_ENROLL_DATA = 6100
let MT_ENROLL_END = 6101
let EV_MWA_VOICE_INTERACTION_CLOSE_REQUEST = 59
let EV_MWA_VOICE_INTERACTION_COMPLETE = 60
let EV_ACTION_FULFILLMENT_RESPONSE = 67
let EV_START_OF_USER_SPEECH = 71
let EV_LIVE_AI_CLIENT_RECEIVED_FIRST_FRAME = 262
let EV_SERVER_CONNECTION_STATUS = 263
let EV_MWA_INTERACTION_CREATION_SUCCESS = 265
let EV_SESSION_MODE_UPDATE_RESPONSE = 289
let EV_SESSION_STATE_BROADCAST = 333
let EV_SESSION_STATE_UPDATE = 339
let EV_ON_PHONE_UNDERSTANDING = 342
let EV_KEEP_AIR_SESSION_ALIVE = 392
let REPLY_INTENT = "IN:GET_WEATHER"

/// The svc15 carrier. Field 4 must be I64, or the glasses drop the event.
func netEvent(_ eventId: Int, _ body: Data) -> Data {
    ThriftWriter().i32(1, Int32(eventId)).str(2, body).bool(3, false).i64(4, Int64(body.count)).bool(11, false).done()
}

private func parseNetEvent(_ blob: Data) throws -> (id: Int, body: Data) {
    let f = try Thrift.loads(blob)
    var body = bytes(f[2])
    if (f[3] as? Bool) == true, !body.isEmpty, let inflated = zlibInflate(body) { body = inflated }
    return (int(f[1]) ?? -1, body)
}

private func bytes(_ v: Any??) -> Data {
    switch v ?? nil {
    case let d as Data: return d
    case let s as String: return Data(s.utf8)
    default: return Data()
    }
}
private func text(_ v: Any??) -> String {
    switch v ?? nil {
    case let s as String: return s
    case let d as Data: return String(decoding: d, as: UTF8.self)
    default: return ""
    }
}
private func int(_ v: Any??) -> Int? {
    switch v ?? nil {
    case let i as Int64: return Int(i)
    case let i as Int: return i
    default: return nil
    }
}
private func strct(_ v: Any??) -> [Int: Any?] { (v ?? nil) as? [Int: Any?] ?? [:] }
private func nowMs() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }

/// zlib (RFC 1950): skip the 2-byte header, inflate the raw deflate stream.
private func zlibInflate(_ data: Data) -> Data? {
    guard data.count > 2 else { return nil }
    let src = [UInt8](data.dropFirst(2))
    var cap = max(src.count * 8, 4096)
    while cap <= 64 << 20 {
        var dst = [UInt8](repeating: 0, count: cap)
        let n = compression_decode_buffer(&dst, cap, src, src.count, nil, COMPRESSION_ZLIB)
        if n == 0 { return nil }
        if n < cap { return Data(dst[0..<n]) }
        cap *= 4
    }
    return nil
}

/// A real answer the glasses accepted, with our strings spliced in; the glasses speak it themselves.
private let VARM_TEMPLATE = "HBwVACUAKAAAHBggaGV5IG1ldGEgd2hhdCdzIHRoZSB3ZWF0aGVyIGxpa2UVJCJFEDwSEgASMXIAGRwsGEFJdCdzIHN1bm55LCB3aXRoIGEgaGlnaCBvZiA3OSBhbmQgYSBsb3cgb2YgNTcgZGVncmVlcyBGYWhyZW5oZWl0LjhBSXQncyBzdW5ueSwgd2l0aCBhIGhpZ2ggb2YgNzkgYW5kIGEgbG93IG9mIDU3IGRlZ3JlZXMgRmFocmVuaGVpdC4ZDBkMAAAsGAhnZW5fY2hhdCgGc2VhcmNoLDgHd2VhdGhlchgHZmFjdHVhbEgHVU5LTk9XThgOSU46R0VUX1dFQVRIRVIRESc/78iUIAAAABdAAAAAAAAAABIhFz/v1DGAAAAAEhgHZHluYW1pYxIRGAZub25fbW0REZgPaGlnaC1jb25maWRlbmNlIhISABwYC1dlYXRoZXIgQVBJESgAAAAAODEwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMF8wMDAwMDAwMDAwMDAwMDAwISgkMDAwMDAwMDAtMDAwMC00MDAwLTgwMDAtMDAwMDAwMDAwMDAwIhIcKQgSGAAVABkIABgIZW5fVVMuNTgRFfKhwAEYB1dFQVRIRVIVAiWqQigOSU46R0VUX1dFQVRIRVIyJQIYKWxsYW1hNHYtMTdiLXdlYXJsbGFtYV9tM190aGlua2VyX2ZvbGxvd3VwHBIYABIAHAAA"

func varm(interactionId: String, transcript: String, text answerText: String) throws -> Data {
    let raw = Data(base64Encoded: VARM_TEMPLATE)!
    let old = try Thrift.loads(raw)
    let server = strct(old[1])
    var mapping: [String: Data] = [:]
    mapping[text(old[8])] = Data(interactionId.utf8)
    let heard = text(strct(server[2])[1])
    if !heard.isEmpty { mapping[heard] = Data((transcript.isEmpty ? answerText : transcript).utf8) }
    let first = ((server[3] ?? nil) as? [Any?])?.first ?? nil
    let answer = text(strct(strct(first)[2])[1])
    if !answer.isEmpty { mapping[answer] = Data(answerText.utf8) }
    var out = try Thrift.replaceStrings(raw, mapping: mapping)
    // No audio follows: streamingBackTts (6) and isUsingPartialResponseStreaming (14) go false.
    for field in [6, 14] { out = try Thrift.setBool(out, fid: field, value: false) }
    return out
}

public struct WakePhraseResult: Sendable, Equatable {
    public let success: Bool
    public let error: String
    public let wakeword: String
    public let transcript: String
}

public final class NSLockedValue<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    public init(_ value: T) { self.value = value }
    public func withLock<R>(_ f: (inout T) -> R) -> R { lock.withLock { f(&value) } }
}

/// 16 kHz samples cut to where the voice is, with a little room each side, as 16-bit PCM; nil when it never rises.
func speechOf(_ samples: [Float]) -> Data? {
    let frame = 160 // 10 ms
    let frames = samples.count / frame
    guard frames > 0 else { return nil }
    let levels: [Float] = (0..<frames).map { f in
        var sum: Float = 0
        for k in 0..<frame { let v = samples[f * frame + k] * 32768; sum += v * v }
        return (sum / Float(frame)).squareRoot()
    }
    // The quiet tenth is the room; the voice stands well above it.
    let floor = levels.sorted()[frames / 10]
    let loud = max(floor * 4, 300)
    guard let first = levels.firstIndex(where: { $0 > loud }), let last = levels.lastIndex(where: { $0 > loud }) else { return nil }
    let from = max(0, first - 15) * frame, to = min(frames, last + 25) * frame
    return pcm16(samples[from..<to])
}

func pcm16(_ samples: ArraySlice<Float>) -> Data {
    var out = Data(capacity: samples.count * 2)
    for v in samples {
        let i = Int16(max(-32768, min(32767, (v * 32768).rounded())))
        withUnsafeBytes(of: i.littleEndian) { out.append(contentsOf: $0) }
    }
    return out
}

/// Every string inside a parsed Thrift value, in order.
func allText(_ v: Any?) -> [String] {
    switch v {
    case let s as String: return s.isEmpty ? [] : [s]
    case let d as Data:
        guard !d.isEmpty, let s = String(data: d, encoding: .utf8), s.unicodeScalars.allSatisfy({ $0.value >= 32 || $0 == "\n" }) else { return [] }
        return [s]
    case let m as [Int: Any?]: return m.keys.sorted().flatMap { allText(m[$0] ?? nil) }
    case let a as [Any?]: return a.flatMap { allText($0) }
    case let a as [Any]: return a.flatMap { allText($0) }
    default: return []
    }
}
