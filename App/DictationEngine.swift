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
    /// Leading characters of `partialText` two passes agreed on (lyric fill).
    @Published private(set) var partialStable = 0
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
    private let trace = DictationTrace()
    /// How long the keyboard's latest command took to reach the app, for the trace.
    private var commandAgeMs: Double?
    private var language: String?
    private var utteranceStart = Date()
    private var loopTask: Task<Void, Never>?
    private var heartbeat: Timer?
    private var lastCommandID: UUID?
    private var currentFinal: FinalText?
    private var applyingExternalSettings = false

    /// Bumped whenever a dictation starts, is cancelled or the session ends. Every await in
    /// the dictation path re-checks it, so a pass or stop that resumes late can't touch a
    /// newer dictation's state.
    private var generation = 0
    /// Blocks a second start while the first is still awaiting the mic (permission prompt).
    private var starting = false
    /// Same idea for model loads: stale load tasks don't get to set the status.
    private var loadGeneration = 0

    private static let maxUtterance: TimeInterval = 300
    private static let killsKey = "unexpectedKills"
    private static let liveKey = "sessionLive"
    private static let builtKey = "executableDate"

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
        // Once: the mic now stays on through a session by default (see MurmurSettings.keepMicOn).
        if !UserDefaults.standard.bool(forKey: "micOnByDefault") {
            UserDefaults.standard.set(true, forKey: "micOnByDefault")
            if !settings.keepMicOn {
                settings.keepMicOn = true
                store.writeSettings(settings)
            }
        }
        history = store.history
        keyboardPing = store.keyboardPing

        recordUnexpectedKillIfNeeded()

        capture.onSamples = { [buffer] samples in buffer.append(samples) }
        capture.onInterrupted = { [weak self] in self?.handleInterruption() }

        notifier.observe(MurmurIDs.commandNotification) { [weak self] in self?.handleCommand() }
        notifier.observe(MurmurIDs.settingsNotification) { [weak self] in self?.reloadExternalSettings() }

        publish()
        #if DEBUG
        if let demo = UserDefaults.standard.string(forKey: "demo") {
            applyDemo(demo)
            return
        }
        #endif
        loadModel()
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "bgTest") { Task { await backgroundStartTest() } }
        #endif
    }

    #if DEBUG
    /// `-bgTest YES`: can a dictation start while the app is in the background, after a first
    /// one stopped? Starts and stops one in front, switches to Settings, then starts another
    /// from behind. Notes go to Documents/bgtest.txt (no audio or text is kept).
    private func backgroundStartTest() async {
        var lines: [String] = []
        func note(_ s: String) {
            let state = UIApplication.shared.applicationState
            lines.append("\(s): phase \(phase) mic \(capture.isRunning) ready \(capture.isReady) app \(state == .active ? "front" : state == .background ? "behind" : "inactive") \(errorMessage ?? "")")
        }
        try? await Task.sleep(for: .seconds(3))
        await startDictation(); note("start in front")
        try? await Task.sleep(for: .seconds(2))
        await stopDictation(); note("stopped")
        AppReturn.open("com.apple.Preferences")
        try? await Task.sleep(for: .seconds(4)); note("after switching away")
        await startDictation(); note("start from behind")
        try? await Task.sleep(for: .seconds(2)); note("2 s later")
        await stopDictation(); note("stopped again")
        endSession(); note("ended")
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("bgtest.txt")
        try? lines.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
    }

    /// Screenshot states for design review: launch with `-demo home|live|setup|download`.
    private func applyDemo(_ name: String) {
        modelStatus = .ready(ModelChoice.largeVariant)
        micPermission = .granted
        keyboardPing = KeyboardPing(hasFullAccess: true)
        switch name {
        case "live":
            phase = .recording
            launchedFromKeyboard = true
            sessionExpires = Date().addingTimeInterval(540)
            partialText = "Hey, are you free tomorrow afternoon? I was thinking we could grab lunch at that new place near Thayer"
            partialStable = 61
        case "zh":
            phase = .recording
            sessionExpires = Date().addingTimeInterval(540)
            partialText = "你明天下午有空吗？我想我们可以去学校附近那家新开的餐厅"
            partialStable = 17
        case "setup":
            micPermission = .undetermined
            keyboardPing = nil
            modelStatus = .downloading(0.42)
            history = []
        default:
            lastFinal = "Running ten minutes late, save me a seat. 我马上到！"
            history = [
                HistoryEntry(text: "Running ten minutes late, save me a seat. 我马上到！"),
                HistoryEntry(text: "你明天下午有空吗？我想我们可以去学校附近那家新开的餐厅吃午饭。"),
                HistoryEntry(text: "Can you send me the notes from Thayer Street before class?"),
            ]
        }
    }
    #endif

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
        #if DEBUG
        let loadStart = Date()
        #endif
        loadGeneration += 1
        let myLoad = loadGeneration
        Task { [weak self] in
            guard let self else { return }
            do {
                // Transcriber serialises loads, so a newer request waits for this one and
                // two models are never in memory together.
                try await transcriber.ensureLoaded(variant: variant) { state in
                    Task { @MainActor [weak self] in
                        guard let self, self.loadGeneration == myLoad else { return }
                        switch state {
                        case .downloading(let p): self.modelStatus = .downloading(p)
                        case .loading(let first): self.modelStatus = .preparing(firstTime: first)
                        case .ready: self.modelStatus = .ready(variant)
                        }
                        self.publish()
                    }
                }
                guard loadGeneration == myLoad else { return }
                modelStatus = .ready(variant)
                #if DEBUG
                // How long loading took, in Documents/load.txt.
                let line = "\(Date()) \(variant) loaded in \(String(format: "%.1f", Date().timeIntervalSince(loadStart))) s\n"
                let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("load.txt")
                if let handle = try? FileHandle(forWritingTo: file) {
                    handle.seekToEndOfFile(); handle.write(Data(line.utf8)); try? handle.close()
                } else {
                    try? line.write(to: file, atomically: true, encoding: .utf8)
                }
                #endif
            } catch {
                guard loadGeneration == myLoad else { return }
                modelStatus = .failed(error.localizedDescription)
                // Large failed to load (usually memory): drop to the small model in auto mode.
                if settings.modelChoice == .auto, !fallbackActive {
                    fallbackActive = true
                    loadModel()
                    return
                }
            }
            publish()
        }
    }

    private func recordUnexpectedKillIfNeeded() {
        let defaults = UserDefaults.standard
        var kills = (defaults.array(forKey: Self.killsKey) as? [Date]) ?? []
        // An update or reinstall also ends a live session, but that isn't iOS running out of
        // memory: tell them apart by when the app's executable was written.
        let built = Bundle.main.executableURL
            .flatMap { try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }?
            .timeIntervalSince1970 ?? 0
        let updated = defaults.double(forKey: Self.builtKey) != built
        defaults.set(built, forKey: Self.builtKey)
        if defaults.bool(forKey: Self.liveKey) {
            // Last run ended while the mic session was live: iOS killed us (unless it was updated).
            if !updated { kills.append(Date()) }
            defaults.set(false, forKey: Self.liveKey)
        }
        #if DEBUG
        // `-resetFallback YES`: forget the kills (e.g. ones the developer tools caused).
        if defaults.bool(forKey: "resetFallback") { kills = [] }
        #endif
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
            let returnTo = MurmurIDs.returnBundleID(in: url)
            let returnPID = MurmurIDs.returnPID(in: url)
            Task {
                await startDictation()
                // Mic on: straight back to the app you were typing in. If iOS won't, the
                // banner and the "◀ App" corner are still there.
                guard phase == .recording else { return }
                // iOS sets up the "◀ App" corner a moment after the URL arrives, while the app is
                // still switching in: keep checking for up to 3 s (until the app is in front and
                // has it), and stop if you've already gone back yourself.
                var route: String?
                var waited = 0
                var seen: [String] = []
                var lastNote = ""
                while waited <= 30, phase == .recording {
                    let state = UIApplication.shared.applicationState
                    if state == .background { seen.append("background"); break }
                    let corner = AppReturn.viaCorner(go: false)
                    let note = "\(state == .active ? "a" : "i")\(corner.bundleID != nil || AppReturn.hasCorner ? "+" : "-")"
                    if note != lastNote { seen.append("\(waited * 100)ms \(note)"); lastNote = note }
                    // Only once the app is fully in front: iOS may ignore a switch asked for mid-way.
                    if state == .active, AppReturn.hasCorner || waited >= 15 {
                        route = AppReturn.back(to: returnTo, pid: returnPID)
                        if route != nil { break }
                    }
                    try? await Task.sleep(for: .milliseconds(100))
                    waited += 1
                }
                if route != nil { launchedFromKeyboard = false }
                #if DEBUG
                // What the jump back did, in Documents/return.txt (no text, just the route).
                let taken = route, waitedMs = waited * 100, checks = seen.joined(separator: ",")
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    let state = UIApplication.shared.applicationState
                    let line = "\(Date()) url \(url.absoluteString) route \(taken ?? "none") after \(waitedMs) ms [\(checks)] "
                        + "then \(state == .active ? "still in Murmur" : "left Murmur") corner now \(AppReturn.hasCorner) delivered \(AppReturn.cornerDeliveries)\n"
                    let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                        .appendingPathComponent("return.txt")
                    if let handle = try? FileHandle(forWritingTo: file) {
                        handle.seekToEndOfFile()
                        handle.write(Data(line.utf8))
                        try? handle.close()
                    } else {
                        try? line.write(to: file, atomically: true, encoding: .utf8)
                    }
                }
                #endif
            }
        }
    }

    func requestMicPermission() async -> Bool {
        let granted = await AVAudioApplication.requestRecordPermission()
        micPermission = AVAudioApplication.shared.recordPermission
        return granted
    }

    private func startSession() async -> Bool {
        if capture.isReady { return true }
        if micPermission != .granted {
            guard await requestMicPermission() else {
                errorMessage = "Microphone access is off. Turn it on in Settings → Murmur."
                publish()
                return false
            }
        }
        do {
            if settings.keepMicOn {
                buffer.clearPreroll()
                try capture.start()
            } else {
                try capture.startStandby()
            }
        } catch {
            // Starting audio from the background isn't allowed; the keyboard will open the app.
            capture.stop()
            errorMessage = "Couldn't start the mic: \(error.localizedDescription)"
            phase = .idle
            publish()
            return false
        }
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
        generation += 1
        loopTask = nil
        buffer.end()
        capture.stop()
        heartbeat?.invalidate()
        heartbeat = nil
        UserDefaults.standard.set(false, forKey: Self.liveKey)
        phase = .idle
        partialText = ""
        partialStable = 0
        sessionExpires = nil
        if let reason { errorMessage = reason }
        publish()
    }

    /// iOS took the mic (call, Siri, route failure). Keep what was already said.
    private func handleInterruption() {
        if phase == .recording || phase == .finishing {
            Task {
                if phase == .recording { await stopDictation() }
                // A stop already in progress: let it deliver its text first.
                while phase == .finishing { try? await Task.sleep(for: .milliseconds(100)) }
                endSession(reason: "Mic was interrupted; what you'd said so far was kept.")
            }
        } else {
            endSession(reason: phase == .idle ? nil : "Mic was interrupted.")
        }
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
        guard capture.isReady else { return }
        if phase == .live, let expires = sessionExpires, Date() >= expires {
            endSession()
            return
        }
        publish()
    }

    // MARK: Dictation

    func startDictation() async {
        guard !starting, phase == .idle || phase == .live else { return }
        starting = true
        defer { starting = false }
        trace.begin(commandAgeMs: commandAgeMs)
        commandAgeMs = nil
        guard await startSession() else { return }
        trace.mark("sessionMs")
        guard phase == .live else { return }
        if !capture.isRunning {
            buffer.clearPreroll()
            trace.set("micWasOff", true)
            do {
                try capture.start()
                trace.mark("micMs")
            } catch {
                // iOS refused the mic from the background. End the session so the keyboard
                // opens the app, where starting it is always allowed.
                endSession(reason: "Couldn't start the mic: \(error.localizedDescription)")
                return
            }
        }

        generation += 1
        let gen = generation
        buffer.begin()
        confirmer = StreamingConfirmer()
        language = LanguagePicker.fixedLanguage(for: settings.languageMode)
        utteranceStart = Date()
        partialText = ""
        partialStable = 0
        currentFinal = nil
        errorMessage = nil
        phase = .recording
        trace.mark("recordingMs")
        extendSession()
        publish()
        loopTask = Task { [weak self] in await self?.streamLoop(gen) }
    }

    func stopDictation() async {
        guard phase == .recording else { return }
        let gen = generation
        trace.mark("stopMs")
        if let commandAgeMs { trace.set("stopCmdAgeMs", commandAgeMs.rounded()) }
        commandAgeMs = nil
        phase = .finishing
        publish()
        buffer.end()
        releaseMicIfIdle()
        // Let the in-flight pass finish rather than cancelling it: its result is still
        // useful, and cancelling WhisperKit mid-pass only throws CancellationError.
        let loop = loopTask
        loopTask = nil
        await loop?.value
        guard gen == generation else { return }
        trace.mark("loopDoneMs")

        // First-run case: you stopped before the model finished loading. Wait for it.
        let waitStart = Date()
        while !modelStatus.isReady, Date().timeIntervalSince(waitStart) < 600 {
            if case .failed = modelStatus { break }
            try? await Task.sleep(for: .milliseconds(250))
            guard gen == generation else { return }
            publish()
        }

        let passText = await runPass(final: true, gen: gen)
        guard gen == generation else { return }
        trace.mark("finalPassMs")
        let raw = passText ?? confirmer.confirmedText
        let peak = AudioLevels.peakRMS(buffer.all())
        var text = peak < AudioLevels.speechRMS ? "" : Hallucination.filterFinal(raw, peakRMS: peak)
        text = ChineseText.normalize(text, to: settings.chineseScript)

        var finalText = text
        if !text.isEmpty, settings.cleanupEnabled {
            publish(message: "Cleaning up…")
            let cleaned = await CleanupClient.clean(text, settings: settings)
            guard gen == generation else { return }
            if let cleaned { finalText = ChineseText.normalize(cleaned, to: settings.chineseScript) }
            trace.mark("cleanedMs")
        }

        let final = FinalText(text: finalText)
        currentFinal = final
        lastFinal = finalText
        if !finalText.isEmpty {
            history = History.adding(HistoryEntry(text: finalText, rawText: finalText == text ? nil : text, language: language), to: history)
            store.writeHistory(history)
        }
        partialText = ""
        partialStable = 0
        phase = capture.isReady ? .live : .idle
        extendSession()
        publish()
        trace.finish(text: finalText, raw: text, language: language, audio: buffer.all())
    }

    func cancelDictation() {
        guard phase == .recording || phase == .finishing else { return }
        generation += 1
        loopTask = nil
        buffer.end()
        releaseMicIfIdle()
        partialText = ""
        partialStable = 0
        phase = capture.isReady ? .live : .idle
        extendSession()
        publish()
    }

    /// Between dictations the mic is off unless it's kept on; standby keeps the app alive.
    private func releaseMicIfIdle() {
        guard !settings.keepMicOn, capture.isRunning else { return }
        do {
            try capture.startStandby()
            capture.stopMic()
        } catch {
            // No standby means no way to keep running with the mic off: keep the mic on.
        }
    }

    private func streamLoop(_ gen: Int) async {
        var processed = 0
        while gen == generation, phase == .recording {
            try? await Task.sleep(for: .milliseconds(300))
            guard gen == generation, phase == .recording else { break }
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
            if let text = await runPass(final: false, gen: gen), gen == generation, phase == .recording {
                let next = ChineseText.normalize(text, to: settings.chineseScript)
                partialStable = LyricSplit.stableCount(previous: partialText, current: next)
                partialText = next
                publish()
                trace.partial(next)
            }
        }
    }

    /// One transcription pass over the not-yet-confirmed tail of the utterance.
    /// Returns the full text so far (confirmed + open), or nil if nothing ran or the
    /// dictation it belonged to is gone.
    private func runPass(final: Bool, gen: Int) async -> String? {
        guard modelStatus.isReady else { return nil }
        if language == nil {
            // Auto mode: decide English vs Chinese once there's a second of actual speech
            // (or now, if you've stopped).
            let head = buffer.slice(from: 0, limit: 16_000 * 30)
            let hasSpeech = head.count >= 16_000 && AudioLevels.peakRMS(head) >= AudioLevels.speechRMS
            guard hasSpeech || final else { return nil }
            let detectStart = CACurrentMediaTime()
            do {
                let probs = try await transcriber.detectLanguage(head)
                guard gen == generation else { return nil }
                trace.pass("language", audioSeconds: Double(head.count) / 16_000, startedAt: detectStart, chars: 0, confirmedSeconds: 0)
                language = LanguagePicker.pick(mode: .auto, probabilities: probs)
            } catch {
                guard gen == generation else { return nil }
                // Only settle on a guess at the very end; mid-stream, try again next pass.
                guard final else { return nil }
                language = "en"
            }
        }
        guard let language else { return nil }

        let start = confirmer.confirmedSamples
        let audio = buffer.slice(from: start)
        guard audio.count >= 1_600 else {
            return final ? confirmer.finish(with: []) : confirmer.currentText
        }
        // Skip passes over silence; they only invite hallucinations.
        if !final, AudioLevels.peakRMS(audio) < AudioLevels.speechRMS { return confirmer.currentText }

        // No confirmed-text context in the prompt: one bad early segment would then be
        // fed back into every later pass.
        let prompt = PromptBuilder.prompt(language: language, script: settings.chineseScript,
                                          vocabulary: settings.vocabulary,
                                          audioSeconds: Float(audio.count) / 16_000) ?? ""

        let passStart = CACurrentMediaTime()
        do {
            let segments = try await transcriber.transcribe(audio, language: language, prompt: prompt.isEmpty ? nil : prompt)
            guard gen == generation, confirmer.confirmedSamples == start else { return nil }
            let text: String
            if final {
                text = confirmer.finish(with: segments)
            } else {
                confirmer.update(with: segments, windowSamples: audio.count)
                text = confirmer.currentText
            }
            trace.pass(final ? "final" : "stream", audioSeconds: Double(audio.count) / 16_000, startedAt: passStart,
                       chars: text.count, confirmedSeconds: Double(start) / 16_000)
            return text
        } catch {
            guard gen == generation else { return nil }
            if !(error is CancellationError) {
                errorMessage = "Transcription failed: \(error.localizedDescription)"
            }
            return final ? confirmer.finish(with: []) : nil
        }
    }

    // MARK: Keyboard link

    private func handleCommand() {
        guard let cmd = store.command, cmd.id != lastCommandID else { return }
        lastCommandID = cmd.id
        // Ignore commands left over from long ago (e.g. written before the app was killed).
        guard Date().timeIntervalSince(cmd.sentAt) < 15 else { return }
        commandAgeMs = Date().timeIntervalSince(cmd.sentAt) * 1000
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
        if old.sessionMinutes != settings.sessionMinutes, capture.isReady {
            extendSession()
        }
        if old.keepMicOn != settings.keepMicOn, capture.isReady, phase == .live {
            if settings.keepMicOn {
                buffer.clearPreroll()
                try? capture.start()
            } else {
                releaseMicIfIdle()
            }
        }
    }

    func refreshKeyboardPing() {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "demo") != nil { return }
        #endif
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
            heartbeat: capture.isReady ? Date() : .distantPast,
            partialText: partialText,
            partialStable: partialStable,
            final: currentFinal,
            message: msg,
            language: language,
            sessionExpires: sessionExpires
        )
        store.writeState(state)
        DarwinNotifier.post(MurmurIDs.stateNotification)
    }
}
