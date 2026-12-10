import Foundation

/// Splits live text into the part Whisper has settled on and the part it is still
/// changing, for the lyric-style fill (settled words inked, the rest grey).
public enum LyricSplit {
    /// Number of leading characters of `current` that the previous pass also produced.
    /// In spaced scripts the split backs off to a word boundary so a half-changed word
    /// never shows as half settled.
    public static func stableCount(previous: String, current: String) -> Int {
        let p = Array(previous), c = Array(current)
        var n = 0
        while n < p.count, n < c.count, p[n] == c[n] { n += 1 }
        if n == c.count { return n }
        if n > 0, !(isCJK(c[n - 1]) && isCJK(c[n])) {
            while n > 0, !c[n - 1].isWhitespace, !isCJK(c[n - 1]) { n -= 1 }
        }
        return n
    }

    /// (settled, open) halves of `text`.
    public static func split(_ text: String, stable: Int) -> (String, String) {
        let k = max(0, min(stable, text.count))
        let i = text.index(text.startIndex, offsetBy: k)
        return (String(text[..<i]), String(text[i...]))
    }

    static func isCJK(_ ch: Character) -> Bool {
        guard let s = ch.unicodeScalars.first?.value else { return false }
        return (0x3000...0x9FFF).contains(s) || (0xF900...0xFAFF).contains(s) || (0xFF00...0xFFEF).contains(s)
    }
}
