import MurmurCore
import SwiftUI
import UIKit

/// Practice: the app shows a sentence and you type it on Murmur's own keys, drawn where the
/// keyboard sits. Because the app knows which key every tap was meant for, the keyboard learns
/// where your thumbs land on each key (see `TouchBias`), which everyday typing can only guess.
/// Nothing needs fixing as you go: a tap beside the right key still counts for it.
///
/// Debug builds: `-demo practice` opens this page; `-practiceTest YES` plays two rounds of
/// scripted thumbs with a steady miss and writes what was learned to Documents/practice.txt
/// (nothing is stored).
struct PracticeView: View {
    @StateObject private var model = PracticeModel()
    @Environment(\.dismiss) private var dismiss
    @State private var confirmReset = false

    private static let backdrop = Color(UIColor { $0.userInterfaceStyle == .dark
            ? UIColor(red: 0.125, green: 0.125, blue: 0.125, alpha: 1)
            : UIColor(red: 0.89, green: 0.894, blue: 0.914, alpha: 1) })

    var body: some View {
        VStack(spacing: 0) {
            header
            if model.roundDone {
                summary
            } else {
                prompt
            }
            Spacer(minLength: 0)
            keyboard
            // The system's strip under a keyboard (globe and mic), so the keys sit where they do
            // when you type for real.
            Self.backdrop.frame(height: 75)
        }
        .background(Color(.systemBackground))
        .ignoresSafeArea(.container, edges: .bottom)
        .onDisappear { model.finish() }
        .confirmationDialog("Forget everything the keyboard has learned about your aim?",
                            isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Forget it", role: .destructive) { model.reset() }
        }
        #if DEBUG
        .task {
            if UserDefaults.standard.bool(forKey: "practiceTest") { await model.selfTest() }
        }
        #endif
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Practice")
                .font(.system(.title2, design: .rounded, weight: .heavy))
            Spacer()
            Button("Start over") { confirmReset = true }
                .font(.subheadline.weight(.semibold))
                .tint(.secondary)
                .padding(.trailing, 14)
            Button("Done") { dismiss() }
                .font(.body.weight(.bold))
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .frame(minHeight: 52)
    }

    private var prompt: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Type this at your normal speed. Don't fix mistakes: a tap beside the right key still counts.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            model.shown
                .font(.system(size: 27, weight: .semibold, design: .rounded))
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(model.sentence)
            if let hint = model.hint {
                Text(hint)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
            }
            Spacer(minLength: 0)
            score
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private var score: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Sentence \(model.index + 1) of \(model.order.count)")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
            if model.counted >= 10 {
                Text("Right key: \(model.percent(model.learnedRight)) with what it has learned, \(model.percent(model.plainRight)) without")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Round done")
                .font(.system(size: 27, weight: .semibold, design: .rounded))
            Text("\(model.percent(model.learnedRight)) of your taps got the right key with what the keyboard has learned. Without it, \(model.percent(model.plainRight)) would have.")
                .font(.body)
                .fixedSize(horizontal: false, vertical: true)
            Text("It has learned from \(model.practised) practice taps so far. Each round sharpens it; the keyboard uses it the next time it opens.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                model.newRound()
            } label: {
                Text("Another round")
                    .font(.body.weight(.bold))
                    .frame(maxWidth: .infinity, minHeight: 52)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .padding(.top, 6)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
    }

    private var keyboard: some View {
        ZStack(alignment: .top) {
            Text(model.roundDone ? "" : "Type the sentence above")
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .frame(height: KeyMetrics.barHeight)
            KeysGrid(rows: KeyLayout.rows(KeyboardLayoutInput(mode: .english, layer: .letters, keyboardType: .default,
                                                              showsGlobe: false, returnIsAction: false)),
                     labels: KeyLabels(shift: .off, mode: .english, layer: .letters, returnLabel: "return",
                                       micEnabled: true),
                     events: KeyEvents(key: { _ in }, moveCursor: { _ in }, deleteWord: {}),
                     haptics: true,
                     topInset: KeyMetrics.keysTop + KeyMetrics.barOverlap,
                     practice: { keys, raw, _ in model.tap(keys: keys, raw: raw) },
                     onReady: { model.keys = $0 })
                .padding(.top, KeyMetrics.barHeight - KeyMetrics.barOverlap)
        }
        .frame(height: KeyMetrics.total)
        .background(Self.backdrop)
    }
}

@MainActor
final class PracticeModel: ObservableObject {
    /// Every letter turns up several times a round (the rare ones too), among everyday phrases.
    static let sentences = [
        "the quick brown fox jumps over the lazy dog",
        "pack my box with five dozen liquor jugs",
        "i will be there in about ten minutes",
        "how vexingly quick daft zebras jump",
        "can you send me the address again please",
        "sixty zippers were quickly picked from the woven jute bag",
        "that sounds good to me see you at lunch",
        "we promptly judged antique ivory buckles for the next prize",
        "what time are we meeting tomorrow morning",
        "crazy fredrick bought many very exquisite opal jewels",
        "sorry i missed your call just got home",
        "just keep examining every low bid quoted for zinc etchings",
    ]

