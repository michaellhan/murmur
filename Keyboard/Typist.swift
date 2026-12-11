import MurmurCore
import UIKit

/// One slot in the English suggestion bar.
struct Suggestion: Equatable, Identifiable {
    enum Kind { case literal, correction, completion }
    let text: String
    let kind: Kind
    var id: String { "\(kind)-\(text)" }
}

/// Everything about typing: layers, shift, English autocorrect and suggestions, and pinyin
/// composition. Talks to the text field only through the controller's document proxy.
@MainActor
final class Typist: ObservableObject {
    @Published private(set) var mode: TypingMode
    @Published private(set) var layer: KeyLayer = .letters
    @Published private(set) var shift: ShiftState = .off
    @Published var candidatesExpanded = false
    /// Whether pinyin is being composed (the return key reads 确认 meanwhile).
    @Published private(set) var isComposing = false

    /// What the bar above the keys shows. It is its own object so that a keystroke redraws only
    /// the bar: anything published here on Typist redraws the whole keyboard, keys included.
    let bar = TypingBar()
    private(set) var suggestions: [Suggestion] {
        get { bar.suggestions }
        set { if newValue != bar.suggestions { bar.suggestions = newValue } }
    }
    private(set) var candidates: [PinyinCandidate] {
        get { bar.candidates }
        set { if newValue != bar.candidates { bar.candidates = newValue } }
    }
    private(set) var dictionaryReady: Bool {
        get { bar.dictionaryReady }
        set { if newValue != bar.dictionaryReady { bar.dictionaryReady = newValue } }
    }
    private(set) var composer = PinyinComposer() {
        didSet { composerChanged() }
    }

    private func composerChanged() {
        let composing = composer.isComposing
        if composing != isComposing { isComposing = composing }
        if composing != bar.isComposing { bar.isComposing = composing }
        let shown = composing ? compositionDisplay : ""
        if shown != bar.composition { bar.composition = shown }
    }
    @Published var showsEmoji = false

    /// Called when the person switches between 中 and EN.
    var onModeChange: ((TypingMode) -> Void)?
    /// The mic key.
    var onMic: (() -> Void)?
    /// The return key typed a return (not a pinyin commit).
    var onReturn: (() -> Void)?
    /// When one of this keyboard's own keys last changed the text: a field that empties right
    /// after is this keyboard's doing, not the app sending the message.
    private(set) var lastKeyAt = Date.distantPast

    private let target: TextTarget
    private let checker = UITextChecker()
    private var lexicon: [String: String] = [:]
    private var lastShiftTap = Date.distantPast
    /// Shift was turned on by its key (not by auto-capitalization): only typing a letter or
    /// tapping it again turns it off, never a refresh of the text around the cursor.
    private var shiftManual = false
    /// A finger is resting on shift: every letter typed meanwhile is a capital.
    private var shiftIsHeld = false
    private var typedWhileShiftHeld = false
    /// The press that began this hold turned shift off; it stays on while held, off on release.
    private var shiftOffOnRelease = false
    /// The end of the text just after the last space we typed: a second space makes ". " only
    /// if the cursor is still there.
    private var lastSpaceTail = ""
    /// The previous key was a space we typed (for double-space → ". ").
    private var lastWasSpace = false
    private var lastSpaceAt = Date.distantPast
    /// The last autocorrection, so an immediate delete can undo it.
    private var lastCorrection: (original: String, replaced: String)?

    private static var dictionary: PinyinDictionary?
    /// Every use of the dictionary except `segmented` (which reads only immutable data) runs
    /// here: candidates are found off the main thread, so a keystroke never waits for them,
    /// and the learned weights are only ever touched from this one queue.
    private static let pinyinQueue = DispatchQueue(label: "murmur.pinyin", qos: .userInteractive)
    /// Bumped per request, so a slow answer for older input is dropped.
    private var candidateGeneration = 0
    /// The input (pending pinyin and context) the shown candidates were computed for.
    private var candidatesKey = ""
    private var currentCandidatesKey: String { composer.pending + "\u{1}" + compositionContext }
    private static let defaults = UserDefaults.standard
    private static let picksKey = "pinyinPicks"
    private static let phrasesKey = "pinyinPhrases"

