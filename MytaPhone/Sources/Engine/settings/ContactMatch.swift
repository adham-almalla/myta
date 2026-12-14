import Foundation

/// A spoken name to a contact: "niko" finds Nico, "mom" a nickname, "john" John Smith. Speech gets a letter or two
/// wrong, so close spellings count, the closer the better; nil when nothing is close.
public enum ContactMatch {
    public static func best<T>(_ heard: [String], in contacts: [(T, [String])]) -> (T, Int)? {
        var top: (T, Int)?
        for h in heard {
            let said = norm(h)
            guard said.count >= 2 else { continue }
            for (c, names) in contacts {
                for n in names {
                    let s = score(said, norm(n))
                    if s > 0, s > (top?.1 ?? 0) { top = (c, s) }
                }
            }
        }
        return top
    }

    /// 100 the whole name, 90 its first word or a whole word, less for a near spelling, 0 none.
    static func score(_ said: String, _ name: String) -> Int {
        guard !name.isEmpty else { return 0 }
        if said == name { return 100 }
        let words = name.split(separator: " ").map(String.init)
        if words.first == said { return 90 }
        if words.contains(said) { return 85 }
        // Spoken surname with first name ("john smith" against "john a smith").
        let saidWords = said.split(separator: " ").map(String.init)
        if saidWords.count > 1, saidWords.allSatisfy(words.contains) { return 88 }
        // Close spellings of the whole name or its first word.
        for (target, base) in [(name, 70), (words.first ?? name, 65)] {
            let d = distance(said, target), longest = max(said.count, target.count)
            let allowed = longest >= 8 ? 2 : longest >= 4 ? 1 : 0
            if d <= allowed { return base - d * 5 }
            if sound(said) == sound(target), longest >= 3 { return base - 12 }
        }
        return 0
    }

    static func norm(_ s: String) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        return folded.map { $0.isLetter || $0.isNumber ? String($0) : " " }.joined()
            .split(separator: " ").joined(separator: " ")
    }

    /// Letters that sound alike made one: s/z, c/k/q, ph/f, v/w, doubled letters, vowels after the first.
    static func sound(_ s: String) -> String {
        var t = s.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "ph", with: "f")
        for (a, b) in [("z", "s"), ("c", "k"), ("q", "k"), ("w", "v"), ("y", "i")] { t = t.replacingOccurrences(of: a, with: b) }
        var out = ""
        for (i, ch) in t.enumerated() {
            if i > 0, "aeiou".contains(ch) { continue }
            if out.last == ch { continue }
            out.append(ch)
        }
        return out
    }

    static func distance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return prev[b.count]
    }
}
