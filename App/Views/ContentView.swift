import MurmurCore
import SwiftUI

/// Home: the transcript owns the screen, one mic below it, History and Settings in sheets.
struct ContentView: View {
    @EnvironmentObject private var engine: DictationEngine
    @State private var sheet: Sheet?
    @State private var practising = false

    enum Sheet: String, Identifiable {
        case history, settings
        var id: String { rawValue }
    }

    private var showsBackStrip: Bool { engine.launchedFromKeyboard && engine.phase != .idle }

    var body: some View {
        VStack(spacing: 0) {
            if showsBackStrip { BackStrip() }
            TopBar()
            Stage()
                .frame(maxHeight: .infinity)
            StatusLine()
                .padding(.horizontal, 24)
                .padding(.bottom, 20)
            MicControl()
                .padding(.bottom, 28)
            HStack(spacing: 8) {
                BarButton(title: "History", symbol: "clock.arrow.circlepath",
                          badge: engine.history.isEmpty ? nil : "\(engine.history.count)") { sheet = .history }
                // Teaches the keyboard where your thumbs land (see PracticeView).
                BarButton(title: "Practice", symbol: "keyboard", badge: nil) { practising = true }
                BarButton(title: "Settings", symbol: "slider.horizontal.3",
                          badge: setupDone ? nil : "!") { sheet = .settings }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
        }
        .background(Color(.systemBackground))
        .animation(.easeOut(duration: 0.25), value: showsBackStrip)
        .sheet(item: $sheet) { which in
            NavigationStack {
                switch which {
                case .history: HistoryView()
                case .settings: SettingsView()
                }
            }
            .environmentObject(engine)
        }
        .fullScreenCover(isPresented: $practising) { PracticeView() }
        #if DEBUG
        .onAppear {
            if let s = UserDefaults.standard.string(forKey: "demoSheet") { sheet = Sheet(rawValue: s) }
        }
        .preferredColorScheme(UserDefaults.standard.bool(forKey: "demoLight") ? .light : nil)
        // Marker for the screenshot script on demo pages (as on the keyboard lab): a capture
        // without it isn't this page, and is deleted unseen.
        .overlay(alignment: .topLeading) {
            if UserDefaults.standard.string(forKey: "demo") != nil {
                Color(red: 1, green: 0, blue: 1).frame(width: 6, height: 6).ignoresSafeArea()
            }
        }
        #endif
    }

    private var setupDone: Bool {
        engine.micPermission == .granted && engine.keyboardPing?.hasFullAccess == true
    }
}

// MARK: Top

/// Shown when the keyboard bounced you here: points at iOS's ◀ back link.
private struct BackStrip: View {
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.up.left")
                .font(.body.weight(.bold))
            Text("Listening. Tap your app's name in the top-left corner to go back.")
                .font(.subheadline.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .background(Color.cobaltDeep)
        .transition(.move(edge: .top).combined(with: .opacity))
    }
}

private struct TopBar: View {
    @EnvironmentObject private var engine: DictationEngine

    var body: some View {
        HStack {
            Text("Murmur")
                .font(.system(.title2, design: .rounded, weight: .heavy))
            Spacer()
            Menu {
                Picker("Language", selection: $engine.settings.languageMode) {
                    Text("Auto · English + 中文").tag(LanguageMode.auto)
                    Text("English").tag(LanguageMode.english)
                    Text("中文").tag(LanguageMode.chinese)
                }
            } label: {
                Text(languageLabel)
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            }
            .accessibilityLabel("Language")
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .frame(minHeight: 52)
    }

    private var languageLabel: String {
        switch engine.settings.languageMode {
        case .auto: return "Auto · EN 中"
        case .english: return "English"
        case .chinese: return "中文"
        }
    }
}

// MARK: Stage

private struct Stage: View {
    @EnvironmentObject private var engine: DictationEngine
    @State private var copied = false

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    content
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.top, 28)
                .padding(.bottom, 12)
                .id("end")
            }
            .scrollBounceBehavior(.basedOnSize)
            .onChange(of: engine.partialText) { _, _ in
                withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder private var content: some View {
        switch engine.phase {
        case .recording where !engine.partialText.isEmpty:
            LyricText(text: engine.partialText, stable: engine.partialStable, live: true)
        case .recording:
            Placeholder(lines: ["Listening…", "我在听…"])
        case .finishing:
            LyricText(text: engine.partialText, stable: 0, live: true)
                .opacity(0.8)
        default:
            if let final = engine.lastFinal, !final.isEmpty {
                LyricText(text: final, stable: final.count, live: false)
                    .textSelection(.enabled)
                Button {
                    UIPasteboard.general.string = final
                    copied = true
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .onChange(of: final) { _, _ in copied = false }
            } else if needsSetup {
                SetupSteps()
            } else {
                Placeholder(lines: ["Tap the mic and talk.", "说吧，我在听。"])
            }
        }
    }

    private var needsSetup: Bool {
        engine.micPermission != .granted || engine.keyboardPing?.hasFullAccess != true
    }
}

/// Live text: settled words in the tint (inked once finished), words Whisper may still change in grey.
struct LyricText: View {
    let text: String
    let stable: Int
    let live: Bool

    var body: some View {
        let (settled, open) = LyricSplit.split(text, stable: stable)
        (Text(settled).foregroundStyle(live ? Color.accentColor : Color.primary)
            + Text(open).foregroundStyle(Color("Lyric")))
            .font(.system(text.count > 220 ? .title2 : .largeTitle, design: .rounded, weight: .bold))
            .lineSpacing(4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .animation(.easeOut(duration: 0.18), value: stable)
            .accessibilityLabel(text)
    }
}

private struct Placeholder: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(lines, id: \.self) {
                Text($0)
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                    .foregroundStyle(Color("Lyric"))
            }
        }
    }
}

