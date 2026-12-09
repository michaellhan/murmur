import AVFoundation
import Combine
import MurmurCore
import UIKit

/// The app's brain: mic session, streaming transcription, and the link to the keyboard.
@MainActor
final class DictationEngine: ObservableObject {
    enum ModelStatus: Equatable {
        case idle
        case downloading(Double)
        case preparing(firstTime: Bool)
        case ready(String)
        case failed(String)

        var isReady: Bool { if case .ready = self { return true } else { return false } }

        var label: String {
            switch self {
            case .idle: return "Not loaded"
            case .downloading(let p): return "Downloading model… \(Int(p * 100))%"
            case .preparing(let first): return first ? "Preparing model for this iPhone (first time only, a few minutes)…" : "Loading model…"
            case .ready(let v): return "Ready · \(DictationEngine.modelName(v))"
            case .failed(let msg): return "Model error: \(msg)"
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var partialText = ""
    @Published private(set) var lastFinal: String?
    @Published private(set) var modelStatus: ModelStatus = .idle
    @Published private(set) var sessionExpires: Date?
    @Published private(set) var errorMessage: String?
    @Published private(set) var fallbackActive = false
    @Published private(set) var history: [HistoryEntry] = []
    @Published private(set) var keyboardPing: KeyboardPing?
    @Published private(set) var micPermission: AVAudioApplication.recordPermission = AVAudioApplication.shared.recordPermission
    /// True after the keyboard opened the app; the UI tells you to go back.
    @Published var launchedFromKeyboard = false

    @Published var settings: MurmurSettings {
        didSet {
            guard settings != oldValue, !applyingExternalSettings else { return }
            store.writeSettings(settings)
            DarwinNotifier.post(MurmurIDs.settingsNotification)
            settingsChanged(from: oldValue)
        }
    }

    private let store: SharedStore
    private let notifier = DarwinNotifier()
    private let capture = AudioCapture()
    private let buffer = SampleBuffer()
    private let transcriber = Transcriber()

    private var confirmer = StreamingConfirmer()
    private var language: String?
    private var utteranceStart = Date()
    private var loopTask: Task<Void, Never>?
    private var heartbeat: Timer?
    private var lastCommandID: UUID?
    private var currentFinal: FinalText?
    private var applyingExternalSettings = false
    private var loadTask: Task<Void, Never>?

    private static let maxUtterance: TimeInterval = 300
    private static let killsKey = "unexpectedKills"
    private static let liveKey = "sessionLive"

    init() {
        if let shared = SharedStore.appGroup() {
            store = shared
        } else {
            // Entitlement problem; keep the app usable on its own.
            let local = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            store = SharedStore(directory: local.appendingPathComponent("Murmur"))
            errorMessage = "App Group unavailable: the keyboard can't talk to the app."
        }
        settings = store.settings
        history = store.history
        keyboardPing = store.keyboardPing

        recordUnexpectedKillIfNeeded()

        capture.onSamples = { [buffer] samples in buffer.append(samples) }
        capture.onInterrupted = { [weak self] in self?.endSession(reason: "Mic interrupted") }

        notifier.observe(MurmurIDs.commandNotification) { [weak self] in self?.handleCommand() }
        notifier.observe(MurmurIDs.settingsNotification) { [weak self] in self?.reloadExternalSettings() }

        publish()
        loadModel()
    }

    // MARK: Model

    nonisolated static func modelName(_ variant: String) -> String {
        switch variant {
        case ModelChoice.largeVariant: return "Large v3 Turbo"
        case ModelChoice.smallVariant: return "Small"
        case ModelChoice.baseVariant: return "Base"
        default: return variant
        }
    }

    func loadModel() {
        let variant = settings.modelChoice.variant(fallbackActive: fallbackActive)
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await transcriber.ensureLoaded(variant: variant) { state in
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        switch state {
                        case .downloading(let p): self.modelStatus = .downloading(p)
                        case .loading(let first): self.modelStatus = .preparing(firstTime: first)
                        case .ready: self.modelStatus = .ready(variant)
                        }
                        self.publish()
                    }
                }
                modelStatus = .ready(variant)
            } catch {
                if Task.isCancelled { return }
                modelStatus = .failed(error.localizedDescription)
                // Large failed to load (usually memory): drop to the small model in auto mode.
                if settings.modelChoice == .auto, !fallbackActive {
                    fallbackActive = true
                    loadModel()
                }
            }
            publish()
        }
    }

