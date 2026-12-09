import Foundation

public enum LanguagePicker {
    /// Whisper language code to decode with. In auto mode only English and Chinese compete,
    /// so a heavy accent never gets transcribed as some third language.
    public static func pick(mode: LanguageMode, probabilities: [String: Float]?) -> String {
        switch mode {
        case .english: return "en"
        case .chinese: return "zh"
        case .auto:
            guard let p = probabilities else { return "en" }
            let en = p["en"] ?? -.infinity
            let zh = p["zh"] ?? -.infinity
            return zh > en ? "zh" : "en"
        }
    }

    /// Mode is decided up front when it isn't auto; auto needs audio first.
    public static func fixedLanguage(for mode: LanguageMode) -> String? {
        switch mode {
        case .english: return "en"
        case .chinese: return "zh"
        case .auto: return nil
        }
    }
}

public enum ChineseText {
    /// Whisper mixes Simplified and Traditional characters; normalise to one script.
    public static func normalize(_ text: String, to script: ChineseScript) -> String {
        guard TextJoin.containsCJK(text) else { return text }
        let transform = StringTransform(script == .simplified ? "Hant-Hans" : "Hans-Hant")
        return text.applyingTransform(transform, reverse: false) ?? text
    }
}

public enum PromptBuilder {
    /// Text fed to Whisper as the "previous text" prompt. It biases spelling toward your
    /// vocabulary and, for Chinese, toward the chosen script and full punctuation.
    ///
    /// Chinese gets no prompt on the first few seconds of audio: on a 1–2 s window Whisper
    /// tends to echo or loop on the prompt instead of transcribing.
    public static let minChinesePromptSeconds: Float = 3

    public static func prompt(language: String, script: ChineseScript, vocabulary: [String], audioSeconds: Float = .infinity) -> String? {
        let words = vocabulary
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var parts: [String] = []
        if language == "zh" {
            guard audioSeconds >= minChinesePromptSeconds else { return nil }
            parts.append(script == .simplified ? "以下是普通话的句子，使用简体中文和标点符号。" : "以下是普通話的句子，使用繁體中文和標點符號。")
            if !words.isEmpty { parts.append(words.joined(separator: "、") + "。") }
        } else if !words.isEmpty {
            parts.append(words.joined(separator: ", ") + ".")
        }
        guard !parts.isEmpty else { return nil }
        // Whisper's prompt window is ~224 tokens; keep well inside it.
        let joined = parts.joined(separator: " ")
        return String(joined.prefix(400))
    }
}
