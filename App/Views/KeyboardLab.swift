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
                LabText(target: lab.target)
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
                    .frame(height: CGFloat(UserDefaults.standard.double(forKey: "kbBottom").nonZero ?? 71 - KeyMetrics.keysBottom))
            }
        }
        .ignoresSafeArea(.container, edges: .bottom)
        // Marker for the screenshot script: a capture without it isn't this page, and is deleted unseen.
        .overlay(alignment: .topLeading) {
            Color(red: 1, green: 0, blue: 1).frame(width: 6, height: 6).ignoresSafeArea()
        }
        .preferredColorScheme(UserDefaults.standard.bool(forKey: "demoLight") ? .light : nil)
        .task {
            guard variant == "kb", let script = UserDefaults.standard.string(forKey: "kbType") else { return }
            lab.typist.appear()
            try? await Task.sleep(for: .milliseconds(1200))   // let the pinyin dictionary load
            for ch in script {
                lab.play(ch)
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        .onAppear { if UserDefaults.standard.string(forKey: "kbType") == nil { lab.typist.appear() } }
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
