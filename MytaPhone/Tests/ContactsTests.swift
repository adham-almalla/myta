import XCTest
@testable import Engine

final class ContactsTests: XCTestCase {
    let nico = GlassesContact(id: "ABC:ABPerson", name: "Nico, \"Z\"",
                              numbers: [.init(type: 2, countryCode: "971", label: "mobile", number: "+971501234567"),
                                        .init(type: 3, countryCode: "", label: "Dubai; office", number: "043334444")],
                              favorite: true, nicknames: ["Nic"])

    /// Written for a check with Google's own FlexBuffers reader (FLEX_OUT set).
    func testEncodeForReader() throws {
        guard let out = ProcessInfo.processInfo.environment["FLEX_OUT"] else { return }
        try encodeContact(nico).write(to: URL(fileURLWithPath: out))
    }

    func testEncodingIsStable() {
        XCTAssertEqual(encodeContact(nico), encodeContact(nico))
    }

    func testNumbers() {
        XCTAssertEqual(dialable("+971 50 123-4567"), "+971501234567")
        XCTAssertEqual(dialable("00 44 20 7946 0000"), "+442079460000")
        XCTAssertEqual(dialable("(04) 333 4444"), "043334444")
        XCTAssertEqual(callingCode("+971501234567"), "971")
        XCTAssertEqual(callingCode("+442079460000"), "44")
        XCTAssertEqual(callingCode("+15551234567"), "1")
        XCTAssertEqual(callingCode("043334444"), "")
    }
}

/// The glasses' side of contacts_native and of the calls service, played in memory.
final class ContactSyncTests: XCTestCase {
    private struct NullLink: PlaintextLink {
        func send(_ plaintext: Data) async throws {}
        func receive() async throws -> Data { try await Task.sleep(nanoseconds: 60_000_000_000); return Data() }
    }
    private final class Capture: PlaintextLink, @unchecked Sendable {
        let lock = NSLock()
        var frames: [Data] = []
        func send(_ plaintext: Data) async throws { lock.withLock { frames.append(plaintext) } }
        func receive() async throws -> Data { try await Task.sleep(nanoseconds: 60_000_000_000); return Data() }
    }

    /// A pair of glasses holding `held`, answering as RLDrive does.
    private final class FakeGlasses: @unchecked Sendable {
        let lock = NSLock()
        var held: [String: Data] = [:]
        var parts: [String: [Int64: Data]] = [:]
        var rounds0 = 0
        let drive: RlDriveResponder
        let mux = DataXConnection(link: NullLink(), registry: ChannelRegistry())
        init(drive: RlDriveResponder) { self.drive = drive }

        func receive(_ message: Data) async throws {
            let outer = try Wire.parse(message)
            var whole = message
            if outer.varint(1) == 5 {
                let id = String(decoding: outer.bytes(5), as: UTF8.self)
                let done: Data? = lock.withLock {
                    parts[id, default: [:]][outer.varint(8)] = outer.bytes(2)
                    guard Int64(parts[id]!.count) == outer.varint(7) else { return nil }
                    let data = parts[id]!.keys.sorted().reduce(Data()) { $0 + parts[id]![$1]! }
                    parts[id] = nil
                    return data
                }
                guard let done else { return }
                whole = Wire.fieldVarint(1, 1) + Wire.fieldBytes(2, done) + Wire.fieldBytes(6, outer.bytes(6))
            }
            let sync = try decodeSync(whole)
            if sync.round == 0 {
                lock.withLock { rounds0 += 1 }
                let objects = lock.withLock { held.map { PushObject(uri: $0.key, type: TYPE_CONTACT, data: $0.value) } }
                try await answer(buildSync(namespace: CONTACTS_NATIVE, requestId: sync.requestId, round: 1, types: [TYPE_KV, TYPE_CONTACT], objects: objects), terminated: false)
            } else {
                lock.withLock { for o in sync.objects where o.type == TYPE_CONTACT { if o.deleted { held[o.uri] = nil } else { held[o.uri] = o.bytes } } }
                try await answer(buildSync(namespace: CONTACTS_NATIVE, requestId: sync.requestId, round: 3, types: [TYPE_KV]), terminated: true)
            }
        }

        private func answer(_ m: Data, terminated: Bool) async throws {
            var m = m
            if terminated {
                let o = try Wire.parse(m)
                m = Wire.fieldVarint(1, 1) + Wire.fieldBytes(2, o.bytes(2) + Wire.fieldVarint(22, 1)) + Wire.fieldBytes(6, o.bytes(6))
            }
            let info = MessageInfo(flags: HeaderFlags(), length: m.count, channelId: 1, serviceId: SVC_RLDRIVE, messageType: MT_SYNC_MESSAGE)
            try await drive.respond(message: DataXMessage(info: info, payload: m), connection: mux)
        }
    }

    private func people(_ n: Int) -> [GlassesContact] {
        (0..<n).map { GlassesContact(id: "c\($0)", name: "Person \($0)", numbers: [.init(type: 2, countryCode: "971", label: "mobile", number: "+97150000\(1000 + $0)")]) }
    }

