import AVFoundation
import XCTest
@testable import Engine

final class MicAudioTests: XCTestCase {
    /// One second of a tone, Opus-encoded, framed as the glasses send it, decodes back to ~16000 samples with sound in it.
    func testOpusRoundTrip() throws {
        let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false)!
        let opus = AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatOpus, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1])!
        let enc = AVAudioConverter(from: pcm, to: opus)!
        let src = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 48000)!
        src.frameLength = 48000
        for i in 0..<48000 { src.floatChannelData![0][i] = 0.5 * sin(Float(i) * 2 * .pi * 440 / 48000) }
        var given = false
        var chunk = Data()
        while true {
            let out = AVAudioCompressedBuffer(format: opus, packetCapacity: 8, maximumPacketSize: enc.maximumOutputPacketSize)
            var err: NSError?
            let st = enc.convert(to: out, error: &err) { _, status in
                if given { status.pointee = .endOfStream; return nil }
                given = true; status.pointee = .haveData; return src
            }
            XCTAssertNil(err)
            for p in 0..<Int(out.packetCount) {
                let d = out.packetDescriptions![p]
                let bytes = Data(bytes: out.data.advanced(by: Int(d.mStartOffset)), count: Int(d.mDataByteSize))
                var len = UInt32(bytes.count).bigEndian
                chunk.append(Data(bytes: &len, count: 4)); chunk.append(bytes)
            }
            if st == .endOfStream || st == .error || out.packetCount == 0 { break }
        }
        let mic = MicAudio(interaction: "x")
        mic.hear(chunk)
        let s = mic.samples()
        print("MIC packets \(mic.packetCount) samples \(s.count)")
        XCTAssertGreaterThan(s.count, 14000)
        let rms = sqrt(s.map { $0 * $0 }.reduce(0, +) / Float(max(1, s.count)))
        XCTAssertGreaterThan(rms, 0.1)
    }
}
