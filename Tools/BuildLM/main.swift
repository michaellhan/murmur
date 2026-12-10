// Builds the pinyin keyboard's word-pair language model (Keyboard/Resources/pinyin-lm.bin).
//
//   gzcat zh_cn.txt.gz | buildlm count Keyboard/Resources/pinyin.tsv counts.bin
//   buildlm model Keyboard/Resources/pinyin.tsv counts.bin Keyboard/Resources/pinyin-lm.bin
//
// `count` splits every line of a Chinese corpus at anything that is not a hanzi, segments each
// run into dictionary words (most probable split by the dictionary's own frequencies), and counts
// words and adjacent word pairs, with a sentence-start marker before each run.
// `model` turns the counts into what the keyboard adds to its scores (see PinyinLanguageModel):
//   - per word: log(P_mixed(w) / P_dict(w)), where P_mixed blends the corpus share with the
//     dictionary's (the dictionary's web-text counts underrate everyday speech);
//   - per context word v: log of the back-off weight λ(v) for pairs not stored;
//   - per stored pair (v, w): log(P(w | v) / P_mixed(w)), absolute-discounted and interpolated.
// Env: UNI_LAMBDA (corpus share in the unigram, default 0.6), MIN_COUNT (pairs kept, default 3),
// DISCOUNT (default 0.75).

import Foundation

let bos: UInt16 = 0

struct Vocab {
    var words: [String] = ["<s>"]
    var dictFreq: [Double] = [0]
    var byKey: [UInt64: UInt16] = [:]

    init(tsv path: String) {
        let text = try! String(contentsOfFile: path, encoding: .utf8)
        var index: [String: Int] = [:]
        for line in text.split(separator: "\n") {
            let cols = line.split(separator: "\t")
            guard cols.count >= 3, let f = Double(cols[2]) else { continue }
            let w = String(cols[1])
            if let i = index[w] {
                dictFreq[i] += f
            } else {
                index[w] = words.count
                words.append(w)
                dictFreq.append(f)
            }
        }
        precondition(words.count < 65_536, "vocabulary too large for 16-bit ids")
        for (i, w) in words.enumerated() where i > 0 {
            if let k = Vocab.key(Array(w.unicodeScalars).map { UInt16(truncatingIfNeeded: $0.value) }[...]) {
                byKey[k] = UInt16(i)
            }
        }
    }

    /// Up to four BMP characters packed into one integer.
    static func key(_ s: ArraySlice<UInt16>) -> UInt64? {
        guard s.count >= 1, s.count <= 4 else { return nil }
        var k: UInt64 = 0
        for c in s { k = (k << 16) | UInt64(c) }
        return k | (UInt64(s.count) << 62)
    }
}

func isHanzi(_ v: UInt32) -> Bool {
    (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) || v == 0x3007
}

// MARK: count

func count(tsv: String, out: String) {
    let vocab = Vocab(tsv: tsv)
    let total = vocab.dictFreq.reduce(0, +)
    let cost: [Double] = vocab.dictFreq.map { $0 > 0 ? -log($0 / total) : 0 }
    let oovCost = -log(0.1 / total)

    var uni = [UInt64](repeating: 0, count: vocab.words.count)
    var pairs: [UInt32: UInt32] = [:]
    pairs.reserveCapacity(16_000_000)
    var lines = 0, chars = 0, oov = 0

    var run: [UInt16] = []
    var best: [Double] = []
    var back: [Int] = []
    var ids: [Int32] = []

    func flush() {
        let n = run.count
        guard n > 0 else { return }
        chars += n
        best = [Double](repeating: .infinity, count: n + 1)
        back = [Int](repeating: 0, count: n + 1)
        ids = [Int32](repeating: -1, count: n + 1)
        best[0] = 0
        for i in 0..<n where best[i] < .infinity {
            var matchedOne = false
            for len in 1...min(4, n - i) {
                guard let k = Vocab.key(run[i..<(i + len)]), let id = vocab.byKey[k] else { continue }
                if len == 1 { matchedOne = true }
                let c = best[i] + cost[Int(id)]
                if c < best[i + len] { best[i + len] = c; back[i + len] = i; ids[i + len] = Int32(id) }
            }
            if !matchedOne {
                let c = best[i] + oovCost
                if c < best[i + 1] { best[i + 1] = c; back[i + 1] = i; ids[i + 1] = -1 }
            }
        }
        var seq: [Int32] = []
        var j = n
        while j > 0 { seq.append(ids[j]); j = back[j] }
        var prev: Int32 = Int32(bos)
        for id in seq.reversed() {
            if id < 0 { oov += 1; prev = -1; continue }
            uni[Int(id)] += 1
            if prev >= 0 { pairs[(UInt32(prev) << 16) | UInt32(id), default: 0] += 1 }
            prev = id
        }
        uni[Int(bos)] += 1
        run.removeAll(keepingCapacity: true)
    }

    while let line = readLine(strippingNewline: true) {
        lines += 1
        for s in line.unicodeScalars {
            if isHanzi(s.value) { run.append(UInt16(s.value)) } else { flush() }
        }
        flush()
        if lines % 1_000_000 == 0 {
            FileHandle.standardError.write("\(lines / 1_000_000)M lines, \(chars / 1_000_000)M hanzi, \(pairs.count) pairs\n".data(using: .utf8)!)
        }
    }

    // counts.bin: u32 vocabCount, u64 uni[vocabCount], u32 pairCount, (u32 key, u32 count)* sorted, count >= 2
    var data = Data()
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    put(UInt32(vocab.words.count))
    for u in uni { put(u) }
    let kept = pairs.filter { $0.value >= 2 }.sorted { $0.key < $1.key }
    put(UInt32(kept.count))
    for (k, c) in kept { put(k); put(c) }
    try! data.write(to: URL(fileURLWithPath: out))
    print("lines \(lines), hanzi \(chars), oov chars \(oov), tokens \(uni.reduce(0, +)), distinct pairs \(pairs.count), kept (>=2) \(kept.count)")
}

