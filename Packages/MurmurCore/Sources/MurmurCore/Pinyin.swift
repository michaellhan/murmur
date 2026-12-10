import Foundation

/// One choice in the pinyin candidate bar.
public struct PinyinCandidate: Equatable, Sendable {
    public let text: String
    /// How many characters of the typed input this candidate covers, counted from the start.
    public let consumed: Int
    /// True for a guess built from several dictionary words (or a phrase learned from one),
    /// which is worth remembering as a whole when picked.
    public let isPhrase: Bool

    public init(text: String, consumed: Int, isPhrase: Bool = false) {
        self.text = text
        self.consumed = consumed
        self.isPhrase = isPhrase
    }
}

/// A pinyin → hanzi dictionary and the matcher over it.
///
/// Entries are kept sorted by their syllable sequence, so every prefix of syllables names one
/// contiguous range: the matcher walks that implicit trie by binary search instead of building
/// one, which keeps the keyboard extension's memory small.
///
/// Input may be full syllables ("nihao"), an unfinished last syllable ("zhongg"), initials only
/// ("zg" → 中国), or any mix; an apostrophe forces a syllable break ("xi'an").
public final class PinyinDictionary: @unchecked Sendable {
    private let syllables: [String]
    private let syllableID: [String: UInt16]
    /// Every prefix of every syllable (and every syllable) → the syllable ids that start with it.
    private let byPrefix: [String: [UInt16]]
    private let seq: [UInt16]
    private let start: [Int32]
    private let length: [UInt8]
    private let words: [String]
    private let logFreq: [Float]
    private let logTotal: Float
    /// Word-pair statistics, when bundled; `entryWord` maps each entry to its id there.
    private let model: PinyinLanguageModel?
    private let entryWord: [UInt16]
    private static let noWord = UInt16.max
    /// Each start of a syllable ("" included) → how often each letter comes next, weighted by
    /// how common the syllables are. Drives the touch targets of the pinyin keyboard.
    let letterTable: [String: [Character: Float]]

    /// Extra weight for words the person has picked before (text → log-scale bonus).
    public var boost: [String: Float] = [:]
    /// Phrases the person picked for an exact input (key from `phraseKey`), offered first when
    /// they type it again.
    public var learnedPhrases: [String: String] = [:]

    /// The form typed input is learned under: lower case, letters and apostrophes only.
    public static func phraseKey(_ raw: String) -> String {
        String(raw.lowercased().filter { $0 == "'" || ($0.isASCII && $0.isLetter) })
    }

    static let initials: Set<String> = [
        "b", "p", "m", "f", "d", "t", "n", "l", "g", "k", "h", "j", "q", "x",
        "zh", "ch", "sh", "r", "z", "c", "s", "y", "w",
    ]
    private static let abbreviationPenalty: Float = 6
    private static let partialPenalty: Float = 2
    /// How many whole-input sentence guesses lead the candidate bar.
    static let sentenceCount = 3
    /// Paths kept per position, and words tried per step, when the word-pair model is on.
    static let modelBeam = 20

    /// Parses lines of "syllables<TAB>word<TAB>frequency", syllables separated by spaces.
    public init(tsv: String, model: PinyinLanguageModel? = nil) {
        var rows: [(sylls: [Substring], word: String, freq: Float)] = []
        rows.reserveCapacity(60_000)
        var names = Set<String>()
        for line in tsv.split(separator: "\n", omittingEmptySubsequences: true) {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 3, let freq = Float(cols[2]), freq > 0 else { continue }
            let sylls = cols[0].split(separator: " ")
            guard !sylls.isEmpty, sylls.count < 255 else { continue }
            for s in sylls { names.insert(String(s)) }
            rows.append((sylls, String(cols[1]), freq))
        }

        let sortedNames = names.sorted()
        var ids: [String: UInt16] = [:]
        for (i, name) in sortedNames.enumerated() { ids[name] = UInt16(i) }
        var prefixes: [String: [UInt16]] = [:]
        for (i, name) in sortedNames.enumerated() {
            for n in 1...name.count {
                prefixes[String(name.prefix(n)), default: []].append(UInt16(i))
            }
        }

        let encoded: [(ids: [UInt16], word: String, freq: Float)] = rows.map { row in
            (row.sylls.map { ids[String($0)]! }, row.word, row.freq)
        }.sorted { a, b in a.ids.lexicographicallyPrecedes(b.ids) }

        var seq: [UInt16] = []
        var start: [Int32] = []
        var length: [UInt8] = []
        var words: [String] = []
        var logFreq: [Float] = []
        var total: Float = 0
        var syllableWeight = [Float](repeating: 0, count: sortedNames.count)
        seq.reserveCapacity(encoded.count * 2)
        for entry in encoded {
            for id in entry.ids { syllableWeight[Int(id)] += entry.freq }
            start.append(Int32(seq.count))
            length.append(UInt8(entry.ids.count))
            seq.append(contentsOf: entry.ids)
            words.append(entry.word)
            logFreq.append(log(entry.freq))
            total += entry.freq
        }

        var table: [String: [Character: Float]] = [:]
        for (i, name) in sortedNames.enumerated() {
            let chars = Array(name)
            for n in 0..<chars.count {
                table[String(chars[..<n]), default: [:]][chars[n], default: 0] += syllableWeight[i]
            }
        }
        self.letterTable = table
        self.syllables = sortedNames
        self.syllableID = ids
        self.byPrefix = prefixes
        self.seq = seq
        self.start = start
        self.length = length
        self.words = words
        var entryWord = [UInt16](repeating: Self.noWord, count: words.count)
        if let model {
            for i in words.indices {
                guard let id = model.id(of: words[i]) else { continue }
                entryWord[i] = id
                logFreq[i] += model.unigramAdjustment(id)
            }
        }

        self.logFreq = logFreq
        self.logTotal = log(max(total, 1))
        self.model = model
        self.entryWord = entryWord
    }

