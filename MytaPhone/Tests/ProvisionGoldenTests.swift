import XCTest
@testable import Engine

/// Prints PGOLD lines compared against Python's urllib/json/gzip, which the Kotlin port copies byte for byte.
final class ProvisionGoldenTests: XCTestCase {
    func testGolden() throws {
        let tricky = "a b+c/d=é~_.-*&ü😀\"\\\n"
        func out(_ name: String, _ value: String) { print("PGOLD \(name) \(value)") }
        out("quote", pyQuote(tricky))
        out("quoteplus", pyQuotePlus(tricky))
        out("urlencode", pyUrlencode([("k 1", tricky), ("pair_protocol_version", "4")]))
        out("jsondumps", pyJsonDumps([("device_nonce", "AAE="), ("app_pubkey", tricky), ("secondary_cert", "")]))
        let qs = parseQs("code=AQ%2Bb+c&state=x%3D&empty=&code=2")
        out("parseqs", qs.keys.sorted().map { "\($0)=\(qs[$0]!.joined(separator: "|"))" }.joined(separator: ","))
        out("b64lenient", lenientBase64("QUJD\nRA==!").base64EncodedString())
        let r = Receipt(signature: Data([1, 2, 3]), bodyJson: Data("{\"serial\": \"X\"}".utf8))
        out("receipt", r.encode().map { String(format: "%02x", $0) }.joined())
        let back = try Receipt.decode(r.encode())
        XCTAssertEqual(back.signature, r.signature); XCTAssertEqual(back.bodyJson, r.bodyJson)
        let big = Data((0..<5000).map { UInt8(($0 * 7) % 251) })
        try gzip(big).write(to: URL(fileURLWithPath: "/tmp/myta-gz-test.gz"))
        out("crc", String(crc32(big)))
        let key = try generateOwnerKey()
        XCTAssertEqual(key.publicKey64.count, 64)
        XCTAssertEqual(try ownerKeyFromPem(key.pem).publicKey64, key.publicKey64)
        let auth = authorizeUrl()
        XCTAssertTrue(auth.url.hasPrefix("https://accounts.meta.com/oidc/?app_id=934401142814369&scope=openid&response_type=code&redirect_uri=https%3A%2F%2Faccounts.meta.com%2Fnative%2Foidc%2Fredirect%2Fmetaai&state="))
        XCTAssertEqual(auth.state.count, 22)
    }
}
