import MurmurCore
import SwiftUI
import UIKit

@MainActor
final class KeyboardModel: ObservableObject {
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var partialText = ""
    @Published private(set) var partialStable = 0
    @Published private(set) var message: String?
    @Published private(set) var hasFullAccess = false
    @Published private(set) var languageMode: LanguageMode = .auto
    @Published private(set) var returnLabel = "return"
    @Published private(set) var showsGlobe = false
    /// Set right after a tap, before the app confirms, so the button reacts instantly.
    @Published private(set) var pending: Command?

    private weak var controller: KeyboardViewController?
    private var store: SharedStore?
    private var notifier: DarwinNotifier?
    private var timer: Timer?
    private var lastHandledFinal: UUID?
    /// True once this keyboard has started, watched or stopped a dictation: its final text
    /// belongs in this text field, however long the model took (first run can take minutes).
    private var awaitingFinal = false
    /// Press return after inserting the final text (stop and send).
    private var sendOnFinal = false
    /// Dictated words went into this field and haven't been sent yet.
    private var dictatedHere = false

    let typist: Typist

    init(controller: KeyboardViewController) {
        self.controller = controller
        typist = Typist(target: ProxyTarget(controller: controller), lexiconFrom: controller)
        typist.onModeChange = { [weak self] mode in self?.typingModeChanged(mode) }
        typist.onMic = { [weak self] in self?.micTapped() }
        typist.onReturn = { [weak self] in self?.returnTyped() }
    }

    /// Dictation follows 中/EN, unless it is on Auto (which already handles both).
    private func typingModeChanged(_ mode: TypingMode) {
        guard let store, languageMode != .auto else { return }
        var settings = store.settings
        settings.languageMode = mode == .pinyin ? .chinese : .english
        guard settings.languageMode != languageMode else { return }
        store.writeSettings(settings)
        languageMode = settings.languageMode
        DarwinNotifier.post(MurmurIDs.settingsNotification)
    }

    var isDictating: Bool { displayPhase == .recording || displayPhase == .finishing }