    init(target: TextTarget, lexiconFrom controller: UIInputViewController?) {
        self.target = target
        mode = TypingMode(rawValue: Self.defaults.string(forKey: "typingMode") ?? "") ?? .english
        controller?.requestSupplementaryLexicon { [weak self] lex in
            var map: [String: String] = [:]
            for entry in lex.entries where entry.userInput != entry.documentText {
                map[entry.userInput.lowercased()] = entry.documentText
            }
            Task { @MainActor in self?.lexicon = map }
        }
        if mode == .pinyin { loadDictionary() }
    }

    private var proxy: TextTarget? { target }
    /// Asked several times per keystroke, so looked up once.
    var language: String { Self.checkerLanguage }
    private static let checkerLanguage: String = {
        let available = UITextChecker.availableLanguages
        let preferred = available.first { $0.hasPrefix("en") }
        return available.contains("en_US") ? "en_US" : (preferred ?? "en_US")
    }()

    /// The kind of field being typed in. Published, because the bottom row depends on it and
    /// another field can take over while the keyboard stays up (name, then email, in a form):
    /// nothing else changes then, and the keys would keep the first field's row.
    @Published private(set) var keyboardType: UIKeyboardType = .default

    /// The layer a field of this kind starts on.
    private static func startLayer(for type: UIKeyboardType) -> KeyLayer {
        switch type {
        case .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad, .numbersAndPunctuation:
            return .numbers
        default:
            return .letters
        }
    }

    // MARK: Lifecycle

    func appear() {
        let type = target.keyboardType
        if type != keyboardType { keyboardType = type }
        layer = Self.startLayer(for: type)
        composer.reset()
        candidates = []
        candidatesExpanded = false
        showsEmoji = false
        refreshContext()
    }

    func disappear() {
        if composer.isComposing { proxy?.insertText(composer.commitRaw()) }
        candidates = []
    }

    /// The text field changed under us (cursor moved, field switched).
    func textDidChange() {
        syncField()
        guard !composer.isComposing else { return }
        refreshContext()
    }

    /// Picks up the kind of field being typed in, if it has changed. Called when the text
    /// changes and when the keyboard lays out (the field isn't always known when it appears).
    func syncField() {
        let type = target.keyboardType
        if type != keyboardType {
            // A different kind of field: its own bottom row, starting on its own layer. Pinyin
            // still being composed belonged to the field that was left; it is dropped, as when
            // the keyboard appears.
            if composer.isComposing {
                composer.reset()
                candidateGeneration += 1
                candidates = []
                candidatesExpanded = false
            }
            keyboardType = type
            let start = Self.startLayer(for: type)
            if layer != start { layer = start }
        }
    }

    // MARK: Keys

    func key(_ kind: KeyKind) {
        lastKeyAt = Date()
        switch kind {
        case .char(let s): type(s)
        case .shift: tapShift()
        case .delete: delete()
        case .layer(let target):
            layer = target
            lastWasSpace = false
            refreshContext()
        case .mode: toggleMode()
        case .space: space()
        case .ret: returnKey()
        case .emoji:
            commitComposition()
            showsEmoji = true
        case .mic:
            commitComposition()
            onMic?()
        case .globe, .spacer: break
        }
    }

    func insertEmoji(_ emoji: String) {
        commitComposition()
        lastWasSpace = false
        lastCorrection = nil
        proxy?.insertText(emoji)
        EmojiCatalog.noteUsed(emoji)
        refreshContext()
    }

    /// Held delete, after a moment: whole words at a time (as the system keyboard does).
    func deleteWord() {
        lastKeyAt = Date()
        lastWasSpace = false
        lastCorrection = nil
        if composer.isComposing {
            // A syllable at a time (then a picked word at a time), so a held delete can stop
            // midway instead of losing the whole composition.
            if !composer.pending.isEmpty, let dict = Self.dictionary {
                let syllable = dict.segmented(composer.pending).split(separator: " ").last?.count ?? 1
                var removed = 0
                while removed < syllable, !composer.pending.isEmpty {
                    if composer.pending.last != "'" { removed += 1 }
                    composer.backspace()
                }
            } else {
                composer.backspace()
            }
            refreshCandidates()
            return
        }
        guard let proxy else { return }
        let before = proxy.documentContextBeforeInput ?? ""
        var count = 0
        var sawWord = false
        for ch in before.reversed() {
            if ch.isWhitespace || ch.isPunctuation {
                if sawWord { break }
            } else {
                sawWord = true
                // CJK has no spaces: take one character at a time there.
                if ch.unicodeScalars.first.map({ $0.value >= 0x2E80 }) == true {
                    if count == 0 { count = 1 }
                    break
                }
            }
            count += 1
        }
        for _ in 0..<max(1, count) { proxy.deleteBackward() }
        refreshContext()
    }