// MARK: model

func model(tsv: String, countsPath: String, out: String) {
    let env = ProcessInfo.processInfo.environment
    let uniLambda = Double(env["UNI_LAMBDA"] ?? "") ?? 0.6
    let minCount = UInt32(env["MIN_COUNT"] ?? "") ?? 3
    let discount = Double(env["DISCOUNT"] ?? "") ?? 0.75

    let vocab = Vocab(tsv: tsv)
    let counts = try! Data(contentsOf: URL(fileURLWithPath: countsPath))
    var off = 0
    func get<T: FixedWidthInteger>(_: T.Type) -> T {
        let v = counts.subdata(in: off..<(off + MemoryLayout<T>.size)).withUnsafeBytes { $0.loadUnaligned(as: T.self) }
        off += MemoryLayout<T>.size
        return T(littleEndian: v)
    }
    let vc = Int(get(UInt32.self))
    precondition(vc == vocab.words.count, "counts were made from a different dictionary")
    var uni = [Double](repeating: 0, count: vc)
    for i in 0..<vc { uni[i] = Double(get(UInt64.self)) }
    let pc = Int(get(UInt32.self))
    var keys = [UInt32](); keys.reserveCapacity(pc)
    var cnts = [UInt32](); cnts.reserveCapacity(pc)
    for _ in 0..<pc { keys.append(get(UInt32.self)); cnts.append(get(UInt32.self)) }

    // Unigram: blend of corpus share and dictionary share (words only, not <s>).
    let dictTotal = vocab.dictFreq.reduce(0, +)
    let corpusTotal = uni.dropFirst().reduce(0, +)
    var pMixed = [Double](repeating: 0, count: vc)
    var uniAdj = [Float](repeating: 0, count: vc)
    for i in 1..<vc {
        let pd = vocab.dictFreq[i] / dictTotal
        let pcorp = uni[i] / corpusTotal
        pMixed[i] = uniLambda * pcorp + (1 - uniLambda) * pd
        uniAdj[i] = Float(log(pMixed[i] / pd))
    }

    // Context totals come from all pairs counted (including the ones dropped as singletons):
    // c(v) is the number of times v was followed by a dictionary word.
    var ctx = [Double](repeating: 0, count: vc)
    // Pairs seen once were dropped by `count`; approximate their share from the unigram count of v.
    for i in 0..<vc { ctx[i] = uni[i] }
    // Kept mass per context.
    var keptMass = [Double](repeating: 0, count: vc)
    var outKeys: [UInt32] = []
    var outVals: [Int16] = []
    var keptIdx: [Int] = []
    for (j, k) in keys.enumerated() where cnts[j] >= minCount {
        let v = Int(k >> 16)
        guard ctx[v] > 0 else { continue }
        keptMass[v] += (Double(cnts[j]) - discount) / ctx[v]
        keptIdx.append(j)
    }
    var logLambda = [Float](repeating: 0, count: vc)
    var lambda = [Double](repeating: 1, count: vc)
    for v in 0..<vc where ctx[v] > 0 {
        lambda[v] = max(1 - keptMass[v], 1e-4)
        logLambda[v] = Float(log(lambda[v]))
    }
    for j in keptIdx {
        let k = keys[j]
        let v = Int(k >> 16), w = Int(k & 0xFFFF)
        guard pMixed[w] > 0 else { continue }
        let p = (Double(cnts[j]) - discount) / ctx[v] + lambda[v] * pMixed[w]
        let adj = log(p / pMixed[w])
        outKeys.append(k)
        outVals.append(Int16(max(-32767, min(32767, (adj * 1024).rounded()))))
    }

    // pinyin-lm.bin, little endian:
    //   "MLM1", u32 vocabCount, u32 pairCount, u32 vocabBytes, vocab (UTF-8, "\n"-joined),
    //   zero padding to 4, f32 uniAdj[vocabCount], f32 logLambda[vocabCount],
    //   u32 keys[pairCount] (context << 16 | word, ascending), i16 adj×1024[pairCount]
    var data = Data("MLM1".utf8)
    func put<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
    let vocabBytes = Data(vocab.words.joined(separator: "\n").utf8)
    put(UInt32(vc)); put(UInt32(outKeys.count)); put(UInt32(vocabBytes.count))
    data.append(vocabBytes)
    while data.count % 4 != 0 { data.append(0) }
    for f in uniAdj { put(f.bitPattern) }
    for f in logLambda { put(f.bitPattern) }
    for k in outKeys { put(k) }
    for v in outVals { put(UInt16(bitPattern: v)) }
    try! data.write(to: URL(fileURLWithPath: out))
    print("vocab \(vc), pairs \(outKeys.count) (min count \(minCount)), \(data.count / 1024) KB, uni λ \(uniLambda), D \(discount)")
}

let args = CommandLine.arguments
switch args.count > 1 ? args[1] : "" {
case "count" where args.count == 4: count(tsv: args[2], out: args[3])
case "model" where args.count == 5: model(tsv: args[2], countsPath: args[3], out: args[4])
default:
    print("usage: buildlm count <pinyin.tsv> <counts.bin> < corpus.txt\n       buildlm model <pinyin.tsv> <counts.bin> <out.bin>")
    exit(2)
}
