import CryptoKit
import Foundation
import Security
import XCTest
@testable import Engine

final class EngineTests: XCTestCase {

    // MARK: - Framing & SDU

    func testFramingRoundTrip() throws {
        let body = Data([0x01, 0x02, 0x03, 0xAA])
        let packed = Framing.pack(frameType: .data, streamId: 5, body: body)
        XCTAssertEqual(packed[0], UInt8(0x40 | 5))
        let frame = try Framing.unpack(packed)
        XCTAssertEqual(frame.type, FrameType.data.rawValue)
        XCTAssertEqual(frame.streamId, 5)
        XCTAssertEqual(frame.body, body)
        XCTAssertEqual(frame.frameType, .data)
    }

    func testSduLength() throws {
        // DataX frame: bit 7 set, 14-bit length = 10 -> total 4 + 10 = 14
        let dataxHead = Data([0x80, 0x0A, 0x80, 0x01])
        XCTAssertEqual(try Sdu.length(dataxHead), 14)

        // AirShield DATA frame: 0x40, needs 10 bytes; blockCount at byte 9 = 2 -> 10 + 16 * 3 = 58
        XCTAssertNil(try Sdu.length(Data([0x40, 0x00])))
        var airHead = Data(repeating: 0, count: 10)
        airHead[0] = 0x40
        airHead[9] = 2
        XCTAssertEqual(try Sdu.length(airHead), 58)
    }

    // MARK: - Header

    func testHeaderBuildAndParse() throws {
        let hdr = Header.build(
            channelId: 0x8002,
            dataLen: 12,
            serviceId: SVC_MEDIA,
            messageType: 6
        )
        // 2 extension tags (8 bytes) + 12 dataLen = 20 payloadLen
        XCTAssertEqual(hdr.count, 12)
        let info = try Header.parse(hdr + Data(count: 12))
        XCTAssertTrue(info.flags.valid)
        XCTAssertTrue(info.flags.complete)
        XCTAssertTrue(info.flags.hasExtension)
        XCTAssertTrue(info.flags.setService)
        XCTAssertTrue(info.flags.setType)
        XCTAssertEqual(info.channelId, 0x8002)
        XCTAssertEqual(info.serviceId, 18)
        XCTAssertEqual(info.messageType, 6)
        XCTAssertEqual(info.length, 20)
        XCTAssertEqual(info.headerLen, 12)
        XCTAssertEqual(info.wireTotal, 24)
        XCTAssertEqual(info.dataLength, 12)
    }

    // MARK: - Thrift

    func testThriftRoundTripAndPatching() throws {
        let nested = ThriftWriter()
            .str(2, "old")
            .done()
        let raw = ThriftWriter()
            .bool(1, true)
            .i8(2, 42)
            .i32(3, -123)
            .i64(4, 9_876_543_210)
            .str(5, "hello")
            .struct(28, nested)
            .done()

        let fields = try Thrift.loads(raw)
        XCTAssertEqual(fields[1] as? Bool, true)
        XCTAssertEqual(fields[2] as? Int, 42)
        XCTAssertEqual(fields[3] as? Int64, -123)
        XCTAssertEqual(fields[4] as? Int64, 9_876_543_210)
        XCTAssertEqual(fields[5] as? String, "hello")

        let flipped = try Thrift.setBool(raw, fid: 1, value: false)
        XCTAssertEqual(try Thrift.loads(flipped)[1] as? Bool, false)

        let patched = try Thrift.setPathString(raw, path: [28, 2], value: "new-value")
        let nestedMap = try Thrift.loads(patched)[28] as? [Int: Any?]
        XCTAssertEqual(nestedMap?[2] as? String, "new-value")

        let replaced = try Thrift.replaceStrings(raw, mapping: ["hello": Data("world!".utf8)])
        XCTAssertEqual(try Thrift.loads(replaced)[5] as? String, "world!")
    }

    // MARK: - Protobuf (Wire & Messages)

