import XCTest
@testable import Engine

/// Prints the same values as the Kotlin golden harness, to diff Swift against the Mac engine byte for byte.
final class GoldenTests: XCTestCase {
    func b(_ n: Int, _ start: Int) -> Data { Data((0..<n).map { UInt8((start + $0) & 0xFF) }) }
    func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
    func out(_ name: String, _ d: Data) { print("GOLD \(name) \(hex(d))") }

    func testGolden() throws {
        let keys = Kdf.deriveDirectionKeys(ecdhSecret: b(32, 1), nonce: b(16, 40), seed: b(32, 80), preambleIv: b(16, 120))
        out("kdf.aes", keys.aesKey); out("kdf.hmac", keys.hmacKey)
        let fc = FrameCrypto(keys: keys)
        out("seal.1", try fc.seal(b(37, 7))); out("seal.2", try fc.seal(b(16, 9))); out("seal.3", try fc.seal(Data()))
        let fork = fc.forkStream(); out("seal.fork", try fork.seal(b(5, 3)))
        out("pad.15", AirShieldCipher.pad(b(15, 0))); out("pad.16", AirShieldCipher.pad(b(16, 0)))
        out("req.enc", RequestEncryption(publicKey: b(64, 2), challenge: b(16, 70), keyHint: [b(8, 200)]).encode())
        out("req.enc.q", RequestEncryption(publicKey: b(64, 2), challenge: b(16, 70), quirks: 3).encode())
        out("en.enc", EnableEncryption(publicKey: b(64, 5), seed: b(32, 90), iv: b(16, 33), base: 0xDEADBEEF).encode())
        out("en.enc.all", EnableEncryption(publicKey: b(64, 5), seed: b(32, 90), iv: b(16, 33), base: 4000000000, quirks: 1, phasedLinkSetupSupported: 1, supportedLinkSetupServices: 5, linkSwitchVersionSupported: 2).encode())
        var uuid = b(16, 0); uuid[6] = 0x4a; uuid[8] = 0x9b
        out("end.enc", EndLinkSetup(state: 1, uuid: uuid, linkUuid: uuid, userData: [3: b(4, 9)]).encode())
        out("end.enc0", EndLinkSetup().encode())
        out("lsc", LinkSetupConfig(requiredLinkSetupServices: 7).encode())
        let hb = HandshakeBinding(myChallenge: b(16, 1), glChallenge: b(16, 50), mySeed: b(32, 100), glSeed: b(32, 150), myPub: b(64, 10), glPub: b(64, 20), glReqPub: b(64, 30), ecdhSecret: b(32, 40))
        out("bind.primary", hb.primary())
        for c in hb.candidates() { out("bind.\(c.name)", c.value) }
        out("frame", Framing.pack(frameType: .data, streamId: 5, body: b(6, 1)))
        out("hdr.a", Header.build(channelId: 0x8002, dataLen: 12, serviceId: 18, messageType: 6))
        out("hdr.b", Header.build(channelId: 3, dataLen: 300, errorId: 9, qosPriority: 2, qosExperienceTag: 513))
        out("hdr.c", Header.build(channelId: 7, dataLen: 0))
        for v: Int64 in [0, 1, 127, 128, 300, -1, -2, Int64.max, 0xFFFFFFFF] {
            if v < 0 { print("GOLD varint.\(v) ERR") } else { out("varint.\(v)", Wire.encodeVarint(v)) }
            out("uvarint.\(v)", Wire.encodeVarintUnsigned(v))
        }
        out("zz32", Thrift.zigzagVarint32(-123456)); out("zz64", Thrift.zigzagVarint64(-9876543210))
        let inner = ThriftWriter().i32(1, 5).str(2, "hi").done()
        let tw = ThriftWriter().bool(1, true).bool(2, false).i8(3, -4).i32(4, 70000).i64(20, -5).str(5, "héllo").struct(6, inner).listOfStructs(7, [inner, inner]).listOfBinaries(8, [b(3, 1), b(0, 0)]).done()
        out("thrift", tw)
        out("thrift.setbool", try Thrift.setBool(tw, fid: 2, value: true))
        out("thrift.path", try Thrift.setPathString(tw, path: [6, 2], value: "world"))
        out("thrift.repl", try Thrift.replaceStrings(tw, mapping: ["hi": Data("yo!".utf8)]))
        out("proto", ProtoWriter().varint(1, 0).varint(2, 300).bytes(3, b(4, 1)).string(4, "Myta").varint(5, -1).build())
        for h in [b(4, 0), Data([0x40, 3, 0, 0]), Data([0xc0, 0, 9, 9]), Data([0x80, 5, 0, 1]), Data([0x3f, 0xff, 1, 2])] {
            let r: String
            do { r = (try Sdu.length(h)).map(String.init) ?? "null" } catch { r = "ERR" }
            print("GOLD sdu.\(hex(h)) \(r)")
        }
    }
}
