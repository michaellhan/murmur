import Foundation

/// A transcribed segment with times in seconds relative to the audio passed in.
public struct TranscriptSegment: Equatable, Sendable {
    public var start: Float
    public var end: Float
    public var text: String

    public init(start: Float, end: Float, text: String) {
        self.start = start
        self.end = end
        self.text = text
    }
}

/// Live transcription without re-reading the whole utterance every pass.
///
/// Each pass transcribes only the audio after `confirmedSamples`. All segments but the
/// newest `keepUnconfirmed` are frozen: their text is appended to `confirmedText` and the
/// window start moves past them. The newest segments stay open because Whisper often
/// revises the end of what it just heard. Stopping then only needs a short tail pass.
public struct StreamingConfirmer: Equatable, Sendable {
    public static let sampleRate = 16_000

    public private(set) var confirmedText = ""
    public private(set) var confirmedSamples = 0
    public private(set) var unconfirmedText = ""
    public let keepUnconfirmed: Int

    public init(keepUnconfirmed: Int = 1) {
        self.keepUnconfirmed = keepUnconfirmed
    }

    public var currentText: String { TextJoin.join(confirmedText, unconfirmedText) }

    /// Feed one pass's segments (times relative to `confirmedSamples`).
    public mutating func update(with segments: [TranscriptSegment], windowSamples: Int) {
        let cleaned = segments.filter { !Hallucination.isJunk($0.text) }
        if cleaned.count > keepUnconfirmed {
            let toConfirm = cleaned.prefix(cleaned.count - keepUnconfirmed)
            confirmedText = TextJoin.join([confirmedText] + toConfirm.map(\.text))
            let endSample = Int((toConfirm.last!.end * Float(Self.sampleRate)).rounded())
            // Never move past the audio we actually had, and never backwards.
            confirmedSamples += max(0, min(endSample, windowSamples))
            unconfirmedText = TextJoin.join(cleaned.suffix(keepUnconfirmed).map(\.text))
        } else {
            unconfirmedText = TextJoin.join(cleaned.map(\.text))
        }
    }

    /// Feed the last pass after recording stops: everything left is confirmed.
    public mutating func finish(with segments: [TranscriptSegment]) -> String {
        let cleaned = segments.filter { !Hallucination.isJunk($0.text) }
        confirmedText = TextJoin.join([confirmedText] + cleaned.map(\.text))
        unconfirmedText = ""
        return confirmedText
    }
}
