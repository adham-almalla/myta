import Engine
import Foundation

/// The last press's audio as a 16 kHz mono WAV in the temporary folder, for sharing.
func lastAudioFile() -> URL? {
    let s = ButtonAssistant.lastAudio
    guard !s.isEmpty else { return nil }
    var pcm = Data(capacity: s.count * 2)
    for v in s {
        var i = Int16(max(-1, min(1, v)) * 32767).littleEndian
        withUnsafeBytes(of: &i) { pcm.append(contentsOf: $0) }
    }
    func le32(_ v: UInt32) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    func le16(_ v: UInt16) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    var wav = Data("RIFF".utf8) + le32(UInt32(36 + pcm.count)) + Data("WAVEfmt ".utf8)
    wav += le32(16) + le16(1) + le16(1) + le32(16000) + le32(32000) + le16(2) + le16(16)
    wav += Data("data".utf8) + le32(UInt32(pcm.count)) + pcm
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("last-press.wav")
    try? wav.write(to: url)
    return url
}

/// The last press's raw packets, for checking decoders on a computer.
func lastPacketsFile() -> URL? {
    let d = ButtonAssistant.lastPackets
    guard !d.isEmpty else { return nil }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("last-press-raw.bin")
    try? d.write(to: url)
    return url
}