    var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }
    var inputController: UIInputViewController? { controller }
    /// Typing numbers (counts and timings, never text) go in the shared folder, where they can
    /// be read off the phone when the keyboard feels wrong.
    /// (In the group's Library folder: the only part of it developer tools can copy off the phone.)
    var statsURL: URL? {
        store?.directory.deletingLastPathComponent().appendingPathComponent("Library/kbstats.json")
    }

    func appear() {
        guard let controller else { return }
        typist.appear()
        hasFullAccess = controller.hasFullAccess
        store = hasFullAccess ? SharedStore.appGroup() : nil
        refreshReturnKey()

        guard let store else {
            phase = .idle
            return
        }
        store.writeKeyboardPing(KeyboardPing(hasFullAccess: true))
        languageMode = store.settings.languageMode
        // Whatever final text exists now is from before this keyboard appeared: never insert it.
        lastHandledFinal = store.state.final?.id
        awaitingFinal = false

        let notifier = DarwinNotifier()
        notifier.observe(MurmurIDs.stateNotification) { [weak self] in self?.refresh() }
        notifier.observe(MurmurIDs.settingsNotification) { [weak self] in
            guard let self, let store = self.store else { return }
            self.languageMode = store.settings.languageMode
        }
        self.notifier = notifier

        // Darwin notifications can be dropped; also poll, which catches a dead app too.
        self.timer?.invalidate()
        let timer = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        refresh()
    }

    /// needsInputModeSwitchKey crashes (unrecognized selector inside UIKit) if read before the
    /// text document proxy is wired up, which on iOS 27 includes viewWillAppear. Read it at
    /// layout time, as Apple's keyboard template does.
    func refreshGlobe() {
        guard let controller = inputController else { return }
        let needs = controller.needsInputModeSwitchKey
        if needs != showsGlobe { showsGlobe = needs }
    }

    func disappear() {
        typist.disappear()
        timer?.invalidate()
        timer = nil
        notifier = nil
    }

    func refresh() {
        guard let store else { return }
        let state = store.state
        let effective = state.effectivePhase()
        if let pending {
            // Keep the optimistic look until the app catches up (or 3 s pass).
            let caughtUp = (pending == .start && effective == .recording)
                || (pending == .stop && effective != .recording)
                || (pending == .cancel && effective != .recording && effective != .finishing)
                || (pending == .end && effective == .idle)
            if caughtUp { self.pending = nil }
            if pending == .start, effective == .idle {
                // The app couldn't turn the mic on from the background (or iOS closed it):
                // open it, where starting is always allowed, rather than leave the tap dead.
                self.pending = nil
                awaitingFinal = true
                controller?.openAppToDictate()
            }
        }
        // Assign only on change: every @Published write redraws the whole keyboard, and this
        // runs twice a second (and setting an equal value still counts as a change).
        if phase != effective { phase = effective }
        if partialText != state.partialText { partialText = state.partialText }
        if partialStable != (state.partialStable ?? 0) { partialStable = state.partialStable ?? 0 }
        if message != state.message { message = state.message }
        // Covers coming back from the app bounce (new keyboard instance mid-recording) and
        // the app's own 5-minute auto-stop. Uses the raw phase: during the final pass after
        // an interruption the heartbeat is gone but the text is still coming.
        if state.phase == .recording || state.phase == .finishing { awaitingFinal = true }

        if let final = state.final, final.id != lastHandledFinal {
            lastHandledFinal = final.id
            if awaitingFinal {
                if insert(final.text) { dictatedHere = true }
                if sendOnFinal {
                    proxy?.insertText("\n")
                    messageSent()
                }
            }
            awaitingFinal = false
            sendOnFinal = false
            pending = nil
        }
    }

    // MARK: Actions

    func micTapped() {
        guard let store else { return }
        sendOnFinal = false
        UIDevice.current.playInputClick()
        switch MicButtonPolicy.action(for: store.state) {
        case .openApp:
            awaitingFinal = true
            controller?.openAppToDictate()
        case .send(let command):
            send(command)
            awaitingFinal = true
        }
    }

    // MARK: Message sent: mic off

    /// The message went out: turn the mic off rather than leave it live for the rest of the
    /// session. The next mic tap opens the app again, which sends you straight back.
    private func messageSent() {
        dictatedHere = false
        guard let store, store.state.effectivePhase() == .live else { return }
        send(.end)
    }

    /// Return in a field where return sends (send, go, search…) counts as sending.
    private func returnTyped() {
        guard dictatedHere || store?.state.effectivePhase() == .live else { return }
        if proxy?.returnKeyType == .send || returnIsAction { messageSent() }
    }

    /// The app emptied the field after dictated words went in: the message was sent with the
    /// app's own button (Messages' arrow). Not when this keyboard's own keys emptied it.
    func textChanged() {
        guard dictatedHere, let proxy, !proxy.hasText,
              Date().timeIntervalSince(typist.lastKeyAt) > 0.6 else { return }
        messageSent()
    }

    func cancelTapped() {
        send(.cancel)
        awaitingFinal = false
        sendOnFinal = false
    }

    /// Stop, insert the words, then press return: sends in apps where return sends.
    func stopAndSend() {
        guard store != nil, displayPhase == .recording else { return }
        UIDevice.current.playInputClick()
        send(.stop)
        awaitingFinal = true
        sendOnFinal = true
    }

    private func send(_ command: Command) {
        guard let store else { return }
        pending = command
        store.writeCommand(CommandMessage(command: command))
        DarwinNotifier.post(MurmurIDs.commandNotification)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            if self?.pending == command { self?.pending = nil }
        }
    }

    func cycleLanguage() {
        guard let store else { return }
        var settings = store.settings
        settings.languageMode = settings.languageMode.next
        store.writeSettings(settings)
        languageMode = settings.languageMode
        DarwinNotifier.post(MurmurIDs.settingsNotification)
    }

    @discardableResult
    private func insert(_ text: String) -> Bool {
        guard let proxy else { return false }
        let prepared = TextInsertion.prepare(text, before: proxy.documentContextBeforeInput)
        guard !prepared.isEmpty else { return false }
        proxy.insertText(prepared)
        return true
    }


    /// Called on every text change, so it only publishes when the label really changes.
    func refreshReturnKey() {
        let label: String
        switch proxy?.returnKeyType ?? .default {
        case .send: label = "send"
        case .search, .google, .yahoo: label = "search"
        case .go, .route, .join: label = "go"
        case .done: label = "done"
        case .next: label = "next"
        default: label = "return"
        }
        if label != returnLabel { returnLabel = label }
    }

    var displayPhase: Phase {
        switch pending {
        case .start: return .recording
        case .stop: return phase == .recording ? .finishing : phase
        default: return phase
        }
    }

    /// What the strip says when there are no live words to show: one short line, plus an
    /// optional smaller one for the how-to.
    var hint: (title: String, detail: String?) {
        if !hasFullAccess {
            return ("Turn on Allow Full Access", "Settings › General › Keyboard › Keyboards › Murmur")
        }
        switch displayPhase {
        case .recording:
            return (message ?? "Listening…", nil)
        case .finishing:
            return (message ?? "Finishing…", nil)
        case .live, .idle:
            return ("Tap to talk", nil)
        }
    }

    /// Words to show in the strip, if there are any yet.
    var liveText: String? {
        let live = displayPhase == .recording || displayPhase == .finishing
        return live && !partialText.isEmpty ? partialText : nil
    }

    /// Action returns (search, send, go…) get the accent color, as on the system keyboard.
    var returnIsAction: Bool { returnLabel != "return" }
}