/// First run: two steps, each with its own action.
private struct SetupSteps: View {
    @EnvironmentObject private var engine: DictationEngine

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Two steps,\nthen just talk.")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
            step(1, title: "Microphone", done: engine.micPermission == .granted,
                 detail: "Murmur listens only while the mic is on.",
                 action: engine.micPermission == .undetermined ? "Allow" : "Open Settings") {
                if engine.micPermission == .undetermined {
                    Task { _ = await engine.requestMicPermission() }
                } else {
                    openSettings()
                }
            }
            step(2, title: "Murmur keyboard", done: engine.keyboardPing?.hasFullAccess == true,
                 detail: "Keyboards › Add New Keyboard › Murmur, then Allow Full Access. Open it once in any text field.",
                 action: "Open Settings", perform: openSettings)
        }
    }

    private func step(_ n: Int, title: String, done: Bool, detail: String, action: String,
                      perform: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Image(systemName: done ? "checkmark.circle.fill" : "\(n).circle")
                .font(.title2.weight(.semibold))
                .foregroundStyle(done ? Color.accentColor : Color("Lyric"))
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                if !done {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    Button(action, action: perform)
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .padding(.top, 2)
                }
            }
        }
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

// MARK: Status + mic

private struct StatusLine: View {
    @EnvironmentObject private var engine: DictationEngine

    var body: some View {
        VStack(spacing: 10) {
            if let error = engine.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            }
            switch engine.modelStatus {
            case .downloading(let p):
                ProgressView(value: p) {
                    Text("Downloading the speech model · \(Int(p * 100))%")
                        .font(.footnote.weight(.semibold))
                }
                .tint(.accentColor)
            case .preparing(let first):
                HStack(spacing: 8) {
                    ProgressView()
                    Text(first ? "Preparing the model for this iPhone. First time only, a few minutes."
                               : "Loading the model…")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            case .failed:
                HStack {
                    Text("The model didn't load.").font(.footnote.weight(.semibold))
                    Button("Retry") { engine.loadModel() }.font(.footnote.weight(.bold))
                }
            case .idle, .ready:
                sessionLine
            }
        }
        .frame(maxWidth: .infinity)
        .multilineTextAlignment(.center)
    }

    @ViewBuilder private var sessionLine: some View {
        if engine.phase != .idle, let expires = engine.sessionExpires {
            HStack(spacing: 6) {
                Circle().fill(Color.accentColor).frame(width: 7, height: 7)
                Text("\(engine.settings.keepMicOn ? "Mic on" : "Ready") until \(expires, style: .time)")
                Text("·").foregroundStyle(.tertiary)
                Button("Turn off") { engine.endSession() }
                    .fontWeight(.bold)
            }
            .font(.footnote.weight(.semibold))
            .foregroundStyle(.secondary)
        } else if case .ready(let v) = engine.modelStatus {
            Text("\(DictationEngine.modelName(v)) model · on this iPhone")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
        }
    }
}

private struct MicControl: View {
    @EnvironmentObject private var engine: DictationEngine
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulse = false

    private var recording: Bool { engine.phase == .recording }

    var body: some View {
        VStack(spacing: 12) {
            Button {
                Task {
                    if recording { await engine.stopDictation() } else { await engine.startDictation() }
                }
            } label: {
                ZStack {
                    Circle()
                        .stroke(Color.accentColor.opacity(0.25), lineWidth: 10)
                        .frame(width: 112, height: 112)
                        .scaleEffect(recording && pulse && !reduceMotion ? 1.12 : 1)
                        .opacity(recording ? 1 : 0)
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 92, height: 92)
                        .shadow(color: Color.accentColor.opacity(0.35), radius: 14, y: 6)
                    if engine.phase == .finishing {
                        ProgressView().tint(.white).controlSize(.large)
                    } else {
                        Image(systemName: recording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(.white)
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: 120, height: 120)
            }
            .buttonStyle(.plain)
            .disabled(engine.phase == .finishing)
            .accessibilityLabel(recording ? "Stop" : "Start dictation")

            Text(label)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .onChange(of: recording) { _, on in
            pulse = false
            guard on else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
        }
    }

    private var label: String {
        switch engine.phase {
        case .recording: return "Tap to stop"
        case .finishing: return "Finishing…"
        default: return "Tap to talk"
        }
    }
}

private struct BarButton: View {
    let title: String
    let symbol: String
    let badge: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            // The count rides on the icon's corner, not beside the title: three buttons share
            // the row, and "History" plus a count beside it was cut down to "Hi…".
            HStack(spacing: 6) {
                Image(systemName: symbol)
                    .overlay(alignment: .topTrailing) {
                        if let badge {
                            Text(badge)
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(Color.accentColor, in: Capsule())
                                .fixedSize()
                                .offset(x: 9, y: -9)
                        }
                    }
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.body.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .tint(.primary)
    }
}

extension Color {
    /// Fixed deep cobalt for white text on a filled strip (holds 4.5:1 in both appearances).
    static let cobaltDeep = Color(red: 0.169, green: 0.294, blue: 1.0)
}
