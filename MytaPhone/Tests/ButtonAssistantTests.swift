import XCTest
@testable import Engine

final class ButtonAssistantTests: XCTestCase {
    func testVarmSplices() throws {
        let out = try varm(interactionId: "abc-123", transcript: "remind me to buy milk", text: "Sent")
        let f = try Thrift.loads(out)
        XCTAssertEqual(f[8] as? String, "abc-123")
        XCTAssertEqual(f[6] as? Bool, false)
        let s = String(decoding: out, as: UTF8.self)
        XCTAssertTrue(s.contains("remind me to buy milk"))
        XCTAssertTrue(s.contains("Sent"))
        XCTAssertFalse(s.contains("sunny"))
    }
}
