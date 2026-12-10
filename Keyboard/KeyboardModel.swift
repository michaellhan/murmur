import MurmurCore
import SwiftUI
import UIKit

@MainActor
final class KeyboardModel: ObservableObject {
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var partialText = ""
    @Published private(set) var message: String?
    @Published private(set) var hasFullAccess = false
    @Published private(set) var languageMode: LanguageMode = .auto
    @Published private(set) var returnLabel = "return"
    @Published private(set) var showsGlobe = false
    /// Set right after a tap, before the app confirms, so the button reacts instantly.
    @Published private(set) var pending: Command?

    // Typing
    @Published private(set) var page: KeyPage = .letters
    @Published private(set) var shift: ShiftState = .off
    /// Extra keys the field asks for: @ and . for email, . and / for web addresses.
    @Published private(set) var extraKeys: [String] = []
    private var lastShiftTap: Date?
    private var lastKeyWasSpace = false

    private weak var controller: KeyboardViewController?
    private var store: SharedStore?
    private var notifier: DarwinNotifier?
    private var timer: Timer?
    private var lastHandledFinal: UUID?
    /// True once this keyboard has started, watched or stopped a dictation: its final text
    /// belongs in this text field, however long the model took (first run can take minutes).
    private var awaitingFinal = false

    init(controller: KeyboardViewController) {
        self.controller = controller
    }

    var proxy: UITextDocumentProxy? { controller?.textDocumentProxy }
    var inputController: UIInputViewController? { controller }

    func appear() {
        guard let controller else { return }
        hasFullAccess = controller.hasFullAccess
        showsGlobe = controller.needsInputModeSwitchKey
        store = hasFullAccess ? SharedStore.appGroup() : nil
        page = .letters
        if shift == .locked { shift = .off }
        textDidChange()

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

    func disappear() {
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
            if caughtUp { self.pending = nil }
        }
        // Assign only on change: every @Published set redraws the whole keyboard.
        if phase != effective { phase = effective }
        if partialText != state.partialText { partialText = state.partialText }
        if message != state.message { message = state.message }
        // Covers coming back from the app bounce (new keyboard instance mid-recording) and
        // the app's own 5-minute auto-stop. Uses the raw phase: during the final pass after
        // an interruption the heartbeat is gone but the text is still coming.
        if state.phase == .recording || state.phase == .finishing { awaitingFinal = true }

        if let final = state.final, final.id != lastHandledFinal {
            lastHandledFinal = final.id
            if awaitingFinal { insert(final.text) }
            awaitingFinal = false
            pending = nil
        }
    }

    // MARK: Actions

    func micTapped() {
        guard let store else { return }
        UIDevice.current.playInputClick()
        switch MicButtonPolicy.action(for: store.state) {
        case .openApp:
            awaitingFinal = true
            controller?.openApp(MurmurIDs.dictateURL)
        case .send(let command):
            send(command)
            awaitingFinal = true
        }
    }

