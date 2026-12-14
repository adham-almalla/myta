import AVFoundation
import Foundation
import Copus

/// The glasses' microphone for one press: Opus packets from the s0 stream, decoded to 16 kHz mono floats on demand.
/// Ported from Visor's GlassesEars: a chunk is repeated records of either `[u32 LE len][u32 LE ms][u32 BE opus len]
/// [u32 BE range][opus]` or `[u32 BE len][opus]`.
public final class MicAudio: @unchecked Sendable {
    public let interaction: String
    private let lock = NSLock()
    private var packets: [Data] = []
    private var ended = false

    init(interaction: String) { self.interaction = interaction }

    var isEnded: Bool { lock.withLock { ended } }
    var packetCount: Int { lock.withLock { packets.count } }

    func end() { lock.withLock { ended = true } }

    func hear(_ chunk: Data) {
        let b = [UInt8](chunk)
        func be32(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        var found: [Data] = []
        // A little-endian length read big-endian is far larger than the chunk, so this tells the two apart.
        if b.count >= 5, (1...(b.count - 4)).contains(be32(0)) {
            var i = 0
            while b.count - i >= 5 {
                let n = be32(i)
                i += 4
                guard n > 0, n <= b.count - i else { break }
                found.append(Data(b[i..<(i + n)]))
                i += n
            }
        } else {
            var i = 0
            while b.count - i >= 16 {
                let n = be32(i + 8)
                i += 16
                guard n > 0, n <= b.count - i else { break }
                found.append(Data(b[i..<(i + n)]))
                i += n
            }
        }
        lock.withLock { packets.append(contentsOf: found) }
    }

    /// What went wrong decoding, for the log.
    public private(set) var problem = ""

    /// The first packet's opening bytes, for the log.
    public var firstBytes: String {
        guard let p = lock.withLock({ packets.first }) else { return "none" }
        return p.prefix(6).map { String(format: "%02x", $0) }.joined(separator: " ") + " (\(p.count) bytes)"
    }

    /// Everything heard so far, as 16 kHz mono samples. Decoded straight to 16 kHz (the glasses send wideband voice),
    /// one packet per call, so one odd packet can't sink the rest.
    public func samples() -> [Float] {
        let list = lock.withLock { packets }
        guard !list.isEmpty else { return [] }
        // The glasses' length-prefixed records carry 4 bytes (the encoder's range) before the Opus packet.
        // Try both ways and keep whichever libopus accepts.
        let plain = decodeWithLibopus(list, skip: 0)
        let stripped = decodeWithLibopus(list, skip: 4)
        let best = stripped.failures <= plain.failures ? stripped : plain
        problem = best.note
        return best.samples
    }

    /// The packets as they came, each as [u32 BE length][bytes], for checking decoders off the phone.
    public func rawPackets() -> Data {
        var out = Data()
        for p in lock.withLock({ packets }) {
            var n = UInt32(p.count).bigEndian
            withUnsafeBytes(of: &n) { out.append(contentsOf: $0) }
            out.append(p)
        }
        return out
    }

    /// libopus straight to 16 kHz, one decoder for the whole press so it keeps its state between packets.
    func decodeWithLibopus(_ list: [Data], skip: Int) -> (samples: [Float], failures: Int, note: String) {
        var err: Int32 = 0
        guard let decoder = opus_decoder_create(16000, 1, &err), err == 0 else {
            return ([], Int.max, "libopus wouldn't start (\(err))")
        }
        defer { opus_decoder_destroy(decoder) }
        var out: [Float] = []
        var frame = [Float](repeating: 0, count: 5760)  // 120 ms at 48 kHz, the most one packet can hold
        var failures = 0
        for packet in list where packet.count > skip {
            let body = [UInt8](packet.dropFirst(skip))
            let n = body.withUnsafeBufferPointer { inp in
                frame.withUnsafeMutableBufferPointer { o in
                    opus_decode_float(decoder, inp.baseAddress, Int32(inp.count), o.baseAddress!, Int32(o.count), 0)
                }
            }
            if n > 0 { out.append(contentsOf: frame[0..<Int(n)]) } else { failures += 1 }
        }
        if failures > list.count / 2 { return ([], failures, "libopus failed on \(failures) of \(list.count) packets") }
        return (out, failures, failures > 0 ? "libopus skipped \(failures) of \(list.count) packets" : "")
    }

    private func decode(_ list: [Data], rate: Double) -> [Float] {
        guard let opus = AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatOpus, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1]),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: opus, to: pcm) else {
            problem = "no Opus decoder at \(Int(rate)) Hz"
            return []
        }
        var out: [Float] = []
        var failures = 0
        for (index, packet) in list.enumerated() where !packet.isEmpty {
            let frames = AVAudioFrameCount(max(opusSamples(packet), 960) * Int(rate) / 48000 + 64)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: frames) else { continue }
            var given = false
            var error: NSError?
            let status = converter.convert(to: buffer, error: &error) { _, inputStatus in
                if given { inputStatus.pointee = index == list.count - 1 ? .endOfStream : .noDataNow; return nil }
                given = true
                let input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: packet.count)
                packet.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
                input.byteLength = UInt32(packet.count)
                input.packetCount = 1
                input.packetDescriptions?.pointee = AudioStreamPacketDescription(
                    mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
                inputStatus.pointee = .haveData
                return input
            }
            if status == .error || error != nil {
                failures += 1
                if problem.isEmpty || failures == 1 { problem = "\(Int(rate)) Hz: \(error?.localizedDescription ?? "status \(status.rawValue)")" }
                continue
            }
            if let ch = buffer.floatChannelData, buffer.frameLength > 0 {
                out.append(contentsOf: UnsafeBufferPointer(start: ch[0], count: Int(buffer.frameLength)))
            }
        }
        if out.isEmpty, problem.isEmpty { problem = "\(Int(rate)) Hz: decoder gave no audio (\(failures) failed)" }
        return out
    }
}

/// How many 48 kHz samples an Opus packet holds, from its TOC byte (RFC 6716, 3.1).
func opusSamples(_ packet: Data) -> Int {
    guard let toc = packet.first else { return 0 }
    let config = Int(toc >> 3)
    let frameUs: Int
    if config < 12 { frameUs = [10_000, 20_000, 40_000, 60_000][config & 3] }
    else if config < 16 { frameUs = [10_000, 20_000][config & 1] }
    else { frameUs = [2_500, 5_000, 10_000, 20_000][config & 3] }
    let frames: Int
    switch toc & 3 {
    case 0: frames = 1
    case 3: frames = packet.count > 1 ? Int(packet[packet.startIndex + 1] & 0x3F) : 1
    default: frames = 2
    }
    return frameUs * frames * 48 / 1000
}
