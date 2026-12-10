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
/// `-kbBottom N` sets the height of the system strip under the keys (globe and mic).
/// `-kbBench YES` times typing (English, then pinyin) through the real key handling: for each
/// key, how long the main thread stays busy, redraw included. Results go on screen and to
/// Documents/kbbench.txt (`devicectl device copy from --domain-type appDataContainer`).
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
                            ? UIColor(red: 0.162, green: 0.162, blue: 0.162, alpha: 1) : UIColor(red: 0.89, green: 0.894, blue: 0.914, alpha: 1) }))
                Color(UIColor { $0.userInterfaceStyle == .dark
                        ? UIColor(red: 0.162, green: 0.162, blue: 0.162, alpha: 1) : UIColor(red: 0.89, green: 0.894, blue: 0.914, alpha: 1) })
                    .frame(height: CGFloat(UserDefaults.standard.double(forKey: "kbBottom").nonZero ?? 75))
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        // Marker for the screenshot script: a capture without it isn't this page, and is deleted unseen.
        .overlay(alignment: .topLeading) {
            Color(red: 1, green: 0, blue: 1).frame(width: 6, height: 6).ignoresSafeArea()
        }
        .preferredColorScheme(UserDefaults.standard.bool(forKey: "demoLight") ? .light : nil)
        .task {
            if variant == "kb", UserDefaults.standard.bool(forKey: "kbBench") {
                await lab.bench()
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
            if UserDefaults.standard.string(forKey: "kbType") == nil, !UserDefaults.standard.bool(forKey: "kbBench") {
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
        return field
    }

    func updateUIView(_ view: UITextField, context: Context) {}

    final class AutoFocusField: UITextField {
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
