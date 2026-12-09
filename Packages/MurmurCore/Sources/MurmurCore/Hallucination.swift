import Foundation

/// Whisper invents stock phrases from silence or noise, learned from subtitle data.
public enum Hallucination {
    static let exact: Set<String> = [
        "thank you.", "thank you", "thanks for watching!", "thanks for watching.", "thanks for watching",
        "thank you for watching.", "thank you for watching!", "bye.", "you", "you.",
        "please subscribe.", "subscribe.",
        "谢谢观看", "谢谢观看。", "謝謝觀看", "謝謝觀看。", "谢谢", "谢谢。", "謝謝。",
        "请不吝点赞 订阅 转发 打赏支持明镜与点点栏目",
        "請不吝點贊 訂閱 轉發 打賞支持明鏡與點點欄目",
    ]

    static let substrings = [
        "[blank_audio]", "[music]", "(music)", "[silence]", "(silence)", "[no speech]",
        "字幕由", "字幕提供", "amara.org", "subtitles by", "明镜与点点", "明鏡與點點",
        "点赞 订阅", "點贊 訂閱",
    ]

    /// Always-junk output: empty text, subtitle credits and sound tags. Stock phrases like
    /// "Thank you." are not junk on their own; see `filterFinal`.
    public static func isJunk(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if t.isEmpty { return true }
        if substrings.contains(where: { t.contains($0) }) { return true }
        // Bracketed/parenthesised sound tags like "[laughs]" or "(upbeat music)".
        if (t.hasPrefix("[") && t.hasSuffix("]")) || (t.hasPrefix("(") && t.hasSuffix(")")) { return true }
        if (t.hasPrefix("*") && t.hasSuffix("*")) || t.hasPrefix("♪") { return true }
        return false
    }

    /// Decoder stuck in a loop: some 1–8 character unit repeated 4+ times in a row
    /// ("晚晚晚晚…", "你先下午有后,你先下午有后,…").
    public static func isRepetitive(_ text: String) -> Bool {
        let chars = Array(text.filter { !$0.isWhitespace && !$0.isPunctuation })
        guard chars.count >= 8 else { return false }
        for unit in 1...8 where unit * 4 <= chars.count {
            var run = 1
            var i = unit
            while i + unit <= chars.count {
                if chars[i..<(i + unit)] == chars[(i - unit)..<i] {
                    run += 1
                    if run >= 4 { return true }
                    i += unit
                } else {
                    run = 1
                    i += 1
                }
            }
        }
        return false
    }

    /// Phrases above only count when they're the whole utterance and the audio was
    /// quiet; "thank you" is a real thing people dictate. Use this for final text.
    public static func filterFinal(_ text: String, peakRMS: Float) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if substrings.contains(where: { t.lowercased().contains($0) }) {
            // Strip the junk phrase but keep anything real around it.
            var out = t
            for s in substrings { out = out.replacingOccurrences(of: s, with: "", options: .caseInsensitive) }
            return out.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if exact.contains(t.lowercased()) && peakRMS < AudioLevels.speechRMS { return "" }
        return t
    }
}

public enum AudioLevels {
    /// RMS below this over a whole utterance means nobody spoke.
    public static let speechRMS: Float = 0.01

    public static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for s in samples { sum += s * s }
        return (sum / Float(samples.count)).squareRoot()
    }

    /// Loudest 100 ms window, a cheap "did anyone speak" check.
    public static func peakRMS(_ samples: [Float], window: Int = 1_600) -> Float {
        guard !samples.isEmpty else { return 0 }
        var peak: Float = 0
        var i = 0
        while i < samples.count {
            let end = min(i + window, samples.count)
            peak = max(peak, rms(samples[i..<end]))
            i = end
        }
        return peak
    }
}
