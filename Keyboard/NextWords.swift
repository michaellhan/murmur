import Foundation

/// Guesses the next word after a space, as the system keyboard does: what you've typed after a
/// word before (learned on the device, never sent anywhere) first, then a built-in list of
/// common English follow-ons.
@MainActor
enum NextWords {
    private static let storeKey = "nextWords"
    private static var learned: [String: [String: Int]] =
        UserDefaults.standard.dictionary(forKey: storeKey) as? [String: [String: Int]] ?? [:]

    /// How often each word has been typed, over every context.
    private static var vocabulary: [String: Int] = {
        var counts: [String: Int] = [:]
        for (_, words) in learned {
            for (word, n) in words { counts[word, default: 0] += n }
        }
        return counts
    }()

    /// Words this person has typed at least three times that start with `prefix`, most used
    /// first: their names, slang and abbreviations, which no dictionary has.
    static func known(startingWith prefix: String, limit: Int = 3) -> [String] {
        let p = prefix.lowercased()
        guard !p.isEmpty else { return [] }
        return vocabulary
            .filter { $0.value >= 3 && $0.key.count > p.count && $0.key.hasPrefix(p) }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit).map(\.key)
    }

    /// Context key for the start of a sentence.
    static let start = "^"

    /// Up to `limit` guesses for what follows `text` (the field's text before the cursor, which
    /// ends in a space or is empty).
    static func predict(after text: String, limit: Int = 3) -> [String] {
        let (prev, last) = lastTwo(text)
        var out: [String] = []
        func add(_ words: [String]) {
            for w in words where !out.contains(w) && out.count < limit { out.append(w) }
        }
        if let prev, let pair = seed["\(prev) \(last)"] { add(Array(pair.prefix(2))) }
        if let counts = learned[last] {
            add(counts.filter { $0.value >= 2 }.sorted { $0.value > $1.value }.map(\.key))
        }
        if let prev, let pair = seed["\(prev) \(last)"] { add(pair) }
        add(seed[last] ?? [])
        if let counts = learned[last] { add(counts.sorted { $0.value > $1.value }.map(\.key)) }
        if out.isEmpty, last != start { add(seed[start] ?? []) }
        return out
    }

    /// Records the word just finished in `text` (which ends with it, before the space is typed).
    static func learn(from text: String) {
        let (prev, last) = lastTwo(text + " ")
        guard last != start, last.count < 30 else { return }
        let context = prev ?? start
        var counts = learned[context] ?? [:]
        counts[last, default: 0] += 1
        vocabulary[last, default: 0] += 1
        if counts.count > 24, let rare = counts.min(by: { $0.value < $1.value })?.key, rare != last {
            counts[rare] = nil
        }
        learned[context] = counts
        if learned.count > 3000 {
            // Forget the contexts used least.
            let keep = learned.sorted { $0.value.values.reduce(0, +) > $1.value.values.reduce(0, +) }.prefix(2400)
            learned = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        UserDefaults.standard.set(learned, forKey: storeKey)
    }

    /// The last finished word of `text` (lowercased) and the one before it; the start marker
    /// stands in for a word at the start of a sentence.
    private static func lastTwo(_ text: String) -> (String?, String) {
        var words: [String] = []
        var current = ""
        func flush(boundary: Bool) {
            if !current.isEmpty { words.append(current.lowercased()); current = "" }
            if boundary { words.append(start) }
        }
        // Only the tail matters.
        for ch in text.suffix(80) {
            if ch.isLetter || ch == "'" || ch == "\u{2019}" {
                current.append(ch == "\u{2019}" ? "'" : ch)
            } else if ".!?\n".contains(ch) {
                flush(boundary: true)
            } else {
                flush(boundary: false)
            }
        }
        // The text should end in a separator; an unfinished word means no context.
        if !current.isEmpty { words.append(current.lowercased()) }
        if words.isEmpty { return (nil, start) }
        let last = words[words.count - 1]
        let prev = words.count > 1 ? words[words.count - 2] : start
        return (last == start ? nil : prev, last)
    }

    /// Common follow-ons, most likely first. Two-word keys win over one-word keys.
    private static let seed: [String: [String]] = {
        var map: [String: [String]] = [:]
        for line in seedText.split(separator: "\n") {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            map[String(parts[0]).trimmingCharacters(in: .whitespaces)] =
                parts[1].split(separator: " ").map(String.init)
        }
        return map
    }()

    private static let seedText = """
    ^: i the i'm it thanks ok yes hey so we that what
    i: think have was love don't can will just am know need want
    i'm: not going so sure good at on just
    i'll: be let send call see have do
    i've: been got never seen
    i'd: love be like say
    you: can are have know want guys too should
    you're: welcome right the a not
    we: can are have should will need
    we're: going not all on
    they: are were have said will
    he: is was said has
    she: is was said has
    it: is was would will looks sounds
    it's: a not the just so been ok fine
    that: is was would sounds you i works makes
    that's: a what the it great fine true
    this: is was week weekend morning one
    the: same best other first way time only end
    a: lot few good little great bit new couple
    to: be the do get go see have make me you
    and: i the then it you we
    of: the course my it them us
    in: the a my an about case
    on: the my it a your
    at: the home work least a
    for: the a you me my it sure now
    with: you the me my a
    from: the my work you
    about: it the to that you
    is: a the it not that so going
    are: you we they the not going
    was: a the just so it really not
    do: you it we i not that
    don't: know think have want worry need forget
    can: you i we be do get
    can't: wait believe do find make
    will: be do you let have send
    would: be you love like have it
    have: a to you been the fun any time
    going: to on out back home
    want: to it me you
    need: to a it you help
    just: a got wanted saw finished need now the
    so: much i it the we good sorry
    not: sure a the really yet going too
    thank: you
    thanks: for so again man
    how: are about was is do much long
    how's: it the your
    what: are is time do about you happened
    what's: up the your going
    when: you i is are we do
    where: are is do you
    see: you the it if what
    let: me us you know
    let's: go do get see meet
    me: know a to and the too up
    my: phone mom friend car way house
    your: phone place way mom house
    good: morning night luck job time idea to
    love: you it that the
    get: a the it to back home
    got: a it the to home back
    know: what if how the you that
    think: it so i that you about
    sounds: good great like fun
    looks: good great like
    ok: i sounds so cool thanks
    okay: i sounds so thanks
    yes: i please it
    yeah: i it that but we
    no: problem worries i way one
    sure: thing i why you
    hey: what how are i guys
    hi: how i there
    call: you me back
    talk: to later soon
    later: today tonight than
    tomorrow: morning night i
    tonight: i at
    miss: you
    be: there a the able back fine careful
    there: is are was in soon
    here: is are in
    right: now there back
    some: of time people more
    all: the of good right day
    one: of more day thing
    time: to i for
    really: good nice want need like
    very: much good nice
    too: much late bad many
    much: better more as
    come: over back home to
    go: to home out back for
    back: to home in
    home: and now soon i
    work: today tomorrow and
    up: to with for and
    out: of and to for
    if: you i it we that
    but: i it the you we
    or: not something the
    because: i it the you
    like: a the it to that you
    make: sure it a the
    take: a care the it
    happy: birthday to new holidays
    by: the then now
    now: i and that it
    maybe: we i next tomorrow
    please: let send call don't
    sorry: i for about to
    great: job idea to time
    nice: to job one
    almost: there done
    leaving: now soon in
    on my: way own phone
    see you: soon tomorrow later there
    let me: know see check
    how are: you things
    talk to: you
    i love: you it
    thank you: so for very
    what are: you we
    are you: ok coming free going sure
    do you: want have know think
    in the: morning car end
    at the: moment end
    on the: way other
    i don't: know think have
    i think: so it i we
    i have: a to been no
    be there: in soon
    have a: good great nice
    have fun: and
    good night: and
    on your: way
    i can: do
    i'll be: there home back
    """
}