    func moveCursor(_ by: Int) {
        guard !composer.isComposing else { return }
        proxy?.adjustTextPosition(byCharacterOffset: by)
        lastCorrection = nil
        lastWasSpace = false
    }

    private func type(_ s: String) {
        lastWasSpace = false
        let letter = s.count == 1 && s.first!.isASCII && s.first!.isLetter
        if mode == .pinyin, composer.isComposing, s == "'" {
            // Syllable break inside pinyin ("xi'an").
            composer.type("'")
            layer = .letters
            refreshCandidates()
            return
        }
        if mode == .pinyin, layer == .letters, letter, shift == .off || composer.isComposing {
            composer.type(Character(s.lowercased()))
            // Shift tapped mid-pinyin does nothing; don't let it capitalize a later letter.
            if shift == .on, !shiftIsHeld {
                shift = .off
                shiftManual = false
            }
            refreshCandidates()
            return
        }
        commitComposition()
        var text = s
        if letter, shift != .off { text = s.uppercased() }
        if !letter, ".,?!;:".contains(s), mode == .english { autocorrectCurrentWord() }
        lastCorrection = nil
        proxy?.insertText(text)
        if shift == .on {
            if shiftIsHeld {
                typedWhileShiftHeld = true
            } else {
                shift = .off
                shiftManual = false
            }
        }
        if layer != .letters, s == "'" { layer = .letters }
        refreshContext()
    }

    private func tapShift() {
        let now = Date()
        switch shift {
        case .off:
            shift = .on
        case .on:
            shift = now.timeIntervalSince(lastShiftTap) < 0.35 ? .locked : .off
        case .locked:
            shift = .off
        }
        lastShiftTap = now
        shiftManual = shift == .on
    }

    /// A finger came down on shift, or left it. Held, shift is a modifier: it stays on for
    /// every letter typed, then goes off on release. Tapped alone, it stays on for one letter.
    func shiftHeld(_ held: Bool) {
        if held {
            shiftIsHeld = true
            typedWhileShiftHeld = false
            // Shift was on and this press turned it off: it is still a capital for as long as
            // the finger rests on it.
            shiftOffOnRelease = shift == .off
            if shiftOffOnRelease { shift = .on }
            return
        }
        guard shiftIsHeld else { return }
        shiftIsHeld = false
        if typedWhileShiftHeld || shiftOffOnRelease, shift == .on {
            shift = .off
            shiftManual = false
        }
        shiftOffOnRelease = false
    }

    private func delete() {
        lastWasSpace = false
        if composer.isComposing {
            composer.backspace()
            refreshCandidates()
            return
        }
        guard let proxy else { return }
        if let fix = lastCorrection, (proxy.documentContextBeforeInput ?? "").hasSuffix(fix.replaced + " ") {
            for _ in 0..<(fix.replaced.count + 1) { proxy.deleteBackward() }
            proxy.insertText(fix.original)
            checker.ignoreWord(fix.original)
            lastCorrection = nil
            refreshContext()
            return
        }
        lastCorrection = nil
        proxy.deleteBackward()
        refreshContext()
    }