    enum Mark { case right, beside, skipped }

    @Published private(set) var order = PracticeModel.sentences.shuffled()
    @Published private(set) var index = 0
    @Published private(set) var marks: [Mark] = []
    @Published private(set) var hint: String?
    @Published private(set) var roundDone = false
    /// This visit: taps counted, and how many got the right key with the aim as it stood when
    /// they landed, and with no learning at all.
    @Published private(set) var counted = 0
    @Published private(set) var learnedRight = 0
    @Published private(set) var plainRight = 0
    @Published private(set) var practised = 0

    weak var keys: KeysView? {
        didSet { if let keys { practised = Int(keys.currentAim.practised) } }
    }
    private var pending: [(letter: Character?, raw: CGPoint)] = []
    private var strays = 0
    private let untaught = TouchBias()

    var sentence: String { order[index] }
    private var letters: [Character] { Array(sentence) }

    func percent(_ right: Int) -> String {
        counted == 0 ? "0%" : "\(Int((Double(right) / Double(counted) * 100).rounded()))%"
    }

    /// The sentence, with what has been typed coloured in and the next letter underlined.
    var shown: Text {
        var out = Text("")
        for (i, ch) in letters.enumerated() {
            // (A space shows as a dot, so a missed one is easy to see; the line can break after it.)
            var piece = Text(ch == " " ? "\u{00B7}\u{200B}" : String(ch))
            if i < marks.count {
                switch marks[i] {
                case .right: piece = piece.foregroundColor(.accentColor)
                case .beside: piece = piece.foregroundColor(.orange)
                case .skipped: piece = piece.foregroundColor(.red).strikethrough()
                }
            } else if i == marks.count {
                piece = piece.foregroundColor(.primary).underline()
            } else {
                piece = piece.foregroundColor(Color(.tertiaryLabel))
            }
            out = out + piece
        }
        return out
    }

    /// A tap landed at `raw` on the practice keys.
    func tap(keys: KeysView, raw: CGPoint) {
        self.keys = keys
        let letters = self.letters
        guard !roundDone, marks.count < letters.count else { return }
        let want = letters[marks.count]
        if near(want, raw, keys) {
            take(want, raw, keys)
        } else if marks.count + 1 < letters.count, near(letters[marks.count + 1], raw, keys),
                  matches(keys.typed(atRaw: raw, aim: keys.currentAim), letters[marks.count + 1]) {
            // Clearly the letter after: one was left out. Carry on from here.
            marks.append(.skipped)
            take(letters[marks.count], raw, keys)
        } else {
            strays += 1
            hint = want == " " ? "Next is a space" : "Next is \u{201C}\(want)\u{201D}"
            // Never stuck: after three tries it moves on.
            if strays >= 3 {
                marks.append(.skipped)
                strays = 0
                hint = nil
            }
        }
        if marks.count >= letters.count { sentenceDone() }
    }

    /// Whether a tap is on that key or within half a key of it: near enough to have been meant
    /// for it. Anything further is a slip, not a habit, and teaches nothing.
    private func near(_ ch: Character, _ raw: CGPoint, _ keys: KeysView) -> Bool {
        guard let frame = keys.keyFrame(of: ch == " " ? "space" : String(ch)) else { return false }
        let pitch = keys.keyPitch
        return frame.insetBy(dx: ch == " " ? 0 : -pitch.width * 0.5, dy: -pitch.height * 0.5).contains(raw)
    }

