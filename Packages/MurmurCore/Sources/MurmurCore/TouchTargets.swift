import CoreGraphics
import Foundation

/// Language-aware hit testing for letter keys, as the system keyboard does it: the keys stay
/// where they are drawn, but a tap near the edge between two keys goes to the letter that is
/// likelier to come next. A tap well inside a key always types that key.
public enum TouchTargets {
    /// Spread of a tap around the key the finger meant, as a fraction of the key pitch.
    static let spread: CGFloat = 0.42
    /// The same, up and down. Tighter: rows are further apart than keys, and a tap inside a
    /// drawn key should never go to the row above or below it.
    static let spreadDown: CGFloat = 0.33
    /// The most a letter's likelihood may count, in nats either way. With `spread` this moves
    /// the edge between two keys by at most about a fifth of a key.
    public static let priorLimit: Float = 0.55

    /// The letter key a touch at `point` means. `keys` are the letter keys' frames; `prior`
    /// gives each letter's log-likelihood relative to the others (missing letters count as 0).
    /// `pitch` is the distance from one key's centre to the next, across and down.
    public static func choose(_ point: CGPoint, keys: [(letter: Character, frame: CGRect)],
                              prior: [Character: Float], pitch: CGSize) -> Int? {
        guard !keys.isEmpty, pitch.width > 0, pitch.height > 0 else { return nil }
        let sx = spread * pitch.width, sy = spreadDown * pitch.height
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

    // MARK: Slides and the space bar

    /// How far a finger must travel from where it landed before the key under it can change.
    /// Thumbs roll a few points during a tap; without this a tap near an edge types the
    /// neighbour. A deliberate slide to fix a miss travels much further.
    public static func slideThreshold(pitch: CGFloat) -> CGFloat { pitch * 0.3 }

    /// How far (pt) the edge between the bottom letter row and the space bar moves towards the
    /// letters, for a likelihood of space from -1 (a space makes no sense here) to 1 (the word
    /// is finished). Stays inside the gap when a space is likely and takes at most a sliver of
    /// the space bar's top when it isn't.
    public static func spaceEdgeShift(bias: Float) -> CGFloat {
        CGFloat(max(-1, min(1, bias))) * 5
    }

    /// Short words that are finished as they stand (a spell checker also accepts stray letter
    /// pairs, which mustn't count as a word waiting for its space).
    static let shortWords: Set<String> = [
        "a", "i", "to", "of", "in", "it", "is", "be", "as", "at", "so", "we", "he", "by", "or", "on",
        "do", "if", "me", "my", "up", "an", "go", "no", "us", "am", "ok", "hi", "oh",
    ]

    /// How likely a space is after `word` (the letters typed since the last space), -1 to 1.
    /// `isWord`: a dictionary has it. `canContinue`: longer words start with it.
    public static func spaceBias(word: String, isWord: Bool, canContinue: Bool) -> Float {
        // Nothing typed: a letter starts the next word.
        if word.isEmpty { return -0.6 }
        if isWord, word.count >= 3 || shortWords.contains(word.lowercased()) { return canContinue ? 0.5 : 0.9 }
        // An unfinished word: a letter is far likelier. Unknown letters (a name, slang): no view.
        return canContinue ? -0.6 : 0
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

/// Where this person's taps land relative to the middle of the keys they meant, learned as they
/// type and taken off each new tap before it is matched to a key. Thumbs miss in a steady
/// direction (low, and towards the hand's own side), so each half of the keyboard keeps its own
/// average, and the space bar its own height. Measured on the phone (2026-12-10): this user's
/// left thumb lands 6.3 pt low and the right 3.1 pt low and 3.3 pt left, enough to put many
/// taps in the row below when nothing is taken off.
public struct TouchBias: Codable, Equatable, Sendable {
    public struct Side: Codable, Equatable, Sendable {
        public var dx: Double = 0
        public var dy: Double = 0
        public var count: Double = 0
        public init() {}
        public init(dx: Double, dy: Double, count: Double) {
            self.dx = dx
            self.dy = dy
            self.count = count
        }
    }
    public var left = Side()
    public var right = Side()
    /// Taps on the space bar: only how high or low they land is used.
    public var bottom = Side()

    /// Before anything is learned: thumbs land a little below what they aim at.
    static let usualDrop: Double = 3.5
    /// How many taps that starting guess is worth against what has been measured.
    static let priorWeight: Double = 12
    /// The most a tap is ever moved, across and down (pt).
    public static let limit = CGSize(width: 6, height: 11)

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        left = try c.decodeIfPresent(Side.self, forKey: .left) ?? Side()
        right = try c.decodeIfPresent(Side.self, forKey: .right) ?? Side()
        bottom = try c.decodeIfPresent(Side.self, forKey: .bottom) ?? Side()
    }

    private static func estimate(_ side: Side) -> CGSize {
        let total = side.count + priorWeight
        let dx = side.dx * side.count / total
        let dy = (side.dy * side.count + usualDrop * priorWeight) / total
        return CGSize(width: max(-limit.width, min(limit.width, CGFloat(dx))),
                      height: max(-limit.height, min(limit.height, CGFloat(dy))))
    }

    /// What to subtract from a tap on that half before matching it to a key: the whole measured
    /// miss (the starting guess, until there are taps to go on).
    public func correction(leftHalf: Bool) -> CGSize {
        Self.estimate(leftHalf ? left : right)
    }

    /// How far below the middle of the space bar its taps land.
    public var bottomDrop: CGFloat { Self.estimate(bottom).height }

    /// Records a tap that landed `offset` from the middle of the key it typed. `pitch` is the
    /// distance between key centres. Only taps that, once corrected, sit clearly on their key
    /// count: one near an edge may have been meant for the neighbour, and learning from those
    /// would drag the average towards whichever way the keys were already being misread.
    public mutating func learn(offset: CGSize, leftHalf: Bool, pitch: CGSize) {
        let now = correction(leftHalf: leftHalf)
        guard abs(offset.width - now.width) < pitch.width * 0.45,
              abs(offset.height - now.height) < pitch.height * 0.42 else { return }
        if leftHalf { Self.add(offset, to: &left) } else { Self.add(offset, to: &right) }
    }

    /// Records a tap on the space bar that landed `dy` below its middle.
    public mutating func learnBottom(dy: CGFloat, pitch: CGSize) {
        guard abs(dy - bottomDrop) < pitch.height * 0.42 else { return }
        Self.add(CGSize(width: 0, height: dy), to: &bottom)
    }

    private static func add(_ offset: CGSize, to side: inout Side) {
        side.count = min(side.count + 1, 400)
        // A plain average at first, then a slow moving one that follows changes of grip.
        let rate = 1 / min(side.count, 150)
        side.dx += (Double(offset.width) - side.dx) * rate
        side.dy += (Double(offset.height) - side.dy) * rate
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
