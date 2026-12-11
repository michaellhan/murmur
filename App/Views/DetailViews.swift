import MurmurCore
import SwiftUI

struct VocabularyView: View {
    @EnvironmentObject private var engine: DictationEngine
    @State private var newWord = ""

    var body: some View {
        List {
            Section {
                HStack {
                    TextField("Add a name or word", text: $newWord)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit(add)
                    Button("Add", action: add)
                        .disabled(newWord.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } footer: {
                Text("Names and words you say often, in English or 中文. Keep it short.")
            }
            Section {
                ForEach(engine.settings.vocabulary, id: \.self) { Text($0) }
                    .onDelete { engine.settings.vocabulary.remove(atOffsets: $0) }
            }
        }
        .navigationTitle("Vocabulary")
        .toolbar { EditButton() }
    }

    private func add() {
        let word = newWord.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !word.isEmpty, !engine.settings.vocabulary.contains(word) else { return }
        engine.settings.vocabulary.append(word)
        newWord = ""
    }
}

struct CleanupSettingsView: View {
    @EnvironmentObject private var engine: DictationEngine
    @State private var key = Keychain.apiKey ?? ""
    @State private var saved = false

    var body: some View {
        Form {
            Section {
                Toggle("Clean up with Claude", isOn: $engine.settings.cleanupEnabled)
            } footer: {
                Text("After you stop, Claude rewrites what you said into what you meant: fixes misheard words, drops filler and rambling, and tightens it up. Sends your words to Anthropic only while on.")
            }
            Section {
                SecureField("sk-ant-…", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(saved ? "Saved" : (key.isEmpty ? "Clear key" : "Save key")) {
                    Keychain.setAPIKey(key.trimmingCharacters(in: .whitespacesAndNewlines))
                    saved = true
                }
                .onChange(of: key) { saved = false }
            } header: {
                Text("Anthropic API key")
            } footer: {
                Text(Keychain.builtInKey == nil
                     ? "From console.anthropic.com. Kept in this iPhone's Keychain."
                     : "Optional. Murmur has a key built in; one saved here (from console.anthropic.com, kept in this iPhone's Keychain) is used instead.")
            }
            Section("Model") {
                Picker("Model", selection: $engine.settings.cleanupModel) {
                    ForEach(CleanupModel.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            }
        }
        .navigationTitle("Claude cleanup")
        .onChange(of: key) { _, _ in saved = false }
    }
}

/// Settings sheet: a short fixed set, one plain line where a line is needed.
struct SettingsView: View {
    @EnvironmentObject private var engine: DictationEngine
    @Environment(\.dismiss) private var dismiss

    private var keyboardReady: Bool { engine.keyboardPing?.hasFullAccess == true }

    var body: some View {
        Form {
            Section("Language") {
                Picker("Listen for", selection: $engine.settings.languageMode) {
                    Text("Auto · English + 中文").tag(LanguageMode.auto)
                    Text("English").tag(LanguageMode.english)
                    Text("中文").tag(LanguageMode.chinese)
                }
                Picker("Chinese characters", selection: $engine.settings.chineseScript) {
                    Text("简体").tag(ChineseScript.simplified)
                    Text("繁體").tag(ChineseScript.traditional)
                }
                .pickerStyle(.segmented)
                NavigationLink {
                    VocabularyView()
                } label: {
                    LabeledContent("Vocabulary", value: engine.settings.vocabulary.isEmpty ? "None" : "\(engine.settings.vocabulary.count)")
                }
            }

            Section {
                Toggle("Keep mic on between dictations", isOn: $engine.settings.keepMicOn)
                Picker("Ready for", selection: $engine.settings.sessionMinutes) {
                    Text("1 min").tag(1)
                    Text("5 min").tag(5)
                    Text("10 min").tag(10)
                    Text("30 min").tag(30)
                    Text("1 hour").tag(60)
                    Text("2 hours").tag(120)
                    Text("4 hours").tag(240)
                }
                Picker("Model", selection: $engine.settings.modelChoice) {
                    Text("Auto").tag(ModelChoice.auto)
                    ForEach(ModelChoice.allCases.filter { $0 != .auto }, id: \.self) { Text($0.displayName).tag($0) }
                }
                if engine.fallbackActive, engine.settings.modelChoice == .auto {
                    Button("Using Small after iOS closed Murmur. Try Large again") { engine.resetFallback() }
                        .font(.footnote)
                }
                NavigationLink {
                    CleanupSettingsView()
                } label: {
                    LabeledContent("Claude cleanup", value: engine.settings.cleanupEnabled ? "On" : "Off")
                }
            } header: {
                Text("Dictation")
            } footer: {
                Text(engine.settings.keepMicOn
                     ? "The mic stays on while Murmur is ready, so the keyboard starts dictating without opening Murmur. Nothing is kept between dictations. iOS shows the mic indicator the whole time."
                     : "The mic turns on only while you dictate. iOS won't turn it on for Murmur in the background, so each dictation opens Murmur and you tap ◀ to go back.")
            }

            Section("Setup") {
                status("Microphone", ok: engine.micPermission == .granted)
                status("Keyboard with Full Access", ok: keyboardReady)
                if engine.micPermission != .granted || !keyboardReady {
                    Button("Open iPhone Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }

            Section {
            } footer: {
                Text("Speech is turned into text on this iPhone. Nothing leaves it unless Claude cleanup is on.")
            }
        }
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }

    private func status(_ title: String, ok: Bool) -> some View {
        LabeledContent(title) {
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? Color.accentColor : .orange)
        }
    }
}

struct HistoryView: View {
    @EnvironmentObject private var engine: DictationEngine
    @Environment(\.dismiss) private var dismiss
    @State private var copied: UUID?
    @State private var confirmClear = false

    var body: some View {
        List {
            ForEach(engine.history) { entry in
                Button {
                    UIPasteboard.general.string = entry.text
                    withAnimation { copied = entry.id }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.text)
                            .font(.system(.body, design: .rounded, weight: .semibold))
                            .foregroundStyle(.primary)
                        HStack(spacing: 4) {
                            Text(entry.createdAt, format: .relative(presentation: .named))
                            if copied == entry.id {
                                Text("· Copied").foregroundStyle(Color.accentColor).fontWeight(.semibold)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
            .onDelete { engine.deleteHistory(at: $0) }
        }
        .overlay {
            if engine.history.isEmpty {
                ContentUnavailableView("Nothing yet", systemImage: "text.bubble",
                                       description: Text("Your last \(History.limit) dictations land here. Tap one to copy it."))
            }
        }
        .confirmationDialog("Clear all history?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear History", role: .destructive) { engine.clearHistory() }
        }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            if !engine.history.isEmpty {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Clear", role: .destructive) { confirmClear = true }
                }
            }
        }
    }
}
