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
                Text("Names, places and jargon you use, in English or 中文. Murmur nudges Whisper toward these spellings. Keep it to what you actually say; a very long list can make results worse.")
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
                Text("After you stop, Claude removes filler words and fixes punctuation before the text is inserted. Adds about half a second with Haiku. If it's slow or fails, the raw transcript is inserted instead. Your words are sent to Anthropic's API only when this is on.")
            }
            Section {
                SecureField("sk-ant-…", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(saved ? "Saved" : "Save key") {
                    Keychain.setAPIKey(key.trimmingCharacters(in: .whitespacesAndNewlines))
                    saved = true
                }
                .disabled(key.isEmpty)
            } header: {
                Text("Anthropic API key")
            } footer: {
                Text("Create one at console.anthropic.com → API Keys. Stored in this iPhone's Keychain only.")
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

struct HistoryView: View {
    @EnvironmentObject private var engine: DictationEngine
    @State private var copied: UUID?

    var body: some View {
        List {
            if engine.history.isEmpty {
                Text("Nothing yet. Your last \(History.limit) dictations show up here.")
                    .foregroundStyle(.secondary)
            }
            ForEach(engine.history) { entry in
                Button {
                    UIPasteboard.general.string = entry.text
                    copied = entry.id
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.text).foregroundStyle(.primary)
                        HStack {
                            Text(entry.createdAt, style: .relative)
                            if copied == entry.id { Text("· Copied") }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }
            .onDelete { engine.deleteHistory(at: $0) }
        }
        .navigationTitle("History")
        .toolbar {
            if !engine.history.isEmpty {
                Button("Clear", role: .destructive) { engine.clearHistory() }
            }
        }
    }
}