    public convenience init(contentsOf url: URL, model: PinyinLanguageModel? = nil) throws {
        self.init(tsv: try String(contentsOf: url, encoding: .utf8), model: model)
    }

    public var count: Int { words.count }

    func syllableIDExists(_ name: String) -> Bool { syllableID[name] != nil }

    // MARK: Candidates

    /// Candidates for the typed input, best first: the likeliest readings of the whole input
    /// (one word or several), then the other words covering all of it, then words covering a
    /// leading part of it (longest first), so picking one leaves the rest still being typed.
    /// `context` is the text before the input, which the word-pair model conditions on.
    public func candidates(for raw: String, context: String? = nil, limit: Int = 80) -> [PinyinCandidate] {
        let input = Input(raw)
        guard !input.letters.isEmpty else { return [] }

        let found = matches(in: input, from: 0, allowAbbreviation: true)
        var ranked = found.map { m -> (text: String, consumed: Int, score: Float) in
            (words[m.entry], input.rawEnd(m.end), m.score + bonus(m.entry))
        }
        ranked.sort { a, b in
            if a.consumed != b.consumed { return a.consumed > b.consumed }
            return a.score > b.score
        }

        var out: [PinyinCandidate] = []
        var seen = Set<String>()
        func add(_ text: String, _ consumed: Int, phrase: Bool = false) {
            guard !text.isEmpty, seen.insert(text).inserted else { return }
            out.append(PinyinCandidate(text: text, consumed: consumed, isPhrase: phrase))
        }

        let full = input.raw.count
        if let learned = learnedPhrases[Self.phraseKey(raw)] {
            add(learned, full, phrase: true)
        }
        let start = context.flatMap { model?.context(before: $0) } ?? Self.noWord
        for sentence in sentences(for: input, keep: Self.sentenceCount, context: start) {
            add(sentence.text, full, phrase: sentence.words > 1)
        }
        for item in ranked {
            add(item.text, item.consumed)
            if out.count >= limit { break }
        }
        if out.isEmpty || out.first?.consumed != full, input.letters.count == 1 {
            // A lone letter with nothing to match still deserves something to pick.
            add(input.raw, full)
        }
        return out
    }

    /// The input split into syllables for display, e.g. "nihaoma" → "ni hao ma", "zhongg" →
    /// "zhong g". Letters that fit no syllable are kept as they are.
    public func segmented(_ raw: String) -> String {
        let input = Input(raw)
        let n = input.letters.count
        guard n > 0 else { return "" }
        // Fewest pieces wins; a piece is a full syllable or, at the end, a syllable prefix.
        var best = [Int](repeating: Int.max, count: n + 1)
        var back = [Int](repeating: -1, count: n + 1)
        best[0] = 0
        for i in 0..<n where best[i] != Int.max {
            for len in 1...min(6, n - i) {
                guard !input.hasBreak(inside: i, i + len) else { break }
                let piece = input.text(i, i + len)
                let ok = syllableID[piece] != nil || (i + len == n && byPrefix[piece] != nil)
                let cost = best[i] + (ok ? 1 : 3)
                if (ok || len == 1), cost < best[i + len] {
                    best[i + len] = cost
                    back[i + len] = i
                }
            }
        }
        var pieces: [String] = []
        var j = n
        while j > 0 {
            let i = back[j]
            pieces.append(input.text(i, j))
            j = i
        }
        return pieces.reversed().joined(separator: " ")
    }

