import XCTest
@testable import Engine

/// Reads a real ownership backup when MYTA_BACKUP points at one; prints only the serial and key length.
final class BackupTests: XCTestCase {
    func testRealBackup() throws {
        guard let path = ProcessInfo.processInfo.environment["MYTA_BACKUP"] else { throw XCTSkip("no MYTA_BACKUP") }
        let bundles = try bundlesFromJson(try String(contentsOfFile: path, encoding: .utf8))
        XCTAssertFalse(bundles.isEmpty)
        for b in bundles {
            let key = try readPrivateKeyPem(b.privateKeyPem)
            print("BACKUP serial \(b.serial) pubkey bytes \(publicKeyOf(key).count)")
        }
    }
}