    private func recordUnexpectedKillIfNeeded() {
        let defaults = UserDefaults.standard
        var kills = (defaults.array(forKey: Self.killsKey) as? [Date]) ?? []
        if defaults.bool(forKey: Self.liveKey) {
            // Last run ended while the mic session was live: iOS killed us.
            kills.append(Date())
            defaults.set(false, forKey: Self.liveKey)
        }
        kills = FallbackPolicy.recent(kills)
        defaults.set(kills, forKey: Self.killsKey)
        fallbackActive = FallbackPolicy.shouldFallBack(kills: kills)
    }

    func resetFallback() {
        UserDefaults.standard.set([Date](), forKey: Self.killsKey)
        fallbackActive = false
        loadModel()
    }

    // MARK: Session

    func handleURL(_ url: URL) {
        guard url.scheme == MurmurIDs.urlScheme else { return }
        if url.host == "dictate" {
            launchedFromKeyboard = true
            Task { await startDictation() }
        }
    }

    func requestMicPermission() async -> Bool {
        let granted = await AVAudioApplication.requestRecordPermission()
        micPermission = AVAudioApplication.shared.recordPermission
        return granted
    }

    private func startSession() async -> Bool {
        if capture.isRunning { return true }
        if micPermission != .granted {
            guard await requestMicPermission() else {
                errorMessage = "Microphone access is off. Turn it on in Settings → Murmur."
                publish()
                return false
            }
        }
        do {
            try capture.start()
        } catch {
            // Starting the mic from the background isn't allowed; the keyboard will open the app.
            errorMessage = "Couldn't start the mic: \(error.localizedDescription)"
            phase = .idle
            publish()
            return false
        }
        errorMessage = nil
        UserDefaults.standard.set(true, forKey: Self.liveKey)
        phase = .live
        extendSession()
        startHeartbeat()
        return true
    }

    private func extendSession() {
        sessionExpires = Date().addingTimeInterval(TimeInterval(max(1, settings.sessionMinutes) * 60))
    }

    func endSession(reason: String? = nil) {
        loopTask?.cancel()
        loopTask = nil
        buffer.end()
        capture.stop()
        heartbeat?.invalidate()
        heartbeat = nil
        UserDefaults.standard.set(false, forKey: Self.liveKey)
        phase = .idle
        partialText = ""
        sessionExpires = nil
        if let reason { errorMessage = reason }
        publish()
    }

    private func startHeartbeat() {
        heartbeat?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeat = timer
    }

    private func tick() {
        guard capture.isRunning else { return }
        if phase == .live, let expires = sessionExpires, Date() >= expires {
            endSession()
            return
        }
        publish()
    }

    // MARK: Dictation

    func startDictation() async {
        guard phase == .idle || phase == .live else { return }
        guard await startSession() else { return }
        buffer.begin()
        confirmer = StreamingConfirmer()
        language = LanguagePicker.fixedLanguage(for: settings.languageMode)
        utteranceStart = Date()
        partialText = ""
        currentFinal = nil
        phase = .recording
        extendSession()
        publish()
        loopTask = Task { [weak self] in await self?.streamLoop() }
    }

    func stopDictation() async {
        guard phase == .recording else { return }
        phase = .finishing
        publish()
        buffer.end()
        let loop = loopTask
        loopTask = nil
        loop?.cancel()
        await loop?.value

        // First-run case: you stopped before the model finished loading. Wait for it.
        let waitStart = Date()
        while !modelStatus.isReady, Date().timeIntervalSince(waitStart) < 600 {
            if case .failed = modelStatus { break }
            try? await Task.sleep(for: .milliseconds(250))
            publish()
        }

        let raw = await runPass(final: true) ?? confirmer.confirmedText
        let peak = AudioLevels.peakRMS(buffer.all())
        var text = peak < AudioLevels.speechRMS ? "" : Hallucination.filterFinal(raw, peakRMS: peak)
        text = ChineseText.normalize(text, to: settings.chineseScript)

        var finalText = text
        if !text.isEmpty, settings.cleanupEnabled {
            publish(message: "Cleaning up…")
            if let cleaned = await CleanupClient.clean(text, settings: settings) {
                finalText = ChineseText.normalize(cleaned, to: settings.chineseScript)
            }
        }

        let final = FinalText(text: finalText)
        currentFinal = final
        lastFinal = finalText
        if !finalText.isEmpty {
            history = History.adding(HistoryEntry(text: finalText, rawText: finalText == text ? nil : text, language: language), to: history)
            store.writeHistory(history)
        }
        partialText = ""
        phase = capture.isRunning ? .live : .idle
        extendSession()
        publish()
    }

