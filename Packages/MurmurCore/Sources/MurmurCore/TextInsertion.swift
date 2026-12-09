import Foundation

public enum TextInsertion {
    /// The exact string to insert given the text already before the cursor:
    /// adds a separating space where needed and lowercases Whisper's automatic
    /// capital when dropping into the middle of a sentence.
    public static func prepare(_ raw: String, before: String?) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        guard let before, let last = before.last else { return text }

        let lastNonSpace = before.last(where: { !$0.isWhitespace })
        let first = text.first!

        // Mid-sentence: previous visible character is a lowercase letter, digit or comma.
        if let p = lastNonSpace, p.isLowercase || p.isNumber || p == "," {
            text = lowercasingFirstWord(text)
        }

        if last.isWhitespace { return text }
        if TextJoin.isCJK(last) || TextJoin.isCJK(first) { return text }
        if TextJoin.isClosingPunctuation(first) { return text }
        if "([{\"'“‘/-@#".contains(last) { return text }
        return " " + text
    }

    static func lowercasingFirstWord(_ text: String) -> String {
        let word = text.prefix(while: { $0.isLetter || $0 == "'" || $0 == "’" })
        guard let f = word.first, f.isUppercase else { return text }
        // Keep "I", "I'm", acronyms ("NASA") and words with inner capitals ("iPhone", "McDonald").
        if word == "I" || word.hasPrefix("I'") || word.hasPrefix("I’") { return text }
        if word.count > 1, word.dropFirst().contains(where: { $0.isUppercase }) { return text }
        return f.lowercased() + text.dropFirst()
    }
}