    private func space() {
        if composer.isComposing {
            if let first = currentCandidates().first {
                pick(first)
            } else {
                proxy?.insertText(composer.commitRaw())
                refreshCandidates()
            }
            return
        }
        guard let proxy else { return }
        let before = proxy.documentContextBeforeInput ?? ""
        if lastWasSpace, mode == .english, before.hasSuffix(" "), String(before.suffix(24)) == lastSpaceTail,
           let prev = before.dropLast().last, prev.isLetter || prev.isNumber {
            // Double space: ". " (as on the system keyboard).
            proxy.deleteBackward()
            proxy.insertText(". ")
            lastWasSpace = false
            lastCorrection = nil
        } else {
            if mode == .english { autocorrectCurrentWord() } else { lastCorrection = nil }
            if autocorrectEnabled, !currentWord().isEmpty {
                NextWords.learn(from: proxy.documentContextBeforeInput ?? "")
            }
            proxy.insertText(" ")
            lastWasSpace = true
            lastSpaceAt = Date()
            let after = proxy.documentContextBeforeInput ?? ""
            lastSpaceTail = String((after == before ? before + " " : after).suffix(24))
        }
        if layer != .letters { layer = .letters }
        refreshContext()
    }

    private func returnKey() {
        lastWasSpace = false
        lastCorrection = nil
        if composer.isComposing {
            proxy?.insertText(composer.commitRaw())
            refreshCandidates()
            return
        }
        proxy?.insertText("\n")
        refreshContext()
        onReturn?()
    }

    private func toggleMode() {
        commitComposition(raw: true)
        mode = mode == .english ? .pinyin : .english
        Self.defaults.set(mode.rawValue, forKey: "typingMode")
        layer = .letters
        candidatesExpanded = false
        if mode == .pinyin { loadDictionary() }
        refreshContext()
        onModeChange?(mode)
    }

    // MARK: Suggestions and candidates

    func pick(_ suggestion: Suggestion) {
        guard let proxy else { return }
        let word = currentWord()
        for _ in 0..<word.count { proxy.deleteBackward() }
        proxy.insertText(suggestion.text)
        if autocorrectEnabled { NextWords.learn(from: proxy.documentContextBeforeInput ?? "") }
        proxy.insertText(" ")
        if suggestion.kind == .literal { checker.ignoreWord(suggestion.text) }
        lastCorrection = nil
        lastWasSpace = true
        lastSpaceTail = String((proxy.documentContextBeforeInput ?? "").suffix(24))
        refreshContext()
    }

    func pick(_ shown: PinyinCandidate) {
        // A tap on the bar picks what was on screen; if typing has moved on since, use the same
        // word from the up-to-date list (its coverage is relative to what's typed now).
        var candidate = shown
        if candidatesKey != currentCandidatesKey {
            guard let fresh = currentCandidates().first(where: { $0.text == shown.text }) else { return }
            candidate = fresh
        }
        // All the pinyin of this composition, for learning the finished phrase.
        let typed = composer.picked.map(\.pinyin).joined() + composer.pending
        let builtInSteps = !composer.picked.isEmpty
        if let text = composer.choose(candidate) {
            proxy?.insertText(text)
            candidatesExpanded = false
            if candidate.isPhrase || builtInSteps { learnPhrase(text, for: typed) }
        }
        if !candidate.isPhrase { remember(candidate.text) }
        refreshCandidates()
    }

    /// The returnLabel the key grid shows: Chinese in 中 mode, and 确认 (enter the letters as
    /// typed) while composing, as on the system pinyin keyboard.
    func displayedReturnLabel(_ english: String) -> String {
        guard mode == .pinyin else { return english }
        if isComposing { return "确认" }
        switch english {
        case "go": return "前往"
        case "search": return "搜索"
        case "send": return "发送"
        case "done": return "完成"
        case "next": return "下一项"
        default: return english
        }
    }

    /// Commits whatever is being composed: the top candidates, or the raw letters.
    private func commitComposition(raw: Bool = false) {
        guard composer.isComposing else { return }
        if raw {
            proxy?.insertText(composer.commitRaw())
        } else {
            var guardCount = 0
            while composer.isComposing, guardCount < 20 {
                guardCount += 1
                let pending = composer.pending, context = compositionContext
                let dict = Self.dictionary
                guard let first = Self.pinyinQueue.sync(execute: {
                          dict?.candidates(for: pending, context: context, limit: 1).first
                      }),
                      !composer.pending.isEmpty else {
                    proxy?.insertText(composer.commitRaw())
                    break
                }
                if let text = composer.choose(first) { proxy?.insertText(text) }
            }
        }
        candidateGeneration += 1
        candidates = []
        candidatesExpanded = false
    }