    func cancelTapped() {
        send(.cancel)
        awaitingFinal = false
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

    private func insert(_ text: String) {
        guard let proxy else { return }
        let prepared = TextInsertion.prepare(text, before: proxy.documentContextBeforeInput)
        guard !prepared.isEmpty else { return }
        proxy.insertText(prepared)
        lastKeyWasSpace = false
        updateAutoShift()
    }

    // MARK: Typing

    /// A letter, digit or symbol key. Letters follow the shift key.
    func typeKey(_ key: String) {
        guard let proxy else { return }
        let text = (page == .letters && shift != .off) ? key.uppercased() : key
        proxy.insertText(text)
        lastKeyWasSpace = false
        if shift == .on { shift = .off }
        // Like the system keyboard: an apostrophe takes you back to letters.
        if page != .letters && key == "'" { page = .letters }
        updateAutoShift()
    }

    func space() {
        guard let proxy else { return }
        if lastKeyWasSpace, TypingRules.shouldInsertPeriod(before: proxy.documentContextBeforeInput) {
            proxy.deleteBackward()
            proxy.insertText(". ")
            lastKeyWasSpace = false
        } else {
            proxy.insertText(" ")
            lastKeyWasSpace = true
        }
        if page != .letters { page = .letters }
        updateAutoShift()
    }

    func deleteBackward() {
        proxy?.deleteBackward()
        lastKeyWasSpace = false
        updateAutoShift()
    }

    func returnKey() {
        proxy?.insertText("\n")
        lastKeyWasSpace = false
        if page != .letters { page = .letters }
        updateAutoShift()
    }

    /// One tap: next letter only. Two quick taps: caps lock. Tap again to release.
    func shiftTapped() {
        let now = Date()
        defer { lastShiftTap = now }
        if shift == .locked {
            shift = .off
        } else if let last = lastShiftTap, now.timeIntervalSince(last) < 0.35 {
            shift = .locked
        } else {
            shift = shift == .on ? .off : .on
        }
    }

    /// The 123 / ABC key.
    func togglePage() {
        page = page == .letters ? .numbers : .letters
    }

    /// The #+= / 123 key on the number pages.
    func toggleSymbols() {
        page = page == .symbols ? .numbers : .symbols
    }

    /// The host changed the text or moved the cursor, or a new field took focus.
    func textDidChange() {
        lastKeyWasSpace = false
        refreshReturnKey()
        switch proxy?.keyboardType ?? .default {
        case .emailAddress: extraKeys = ["@", "."]
        case .URL: extraKeys = [".", "/"]
        default: extraKeys = []
        }
        updateAutoShift()
    }

    private func updateAutoShift() {
        guard shift != .locked else { return }
        let mode: TypingRules.Capitalization
        switch proxy?.autocapitalizationType ?? .sentences {
        case .none: mode = .none
        case .words: mode = .words
        case .allCharacters: mode = .allCharacters
        default: mode = .sentences
        }
        let next: ShiftState = TypingRules.shouldCapitalize(before: proxy?.documentContextBeforeInput, mode: mode) ? .on : .off
        if shift != next { shift = next }
    }

    private func refreshReturnKey() {
        switch proxy?.returnKeyType ?? .default {
        case .send: returnLabel = "send"
        case .search, .google, .yahoo: returnLabel = "search"
        case .go, .route, .join: returnLabel = "go"
        case .done: returnLabel = "done"
        case .next: returnLabel = "next"
        default: returnLabel = "return"
        }
    }

    var displayPhase: Phase {
        switch pending {
        case .start: return .recording
        case .stop: return phase == .recording ? .finishing : phase
        default: return phase
        }
    }

    var statusText: String {
        if !hasFullAccess {
            return "Turn on Allow Full Access: Settings → General → Keyboard → Keyboards → Murmur."
        }
        switch displayPhase {
        case .recording:
            if let message, partialText.isEmpty { return message }
            return partialText.isEmpty ? "Listening…" : partialText
        case .finishing:
            return message ?? (partialText.isEmpty ? "Finishing…" : partialText)
        case .live:
            return "Tap the mic and talk."
        case .idle:
            return "Tap the mic — Murmur opens for a second to turn on the mic, then tap ◀ to come back."
        }
    }

    /// One short line for the strip above the keys when not dictating.
    var hintText: String? {
        if !hasFullAccess { return "Allow Full Access in Settings to dictate" }
        switch displayPhase {
        case .idle: return "Mic off · tap the mic to turn it on"
        case .live: return "Mic on · tap the mic and talk"
        case .recording, .finishing: return nil
        }
    }

    /// Send, Go, Search and Done get the coloured return key, as on the system keyboard.
    var returnIsProminent: Bool { returnLabel != "return" && returnLabel != "next" }

    var isDictating: Bool { displayPhase == .recording || displayPhase == .finishing }
}

enum KeyPage { case letters, numbers, symbols }

enum ShiftState { case off, on, locked }