    // MARK: Matching

    private struct Match {
        let entry: Int
        let end: Int
        let score: Float
    }

    /// Every dictionary word that matches the input starting at letter `from`.
    private func matches(in input: Input, from: Int, allowAbbreviation: Bool) -> [Match] {
        var out: [Match] = []
        walk(input, at: from, range: 0..<words.count, depth: 0, penalty: 0,
             allowAbbreviation: allowAbbreviation, into: &out)
        return out
    }

    private func walk(_ input: Input, at p: Int, range: Range<Int>, depth: Int, penalty: Float,
                      allowAbbreviation: Bool, into out: inout [Match]) {
        let n = input.letters.count
        guard p < n, depth < 8 else { return }

        func step(_ id: UInt16, to next: Int, extra: Float) {
            let sub = narrow(range, depth: depth, to: id)
            guard !sub.isEmpty else { return }
            var i = sub.lowerBound
            while i < sub.upperBound, Int(length[i]) == depth + 1 {
                out.append(Match(entry: i, end: next, score: logFreq[i] - penalty - extra))
                i += 1
            }
            if i < sub.upperBound {
                walk(input, at: next, range: i..<sub.upperBound, depth: depth + 1, penalty: penalty + extra,
                     allowAbbreviation: allowAbbreviation, into: &out)
            }
        }

        // Full syllables.
        for len in 1...min(6, n - p) {
            if input.hasBreak(inside: p, p + len) { break }
            if let id = syllableID[input.text(p, p + len)] {
                step(id, to: p + len, extra: 0)
            }
        }
        // The unfinished last syllable.
        if !input.hasBreak(inside: p, n), n - p <= 6, let ids = byPrefix[input.text(p, n)] {
            let typed = input.text(p, n)
            for id in ids where syllables[Int(id)] != typed {
                step(id, to: n, extra: Self.partialPenalty)
            }
        }
        // Initials standing for whole syllables ("zg" → zhong guo).
        guard allowAbbreviation else { return }
        for len in [2, 1] where p + len < n && !input.hasBreak(inside: p, p + len) {
            let token = input.text(p, p + len)
            guard Self.initials.contains(token), let ids = byPrefix[token] else { continue }
            for id in ids where syllables[Int(id)] != token {
                step(id, to: p + len, extra: Self.abbreviationPenalty)
            }
        }
    }

    /// The part of `range` (entries sharing their first `depth` syllables) whose next syllable is `id`.
    private func narrow(_ range: Range<Int>, depth: Int, to id: UInt16) -> Range<Int> {
        func key(_ i: Int) -> Int {
            Int(length[i]) > depth ? Int(seq[Int(start[i]) + depth]) : -1
        }
        let target = Int(id)
        var lo = range.lowerBound, hi = range.upperBound
        while lo < hi {
            let mid = (lo + hi) / 2
            if key(mid) < target { lo = mid + 1 } else { hi = mid }
        }
        let first = lo
        hi = range.upperBound
        while lo < hi {
            let mid = (lo + hi) / 2
            if key(mid) <= target { lo = mid + 1 } else { hi = mid }
        }
        return first..<lo
    }

    private func bonus(_ entry: Int) -> Float {
        boost[words[entry]] ?? 0
    }