    /// The pinyin line above the candidates: picked words, then the rest split into syllables.
    var compositionDisplay: String {
        let rest = Self.dictionary?.segmented(composer.pending) ?? composer.pending
        return composer.pickedText + rest
    }

    private func refreshCandidates() {
        if composer.pending.isEmpty {
            if composer.isComposing {
                // Everything left was picked already; shouldn't linger.
                proxy?.insertText(composer.commitRaw())
            }
            candidateGeneration += 1
            candidates = []
            candidatesExpanded = false
            refreshContext()
            return
        }
        guard let dict = Self.dictionary else {
            candidates = []
            return
        }
        let pending = composer.pending, context = compositionContext, key = currentCandidatesKey
        candidateGeneration += 1
        let generation = candidateGeneration
        Self.pinyinQueue.async {
            let found = dict.candidates(for: pending, context: context)
            Task { @MainActor [weak self] in
                guard let self, generation == self.candidateGeneration else { return }
                self.candidates = found
                self.candidatesKey = key
            }
        }
    }

    /// Candidates for exactly what is typed now: the shown ones if they're current, else found
    /// right away (space or a tap can come before the background answer).
    private func currentCandidates() -> [PinyinCandidate] {
        let key = currentCandidatesKey
        if candidatesKey == key { return candidates }
        guard let dict = Self.dictionary, !composer.pending.isEmpty else { return [] }
        let pending = composer.pending, context = compositionContext
        let found = Self.pinyinQueue.sync { dict.candidates(for: pending, context: context) }
        candidateGeneration += 1
        candidates = found
        candidatesKey = key
        return found
    }

    /// The text the pinyin being typed follows: the field's text before the cursor plus the words
    /// already picked from this composition (the word-pair model conditions on its last word).
    private var compositionContext: String {
        (proxy?.documentContextBeforeInput ?? "") + composer.pickedText
    }

