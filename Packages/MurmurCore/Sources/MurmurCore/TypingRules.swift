import Foundation

/// The small rules a typing keyboard follows: when the next letter is a capital and when
/// a double space becomes a full stop. Plain values so both sides can be tested on the Mac.
public enum TypingRules {
    public enum Capitalization: Sendable {
        case none, words, sentences, allCharacters
    }

    /// Whether the next letter should be a capital, given the text before the cursor.
    /// `before` is nil when the host doesn't say; treat that as the start of the field.
    public static func shouldCapitalize(before: String?, mode: Capitalization) -> Bool {
        switch mode {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            guard let last = before?.last else { return true }
            return last.isWhitespace
        case .sentences:
            guard let before, let last = before.last else { return true }
            if last.isNewline { return true }
            guard last.isWhitespace else { return false }
            guard let lastVisible = before.last(where: { !$0.isWhitespace }) else { return true }
            return ".!?".contains(lastVisible)
        }
    }

    /// True when a space typed now should turn the trailing space into ". ":
    /// the text ends in exactly one space that follows a letter or digit.
    public static func shouldInsertPeriod(before: String?) -> Bool {
        guard let before, before.last == " " else { return false }
        let rest = before.dropLast()
        guard let previous = rest.last else { return false }
        return previous.isLetter || previous.isNumber
    }
}
