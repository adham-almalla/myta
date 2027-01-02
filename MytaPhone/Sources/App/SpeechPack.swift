import CryptoKit
import Foundation

/// A file of Telegram's TinyASR (huggingface.co/TelegramMessenger/TinyASR, Apache-2.0), downloaded once.
struct SpeechPack {
    let file: String, languages: [String], bytes: Int, sha256: String

    /// Pinned, so what's downloaded is what was tested.
    private static let base = "https://huggingface.co/TelegramMessenger/TinyASR/resolve/688bb321efd4609a4ff1378647faba0a6ce4e48e/models/"
    private static let folder: URL = {
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Speech", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues()
        v.isExcludedFromBackup = true
        try? d.setResourceValues(v)
        return d
    }()

    /// Unpacked, on the phone.
    var local: URL { Self.folder.appendingPathComponent(String(file.dropLast(3))) }
    var here: Bool { FileManager.default.fileExists(atPath: local.path) }

    static func holding(_ language: String) -> SpeechPack { all.first { $0.languages.contains(language) } ?? all[0] }

    /// The languages to pick from, by name.
    static let languages: [(id: String, name: String)] = all.flatMap(\.languages).map { id in
        (id, special[id] ?? Locale.current.localizedString(forIdentifier: id) ?? id)
    }.sorted { $0.name.localizedCompare($1.name) == .orderedAscending }

    private static let special = ["ar-Levantine": "Arabic (Levantine)", "ar-Gulf": "Arabic (Gulf)", "no-Bokm\u{e5}l": "Norwegian Bokm\u{e5}l", "no-Nynorsk": "Norwegian Nynorsk",
                                  "ku-Kurmanji": "Kurdish (Kurmanji)", "ku-Sorani": "Kurdish (Sorani)", "uz-Latin-Russian": "Uzbek with Russian"]

    /// The phone's own language, when there is one for it.
    static var usual: String {
        for l in Locale.preferredLanguages {
            if all.contains(where: { $0.languages.contains(l) }) { return l }
            if l.hasPrefix("zh") { return l.contains("Hant") || l.contains("TW") || l.contains("HK") ? "zh-Hant" : "zh-Hans" }
            if l.hasPrefix("nb") || l.hasPrefix("no") { return "no-Bokm\u{e5}l" }
            let short = String(l.prefix { $0 != "-" })
            if all.contains(where: { $0.languages.contains(short) }) { return short }
        }
        return "en"
    }

