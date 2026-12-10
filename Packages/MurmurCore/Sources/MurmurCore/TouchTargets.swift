import CoreGraphics
import Foundation

/// Language-aware hit testing for letter keys, as the system keyboard does it: the keys stay
/// where they are drawn, but a tap near the edge between two keys goes to the letter that is
/// likelier to come next. A tap well inside a key always types that key.
public enum TouchTargets {
    /// Spread of a tap around the key the finger meant, as a fraction of the key pitch.
    static let spread: CGFloat = 0.42
    /// The most a letter's likelihood may count, in nats either way. With `spread` this moves
    /// the edge between two keys by at most about a fifth of a key.
    public static let priorLimit: Float = 0.55

    /// The letter key a touch at `point` means. `keys` are the letter keys' frames; `prior`
    /// gives each letter's log-likelihood relative to the others (missing letters count as 0).
    /// `pitch` is the distance from one key's centre to the next, across and down.
    public static func choose(_ point: CGPoint, keys: [(letter: Character, frame: CGRect)],
                              prior: [Character: Float], pitch: CGSize) -> Int? {
        guard !keys.isEmpty, pitch.width > 0, pitch.height > 0 else { return nil }
        let sx = spread * pitch.width, sy = spread * pitch.height
        var best: (index: Int, score: Float)?
        for (i, key) in keys.enumerated() {
            let dx = (point.x - key.frame.midX) / sx
            let dy = (point.y - key.frame.midY) / sy
            // Only keys within reach compete.
            guard abs(dx) < 3, abs(dy) < 3 else { continue }
            let p = max(-priorLimit, min(priorLimit, prior[key.letter] ?? 0))
            let score = Float(-(dx * dx + dy * dy) / 2) + p
            if best == nil || score > best!.score { best = (i, score) }
        }
        return best?.index
    }

    /// Log-likelihoods relative to an even spread over the alphabet, from weights per letter.
    static func relative(_ weights: [Character: Float]) -> [Character: Float] {
        let total = weights.values.reduce(0, +)
        guard total > 0 else { return [:] }
        var out: [Character: Float] = [:]
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            let p = (weights[letter] ?? 0) / total
            // A floor keeps letters the model never saw from vanishing entirely.
            out[letter] = log(max(p, 0.002) * 26)
        }
        return out
    }

    // MARK: English

    /// How often English words start with each letter (per mille, running text).
    static let englishInitials: [Character: Float] = [
        "a": 117, "b": 44, "c": 52, "d": 32, "e": 28, "f": 40, "g": 16, "h": 42, "i": 73,
        "j": 5, "k": 9, "l": 24, "m": 38, "n": 23, "o": 76, "p": 43, "q": 2, "r": 28,
        "s": 67, "t": 160, "u": 12, "v": 8, "w": 55, "x": 1, "y": 8, "z": 1,
    ]

    /// Likelihoods of the next letter of an English word, from the letters typed so far
    /// (`prefix`) and the dictionary's completions of them, likeliest first.
    public static func english(prefix: String, completions: [String]) -> [Character: Float] {
        let typed = prefix.lowercased()
        guard !typed.isEmpty else { return relative(englishInitials) }
        let n = typed.count
        var weights: [Character: Float] = [:]
        for (rank, word) in completions.prefix(40).enumerated() {
            let w = word.lowercased()
            guard w.count > n, w.hasPrefix(typed) else { continue }
            let next = w[w.index(w.startIndex, offsetBy: n)]
            guard next.isASCII, next.isLetter else { continue }
            weights[next, default: 0] += 1 / Float(rank + 2)
        }
        return relative(weights)
    }
}

extension PinyinDictionary {
    /// Likelihoods of the next letter of pinyin input: carrying on the syllable being typed,
    /// or starting the next one (a full syllable or just its initial).
    public func nextLetterPrior(after raw: String) -> [Character: Float] {
        let typed = raw.lowercased().split(separator: "'", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let partial = trailingSyllablePrefix(of: typed)
        let carryOn = letterTable[partial] ?? [:]
        let fresh = letterTable[""] ?? [:]
        // After a whole syllable, or nothing, a new one is as likely as a longer one; mid-
        // syllable, a new one still starts often because people type initials (wysjl).
        let newShare: Float = partial.isEmpty ? 1 : (syllableIDExists(partial) ? 0.5 : 0.3)
        var weights: [Character: Float] = [:]
        let carryTotal = carryOn.values.reduce(0, +), freshTotal = fresh.values.reduce(0, +)
        if carryTotal > 0 {
            for (c, w) in carryOn { weights[c, default: 0] += (1 - newShare) * w / carryTotal }
        }
        if freshTotal > 0 {
            for (c, w) in fresh { weights[c, default: 0] += newShare * w / freshTotal }
        }
        return TouchTargets.relative(weights)
    }

    /// The longest tail of `typed` that starts some syllable.
    private func trailingSyllablePrefix(of typed: String) -> String {
        let chars = Array(typed)
        for n in stride(from: min(6, chars.count), through: 1, by: -1) {
            let tail = String(chars[(chars.count - n)...])
            if letterTable[tail] != nil || syllableIDExists(tail) { return tail }
        }
        return ""
    }
}
