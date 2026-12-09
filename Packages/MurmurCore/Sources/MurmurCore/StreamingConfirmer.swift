import Foundation

/// A transcribed segment with times in seconds relative to the audio passed in.
public struct TranscriptSegment: Equatable, Sendable {
    public var start: Float
    public var end: Float
    public var text: String
    /// Whisper's gzip compression ratio; above ~2.4 the text is a repetition loop.
    public var compressionRatio: Float

    public init(start: Float, end: Float, text: String, compressionRatio: Float = 1) {
        self.start = start
        self.end = end
        self.text = text
        self.compressionRatio = compressionRatio
    }
}

/// Live transcription without re-reading the whole utterance every pass.
///
/// Each pass transcribes only the audio after `confirmedSamples`. A segment is frozen
/// (appended to `confirmedText`, window start moved past it) only once two consecutive
/// passes agree on it, it isn't the newest segment, and it ends at least `stableMargin`
/// before the newest audio. Early passes over a second or two of audio are often wrong,
/// especially in Chinese; freezing them would lock the mistake in and poison later passes.
/// Stopping then only needs a short tail pass.
public struct StreamingConfirmer: Equatable, Sendable {
    public static let sampleRate = 16_000

    public private(set) var confirmedText = ""
    public private(set) var confirmedSamples = 0
    public private(set) var unconfirmedText = ""
    public let keepUnconfirmed: Int
    public let stableMargin: Float
    /// If nothing has been confirmable for this long (Whisper keeps changing its mind),
    /// confirm anyway so passes don't grow without bound.
    public let forceAfter: Float

    /// Previous pass's open segments, times relative to the current window start.
    private var previous: [TranscriptSegment] = []

    public init(keepUnconfirmed: Int = 1, stableMargin: Float = 1.0, forceAfter: Float = 20) {
        self.keepUnconfirmed = keepUnconfirmed
        self.stableMargin = stableMargin
        self.forceAfter = forceAfter
    }

    public var currentText: String { TextJoin.join(confirmedText, unconfirmedText) }

    static func usable(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        segments.filter {
            !Hallucination.isJunk($0.text) && !Hallucination.isRepetitive($0.text) && $0.compressionRatio <= 2.4
        }
    }

    static func key(_ text: String) -> String {
        String(text.lowercased().filter { $0.isLetter || $0.isNumber })
    }

    /// Feed one pass's segments (times relative to `confirmedSamples`).
    public mutating func update(with segments: [TranscriptSegment], windowSamples: Int) {
        let cleaned = Self.usable(segments)
        let windowSeconds = Float(windowSamples) / Float(Self.sampleRate)
        let force = windowSeconds >= forceAfter

        var count = 0
        for (i, seg) in cleaned.enumerated() {
            guard i < cleaned.count - keepUnconfirmed else { break }
            if !force {
                guard seg.end <= windowSeconds - stableMargin,
                      i < previous.count,
                      Self.key(previous[i].text) == Self.key(seg.text),
                      abs(previous[i].end - seg.end) < 0.6 else { break }
            }
            count = i + 1
        }

        if count > 0 {
            let frozen = cleaned.prefix(count)
            confirmedText = TextJoin.join([confirmedText] + frozen.map(\.text))
            let endSeconds = min(frozen.last!.end, windowSeconds)
            confirmedSamples += max(0, Int((endSeconds * Float(Self.sampleRate)).rounded()))
            // Re-base the remaining segments onto the new window start.
            previous = cleaned.dropFirst(count).map {
                TranscriptSegment(start: $0.start - endSeconds, end: $0.end - endSeconds, text: $0.text, compressionRatio: $0.compressionRatio)
            }
        } else {
            previous = cleaned
        }
        unconfirmedText = TextJoin.join(cleaned.dropFirst(count).map(\.text))
    }

    /// Feed the last pass after recording stops: everything left is confirmed.
    public mutating func finish(with segments: [TranscriptSegment]) -> String {
        confirmedText = TextJoin.join([confirmedText] + Self.usable(segments).map(\.text))
        unconfirmedText = ""
        previous = []
        return confirmedText
    }
}
