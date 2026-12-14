import AVFoundation
import Foundation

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

    /// Everything heard so far, as 16 kHz mono samples.
    public func samples() -> [Float] {
        let list = lock.withLock { packets }
        guard !list.isEmpty,
              let opus = AVAudioFormat(settings: [AVFormatIDKey: kAudioFormatOpus, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 1]),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48000, channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: opus, to: pcm) else { return [] }
        let total = list.reduce(0) { $0 + opusSamples($1) }
        guard let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: AVAudioFrameCount(total + 9600)) else { return [] }
        var next = 0
        var error: NSError?
        // One pass over every packet, then end of stream, so the decoder hands over all it holds.
        _ = converter.convert(to: output, error: &error) { _, status in
            while next < list.count {
                let packet = list[next]
                next += 1
                guard !packet.isEmpty else { continue }
                let input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: packet.count)
                packet.withUnsafeBytes { input.data.copyMemory(from: $0.baseAddress!, byteCount: packet.count) }
                input.byteLength = UInt32(packet.count)
                input.packetCount = 1
                input.packetDescriptions?.pointee = AudioStreamPacketDescription(
                    mStartOffset: 0, mVariableFramesInPacket: 0, mDataByteSize: UInt32(packet.count))
                status.pointee = .haveData
                return input
            }
            status.pointee = .endOfStream
            return nil
        }
        guard error == nil, let ch = output.floatChannelData else { return [] }
        let out48 = Array(UnsafeBufferPointer(start: ch[0], count: Int(output.frameLength)))
        // 48 kHz to 16 kHz: the mean of each three.
        var out = [Float](repeating: 0, count: out48.count / 3)
        for k in 0..<out.count { out[k] = (out48[3 * k] + out48[3 * k + 1] + out48[3 * k + 2]) / 3 }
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
