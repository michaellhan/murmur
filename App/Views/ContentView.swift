import MurmurCore
import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var engine: DictationEngine

    var body: some View {
        NavigationStack {
            List {
                if engine.launchedFromKeyboard, engine.phase != .idle {
                    GoBackBanner()
                }
                if let error = engine.errorMessage {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                    }
                }
                StatusSection()
                TryItSection()
                SetupSection()
                SettingsSection()
                Section {
                    NavigationLink {
                        HistoryView()
                    } label: {
                        Label("History", systemImage: "clock.arrow.circlepath")
                            .badge(engine.history.count)
                    }
                }
            }
            .navigationTitle("Murmur")
        }
    }
}

private struct GoBackBanner: View {
    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                Label("Listening — go back to your app", systemImage: "waveform")
                    .font(.headline)
                Text("Tap ◀ in the top-left corner of the screen to return. Your words show up on the Murmur keyboard; tap the mic there when you're done.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.vertical, 4)
        }
        .listRowBackground(Color.accentColor.opacity(0.15))
    }
}

private struct StatusSection: View {
    @EnvironmentObject private var engine: DictationEngine

    var body: some View {
        Section("Status") {
            HStack {
                Image(systemName: engine.modelStatus.isReady ? "checkmark.circle.fill" : "cpu")
                    .foregroundStyle(engine.modelStatus.isReady ? .green : .secondary)
                Text(engine.modelStatus.label)
                Spacer()
            }
            if case .downloading(let p) = engine.modelStatus {
                ProgressView(value: p)
            }
            if case .preparing = engine.modelStatus {
                ProgressView()
            }
            if case .failed = engine.modelStatus {
                Button("Retry") { engine.loadModel() }
            }
            HStack {
                Image(systemName: engine.phase == .idle ? "mic.slash" : "mic.fill")
                    .foregroundStyle(engine.phase == .idle ? Color.secondary : Color.orange)
                if engine.phase == .idle {
                    Text("Mic session off")
                } else if let expires = engine.sessionExpires {
                    Text("Mic live · ends \(expires, style: .time)")
                }
                Spacer()
                if engine.phase != .idle {
                    Button("Stop") { engine.endSession() }
                        .buttonStyle(.bordered)
                }
            }
        }
    }
}

private struct TryItSection: View {
    @EnvironmentObject private var engine: DictationEngine

    var body: some View {
        Section("Try it here") {
            HStack {
                Button {
                    Task {
                        if engine.phase == .recording {
                            await engine.stopDictation()
                        } else {
                            await engine.startDictation()
                        }
                    }
                } label: {
                    Label(engine.phase == .recording ? "Stop" : "Dictate",
                          systemImage: engine.phase == .recording ? "stop.circle.fill" : "mic.circle.fill")
                }
                .buttonStyle(.borderedProminent)
                .tint(engine.phase == .recording ? .red : .accentColor)
                .disabled(engine.phase == .finishing)
                if engine.phase == .finishing { ProgressView().padding(.leading, 8) }
            }
            if engine.phase == .recording {
                Text(engine.partialText.isEmpty ? "Listening…" : engine.partialText)
                    .foregroundStyle(engine.partialText.isEmpty ? .secondary : .primary)
            } else if let final = engine.lastFinal, !final.isEmpty {
                Text(final)
                    .textSelection(.enabled)
                Button("Copy") { UIPasteboard.general.string = final }
            }
        }
    }
}

private struct SetupSection: View {
    @EnvironmentObject private var engine: DictationEngine

    private var keyboardReady: Bool { engine.keyboardPing?.hasFullAccess == true }

    var body: some View {
        Section {
            HStack {
                step(done: engine.micPermission == .granted, title: "Microphone access")
                Spacer()
                if engine.micPermission == .undetermined {
                    Button("Allow") { Task { _ = await engine.requestMicPermission() } }
                } else if engine.micPermission == .denied {
                    Button("Open Settings") { openSettings() }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    step(done: keyboardReady, title: "Murmur keyboard with Full Access")
                    Spacer()
                    if !keyboardReady {
                        Button("Open Settings") { openSettings() }
                    }
                }
                if !keyboardReady {
                    Text("In Settings: Keyboards → turn on Murmur and Allow Full Access. Full Access lets the keyboard talk to this app; Murmur never sends what you type anywhere. Then open the keyboard once (🌐 key in any text field) so this shows ✓.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("Setup")
        }
    }

    private func step(done: Bool, title: String) -> some View {
        Label(title, systemImage: done ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(done ? .primary : .secondary)
            .symbolRenderingMode(.multicolor)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }
}

private struct SettingsSection: View {
    @EnvironmentObject private var engine: DictationEngine

    var body: some View {
        Section("Settings") {
            Picker("Language", selection: $engine.settings.languageMode) {
                Text("Auto (English + 中文)").tag(LanguageMode.auto)
                Text("English").tag(LanguageMode.english)
                Text("中文").tag(LanguageMode.chinese)
            }
            Picker("Chinese characters", selection: $engine.settings.chineseScript) {
                Text("简体").tag(ChineseScript.simplified)
                Text("繁體").tag(ChineseScript.traditional)
            }
            Picker("Model", selection: $engine.settings.modelChoice) {
                ForEach(ModelChoice.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            if engine.fallbackActive, engine.settings.modelChoice == .auto {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Using the Small model because iOS closed Murmur several times while it held the large one.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Button("Try Large again") { engine.resetFallback() }
                        .font(.footnote)
                }
            }
            Picker("Mic stays live for", selection: $engine.settings.sessionMinutes) {
                Text("1 minute").tag(1)
                Text("5 minutes").tag(5)
                Text("10 minutes").tag(10)
                Text("30 minutes").tag(30)
                Text("1 hour").tag(60)
            }
            NavigationLink {
                VocabularyView()
            } label: {
                LabeledContent("Vocabulary", value: "\(engine.settings.vocabulary.count)")
            }
            NavigationLink {
                CleanupSettingsView()
            } label: {
                LabeledContent("Claude cleanup", value: engine.settings.cleanupEnabled ? "On" : "Off")
            }
        }
    }
}
