#if DEBUG
import MurmurCore
import SwiftUI
import UIKit

/// Keyboard test page (debug builds): launch with `-demo kb` to see Murmur's typing surface
/// driven by a stand-in text field, or `-demo kb-ref` for Apple's keyboard (via a password
/// field) in the same spot, for side-by-side screenshots.
///
/// `-kbType "helo wrold "` types a script through the real key handling: letters, space, `<`
/// delete, `\n` return, `~` 中/EN, `%` emoji panel, `+` all candidates, `#` 123, `$` #+=.
/// `-demoLight YES` / `-demoDark YES` force the appearance; `-kbRefType numbers` opens Apple's
/// keyboard on its numbers layer.
/// `-kbBottom N` sets the height of the system strip under the keys (globe and mic).
/// `-kbBench YES` times typing (English, then pinyin) through the real key handling: for each
/// key, how long the main thread stays busy, redraw included. Results go on screen and to
/// Documents/kbbench.txt (`devicectl device copy from --domain-type appDataContainer`).
/// `-kbTouch YES` plays fingers on the real key grid (taps, drifting taps, slides, rollover,
/// held shift, the space bar as a trackpad) and checks what gets typed; results go on screen
/// and to Documents/kbtouch.txt.
struct KeyboardLab: View {
    let variant: String
    @StateObject private var lab = LabModel()

