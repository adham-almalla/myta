import XCTest
@testable import Engine

/// Decodes a "Share raw audio" file from the phone when MYTA_RAW points at one (kept out of the repo).
final class RawMicTests: XCTestCase {
    func testRawFile() throws {
        guard let path = ProcessInfo.processInfo.environment["MYTA_RAW"] else { throw XCTSkip("no MYTA_RAW") }
        let d = [UInt8](try Data(contentsOf: URL(fileURLWithPath: path)))
        let mic = MicAudio(interaction: "t")
        var i = 0
        while i + 4 <= d.count {
            let n = Int(d[i]) << 24 | Int(d[i+1]) << 16 | Int(d[i+2]) << 8 | Int(d[i+3])
            mic.hear(Data(d[i..<(i + 4 + n)]))
            i += 4 + n
        }
        let s = mic.samples()
        let peak = s.map(abs).max() ?? 0
        print("RAW samples \(s.count) peak \(peak) problem '\(mic.problem)'")
        XCTAssertGreaterThan(s.count, 16000)
        XCTAssertLessThanOrEqual(peak, 1.01)
        XCTAssertEqual(mic.problem, "")
        if let out = ProcessInfo.processInfo.environment["MYTA_WAV"] {
            var w = Data("RIFF".utf8); func u32(_ v: Int) { var x = UInt32(v).littleEndian; withUnsafeBytes(of: &x) { w.append(contentsOf: $0) } }
            func u16(_ v: Int) { var x = UInt16(v).littleEndian; withUnsafeBytes(of: &x) { w.append(contentsOf: $0) } }
            u32(36 + s.count * 2); w.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(16000); u32(32000); u16(2); u16(16)
            w.append(contentsOf: Array("data".utf8)); u32(s.count * 2)
            for v in s { var x = Int16(max(-1, min(1, v)) * 32767).littleEndian; withUnsafeBytes(of: &x) { w.append(contentsOf: $0) } }
            try w.write(to: URL(fileURLWithPath: out))
        }
    }
}