    func testProtobufMessagesRoundTrip() throws {
        let pub = Data((0..<64).map { UInt8($0) })
        let chal = Data((0..<16).map { UInt8($0 + 1) })
        let req = RequestEncryption(publicKey: pub, challenge: chal, quirks: 0)
        let reqDec = try RequestEncryption.decode(req.encode())
        XCTAssertEqual(reqDec, req)

        let seed = Data((0..<32).map { UInt8($0) })
        let iv = Data((0..<16).map { UInt8($0 + 2) })
        let en = EnableEncryption(
            publicKey: pub,
            seed: seed,
            iv: iv,
            base: 0xDEAD_BEEF,
            parameters: 31,
            supportedLinkSetupServices: Int64(bitPattern: 0x8000_0000_0000_0001)
        )
        let enDec = try EnableEncryption.decode(en.encode())
        XCTAssertEqual(enDec, en)

        let u1 = LinkUuid.random()
        let u2 = LinkUuid.random()
        XCTAssertTrue(LinkUuid.isValid(u1))
        let end = EndLinkSetup(state: 1, uuid: u1, linkUuid: u2, userData: [7: Data([1, 2, 3])])
        let endDec = try EndLinkSetup.decode(end.encode())
        XCTAssertEqual(endDec, end)

        let cfg = LinkSetupConfig(requiredLinkSetupServices: 42)
        XCTAssertEqual(try LinkSetupConfig.decode(cfg.encode()), cfg)
    }

    // MARK: - KDF & Cipher

    func testKdfAndCipherFixedInputs() throws {
        let secret = Data((0..<32).map { UInt8($0) })
        let nonce = Data((0..<16).map { UInt8($0 + 0x10) })
        let seed = Data((0..<32).map { UInt8($0 + 0x20) })
        let iv = Data((0..<16).map { UInt8($0 + 0x30) })

        let keys1 = Kdf.deriveDirectionKeys(ecdhSecret: secret, nonce: nonce, seed: seed, preambleIv: iv)
        let keys2 = Kdf.deriveDirectionKeys(ecdhSecret: secret, nonce: nonce, seed: seed, preambleIv: iv)
        XCTAssertEqual(keys1, keys2)
        XCTAssertEqual(keys1.aesKey.count, 32)
        XCTAssertEqual(keys1.hmacKey.count, 32)
        XCTAssertEqual(keys1.iv, iv)

        // Exact padding bytes: 5-byte input -> 11 pad bytes of (11 + 0xC0 = 0xCB)
        let padded = AirShieldCipher.pad(Data([1, 2, 3, 4, 5]))
        XCTAssertEqual(padded.count, 16)
        XCTAssertEqual(Array(padded.suffix(11)), [UInt8](repeating: 0xCB, count: 11))
        XCTAssertEqual(try AirShieldCipher.unpad(padded), Data([1, 2, 3, 4, 5]))

        // Seal & unseal with FrameCrypto
        let tx = FrameCrypto(keys: keys1, initTxSeq: 100)
        let rx = FrameCrypto(keys: keys1, initRxSeq: 100)
        let pt1 = Data("AirShield test frame 1".utf8)
        let pt2 = Data("AirShield test frame 2".utf8)
        let f1 = try tx.seal(pt1)
        let f2 = try tx.seal(pt2)
        XCTAssertEqual(try rx.unseal(f1), pt1)
        XCTAssertEqual(try rx.unseal(f2), pt2)

        // Tamper check
        var bad = try tx.seal(pt1)
        bad[bad.count - 1] ^= 0xFF
        XCTAssertThrowsError(try rx.unseal(bad))
    }

    // MARK: - PEM, DER & ECDSA Trust Signing