    private func matches(_ kind: KeyKind?, _ ch: Character) -> Bool {
        switch kind {
        case .space: return ch == " "
        case .char(let s): return s.lowercased() == String(ch)
        default: return false
        }
    }

    private func take(_ want: Character, _ raw: CGPoint, _ keys: KeysView) {
        let learned = matches(keys.typed(atRaw: raw, aim: keys.currentAim), want)
        counted += 1
        if learned { learnedRight += 1 }
        if matches(keys.typed(atRaw: raw, aim: untaught), want) { plainRight += 1 }
        marks.append(learned ? .right : .beside)
        pending.append((want == " " ? nil : want, raw))
        strays = 0
        hint = nil
    }

    private func sentenceDone() {
        learn()
        let finished = index
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            guard index == finished, !roundDone else { return }
            if index + 1 < order.count {
                index += 1
                marks = []
            } else {
                roundDone = true
            }
        }
    }

    private func learn() {
        guard let keys, !pending.isEmpty else { return }
        keys.train(pending)
        pending = []
        practised = Int(keys.currentAim.practised)
    }

    /// Leaving part-way: what was typed so far still counts.
    func finish() { learn() }

    func newRound() {
        order = Self.sentences.shuffled()
        index = 0
        marks = []
        counted = 0
        learnedRight = 0
        plainRight = 0
        roundDone = false
    }

    func reset() {
        pending = []
        keys?.forgetAim()
        practised = 0
        newRound()
    }

    #if DEBUG
    private final class Finger {}

    /// A picture of the app's own window (nothing else on the phone can be in it).
    private func snapshot(_ name: String) {
        guard let window = keys?.window else { return }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
        try? image.pngData()?.write(to: url)
    }

    /// Two rounds typed by scripted thumbs that land low on the top row, high on the bottom
    /// letter row and a little towards the middle, with some scatter. Nothing is stored.
    func selfTest() async {
        try? await Task.sleep(for: .milliseconds(900))
        guard let keys else { return }
        keys.debugSetAim(nil)
        snapshot("practice-start.png")
        var lines: [String] = []
        var typed = 0
        var seed: UInt64 = 42
        func noise() -> CGFloat {
            // Roughly bell-shaped, about 7 pt of scatter (what this user's real taps show).
            var sum = 0.0
            for _ in 0..<4 {
                seed = seed &* 6364136223846793005 &+ 1442695040888963407
                sum += Double(seed >> 33) / Double(1 << 31) - 0.5
            }
            return CGFloat(sum * 12)
        }
        for round in 1...2 {
            if round > 1 { newRound() }
            while !roundDone {
                let letters = self.letters
                guard marks.count < letters.count else {
                    try? await Task.sleep(for: .milliseconds(30))
                    continue
                }
                let want = letters[marks.count]
                guard let frame = keys.keyFrame(of: want == " " ? "space" : String(want)) else { break }
                var miss = CGSize.zero
                if "qwertyuiop".contains(want) { miss = CGSize(width: frame.midX < 201 ? 2 : -6, height: 13) }
                if "asdfghjkl".contains(want) { miss = CGSize(width: frame.midX < 201 ? 3 : -4, height: 5) }
                if "zxcvbnm".contains(want) { miss = CGSize(width: 0, height: -11) }
                let finger = Finger()
                let x = want == " " ? frame.midX + noise() * 6 : frame.midX + miss.width + noise()
                keys.touchBegan([(ObjectIdentifier(finger), CGPoint(x: x, y: frame.midY + miss.height + noise()))])
                keys.touchEnded(ObjectIdentifier(finger))
                typed += 1
                if typed == 14 {
                    try? await Task.sleep(for: .milliseconds(120))
                    snapshot("practice-mid.png")
                }
                await Task.yield()
            }
            lines.append("round \(round): \(counted) taps, right key \(percent(learnedRight)) learned, \(percent(plainRight)) plain")
        }
        let aim = keys.currentAim
        for letter in ["q", "p", "a", "l", "z", "m"] {
            if let k = aim.keys[letter] {
                lines.append(String(format: "%@: dx %.1f dy %.1f n %.0f", letter, k.dx, k.dy, k.count))
            }
        }
        lines.append("practised \(Int(aim.practised))")
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("practice.txt")
        try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        try? await Task.sleep(for: .milliseconds(300))
        snapshot("practice-done.png")
    }
    #endif
}