    /// The likeliest runs of words covering all of the input, best first (up to `keep`). Syllables
    /// may be typed as initials ("wysjl" → 我要睡觉了); each costs `abbreviationPenalty`, so full
    /// spellings win when they are typed.
    /// With a word-pair model each step also scores how well a word follows the one before it
    /// (`context` is the word before the input, or `noWord`).
    private func sentences(for input: Input, keep: Int, context: UInt16) -> [(text: String, words: Int, score: Float)] {
        struct Path {
            let score: Float
            let from: Int
            let rank: Int
            let entry: Int
            let word: UInt16
        }
        let n = input.letters.count
        let beam = model == nil ? keep + 2 : Self.modelBeam
        var paths = [[Path]](repeating: [], count: n + 1)
        paths[0] = [Path(score: 0, from: -1, rank: -1, entry: -1, word: context)]
        for i in 0..<n where !paths[i].isEmpty {
            // The strongest few words per end position.
            var top: [Int: [Match]] = [:]
            for m in matches(in: input, from: i, allowAbbreviation: true) {
                top[m.end, default: []].append(
                    Match(entry: m.entry, end: m.end, score: m.score + bonus(m.entry)))
            }
            for (end, ms) in top {
                let words = ms.sorted { $0.score > $1.score }.prefix(beam)
                var next = paths[end]
                for (rank, p) in paths[i].enumerated() {
                    for m in words {
                        let w = entryWord[m.entry]
                        var pair: Float = 0
                        if let model, p.word != Self.noWord, w != Self.noWord {
                            pair = model.adjustment(after: p.word, w)
                        }
                        next.append(Path(score: p.score + m.score - logTotal + pair,
                                         from: i, rank: rank, entry: m.entry, word: w))
                    }
                }
                next.sort { $0.score > $1.score }
                paths[end] = Array(next.prefix(beam))
            }
        }

        var out: [(text: String, words: Int, score: Float)] = []
        var seen = Set<String>()
        for final in paths[n] {
            var parts: [String] = []
            var p = final
            while p.from >= 0 {
                parts.append(words[p.entry])
                p = paths[p.from][p.rank]
            }
            let text = parts.reversed().joined()
            guard seen.insert(text).inserted else { continue }
            out.append((text, parts.count, final.score))
            if out.count == keep { break }
        }
        return out
    }
}

/// Typed pinyin as letters plus where apostrophes forced a break.
private struct Input {
    let raw: String
    let letters: [Character]
    /// breaks[i] is true when an apostrophe sits right before letter i.
    let breaks: [Bool]
    /// rawIndex[i]: position in `raw` just after letter i-1 (rawIndex[0] = 0).
    private let rawIndex: [Int]

    init(_ raw: String) {
        var letters: [Character] = []
        var breaks: [Bool] = []
        var rawIndex: [Int] = [0]
        var pendingBreak = false
        var offset = 0
        for ch in raw.lowercased() {
            offset += 1
            if ch == "'" {
                pendingBreak = true
                continue
            }
            guard ch.isASCII, ch.isLetter else { continue }
            letters.append(ch)
            breaks.append(pendingBreak)
            rawIndex.append(offset)
            pendingBreak = false
        }
        self.raw = raw
        self.letters = letters
        self.breaks = breaks
        self.rawIndex = rawIndex
    }

    func text(_ a: Int, _ b: Int) -> String {
        var s = String(letters[a..<b])
        // ü is typed as v; the dictionary spells lüe/nüe as lue/nue.
        if s.hasSuffix("ve"), s.count >= 3 { s = String(s.dropLast(2)) + "ue" }
        return s
    }

    /// True if an apostrophe falls strictly inside letters a..<b.
    func hasBreak(inside a: Int, _ b: Int) -> Bool {
        guard b - a > 1 else { return false }
        return breaks[(a + 1)..<b].contains(true)
    }

    /// Raw length up to letter `end`, counting a trailing apostrophe as typed.
    func rawEnd(_ end: Int) -> Int {
        end >= letters.count ? raw.count : rawIndex[end]
    }
}

/// The pinyin being typed and the words already picked from it, until it is all committed.
public struct PinyinComposer: Equatable, Sendable {
    /// Typed pinyin not yet turned into characters.
    public private(set) var pending = ""
    /// Words picked so far, each with the pinyin it replaced (so backspace can undo a pick).
    public private(set) var picked: [Pick] = []

    public struct Pick: Equatable, Sendable {
        public let text: String
        public let pinyin: String
    }

    public init() {}

    public var isComposing: Bool { !pending.isEmpty || !picked.isEmpty }
    public var pickedText: String { picked.map(\.text).joined() }

    public mutating func type(_ letter: Character) {
        pending.append(letter)
    }

    public mutating func backspace() {
        if !pending.isEmpty {
            pending.removeLast()
        } else if let last = picked.popLast() {
            pending = last.pinyin
        }
    }

    /// Picks a candidate. Returns the text to insert once nothing is left to type, else nil.
    public mutating func choose(_ candidate: PinyinCandidate) -> String? {
        let used = min(candidate.consumed, pending.count)
        picked.append(Pick(text: candidate.text, pinyin: String(pending.prefix(used))))
        pending = String(pending.dropFirst(used))
        while pending.hasPrefix("'") { pending.removeFirst() }
        guard pending.isEmpty else { return nil }
        let text = pickedText
        reset()
        return text
    }

    /// Everything typed, as is: picked words plus the raw pinyin still pending.
    public mutating func commitRaw() -> String {
        let text = pickedText + pending.replacingOccurrences(of: "'", with: "")
        reset()
        return text
    }

    public mutating func reset() {
        pending = ""
        picked = []
    }
}
