import Foundation

public enum TextJoin {
    /// CJK ideographs, kana, hangul and full-width punctuation: scripts written without spaces.
    public static func isCJK(_ c: Character) -> Bool {
        guard let s = c.unicodeScalars.first else { return false }
        switch s.value {
        case 0x3000...0x303F, // CJK symbols and punctuation
             0x3040...0x30FF, // kana
             0x3400...0x4DBF, // CJK ext A
             0x4E00...0x9FFF, // CJK unified
             0xAC00...0xD7AF, // hangul
             0xF900...0xFAFF, // compatibility ideographs
             0xFF00...0xFFEF, // full-width forms
             0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    public static func containsCJK(_ s: String) -> Bool { s.contains(where: isCJK) }

    /// Punctuation that attaches to the previous word (no space before it).
    static func isClosingPunctuation(_ c: Character) -> Bool {
        ".,!?;:)]}%…'\"’”".contains(c) || isCJK(c) && "，。！？；：、）」』》".contains(c)
    }

    /// Joins two transcript pieces with a space only where the scripts call for one.
    public static func join(_ a: String, _ b: String) -> String {
        let left = a.trimmingCharacters(in: .whitespacesAndNewlines)
        let right = b.trimmingCharacters(in: .whitespacesAndNewlines)
        if left.isEmpty { return right }
        if right.isEmpty { return left }
        let l = left.last!, r = right.first!
        if isCJK(l) || isCJK(r) || isClosingPunctuation(r) {
            return left + right
        }
        return left + " " + right
    }

    public static func join(_ parts: [String]) -> String {
        parts.reduce("") { join($0, $1) }
    }
}