    /// After a keystroke: shift now (the next key depends on it), suggestions a moment later.
    /// The spell checker is the slowest thing a keystroke triggers, so it runs after the
    /// character has gone to the app and the key has redrawn, once per burst of changes.
    private func refreshContext() {
        priorFresh = false
        refreshAutoShift()
        guard !suggestionsScheduled else { return }
        suggestionsScheduled = true
        // A short timer, not main.async: the run loop first commits the keystroke's frame and
        // sleeps, then the spell checker runs, so it never delays the key itself. (A timer
        // already due when the pass ends would run before the commit.)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
            guard let self else { return }
            self.suggestionsScheduled = false
            self.refreshSuggestions()
        }
    }
    private var suggestionsScheduled = false

    /// Capitalize the start of sentences. Off by default to match the user's system keyboard
    /// (Settings › General › Keyboard › Auto-Capitalization off), which a custom keyboard can't read.
    static var autoCapitalize: Bool { UserDefaults.standard.bool(forKey: "autoCapitalize") }
    /// Replace misspelled words on space. Off by default (the user's choice); fixes still show
    /// as suggestions to tap.
    static var autoCorrect: Bool { UserDefaults.standard.bool(forKey: "autoCorrect") }

    private func refreshAutoShift() {
        guard shift != .locked, layer == .letters, !shiftManual, !shiftIsHeld else { return }
        guard mode == .english, let proxy else {
            if shift == .on, mode == .pinyin { shift = .off }
            return
        }
        guard Self.autoCapitalize || shift == .on else { return }
        let before = proxy.documentContextBeforeInput ?? ""
        let should: Bool
        switch proxy.autocapitalizationType {
        case .none: should = false
        case _ where !Self.autoCapitalize: should = false
        case .allCharacters: should = true
        case .words: should = before.isEmpty || before.last!.isWhitespace
        default:
            let trimmed = before.trimmingCharacters(in: .whitespaces)
            should = trimmed.isEmpty || before.hasSuffix("\n")
                || (before.last?.isWhitespace == true && [".", "!", "?"].contains(trimmed.last.map(String.init) ?? ""))
        }
        let next: ShiftState = should ? .on : .off
        if next != shift { shift = next }
    }

    private var autocorrectEnabled: Bool {
        guard mode == .english, let proxy else { return false }
        if proxy.autocorrectionType == .no { return false }
        switch proxy.keyboardType {
        case .emailAddress, .URL, .webSearch, .numberPad, .phonePad, .decimalPad, .asciiCapableNumberPad:
            return false
        default:
            return true
        }
    }

    private func currentWord() -> String {
        let before = proxy?.documentContextBeforeInput ?? ""
        var word = ""
        for ch in before.reversed() {
            // A curly apostrophe (as Apple's keyboard types it) is part of the word too: without
            // it a word like don't read as just "t", and a picked suggestion replaced only that.
            guard ch.isLetter || ch == "'" || ch == "\u{2019}" else { break }
            word.insert(ch == "\u{2019}" ? "'" : ch, at: word.startIndex)
        }
        while word.hasPrefix("'") { word.removeFirst() }
        return word
    }

    private func refreshSuggestions() {
        #if DEBUG
        let t0 = CACurrentMediaTime()
        defer { Self.debugSuggestMs += (CACurrentMediaTime() - t0) * 1000 }
        #endif
        let next = computeSuggestions()
        if next != suggestions { suggestions = next }
        updateEnglishPrior()
    }

    // MARK: Touch targets

    /// The last English word the letter likelihoods were worked out for, and them.
    private var priorWord: String?
    private var englishPrior: [Character: Float] = [:]
    private var englishSpaceBias: Float = 0
    /// False from each change to the text until the likelihoods are worked out again (a moment
    /// after the key): a finger that lands in between gets no preference rather than a stale one.
    private var priorFresh = false
    /// Completions looked up while making suggestions, reused for the touch targets.
    private var lastCompletions: (word: String, list: [String])?
    private var lastSpelling: (word: String, misspelled: Bool)?

    /// How likely each letter is to come next, for the keys' hit testing (log scale, relative
    /// to an even spread; empty when unknown). Read on touch-down, so it must be quick.
    func letterPrior() -> [Character: Float] {
        guard layer == .letters else { return [:] }
        if mode == .pinyin {
            return Self.dictionary?.nextLetterPrior(after: composer.pending) ?? [:]
        }
        return priorFresh ? englishPrior : [:]
    }

    /// How likely a space is next, -1 to 1 (see `TouchTargets.spaceBias`). Read on touch-down.
    func spaceBias() -> Float {
        guard layer == .letters else { return 0 }
        if mode == .pinyin { return composer.isComposing ? 0 : -0.5 }
        // A second tap right after a space is the double-space full stop: leave it where it lands.
        if lastWasSpace, Date().timeIntervalSince(lastSpaceAt) < 0.7 { return 0 }
        return priorFresh ? englishSpaceBias : 0
    }

    private func updateEnglishPrior() {
        guard mode == .english, layer == .letters else { return }
        let word = currentWord()
        defer { priorFresh = true }
        guard word != priorWord else { return }
        priorWord = word
        guard word.allSatisfy({ $0.isASCII && $0.isLetter }) else {
            englishPrior = [:]
            englishSpaceBias = 0
            return
        }
        let list = word.isEmpty ? [] : completions(for: word)
        englishPrior = TouchTargets.english(prefix: word, completions: list)
        let lower = word.lowercased()
        englishSpaceBias = TouchTargets.spaceBias(
            word: word, isWord: !word.isEmpty && !isMisspelled(word),
            canContinue: list.contains { $0.count > word.count && $0.lowercased().hasPrefix(lower) })
    }

    /// Words that start with `word`, likeliest first: ones this person types, then the dictionary's.
    private func completions(for word: String) -> [String] {
        if let last = lastCompletions, last.word == word { return last.list }
        let list = NextWords.known(startingWith: word)
            + (checker.completions(forPartialWordRange: NSRange(location: 0, length: (word as NSString).length),
                                   in: word, language: language) ?? [])
        lastCompletions = (word, list)
        return list
    }

    private func isMisspelled(_ word: String) -> Bool {
        if let last = lastSpelling, last.word == word { return last.misspelled }
        let range = NSRange(location: 0, length: (word as NSString).length)
        let miss = checker.rangeOfMisspelledWord(in: word, range: range, startingAt: 0, wrap: false, language: language)
        lastSpelling = (word, miss.location != NSNotFound)
        return miss.location != NSNotFound
    }
    #if DEBUG
    /// Time spent computing suggestions, for the keyboard lab's timing bench.
    static var debugSuggestMs: Double = 0
    #endif

    private func computeSuggestions() -> [Suggestion] {
        guard mode == .english, layer == .letters || !currentWord().isEmpty else {
            return []
        }
        let word = currentWord()
        if word.isEmpty, autocorrectEnabled, layer == .letters {
            // After a space (or in an empty field): guess the next word.
            let before = proxy?.documentContextBeforeInput ?? ""
            if before.isEmpty || before.last!.isWhitespace {
                let sentenceStart = before.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    || ".!?".contains(before.trimmingCharacters(in: .whitespaces).last ?? " ")
                return NextWords.predict(after: before).map {
                    Suggestion(text: sentenceStart && Self.autoCapitalize ? $0.prefix(1).uppercased() + $0.dropFirst() : $0,
                               kind: .completion)
                }
            }
        }
        guard !word.isEmpty, word.allSatisfy({ $0.isASCII }) else {
            return []
        }
        var out: [Suggestion] = []
        var list: [String]?
        if autocorrectEnabled, let fix = correction(for: word, guesses: &list) {
            // With autocorrect off the fix is offered, not applied: a plain slot, no highlight.
            out = [Suggestion(text: word, kind: .literal),
                   Suggestion(text: fix, kind: Self.autoCorrect ? .correction : .completion)]
            if let alt = (list ?? guesses(for: word)).first(where: { $0 != fix }) {
                out.append(Suggestion(text: alt, kind: .completion))
            }
        } else {
            var seen = Set([word.lowercased()])
            let matched = completions(for: word).map { matchCase($0, to: word) }
            out.append(Suggestion(text: word, kind: .literal))
            for c in matched where seen.insert(c.lowercased()).inserted {
                out.append(Suggestion(text: c, kind: .completion))
                if out.count == 3 { break }
            }
            if out.count == 1 { out = [] }
        }
        return out
    }

    private func guesses(for word: String) -> [String] {
        let range = NSRange(location: 0, length: (word as NSString).length)
        var list = checker.guesses(forWordRange: range, in: word, language: language) ?? []
        // A missed double letter (helo, ofice, adress) is the commonest slip, but UITextChecker
        // ranks it level with a changed letter (help); put it first, as the system keyboard does.
        if let i = list.prefix(4).firstIndex(where: { Self.isDoubling($0.lowercased(), of: word.lowercased()) }), i > 0 {
            list.insert(list.remove(at: i), at: 0)
        }
        return list.map { matchCase($0, to: word) }
    }

    /// Whether `guess` is `word` with one of its letters typed twice.
    static func isDoubling(_ guess: String, of word: String) -> Bool {
        let g = Array(guess), w = Array(word)
        guard g.count == w.count + 1 else { return false }
        for i in 0..<w.count where g[i] != w[i] {
            return i > 0 && g[i] == g[i - 1] && Array(g[(i + 1)...]) == Array(w[i...])
        }
        return g[w.count] == w[w.count - 1]
    }

    /// What the word should become when space is pressed, or nil to leave it.
    private func correction(for word: String) -> String? {
        var list: [String]?
        return correction(for: word, guesses: &list)
    }

    /// `guesses` receives the spell checker's guesses if they were looked up (they're slow).
    private func correction(for word: String, guesses list: inout [String]?) -> String? {
        if let expansion = lexicon[word.lowercased()] { return expansion }
        let lower = word.lowercased()
        if let fixed = Self.contractions[lower] { return matchCase(fixed, to: word) }
        guard word.count >= 2 else { return nil }
        // Leave acronyms and mixed case alone.
        if word.dropFirst().contains(where: { $0.isUppercase }) { return nil }
        guard isMisspelled(word) else { return nil }
        list = guesses(for: word)
        guard let best = list?.first else { return nil }
        let plain = best.lowercased().replacingOccurrences(of: "'", with: "")
        guard plain == lower || Self.editDistance(best.lowercased(), lower) <= (word.count > 4 ? 2 : 1) else { return nil }
        return best
    }

    private func autocorrectCurrentWord() {
        lastCorrection = nil
        guard autocorrectEnabled, let proxy else { return }
        let word = currentWord()
        // Text replacements (Settings › Keyboard) expand even with autocorrect off.
        let fix = Self.autoCorrect ? correction(for: word) : lexicon[word.lowercased()]
        guard !word.isEmpty, let fix, fix != word else { return }
        for _ in 0..<word.count { proxy.deleteBackward() }
        proxy.insertText(fix)
        lastCorrection = (word, fix)
    }

    private func matchCase(_ s: String, to word: String) -> String {
        guard let first = word.first, first.isUppercase, let head = s.first else { return s }
        return head.uppercased() + s.dropFirst()
    }

    static let contractions: [String: String] = [
        "i": "I", "im": "I'm", "ive": "I've", "dont": "don't", "cant": "can't", "wont": "won't",
        "didnt": "didn't", "doesnt": "doesn't", "isnt": "isn't", "wasnt": "wasn't", "arent": "aren't",
        "werent": "weren't", "couldnt": "couldn't", "wouldnt": "wouldn't", "shouldnt": "shouldn't",
        "havent": "haven't", "hasnt": "hasn't", "youre": "you're", "theyre": "they're", "thats": "that's",
        "whats": "what's", "theres": "there's", "wheres": "where's", "youve": "you've", "theyve": "they've",
        "youll": "you'll", "theyll": "they'll", "itll": "it'll",
    ]

    static func editDistance(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }
        if b.isEmpty { return a.count }
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [i] + [Int](repeating: 0, count: b.count)
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = cur
        }
        return prev[b.count]
    }

    // MARK: Pinyin dictionary

    private func loadDictionary() {
        if let dict = Self.dictionary {
            let boosts = Self.boosts(), phrases = Self.phrases()
            Self.pinyinQueue.async {
                dict.boost = boosts
                dict.learnedPhrases = phrases
            }
            dictionaryReady = true
            return
        }
        guard let url = Bundle.main.url(forResource: "pinyin", withExtension: "tsv") else { return }
        let modelURL = Bundle.main.url(forResource: "pinyin-lm", withExtension: "bin")
        Task.detached(priority: .userInitiated) {
            let model = modelURL.flatMap { try? PinyinLanguageModel(contentsOf: $0) }
            let dict = try? PinyinDictionary(contentsOf: url, model: model)
            await MainActor.run {
                guard let dict else { return }
                // Not shared yet, so setting these here can't race the queue.
                dict.boost = Self.boosts()
                dict.learnedPhrases = Self.phrases()
                Self.dictionary = dict
                self.dictionaryReady = true
                if self.composer.isComposing {
                    self.composerChanged()
                    self.refreshCandidates()
                }
            }
        }
    }

    private func remember(_ text: String) {
        var picks = Self.defaults.dictionary(forKey: Self.picksKey) as? [String: Int] ?? [:]
        picks[text, default: 0] += 1
        if picks.count > 3000 {
            // Forget the least-used half.
            let keep = picks.sorted { $0.value > $1.value }.prefix(1500)
            picks = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        Self.defaults.set(picks, forKey: Self.picksKey)
        let weight = Self.weight(picks[text] ?? 0)
        if let dict = Self.dictionary {
            Self.pinyinQueue.async { dict.boost[text] = weight }
        }
    }

    /// Remembers that `pinyin` (as typed) meant `text`, so typing it again offers it first.
    private func learnPhrase(_ text: String, for pinyin: String) {
        let key = PinyinDictionary.phraseKey(pinyin)
        guard key.count >= 2, text.count >= 2 else { return }
        var phrases = Self.phrases()
        phrases[key] = text
        if phrases.count > 2000 {
            for k in phrases.keys.shuffled().prefix(500) { phrases[k] = nil }
        }
        Self.defaults.set(phrases, forKey: Self.phrasesKey)
        if let dict = Self.dictionary {
            Self.pinyinQueue.async { dict.learnedPhrases = phrases }
        }
    }

    private static func phrases() -> [String: String] {
        defaults.dictionary(forKey: phrasesKey) as? [String: String] ?? [:]
    }

    private static func boosts() -> [String: Float] {
        let picks = defaults.dictionary(forKey: picksKey) as? [String: Int] ?? [:]
        return picks.mapValues { weight($0) }
    }

    private static func weight(_ count: Int) -> Float { Float(log1p(Double(count))) * 3 }
}
