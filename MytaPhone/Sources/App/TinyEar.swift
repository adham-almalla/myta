import Foundation
import TinyASR

/// Telegram's TinyASR with one pack of languages loaded. Used from one queue: its calls block, and it isn't made for more.
final class TinyEar: @unchecked Sendable {
    private let models: OpaquePointer
    private let queue = DispatchQueue(label: "tinyasr", qos: .userInitiated)

    init(_ pack: SpeechPack) throws {
        var why = [CChar](repeating: 0, count: 512)
        guard let m = tinyasr_load_file(pack.local.path, SpeechPack.vad.local.path, &why, why.count) else { throw Failure(String(cString: why)) }
        models = m
        // The fast cores only: a step waits for its slowest part.
        var cores: Int32 = 0, size = MemoryLayout<Int32>.size
        sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0)
        tinyasr_set_threads(m, UInt32(max(1, min(4, cores))))
    }
    deinit { tinyasr_free(models) }

    struct Failure: LocalizedError { let why: String; init(_ w: String) { why = w }; var errorDescription: String? { why } }
    private struct Word: Decodable { let text: String; let join: Bool? }

    func transcribe(_ samples: [Float], language: String) async throws -> String {
        try await withCheckedThrowingContinuation { k in queue.async { k.resume(with: Result { try self.hear(samples, language) }) } }
    }

    private func hear(_ samples: [Float], _ language: String) throws -> String {
        var why = [CChar](repeating: 0, count: 512)
        guard let f = tinyasr_file_new(models, language, 0, &why, why.count) else { throw Failure(String(cString: why)) }
        defer { tinyasr_file_free(f) }
        var out = ""
        func take() throws {
            while let c = tinyasr_file_next(f) {
                for w in try JSONDecoder().decode([Word].self, from: Data(String(cString: c).utf8)) { out += (out.isEmpty || w.join == true ? "" : " ") + w.text }
            }
        }
        tinyasr_file_push(f, samples, samples.count)
        try take()
        tinyasr_file_finish(f)
        try take()
        // It ends what trails off with dots; without them the assistant sees that a message was cut short.
        return out.replacingOccurrences(of: #"\s*(\.{2,}|…)\s*$"#, with: "", options: .regularExpression)
    }
}
