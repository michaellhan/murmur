import Foundation

/// Word-pair statistics from everyday Chinese (film and TV subtitles), built by Tools/BuildLM.
///
/// It corrects the pinyin dictionary's scores rather than replacing them: a per-word unigram
/// adjustment (the dictionary's web-text counts underrate speech), and for a word following
/// another, log(P(word | previous) / P(word)). The file is memory-mapped, so its pages stay
/// clean and shared instead of counting against the keyboard extension's memory.
public final class PinyinLanguageModel: @unchecked Sendable {
    public static let sentenceStart: UInt16 = 0

    private let base: UnsafeRawPointer
    private let size: Int
    private let uniAdj: UnsafePointer<Float>
    private let logLambda: UnsafePointer<Float>
    private let keys: UnsafePointer<UInt32>
    private let values: UnsafePointer<Int16>
    private let pairCount: Int
    private let ids: [String: UInt16]

    public enum LoadError: Error { case unreadable, badFormat }

    public init(contentsOf url: URL) throws {
        let fd = open(url.path, O_RDONLY)
        guard fd >= 0 else { throw LoadError.unreadable }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_size >= 16 else { throw LoadError.badFormat }
        let size = Int(st.st_size)
        guard let map = mmap(nil, size, PROT_READ, MAP_PRIVATE, fd, 0), map != MAP_FAILED else {
            throw LoadError.unreadable
        }
        let base = UnsafeRawPointer(map)
        func u32(_ at: Int) -> Int { Int(UInt32(littleEndian: base.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
        let vocabCount = u32(4), pairCount = u32(8), vocabBytes = u32(12)
        var off = 16 + vocabBytes
        off = (off + 3) & ~3
        let needed = off + vocabCount * 8 + pairCount * 6
        guard base.load(as: UInt32.self) == UInt32(littleEndian: 0x314D_4C4D),  // "MLM1"
              vocabCount > 0, vocabCount <= 65_536, needed <= size else {
            munmap(map, size)
            throw LoadError.badFormat
        }

        let text = String(decoding: UnsafeRawBufferPointer(start: base + 16, count: vocabBytes), as: UTF8.self)
        var ids: [String: UInt16] = [:]
        ids.reserveCapacity(vocabCount)
        for (i, word) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where i > 0 {
            ids[String(word)] = UInt16(i)
        }

        self.base = base
        self.size = size
        self.uniAdj = (base + off).assumingMemoryBound(to: Float.self)
        self.logLambda = (base + off + vocabCount * 4).assumingMemoryBound(to: Float.self)
        self.keys = (base + off + vocabCount * 8).assumingMemoryBound(to: UInt32.self)
        self.values = (base + off + vocabCount * 8 + pairCount * 4).assumingMemoryBound(to: Int16.self)
        self.pairCount = pairCount
        self.ids = ids
    }

    deinit {
        munmap(UnsafeMutableRawPointer(mutating: base), size)
    }

    public func id(of word: String) -> UInt16? { ids[word] }

    /// Log-ratio by which the corpus moves a word's unigram probability.
    func unigramAdjustment(_ id: UInt16) -> Float { uniAdj[Int(id)] }

    /// log(P(word | previous) / P(word)).
    func adjustment(after previous: UInt16, _ word: UInt16) -> Float {
        let key = UInt32(previous) << 16 | UInt32(word)
        var lo = 0, hi = pairCount
        while lo < hi {
            let mid = (lo + hi) >> 1
            if keys[mid] < key { lo = mid + 1 } else { hi = mid }
        }
        if lo < pairCount, keys[lo] == key { return Float(values[lo]) / 1024 }
        return logLambda[Int(previous)]
    }

    /// The context word for text that comes before the input: the start-of-sentence marker after
    /// nothing, whitespace or punctuation, else the longest dictionary word the text ends with.
    func context(before text: String) -> UInt16? {
        guard let last = text.unicodeScalars.last, Self.isHanzi(last) else { return Self.sentenceStart }
        let tail = Array(text.suffix(4))
        for n in stride(from: tail.count, through: 1, by: -1) {
            if let id = ids[String(tail[(tail.count - n)...])] { return id }
        }
        return nil
    }

    static func isHanzi(_ s: Unicode.Scalar) -> Bool {
        (0x4E00...0x9FFF).contains(s.value) || (0x3400...0x4DBF).contains(s.value)
    }
}