    func cancelDictation() {
        guard phase == .recording || phase == .finishing else { return }
        loopTask?.cancel()
        loopTask = nil
        buffer.end()
        partialText = ""
        phase = capture.isRunning ? .live : .idle
        extendSession()
        publish()
    }

    private func streamLoop() async {
        var processed = 0
        while !Task.isCancelled, phase == .recording {
            try? await Task.sleep(for: .milliseconds(300))
            if Task.isCancelled || phase != .recording { break }
            if Date().timeIntervalSince(utteranceStart) > Self.maxUtterance {
                Task { await self.stopDictation() }
                break
            }
            guard modelStatus.isReady else {
                publish()
                continue
            }
            let total = buffer.count
            // Re-run only once there's ~0.25 s of new audio.
            guard total - processed >= 4_000 else { continue }
            processed = total
            if let text = await runPass(final: false) {
                partialText = ChineseText.normalize(text, to: settings.chineseScript)
                publish()
            }
        }
    }

    /// One transcription pass over the not-yet-confirmed tail of the utterance.
    /// Returns the full text so far (confirmed + open), or nil if nothing ran.
    private func runPass(final: Bool) async -> String? {
        guard modelStatus.isReady else { return nil }
        let all = buffer.count
        if language == nil {
            // Auto mode: decide English vs Chinese once there's a second of speech.
            guard all >= 16_000 || final else { return nil }
            let probs = try? await transcriber.detectLanguage(buffer.slice(from: 0, limit: 16_000 * 30))
            language = LanguagePicker.pick(mode: .auto, probabilities: probs)
        }
        guard let language else { return nil }

        let start = confirmer.confirmedSamples
        let audio = buffer.slice(from: start)
        guard audio.count >= 1_600 else {
            return final ? confirmer.finish(with: []) : confirmer.currentText
        }
        // Skip passes over silence; they only invite hallucinations.
        if !final, AudioLevels.peakRMS(audio) < AudioLevels.speechRMS { return confirmer.currentText }

        let base = PromptBuilder.prompt(language: language, script: settings.chineseScript, vocabulary: settings.vocabulary)
        let context = String(confirmer.confirmedText.suffix(120))
        let prompt = [base, context.isEmpty ? nil : context].compactMap { $0 }.joined(separator: " ")

        do {
            let segments = try await transcriber.transcribe(audio, language: language, prompt: prompt.isEmpty ? nil : prompt)
            if final { return confirmer.finish(with: segments) }
            confirmer.update(with: segments, windowSamples: audio.count)
            return confirmer.currentText
        } catch {
            errorMessage = "Transcription failed: \(error.localizedDescription)"
            return final ? confirmer.finish(with: []) : nil
        }
    }

    // MARK: Keyboard link

    private func handleCommand() {
        guard let cmd = store.command, cmd.id != lastCommandID else { return }
        lastCommandID = cmd.id
        // Ignore commands left over from long ago (e.g. written before the app was killed).
        guard Date().timeIntervalSince(cmd.sentAt) < 15 else { return }
        switch cmd.command {
        case .start: Task { await startDictation() }
        case .stop: Task { await stopDictation() }
        case .cancel: cancelDictation()
        }
    }

    private func reloadExternalSettings() {
        let new = store.settings
        guard new != settings else { return }
        let old = settings
        applyingExternalSettings = true
        settings = new
        applyingExternalSettings = false
        settingsChanged(from: old)
    }

    private func settingsChanged(from old: MurmurSettings) {
        if old.modelChoice != settings.modelChoice, phase != .recording, phase != .finishing {
            loadModel()
        }
        if old.sessionMinutes != settings.sessionMinutes, capture.isRunning {
            extendSession()
        }
    }

    func refreshKeyboardPing() {
        keyboardPing = store.keyboardPing
        micPermission = AVAudioApplication.shared.recordPermission
    }

    func deleteHistory(at offsets: IndexSet) {
        history.remove(atOffsets: offsets)
        store.writeHistory(history)
    }

    func clearHistory() {
        history = []
        store.writeHistory([])
    }

    /// Write state.json and ping the keyboard.
    private func publish(message: String? = nil) {
        var msg = message
        if msg == nil, phase == .recording || phase == .finishing, !modelStatus.isReady {
            msg = modelStatus.label
        }
        let state = SharedState(
            phase: phase,
            heartbeat: capture.isRunning ? Date() : .distantPast,
            partialText: partialText,
            final: currentFinal,
            message: msg,
            language: language,
            sessionExpires: sessionExpires
        )
        store.writeState(state)
        DarwinNotifier.post(MurmurIDs.stateNotification)
    }
}