    /// Downloads and unpacks it, if it isn't here. `progress` goes from 0 to 1.
    func fetch(_ progress: @escaping @Sendable (Double) -> Void) async throws {
        if here { return }
        let (bytes, response) = try await URLSession.shared.bytes(from: URL(string: Self.base + file)!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data(capacity: self.bytes), next = 0
        for try await b in bytes {
            data.append(b)
            if data.count >= next { next += 1 << 18; progress(Double(data.count) / Double(self.bytes)); if data.count > self.bytes { break } }
        }
        guard data.count == self.bytes, SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else { throw URLError(.cannotDecodeContentData) }
        try Self.gunzip(data).write(to: local, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    /// The contents of a gzip file of one member.
    static func gunzip(_ d: Data) throws -> Data {
        guard d.count > 18, d[0] == 0x1F, d[1] == 0x8B, d[2] == 8 else { throw URLError(.cannotDecodeContentData) }
        let flags = d[3]
        var at = 10
        if flags & 4 != 0 { at += 2 + Int(d[at]) + Int(d[at + 1]) << 8 }
        for f in [UInt8(8), 16] where flags & f != 0 { while at < d.count, d[at] != 0 { at += 1 }; at += 1 }
        if flags & 2 != 0 { at += 2 }
        guard at < d.count - 8 else { throw URLError(.cannotDecodeContentData) }
        return try (d.subdata(in: at..<d.count - 8) as NSData).decompressed(using: .zlib) as Data
    }

    /// Finds where somebody speaks.
    static let vad = SpeechPack(file: "silero_vad.onnx.gz", languages: [], bytes: 1936861, sha256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13")

    static let all: [SpeechPack] = [
        SpeechPack(file: "en-ru-uk.tzf.gz", languages: ["en", "ru", "uk"], bytes: 33400935, sha256: "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53"),
        SpeechPack(file: "en-es-it-pt.tzf.gz", languages: ["es", "it", "pt"], bytes: 32201841, sha256: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20"),
        SpeechPack(file: "fr-de.tzf.gz", languages: ["fr", "de"], bytes: 32274593, sha256: "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226"),
        SpeechPack(file: "pl-cs-sk.tzf.gz", languages: ["pl", "cs", "sk"], bytes: 31813763, sha256: "66ecf9a7b787e9dc77e8b1eb56357e38f309101ea8c531825b34961f8da891fd"),
        SpeechPack(file: "nl-sv-no-da-is-af.tzf.gz", languages: ["nl", "sv", "no-Bokmål", "no-Nynorsk", "da", "is", "af"], bytes: 38278216, sha256: "f3953e13b986071c11fc333ae6d9ca973fc0a67e9364fb5203e4ac7082e8d234"),
        SpeechPack(file: "ro-sq.tzf.gz", languages: ["ro", "sq"], bytes: 36809390, sha256: "3ded1e7a2330cf38ebabbf1521d90f91ab6f3c32fbf01be009910fc190546d91"),
        SpeechPack(file: "hu-fi-et.tzf.gz", languages: ["hu", "fi", "et"], bytes: 37774766, sha256: "1a9748a89206e1dd0d34111d36e9c26e6ce81118da9258287601adcaaebca353"),
        SpeechPack(file: "el.tzf.gz", languages: ["el"], bytes: 35845004, sha256: "d3f8672c1908d2bcc34c92ee33b32ea89deea0c0e94559b923d5b4a7f3cc2361"),
        SpeechPack(file: "bg-sr-hr-bs-sl-mk.tzf.gz", languages: ["bg", "sr", "sr-Latn", "hr", "bs", "sl", "mk"], bytes: 36792910, sha256: "5a0818f88129b4ca15a6e5684901329a056661d9b8b8025d69ac8bb242d9d189"),
        SpeechPack(file: "be.tzf.gz", languages: ["be"], bytes: 36771925, sha256: "550c75a2e67f7d9a8f9a294a30d174ea3d4e6823035ce7905581f034c406f744"),
        SpeechPack(file: "lt-lv.tzf.gz", languages: ["lt", "lv"], bytes: 36807639, sha256: "908d833e27a77289c20ff114b9567e45836d33eb7b79af037df649906b7d6991"),
        SpeechPack(file: "hi-mr-ur.tzf.gz", languages: ["hi", "hi-Deva", "mr", "mr-Deva", "ur"], bytes: 31845582, sha256: "e3e961db0dfb0fc7508b70015280a1e7aae97d5a458840ca08b7d475e59a94ed"),
        SpeechPack(file: "bn.tzf.gz", languages: ["bn"], bytes: 35834382, sha256: "acf676cdf33b97072f83224a5af7af105f1a4d86d7e448b6a4afc5d387cba791"),
        SpeechPack(file: "gu-bn-pa-si-or-as.tzf.gz", languages: ["gu", "pa", "si", "or", "as"], bytes: 38290793, sha256: "5199fb8981ed019731d7baa1b078043607814b9c10ee76f0ef741a4583d9c83d"),
        SpeechPack(file: "ta-te-kn-ml.tzf.gz", languages: ["ta", "te", "kn", "ml"], bytes: 38749394, sha256: "650a602c38c3472f0edc7aed79419fa059dc1b8887dc2e49e2333503add04853"),
        SpeechPack(file: "zh.tzf.gz", languages: ["zh-Hans", "zh-Hant"], bytes: 37248428, sha256: "533cd1ccf30fc6f4e0308dfa81f80f0323bacc51a927c1850a24e7a8e176bb59"),
        SpeechPack(file: "ja.tzf.gz", languages: ["ja", "ja-Hira", "ja-Kana"], bytes: 38764152, sha256: "a45ae9ceefd835f445129186d305162ee40a2c7603b2c8bd762e4a51cbb303d7"),
        SpeechPack(file: "yue.tzf.gz", languages: ["yue"], bytes: 39728127, sha256: "8e7cce5aed5c546930259bb7f0eb5073b72194c2a403775b5b30e00c32fec29e"),
        SpeechPack(file: "ko.tzf.gz", languages: ["ko"], bytes: 37771646, sha256: "90628502ceb88b0d06f7d47a0d01f2a2c5be7ff5df940050c8a58837396a24f0"),
        SpeechPack(file: "ar.tzf.gz", languages: ["ar", "ar-EG", "ar-Levantine", "ar-Gulf", "ar-IQ", "ar-MA", "ar-DZ", "ar-TN", "ar-LY", "ar-SD", "ar-YE", "ar-MR"], bytes: 31288180, sha256: "ab77dcb6a17fd2b4b0d0ecf1534f6b1147ab28dbabcd6e5a4c4340bdd5eeb4e3"),
        SpeechPack(file: "fa.tzf.gz", languages: ["fa"], bytes: 35815690, sha256: "88dce8f9af55e337f325834222808017fe5764a35e5a8ac52375b4779808e71f"),
        SpeechPack(file: "am.tzf.gz", languages: ["am"], bytes: 36730123, sha256: "51a75b6df8bdc1b1d220015c5a9849499dfe63b8e1c59b7e9d4fa5777f6bb827"),
        SpeechPack(file: "ku.tzf.gz", languages: ["ku-Kurmanji", "ku-Sorani"], bytes: 36787158, sha256: "142e1985f19571e75761fecd7d40d27d67f6c21090e4245cdebbb28205b08ae8"),
        SpeechPack(file: "he.tzf.gz", languages: ["he"], bytes: 37799563, sha256: "dcda824d137c690816796803af6dfccaab82beb3a1d9387e446803b12aa2d365"),
        SpeechPack(file: "id-ms.tzf.gz", languages: ["id", "ms"], bytes: 31307736, sha256: "5f4dc3a9a59b4ffbac3dfcef3cbd487c1859cb3967f38c1400e7a85230ae7eac"),
        SpeechPack(file: "vi.tzf.gz", languages: ["vi"], bytes: 36794068, sha256: "57435cb0ccc03aabd571b15fe550dcb5474f7abc75d4e7f541aaa7d5cf6d25fe"),
        SpeechPack(file: "th-lo.tzf.gz", languages: ["th", "lo"], bytes: 36804870, sha256: "0293cfe94a3a344c308365e348570427d6436f7bcc737da961d69eedc4c2b7d8"),
        SpeechPack(file: "my.tzf.gz", languages: ["my"], bytes: 35838550, sha256: "d0deec7b8c745e5f66424c3b98e745d300b0c5f881372a040216dfcbdffda7ce"),
        SpeechPack(file: "en-km.tzf.gz", languages: ["km"], bytes: 30127841, sha256: "3c967ecf85208ef859f8610084df306b844f01a82f072aeda1413f960774d590"),
        SpeechPack(file: "tr-az.tzf.gz", languages: ["tr", "az"], bytes: 31313496, sha256: "8c24de3262e4615cb0734a32be7ebf9e48eaddf60d9a9bfd4f95d16bb0691a78"),
        SpeechPack(file: "uz.tzf.gz", languages: ["uz-Latn", "uz-Latin-Russian", "uz-Cyrl"], bytes: 34192838, sha256: "28593eb4d94907077162a508c3953913e25ee1ae7e1c49888812e86e4a955546"),
        SpeechPack(file: "kk-ky.tzf.gz", languages: ["kk", "ky"], bytes: 37766858, sha256: "9af0bc3bb49824d7c5e02a9f81118b19d5d8984af75479a8ab18e8e0ccc7bd12"),
        SpeechPack(file: "tg.tzf.gz", languages: ["tg"], bytes: 36742394, sha256: "362f72d70df36b7c7dfeb78b440165d2c3035468dcb39eed0997aa371ebe2f69"),
        SpeechPack(file: "tk.tzf.gz", languages: ["tk"], bytes: 36778359, sha256: "17c8a03f92f6a80f3d20536fea81b685b8fe801f7b2226c767cf0f27fb27c967"),
        SpeechPack(file: "mn.tzf.gz", languages: ["mn"], bytes: 36715471, sha256: "4ad0c074a4996f2e7de27a96504b5967fb53dc218b1c701c7c7b34d87f50f295"),
        SpeechPack(file: "tt-ba.tzf.gz", languages: ["tt", "ba"], bytes: 37754681, sha256: "3417ec872ce7cd9fff0935534a01d788d05b66d5c3e1b6c84f2b46d020442052"),
        SpeechPack(file: "ka-hy.tzf.gz", languages: ["ka", "hy"], bytes: 36813389, sha256: "28977ea8f4dae34968e1bc8f717dc8c34773fdbad97e5991c4fa369e22e5d73b"),
    ]
}