    func testPemDerParsingAndTrustSigning() throws {
        let key = P256.Signing.PrivateKey()
        let pkcs8Pem = Data(key.pemRepresentation.utf8)
        let parsedPkcs8 = try readPrivateKeyPem(pkcs8Pem)
        XCTAssertEqual(parsedPkcs8.rawRepresentation, key.rawRepresentation)

        // Build SEC1 DER: SEQUENCE { INTEGER 1, OCTET STRING scalar }
        let scalar = key.rawRepresentation
        var sec1Inner = Data([0x02, 0x01, 0x01, 0x04, UInt8(scalar.count)]) + scalar
        var sec1Der = Data([0x30, UInt8(sec1Inner.count)]) + sec1Inner
        let sec1PemStr = "-----BEGIN EC PRIVATE KEY-----\n\(sec1Der.base64EncodedString())\n-----END EC PRIVATE KEY-----\n"
        let parsedSec1 = try readPrivateKeyPem(Data(sec1PemStr.utf8))
        XCTAssertEqual(parsedSec1.rawRepresentation, key.rawRepresentation)

        // Encrypted PEM should throw CredentialsException
        XCTAssertThrowsError(try readPrivateKeyPem(Data("-----BEGIN ENCRYPTED PRIVATE KEY-----\nabc\n-----END ENCRYPTED PRIVATE KEY-----".utf8)))

        // buildEnableTrust signs 32-byte txChallenge without double-hashing
        let bundle = IdentityBundle(
            privateKeyPem: pkcs8Pem,
            glassesAddress: "00000000-0000-0000-0000-000000000000",
            serial: "TEST123",
            createdAt: "2026-01-01T00:00:00Z",
            provenance: "imported",
            state: BundleState.UNVERIFIED
        )
        let creds = BundleCredentials(bundle: bundle)
        let challenge = Data(SHA256.hash(data: Data("binding".utf8)))
        let payload = try buildEnableTrust(credentials: creds, txChallenge: challenge)
        let parsed = try Wire.parse(payload)
        XCTAssertEqual(parsed.bytes(1), Data(SHA256.hash(data: creds.appPublicKey)))
        XCTAssertEqual(parsed.bytes(2).count, 64)
        XCTAssertEqual(parsed.varint(3), Int64(RESIGN_PROVISIONING_CAPABILITIES))
    }

    // MARK: - .mytakey JSON & AesGcmSealer

    func testMytakeyJsonRoundTripAndSealer() throws {
        let pem = Data("-----BEGIN PRIVATE KEY-----\ntest\n-----END PRIVATE KEY-----\n".utf8)
        let bundle = IdentityBundle(
            privateKeyPem: pem,
            glassesAddress: "11111111-2222-3333-4444-555555555555",
            serial: "3400TEST",
            createdAt: "2026-12-10T12:00:00Z",
            provenance: "change-owner",
            state: BundleState.VERIFIED
        )
        let json = try bundlesToJson([bundle])
        XCTAssertTrue(json.contains("\"private_key_pem\""))
        XCTAssertTrue(json.contains("\"glasses_address\""))
        let decoded = try bundlesFromJson(json)
        XCTAssertEqual(decoded, [bundle])

        let sealer = AesGcmSealer(key: SymmetricKey(size: .bits256))
        let sealed = try sealer.seal(Data(json.utf8))
        XCTAssertTrue(sealed.starts(with: Data("VMS1".utf8)))
        let unsealed = try sealer.unseal(sealed)
        XCTAssertEqual(String(decoding: unsealed, as: UTF8.self), json)
    }

    // MARK: - Settings Table Loading

    func testSettingsTableAndSpecsLoading() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources")
        let tsvUrl = root.appendingPathComponent("settings.tsv")
        let jsonUrl = root.appendingPathComponent("settings_ui.json")

        let catalogue = loadCatalogue(from: tsvUrl)
        XCTAssertFalse(catalogue.isEmpty)
        XCTAssertEqual(catalogue["assistant_enabled"]?.field, 2)
        XCTAssertEqual(catalogue["assistant_enabled"]?.kind, .bool)
        XCTAssertEqual(catalogue["two_stage_eis"]?.field, 226)

        let specs = loadSpecs(from: jsonUrl)
        XCTAssertFalse(specs.isEmpty)
        XCTAssertEqual(specs["accessibility_display_daltonizer"]?.group, "Accessibility")

        let encoded = encodeWrite(catalogue["assistant_enabled"]!, "true")
        XCTAssertEqual(encoded, Wire.fieldVarint(2, 1))
        XCTAssertTrue(same(.bool, "1", "true"))
    }
}

private extension ServiceId {
    static let media = ServiceId(rawValue: 18) ?? .linkSetup
}