    func testSyncBringsTheGlassesToThePhone() async {
        let drive = RlDriveResponder()
        let glasses = FakeGlasses(drive: drive)
        let mine = people(250)
        glasses.held = ["c0": encodeContact(mine[0]), "gone": Data([1, 2, 3])]
        let sync = ContactSync(drive: drive) { m in Task { try? await glasses.receive(m) } }
        let r = await sync.sync(mine)
        XCTAssertTrue(r.answered)
        XCTAssertEqual(r.held, 2)
        XCTAssertEqual(r.sent, 249)
        XCTAssertEqual(r.removed, 1)
        XCTAssertEqual(glasses.held, Dictionary(uniqueKeysWithValues: mine.map { ($0.id, encodeContact($0)) }))

        // Nothing changed: one read, nothing sent.
        let again = await sync.sync(mine)
        XCTAssertEqual(again.sent + again.removed, 0)

        // Turned off: all removed.
        let off = await sync.sync([])
        XCTAssertEqual(off.removed, 250)
        XCTAssertTrue(glasses.held.isEmpty)
    }

    func testNoAnswer() async {
        let sync = ContactSync(drive: RlDriveResponder()) { _ in }
        sync.timeoutSeconds = 0.3
        let r = await sync.sync(people(3))
        XCTAssertFalse(r.answered)
    }

    /// "Hey Meta, call Nico" as the glasses send it, answered with why the call couldn't start.
    func testCallRequest() async throws {
        let cap = Capture()
        let mux = DataXConnection(link: cap, registry: ChannelRegistry())
        let asked = NSLockedBox<[String]>([])
        let control = CallControl(log: { _ in }, place: { provider, callee in asked.mutate { $0.append("\(provider) \(callee)") }; return "Tap the notification" })
        let request = Wire.fieldVarint(1, 3) + Wire.fieldBytes(2, Data("+971501234567".utf8)) + Wire.fieldBytes(7, Data("req-1".utf8))
        let info = MessageInfo(flags: HeaderFlags(), length: request.count, channelId: 0x8005, serviceId: SVC_CALLS, messageType: 4)
        try await control.respond(message: DataXMessage(info: info, payload: request), connection: mux)
        XCTAssertEqual(asked.value, ["3 +971501234567"])
        let body = Wire.fieldBytes(1, Data("req-1".utf8)) + Wire.fieldVarint(2, 12) + Wire.fieldBytes(3, Data("Tap the notification".utf8))
        XCTAssertTrue(cap.frames.last?.suffix(body.count) == body)
    }
}

final class NSLockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    var value: T { lock.withLock { v } }
    func mutate(_ f: (inout T) -> Void) { lock.withLock { f(&v) } }
}

final class CallByNameTests: XCTestCase {
    let book: [(String, [String])] = [("Nico", ["Nico"]), ("Mum", ["Rania Haddad", "Mum"]), ("John", ["John A Smith"]),
                                      ("Sara", ["Sara"]), ("Mohammed", ["Mohammed Ali"])]
    func who(_ said: String) -> String? { ContactMatch.best([said], in: book)?.0 }

    func testNames() {
        XCTAssertEqual(who("nico"), "Nico")
        XCTAssertEqual(who("niko"), "Nico")
        XCTAssertEqual(who("mum"), "Mum")
        XCTAssertEqual(who("john smith"), "John")
        XCTAssertEqual(who("sarah"), "Sara")
        XCTAssertEqual(who("muhammad"), "Mohammed")
        XCTAssertNil(who("bob"))
        XCTAssertNil(who("hey meta call niko"))
    }

    func testCalleeFromWords() {
        XCTAssertEqual(ButtonAssistant.calleeOf("hey meta call niko"), "niko")
        XCTAssertEqual(ButtonAssistant.calleeOf("Hey Meta, call Nico on WhatsApp."), "nico")
        XCTAssertEqual(ButtonAssistant.calleeOf("dial john smith please"), "john smith")
        XCTAssertNil(ButtonAssistant.calleeOf("play music"))
        XCTAssertEqual(ButtonAssistant.calleeOf("hey meta call nico at work"), "nico")
        XCTAssertEqual(ButtonAssistant.calleeOf("call nico on his home phone please"), "nico")
        XCTAssertEqual(ButtonAssistant.calleeOf("call nico mobile"), "nico")
        XCTAssertEqual(ButtonAssistant.numberKind("hey meta call nico at work"), 0)
        XCTAssertEqual(ButtonAssistant.numberKind("call nico on his home phone"), 1)
        XCTAssertEqual(ButtonAssistant.numberKind("call nico mobile"), 2)
        XCTAssertNil(ButtonAssistant.numberKind("hey meta call nico"))
    }

    func testStreamerFraming() {
        let a = Data([1, 2, 3]), b = Data([9, 8])
        // 4-byte little-endian lengths.
        XCTAssertEqual(packetsOf(Data([3, 0, 0, 0]) + a + Data([2, 0, 0, 0]) + b), [a, b])
        // Big-endian.
        XCTAssertEqual(packetsOf(Data([0, 0, 0, 3]) + a + Data([0, 0, 0, 2]) + b), [a, b])
        // A bare packet.
        XCTAssertEqual(packetsOf(Data([0x48, 1, 2])), [Data([0x48, 1, 2])])
    }
}