    var body: some View {
        VStack(spacing: 0) {
            if variant == "kb-ref" || variant == "kb-ext" {
                FocusedSecureField()
                    .frame(height: 44)
                    .padding()
                Spacer()
            } else {
                if let report = lab.report {
                    Text(report).font(.system(size: 11, design: .monospaced)).padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !UserDefaults.standard.bool(forKey: "kbBench") {
                    // (Left out of the timing bench: in the real keyboard the text is the app's.)
                    LabText(target: lab.target)
                }
                Spacer()
                TypingSurface(typist: lab.typist,
                              dictation: DictationInfo(hasFullAccess: true, languageLabel: "Auto", message: nil,
                                                       cycleLanguage: {}),
                              returnLabel: "return", returnIsAction: false, showsGlobe: false, controller: nil)
                    .frame(height: KeyMetrics.total)
                    .background(Color(UIColor { $0.userInterfaceStyle == .dark
                            ? UIColor(red: 0.125, green: 0.125, blue: 0.125, alpha: 1) : UIColor(red: 0.89, green: 0.894, blue: 0.914, alpha: 1) }))
                Color(UIColor { $0.userInterfaceStyle == .dark
                        ? UIColor(red: 0.125, green: 0.125, blue: 0.125, alpha: 1) : UIColor(red: 0.89, green: 0.894, blue: 0.914, alpha: 1) })
                    .frame(height: CGFloat(UserDefaults.standard.double(forKey: "kbBottom").nonZero ?? 75))
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        // Marker for the screenshot script: a capture without it isn't this page, and is deleted unseen.
        .overlay(alignment: .topLeading) {
            Color(red: 1, green: 0, blue: 1).frame(width: 6, height: 6).ignoresSafeArea()
        }
        .preferredColorScheme(UserDefaults.standard.bool(forKey: "demoLight") ? .light
                              : (UserDefaults.standard.bool(forKey: "demoDark") ? .dark : nil))
        .task {
            if variant == "kb", UserDefaults.standard.bool(forKey: "kbBench") {
                await lab.bench()
                return
            }
            if variant == "kb", UserDefaults.standard.bool(forKey: "kbTouch") {
                await lab.touchTest()
                return
            }
            guard variant == "kb", let script = UserDefaults.standard.string(forKey: "kbType") else { return }
            lab.typist.appear()
            try? await Task.sleep(for: .milliseconds(1200))   // let the pinyin dictionary load
            for ch in script {
                lab.play(ch)
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        .onAppear {
            if UserDefaults.standard.string(forKey: "kbType") == nil, !UserDefaults.standard.bool(forKey: "kbBench"),
               !UserDefaults.standard.bool(forKey: "kbTouch") {
                lab.typist.appear()
            }
        }
    }
}

/// A text field that takes focus as soon as it's on screen. On the reference page the app
/// refuses third-party keyboards (LabAppDelegate), so this shows Apple's own.
private struct FocusedSecureField: UIViewRepresentable {
    func makeUIView(context: Context) -> UITextField {
        let field = AutoFocusField()
        field.placeholder = "Keyboard"
        field.borderStyle = .roundedRect
        // `-kbRefType numbers` opens Apple's keyboard on its numbers layer.
        // `-kbRefType email|url|search` opens it for that kind of field (for kb-ext too).
        switch UserDefaults.standard.string(forKey: "kbRefType") {
        case "numbers": field.keyboardType = .numbersAndPunctuation
        case "email": field.keyboardType = .emailAddress
        case "url": field.keyboardType = .URL
        case "search": field.keyboardType = .webSearch
        default: break
        }
        return field
    }

    func updateUIView(_ view: UITextField, context: Context) {}

    final class AutoFocusField: UITextField {
        /// On `-demo kb-ext`, ask for Murmur's keyboard by name (otherwise iOS shows whichever
        /// keyboard was used last).
        override var textInputMode: UITextInputMode? {
            guard UserDefaults.standard.string(forKey: "demo") == "kb-ext" else { return super.textInputMode }
            return UITextInputMode.activeInputModes.first {
                ($0.value(forKey: "identifier") as? String)?.contains("murmur") == true
            } ?? super.textInputMode
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            for delay in [0.3, 1.0, 2.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    guard let self, !self.isFirstResponder else { return }
                    _ = self.becomeFirstResponder()
                    self.placeholder = self.isFirstResponder ? "focused" : "not focused"
                }
            }
        }
    }
}

private struct LabText: View {
    @ObservedObject var target: StringTarget

    var body: some View {
        (Text(target.text) + Text("|").foregroundColor(.accentColor))
            .font(.system(size: 20))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
            .padding()
    }
}

@MainActor
private final class LabModel: ObservableObject {
    let target = StringTarget()
    let typist: Typist
    @Published var report: String?

    init() {
        typist = Typist(target: target, lexiconFrom: nil)
    }

    func play(_ ch: Character) {
        switch ch {
        case " ": typist.key(.space)
        case "<": typist.key(.delete)
        case "\n": typist.key(.ret)
        case "~": typist.key(.mode)
        case "%": typist.key(.emoji)
        case "+": typist.candidatesExpanded = true
        case "#": typist.key(.layer(.numbers))
        case "$": typist.key(.layer(.symbols))
        default: typist.key(.char(String(ch)))
        }
    }

    /// Plays one key and returns how long (ms) until the main run loop next goes idle, which
    /// includes SwiftUI's update and the Core Animation commit for that key.
    var keyMs: [Double] = []
    var suggestMs: [Double] = []

    private func timed(_ ch: Character) async -> Double {
        let t0 = CACurrentMediaTime()
        let s0 = Typist.debugSuggestMs
        play(ch)
        let t1 = CACurrentMediaTime()
        defer {
            keyMs.append((t1 - t0) * 1000)
        }
        let total: Double = await withCheckedContinuation { cont in
            var observer: CFRunLoopObserver?
            observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false,
                                                          CFIndex.max) { _, _ in
                if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
                cont.resume(returning: (CACurrentMediaTime() - t0) * 1000)
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
        suggestMs.append(Typist.debugSuggestMs - s0)
        return total
    }

    private func timedOld(_ ch: Character) async -> Double {
        let t0 = CACurrentMediaTime()
        play(ch)
        return await withCheckedContinuation { cont in
            var observer: CFRunLoopObserver?
            observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, false,
                                                          CFIndex.max) { _, _ in
                if let observer { CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes) }
                cont.resume(returning: (CACurrentMediaTime() - t0) * 1000)
            }
            CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
        }
    }

    // MARK: Touch test

    private final class Finger {}

    private static func findKeys() -> KeysView? {
        func search(_ view: UIView) -> KeysView? {
            if let keys = view as? KeysView { return keys }
            for sub in view.subviews {
                if let found = search(sub) { return found }
            }
            return nil
        }
        for scene in UIApplication.shared.connectedScenes {
            guard let windows = (scene as? UIWindowScene)?.windows else { continue }
            for window in windows {
                if let found = search(window) { return found }
            }
        }
        return nil
    }

    /// Plays fingers on the key grid through the same code real touches reach, and checks the
    /// text each case leaves behind.
    func touchTest() async {
        typist.appear()
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        await pause(700)
        if typist.mode == .pinyin { play("~") }
        await pause(300)
        var lines: [String] = []
        func finish() {
            let text = lines.joined(separator: "\n")
            report = text
            let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("kbtouch.txt")
            try? text.write(to: url, atomically: true, encoding: .utf8)
            // Also where the keyboard keeps its typing numbers, to show that folder can be read.
            if let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: MurmurIDs.appGroup) {
                try? text.write(to: group.appendingPathComponent("Library/kbtouch.txt"), atomically: true, encoding: .utf8)
            }
        }
        guard let keys = Self.findKeys() else {
            lines.append("FAIL no key grid on screen")
            finish()
            return
        }
        // No aim correction, so each scripted tap lands exactly where it says (the cases at the
        // end set one on purpose).
        keys.debugSetAim(nil)
        func frame(_ k: String) -> CGRect { keys.debugFrame(of: k) ?? .zero }
        func centre(_ k: String) -> CGPoint { CGPoint(x: frame(k).midX, y: frame(k).midY) }
        func down(_ p: CGPoint) -> Finger {
            let f = Finger()
            keys.touchBegan([(ObjectIdentifier(f), p)])
            return f
        }
        func move(_ f: Finger, _ p: CGPoint) { keys.touchMoved(ObjectIdentifier(f), at: p) }
        func up(_ f: Finger) { keys.touchEnded(ObjectIdentifier(f)) }
        func cancel(_ f: Finger) { keys.touchCancelled(ObjectIdentifier(f)) }
        func tap(_ p: CGPoint) async {
            let f = down(p)
            await pause(30)
            up(f)
            await pause(60)
        }
        func tap(_ k: String) async { await tap(centre(k)) }
        func check(_ name: String, _ want: String, cursor: Int? = nil) async {
            await pause(60)
            var ok = target.text == want
            var note = "got \"\(target.text)\" want \"\(want)\""
            if let cursor {
                ok = ok && target.cursorOffset == cursor
                note += ", cursor moved \(target.cursorOffset) want \(cursor)"
            }
            lines.append("\(ok ? "PASS" : "FAIL") \(name): \(note)")
            target.text = ""
            target.cursorOffset = 0
            typist.textDidChange()
            await pause(80)
        }

        await tap("h"); await tap("i")
        await check("plain taps", "hi")

        let q = frame("q")
        await tap(CGPoint(x: q.midX, y: q.minY - 3))
        await tap(CGPoint(x: q.midX, y: q.minY - 8))
        await check("taps just above the top row", "qq")

        let g = frame("g"), h = frame("h")
        var f = down(CGPoint(x: g.maxX - 6, y: g.midY))
        await pause(20)
        move(f, CGPoint(x: g.maxX + 4, y: g.midY))
        await pause(20)
        up(f)
        await check("a tap that drifts over the edge keeps its key", "g")

        f = down(CGPoint(x: g.midX, y: g.midY))
        await pause(20)
        move(f, CGPoint(x: (g.midX + h.midX) / 2, y: g.midY))
        move(f, CGPoint(x: h.midX, y: h.midY))
        await pause(20)
        up(f)
        await check("a slide to the next key types it", "h")

        let space = frame("space")
        await tap("a")
        f = down(CGPoint(x: space.midX, y: space.midY))
        await pause(20)
        move(f, CGPoint(x: space.midX + 20, y: space.midY + 3))
        await pause(20)
        up(f)
        await check("a space tap that slides is still a space", "a ")

        f = down(CGPoint(x: space.midX - 40, y: space.midY))
        await pause(20)
        move(f, CGPoint(x: space.midX - 10, y: space.midY))
        move(f, CGPoint(x: space.midX + 20, y: space.midY))
        move(f, CGPoint(x: space.midX + 44, y: space.midY))
        await pause(20)
        up(f)
        await check("a long drag on space moves the cursor", "", cursor: 3)

        f = down(CGPoint(x: space.midX, y: space.midY))
        await pause(520)
        move(f, CGPoint(x: space.midX - 24, y: space.midY))
        await pause(20)
        up(f)
        await check("holding space, then moving, moves the cursor", "", cursor: -3)

        await tap("a")
        f = down(CGPoint(x: space.midX, y: space.midY))
        await pause(520)
        up(f)
        await check("a slow press on space is still a space", "a ")

        let fa = down(centre("a"))
        await pause(20)
        let fs = down(centre("s"))
        await pause(20)
        up(fa)
        await pause(20)
        up(fs)
        await check("rolling two fingers keeps the order", "as")

        // Fast typing: three fingers down at once, lifted in order, each typed once.
        let f1 = down(centre("t")); await pause(15)
        let f2 = down(centre("h")); await pause(15)
        let f3 = down(centre("e")); await pause(15)
        up(f1); await pause(10); up(f2); await pause(10); up(f3)
        await check("three fingers overlapping type in order", "the")

        // iOS cancelling a quick tap (it can, near the edges) still types it; a long press or a
        // slide it cancels does not.
        var fc = down(centre("q")); await pause(40); cancel(fc); await pause(60)
        fc = down(centre("p")); await pause(40); cancel(fc); await pause(60)
        fc = down(centre("w")); await pause(500); cancel(fc); await pause(60)
        fc = down(centre("e")); await pause(20); move(fc, CGPoint(x: centre("e").x, y: centre("e").y + 40)); cancel(fc)
        await check("a quick tap iOS cancels is still typed; a long one isn't", "qp")

        f = down(centre("shift"))
        await pause(40)
        await tap("a"); await tap("b")
        up(f)
        await pause(60)
        await tap("c")
        await check("holding shift types capitals", "ABc")

        await tap("shift"); await tap("a"); await tap("b")
        await check("tapping shift capitalizes one letter", "Ab")

        let n = frame("n")
        let between = CGPoint(x: n.midX, y: (n.maxY + space.minY) / 2 + 2)
        for k in ["h", "e", "l", "l", "o"] { await tap(k) }
        await pause(80)
        await tap(between)
        await check("after a finished word, a tap between n and space is a space", "hello ")
        for k in ["h", "e", "l"] { await tap(k) }
        await pause(80)
        await tap(between)
        await check("in the middle of a word, the same tap is a letter", "heln")

        await tap("a"); await tap("b"); await tap("delete")
        await check("delete", "a")

        await tap("o"); await tap("k"); await tap("space"); await tap("space")
        await check("double space", "ok. ")

        f = down(centre("123"))
        await pause(120)
        let five = centre("5")
        move(f, five)
        await pause(20)
        up(f)
        await pause(120)
        await tap("a")
        await check("sliding from 123 to a number types it and comes back", "5a")

        f = down(centre("123"))
        await pause(200)
        await tap("5"); await tap("6")
        up(f)
        await pause(120)
        await tap("a")
        await check("holding 123 while typing numbers comes back on release", "56a")

        f = down(centre("123"))
        await pause(80)
        let seven = down(centre("7"))
        await pause(40)
        up(f)
        await pause(30)
        up(seven)
        await pause(120)
        await tap("8")
        await tap("abc")
        await pause(120)
        await check("a quick 123 tap that overlaps the next key stays on numbers", "78")

        // The letter after ", " lands before the space thumb lifts, while the numbers are
        // still showing.
        let o = centre("o")
        await tap("h"); await tap("i"); await tap("123")
        await pause(120)
        await tap(",")
        var thumb = down(centre("space"))
        await pause(20)
        var finger = down(o)
        await pause(30)
        up(thumb)
        await pause(20)
        up(finger)
        await check("a letter rolled in after comma-space is typed", "hi, o")

        for k in ["a", "b", "c", "d", "e", "f", "g", "h"] { await tap(k) }
        let fd = down(centre("delete"))
        await pause(100)
        f = down(centre("123"))
        await pause(900)
        up(fd)
        up(f)
        await pause(120)
        await tap("abc")
        await pause(120)
        await check("a held delete stops when the layer changes under it", "abcdefg")

        f = down(centre("a"))
        await pause(600)
        up(f)
        let e = frame("e")
        f = down(centre("e"))
        await pause(600)
        move(f, CGPoint(x: e.midX + 4, y: e.midY - 2))
        move(f, CGPoint(x: e.midX + max(e.width, 30), y: e.midY - 50))
        await pause(20)
        up(f)
        await check("a slow press types the letter; sliding picks an accent", "aé")

        await tap("a")
        thumb = down(centre("space"))
        await pause(520)
        finger = down(centre("l"))
        await pause(20)
        up(finger)
        up(thumb)
        await check("a thumb resting on space types it before the next letter", "a l")

        await tap("shift")
        await pause(500)
        f = down(centre("shift"))
        await pause(40)
        await tap("a"); await tap("b")
        up(f)
        await pause(60)
        await tap("c")
        await check("shift already on, then held, still types capitals", "ABc")

        await tap("shift")
        await pause(500)
        await tap("shift")
        await tap("a")
        await check("a second slow tap on shift turns it off", "a")

        await tap("o"); await tap("k"); await tap("space")
        target.text = "word "
        typist.textDidChange()
        await pause(60)
        await tap("space")
        await check("double space does nothing after the cursor moved", "word  ")

        // Overlapping taps are judged on the text so far, the key still held included.
        for k in ["h", "e", "l", "l"] { await tap(k) }
        finger = down(centre("o"))
        await pause(15)
        thumb = down(between)
        await pause(20)
        up(finger)
        up(thumb)
        await check("a tap between n and space rolled off a word's last letter is neutral", "hellon")

        // Thumbs that land low (this user's left lands 6 pt under the key's middle): the tap is
        // matched to the key it was aimed at, not the one it fell on.
        var low = TouchBias()
        low.left = .init(dx: 0, dy: 6, count: 1_000_000)
        low.right = low.left
        low.bottom = low.left
        keys.debugSetAim(low)
        await tap("123")
        await pause(120)
        let three = frame("3"), mark = frame("?"), bar = frame("space")
        await tap(CGPoint(x: three.midX, y: three.midY + 30))
        await tap(CGPoint(x: three.midX, y: three.midY + 36))
        await tap(CGPoint(x: mark.midX, y: bar.minY + 1))
        await tap(CGPoint(x: mark.midX, y: bar.minY + 6))
        await check("with a low aim, taps just under a key still type it", "3:? ")

        // Space hit dead centre while letters are hit low: the edge between them moves down
        // only half as far.
        low.bottom = .init(dx: 0, dy: 0, count: 1_000_000)
        keys.debugSetAim(low)
        await tap("123")
        await pause(120)
        await tap(CGPoint(x: mark.midX, y: bar.minY + 3))
        await check("the space bar keeps its own aim", " ")
        keys.debugSetAim(nil)

        // The margins beside the end keys belong to those keys, as on Apple's keyboard.
        let ka = frame("a"), kl = frame("l"), kq = frame("q"), kp = frame("p"), wide = keys.bounds.width
        await tap(CGPoint(x: 2, y: ka.midY))
        await tap(CGPoint(x: ka.minX - 4, y: ka.midY))
        await tap(CGPoint(x: wide - 2, y: kl.midY))
        await tap(CGPoint(x: 0.5, y: kq.midY))
        await tap(CGPoint(x: wide - 0.5, y: kp.midY))
        await tap(CGPoint(x: -3, y: ka.midY))
        await check("taps in the margins beside a, l, q and p type them", "aalqpa")

        // The bottom row: the letters' sideways aim (this user's c and v land 11 pt left) stays
        // off it, and return's first few points still type space.
        var lean = TouchBias()
        lean.keys = ["c": .init(dx: -11, dy: 0, count: 1_000_000), "v": .init(dx: -11, dy: 0, count: 1_000_000),
                     "m": .init(dx: 6, dy: 0, count: 1_000_000), "n": .init(dx: 6, dy: 0, count: 1_000_000)]
        keys.debugSetAim(lean)
        let sp = frame("space"), ret = frame("return")
        await tap("a")
        await tap(CGPoint(x: sp.minX + 2, y: sp.midY))
        await tap("a")
        await tap(CGPoint(x: ret.minX + 6, y: ret.midY))
        await tap("a")
        await tap(CGPoint(x: ret.minX + 14, y: ret.midY))
        await check("space's ends stay put, and return's first points type space", "a a a\n")
        keys.debugSetAim(nil)

        // A thumb already on the space bar when an apostrophe brings the letters back (the
        // layout is rebuilt under it) still types its space.
        await tap("123")
        await pause(120)
        finger = down(centre("'"))
        await pause(20)
        thumb = down(centre("space"))
        await pause(120)
        up(thumb)
        up(finger)
        await check("a thumb on space keeps its space when the letters come back", "' ")

        // However far the learned aim pulls, a tap on the middle of a drawn key types that key;
        // nearer its edge the aim still decides. (Taps on o and p both land 19 pt left: a tap
        // on o's right edge then meant p. With only o's own aim learned, that tap sat right on
        // the moved edge, and which key won came down to a fraction of a point.)
        var pull = TouchBias()
        pull.keys = ["o": .init(dx: -19, dy: 0, count: 1_000_000), "p": .init(dx: -19, dy: 0, count: 1_000_000)]
        keys.debugSetAim(pull)
        let ko = frame("o")
        await tap(CGPoint(x: ko.midX + 7, y: ko.midY))
        await tap(CGPoint(x: ko.midX + 14, y: ko.midY))
        await check("the middle of a drawn key types it whatever the aim; its edge follows the aim", "op")
        keys.debugSetAim(nil)

        // An accent picked from a key reached by sliding off 123 goes back to the letters.
        f = down(centre("123"))
        await pause(120)
        let dash = frame("-")
        move(f, CGPoint(x: dash.midX, y: dash.midY))
        await pause(600)
        move(f, CGPoint(x: dash.midX + 4, y: dash.midY - 2))
        move(f, CGPoint(x: dash.midX + max(dash.width, 30), y: dash.midY - 50))
        await pause(20)
        up(f)
        await pause(120)
        await tap("a")
        await check("an accent picked after sliding off 123 comes back to the letters", "\u{2014}a")

        finish()
    }

    func bench() async {
        typist.appear()
        var lines: [String] = []
        func stats(_ name: String, _ ms: [Double]) {
            guard !ms.isEmpty else { return }
            let s = ms.sorted()
            let p = { (q: Double) in s[min(s.count - 1, Int(Double(s.count - 1) * q))] }
            lines.append(String(format: "%@ n=%d med %.1f p90 %.1f p99 %.1f max %.1f ms",
                                name.padding(toLength: 14, withPad: " ", startingAt: 0), s.count, p(0.5), p(0.9), p(0.99), s.last!))
        }
        func run(_ script: String, rounds: Int) async -> (letters: [Double], others: [Double]) {
            keyMs = []; suggestMs = []
            var letters: [Double] = [], others: [Double] = []
            for _ in 0..<rounds {
                for ch in script {
                    let ms = await timed(ch)
                    if ch.isLetter { letters.append(ms) } else { others.append(ms) }
                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
            return (letters, others)
        }

        try? await Task.sleep(for: .milliseconds(800))
        if typist.mode == .pinyin { play("~") }
        let en = await run("the quick brown fox jumps over teh lazy dog and thne it runs away ", rounds: 3)
        stats("en letter", en.letters)
        stats("en space/del", en.others)
        stats("en key handler", keyMs)
        stats("en suggestions", suggestMs)

        let t0 = CACurrentMediaTime()
        play("~")
        while !typist.dictionaryReady, CACurrentMediaTime() - t0 < 10 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        lines.append(String(format: "pinyin dictionary load %.0f ms", (CACurrentMediaTime() - t0) * 1000))
        let zh = await run("woyaoshuijiaole wysjl jintiantianqihenhao nihaoma wobuzhidao nzgsm xiexienile ", rounds: 3)
        stats("zh letter", zh.letters)
        stats("zh space(pick)", zh.others)
        stats("zh key handler", keyMs)
        play("~")

        let text = lines.joined(separator: "\n")
        report = text
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("kbbench.txt")
        try? text.write(to: url, atomically: true, encoding: .utf8)
    }
}

/// Refuses custom keyboards on the reference page, so its text field gets Apple's keyboard.
final class LabAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     shouldAllowExtensionPointIdentifier id: UIApplication.ExtensionPointIdentifier) -> Bool {
        !(id == .keyboard && UserDefaults.standard.string(forKey: "demo") == "kb-ref")
    }
}

private extension Double {
    var nonZero: Double? { self == 0 ? nil : self }
}
#endif
