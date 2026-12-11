import MurmurCore
import SwiftUI
import UIKit

/// What the typing surface needs to know about dictation.
struct DictationInfo {
    var hasFullAccess: Bool
    var languageLabel: String
    var message: String?
    var cycleLanguage: () -> Void
}

/// What the bar above the keys shows, published apart from Typist so typing redraws only it.
@MainActor
final class TypingBar: ObservableObject {
    @Published var suggestions: [Suggestion] = []
    @Published var candidates: [PinyinCandidate] = []
    @Published var isComposing = false
    /// The pinyin line: picked words, then the rest split into syllables.
    @Published var composition = ""
    @Published var dictionaryReady = false
}

/// The typing keyboard: a suggestion bar over the keys, or the emoji panel, or every pinyin
/// candidate. Shared by the keyboard extension and the app's keyboard test page.
struct TypingSurface: View {
    @ObservedObject var typist: Typist
    let dictation: DictationInfo
    let returnLabel: String
    let returnIsAction: Bool
    let showsGlobe: Bool
    weak var controller: UIInputViewController?
    /// Where the keys keep their typing numbers (the keyboard extension only).
    var statsURL: URL?

    var body: some View {
        if typist.showsEmoji {
            EmojiPanel(typist: typist)
        } else {
            // The keys sit over the bar's bottom few points: a tap just above the top row
            // types that row, instead of falling in the gap or picking a suggestion.
            ZStack(alignment: .top) {
                TopBar(typist: typist, bar: typist.bar, dictation: dictation)
                    .frame(height: KeyMetrics.barHeight)
                if typist.candidatesExpanded {
                    CandidateGrid(typist: typist, bar: typist.bar)
                        .padding(.top, KeyMetrics.barHeight)
                } else {
                    KeysGrid(rows: KeyLayout.rows(layoutInput),
                             labels: KeyLabels(shift: typist.shift, mode: typist.mode, layer: typist.layer,
                                               returnLabel: typist.displayedReturnLabel(returnLabel),
                                               micEnabled: dictation.hasFullAccess),
                             events: KeyEvents(key: { typist.key($0) },
                                               moveCursor: { typist.moveCursor($0) },
                                               deleteWord: { typist.deleteWord() },
                                               letterPrior: { typist.letterPrior() },
                                               spaceBias: { typist.spaceBias() },
                                               shiftHeld: { typist.shiftHeld($0) }),
                             haptics: dictation.hasFullAccess,
                             topInset: KeyMetrics.keysTop + KeyMetrics.barOverlap,
                             statsURL: statsURL,
                             controller: controller)
                        .padding(.top, KeyMetrics.barHeight - KeyMetrics.barOverlap)
                }
            }
        }
    }

    private var layoutInput: KeyboardLayoutInput {
        KeyboardLayoutInput(mode: typist.mode, layer: typist.layer, keyboardType: typist.keyboardType,
                            showsGlobe: showsGlobe, returnIsAction: returnIsAction)
    }
}

/// Composing pinyin: the pinyin and its candidates. Typing English: up to three suggestions.
/// Otherwise: the dictation language. 中/EN sits at the bar's left end and Murmur's mic at its right end, where Apple's
/// keyboard has its bar button, except while composing (the candidate chevron is there).
private struct TopBar: View {
    @ObservedObject var typist: Typist
    @ObservedObject var bar: TypingBar
    let dictation: DictationInfo

    var body: some View {
        HStack(spacing: 0) {
            if bar.isComposing {
                composition
                expandButton
            } else {
                modeButton
                if !bar.suggestions.isEmpty {
                    Rectangle()
                        .fill(KeyStyle.barDivider)
                        .frame(width: 1, height: 24)
                    SuggestionRow(typist: typist, bar: bar)
                    // Apple's bar sets an end icon off with a divider, like its slots.
                    Rectangle()
                        .fill(KeyStyle.barDivider)
                        .frame(width: 1, height: 24)
                        .padding(.trailing, 5)
                } else {
                    idle
                }
                micButton
            }
        }
        // Apple's end icons sit 18 pt in from the edge, its divider 42 pt.
        .padding(.leading, bar.isComposing ? 4 : 0)
        .padding(.trailing, bar.isComposing ? 4 : 0)
    }

    private var composition: some View {
        // One line: the bar is only as tall as the system's suggestion bar.
        HStack(spacing: 0) {
            Text(bar.composition)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .padding(.leading, 8)
                .padding(.trailing, 2)
            CandidateStrip(candidates: bar.candidates, placeholder: bar.dictionaryReady ? nil : "…") {
                typist.pick($0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var expandButton: some View {
        Button {
            typist.candidatesExpanded.toggle()
        } label: {
            Image(systemName: "chevron.down")
                .font(.system(size: 16, weight: .semibold))
                .rotationEffect(.degrees(typist.candidatesExpanded ? 180 : 0))
                .foregroundStyle(.primary)
                .frame(width: 44)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(typist.candidatesExpanded ? "Fewer candidates" : "More candidates")
    }

    /// Chinese / English, in the bar's left corner (mirroring the mic): out of the way of the
    /// space bar, where it was hit by mistake. The script in use is solid, the other dimmed.
    private var modeButton: some View {
        let on = Color.primary, off = Color.secondary.opacity(0.55)
        return Button {
            UIDevice.current.playInputClick()
            typist.key(.mode)
        } label: {
            (Text("中").font(.system(size: 13)).foregroundColor(typist.mode == .pinyin ? on : off)
                + Text("/").font(.system(size: 14)).foregroundColor(off)
                + Text("EN").font(.system(size: 14)).foregroundColor(typist.mode == .english ? on : off))
                .lineLimit(1)
                .fixedSize()
                .frame(width: 50)
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .buttonStyle(KeyPress())
        .accessibilityLabel(typist.mode == .pinyin ? "Switch to English" : "Switch to Chinese")
    }

    /// The mic sits in the right-edge strip, where iOS holds touches back while it decides
    /// whether an edge swipe is starting, and a SwiftUI button there missed taps. Its taps go
    /// through `TapZone` instead, which hears the finger the moment it lands, over a target
    /// wider than the icon (reaching left over the divider; the keys own everything below).
    private var micButton: some View {
        Image(systemName: "mic.fill")
            .font(.system(size: 19, weight: .medium))
            .foregroundStyle(dictation.hasFullAccess ? KeyStyle.cobalt : Color.secondary.opacity(0.5))
            .frame(width: 36)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .trailing) {
                TapZone(haptics: dictation.hasFullAccess) { typist.key(.mic) }
                    .frame(width: KeyMetrics.micTarget)
            }
            .accessibilityElement()
            .accessibilityLabel("Dictate with Murmur")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { typist.key(.mic) }
    }

    private var idle: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            if dictation.hasFullAccess {
                if let message = dictation.message {
                    Text(message)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Button(action: dictation.cycleLanguage) {
                    HStack(spacing: 4) {
                        Text(dictation.languageLabel)
                            .font(.system(size: 13, weight: .semibold, design: .rounded))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .frame(height: 30)
                    .contentShape(Rectangle())
                }
                .buttonStyle(KeyPress())
                .accessibilityLabel("Dictation language: \(dictation.languageLabel)")
            } else {
                Text("Allow Full Access to dictate")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
    }
}

/// Up to three English suggestions in equal slots. A correction that space will apply sits in a
/// tinted slot; the word as typed shows in quotes beside it.
private struct SuggestionRow: View {
    let typist: Typist
    @ObservedObject var bar: TypingBar

    var body: some View {
        let items = bar.suggestions
        let hasCorrection = items.contains { $0.kind == .correction }
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle()
                        .fill(KeyStyle.barDivider)
                        .frame(width: 1, height: 24)
                }
                Button {
                    UIDevice.current.playInputClick()
                    typist.pick(item)
                } label: {
                    Text(item.kind == .literal && hasCorrection ? "\u{201C}\(item.text)\u{201D}" : item.text)
                        .font(.system(size: 17))
                        .foregroundStyle(item.kind == .correction ? Color.primary : KeyStyle.suggestionText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(item.kind == .correction ? KeyStyle.primaryKey : .clear,
                                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// Every candidate in a grid, in place of the keys.
private struct CandidateGrid: View {
    let typist: Typist
    @ObservedObject var bar: TypingBar

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 0)], spacing: 0) {
                ForEach(Array(bar.candidates.enumerated()), id: \.offset) { index, candidate in
                    Button {
                        UIDevice.current.playInputClick()
                        typist.pick(candidate)
                    } label: {
                        Text(candidate.text)
                            .font(.system(size: 20, weight: index == 0 ? .semibold : .regular))
                            .foregroundStyle(index == 0 ? KeyStyle.cobalt : .primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .padding(.horizontal, 6)
                            .frame(maxWidth: .infinity)
                            .frame(height: 46)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollIndicators(.hidden)
        .hidingSystemScrollEdgeEffect()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

enum KeyStyle {
    static let keyHeight: CGFloat = 46
    static let gap: CGFloat = 6
    static let edge: CGFloat = 6
    static let keyShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    static let cobalt = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.42, green: 0.51, blue: 1, alpha: 1) : UIColor(red: 0.169, green: 0.294, blue: 1, alpha: 1) })
    static let lyric = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.55, green: 0.57, blue: 0.62, alpha: 1) : UIColor(red: 0.45, green: 0.47, blue: 0.52, alpha: 1) })
    static let primaryKey = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.267, green: 0.267, blue: 0.267, alpha: 1) : .white })
    // The suggestion bar's dividers and words, measured against Apple's in each appearance
    // (dark, on the 32/255 backdrop: dividers 49/255, words 162/255).
    static let barDivider = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(white: 1, alpha: 0.076) : UIColor(red: 0.235, green: 0.235, blue: 0.263, alpha: 0.15) })
    static let suggestionText = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(white: 1, alpha: 0.583) : UIColor(white: 0, alpha: 0.67) })
    static let secondaryKey = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.28, alpha: 1) : UIColor(red: 0.67, green: 0.70, blue: 0.74, alpha: 1) })
}

/// Keyboard measurements, matched to the system keyboard.
enum KeyMetrics {
    // Measured on device against the system keyboard in the same text field (iOS 27, 402-pt
    // phone): a 252 pt view puts the keyboard's top edge level with Apple's (the system adds
    // ~22 pt below it before the globe strip). Keys can't hang below the view (iOS clips them),
    // so they're 1 pt shorter than Apple's: the top row lines up exactly and the bottom row sits
    // 4 pt high.
    static let barHeight: CGFloat = 45.7
    // 5.33: the top row starts level with Apple's (measured at 3x).
    static let keysTop: CGFloat = 5.33
    /// How much of the bar's bottom edge takes taps for the top row of keys.
    static let barOverlap: CGFloat = 4
    static let total: CGFloat = 252
    /// Width of the bar mic's tap target, from the keyboard's right edge.
    static let micTarget: CGFloat = 60
}

/// A tap target that acts the moment a finger lands. Its gesture recognizer is told of the
/// touch at once, even near the screen's edges, where a SwiftUI button (or a view's own touch
/// methods) only hears of it late or not at all. It dims while held, like a key.
struct TapZone: UIViewRepresentable {
    var haptics = false
    /// Every touch-down counts, however soon after the last (a key tapped quickly, like delete).
    var everyTap = false
    /// The finger lifted, or iOS took the touch away.
    var release: (() -> Void)?
    let action: () -> Void

    func makeUIView(context: Context) -> TapZoneView { TapZoneView() }

    func updateUIView(_ view: TapZoneView, context: Context) {
        view.action = action
        view.release = release
        view.everyTap = everyTap
        view.haptics = haptics
    }

    static func dismantleUIView(_ view: TapZoneView, coordinator: ()) {
        view.release?()
    }
}

final class TapZoneView: UIView {
    var action: (() -> Void)?
    var release: (() -> Void)?
    var everyTap = false
    var haptics = false
    private let feedback = UIImpactFeedbackGenerator(style: .light)
    private var lastFired: TimeInterval = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(white: 0, alpha: 0.001) // hit-testable but invisible
        let down = TouchDown(target: nil, action: nil)
        down.onDown = { [weak self] in self?.fire() }
        down.onUp = { [weak self] in
            self?.backgroundColor = UIColor(white: 0, alpha: 0.001)
            self?.release?()
        }
        addGestureRecognizer(down)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func fire() {
        // One finger, one tap: a second finger or a bounce within 0.35 s isn't another tap.
        let now = ProcessInfo.processInfo.systemUptime
        guard everyTap || now - lastFired > 0.35 else { return }
        lastFired = now
        backgroundColor = UIColor.label.withAlphaComponent(0.06)
        if haptics { feedback.impactOccurred(intensity: 0.7) }
        action?()
    }
}

/// Never recognizes anything, so it can't block or be blocked; just reports touch-down and lift.
private final class TouchDown: UIGestureRecognizer {
    var onDown: (() -> Void)?
    var onUp: (() -> Void)?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { onDown?() }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { onUp?(); state = .failed }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { onUp?(); state = .failed }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// Darkens a key while it is held, the way system keys respond.
struct KeyPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.1 : 0)
    }
}

extension View {
    /// iOS 26+ blurs scroll content under a scroll view's edges; inside a keyboard that reads
    /// as smeared text. Every scroll view in the keyboard (candidates,
    /// emoji, the dictation strip) turns it off.
    @ViewBuilder func hidingSystemScrollEdgeEffect() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }
}

/// The pinyin candidates in one scrolling row. UIKit rather than SwiftUI: a SwiftUI row took
/// most of a frame to redraw on every keystroke; this reuses its labels and lays them out by hand.
struct CandidateStrip: UIViewRepresentable {
    let candidates: [PinyinCandidate]
    /// Shown when there are no candidates (the dictionary still loading).
    let placeholder: String?
    let onPick: (PinyinCandidate) -> Void

    func makeUIView(context: Context) -> CandidateStripView { CandidateStripView() }

    func updateUIView(_ view: CandidateStripView, context: Context) {
        view.onPick = onPick
        view.show(candidates, placeholder: placeholder)
    }
}

final class CandidateStripView: UIScrollView {
    var onPick: (PinyinCandidate) -> Void = { _ in }
    private var items: [PinyinCandidate] = []
    private var labels: [UILabel] = []
    private var shown: [String] = []
    private static let cobalt = UIColor { KeyCap.cobalt(for: $0) }
    private static let padding: CGFloat = 10

    override init(frame: CGRect) {
        super.init(frame: frame)
        showsHorizontalScrollIndicator = false
        showsVerticalScrollIndicator = false
        alwaysBounceHorizontal = true
        if #available(iOS 26.0, *) {
            // The system edge blur reads as smeared text in a strip this short.
            topEdgeEffect.isHidden = true
            bottomEdgeEffect.isHidden = true
            leftEdgeEffect.isHidden = true
            rightEdgeEffect.isHidden = true
        }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ candidates: [PinyinCandidate], placeholder: String?) {
        let list = Array(candidates.prefix(40))
        items = list
        let texts = list.isEmpty ? [placeholder ?? ""] : list.map(\.text)
        guard texts != shown else { return }
        shown = texts
        while labels.count < texts.count {
            let label = UILabel()
            label.textAlignment = .center
            addSubview(label)
            labels.append(label)
        }
        for (i, label) in labels.enumerated() {
            guard i < texts.count else {
                label.isHidden = true
                continue
            }
            label.isHidden = false
            label.text = texts[i]
            label.font = .systemFont(ofSize: 20, weight: i == 0 && !list.isEmpty ? .semibold : .regular)
            label.textColor = list.isEmpty ? .secondaryLabel : (i == 0 ? Self.cobalt : .label)
        }
        layoutLabels()
        contentOffset = .zero
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if labels.first?.frame.height != bounds.height { layoutLabels() }
    }

    private func layoutLabels() {
        var x: CGFloat = 0
        for (i, label) in labels.enumerated() where i < shown.count {
            let width = ceil(label.intrinsicContentSize.width) + Self.padding * 2
            label.frame = CGRect(x: x, y: 0, width: width, height: bounds.height)
            x += width
        }
        contentSize = CGSize(width: x, height: bounds.height)
    }

    @objc private func tapped(_ gesture: UITapGestureRecognizer) {
        let x = gesture.location(in: self).x
        guard let i = labels.prefix(items.count).firstIndex(where: { $0.frame.minX <= x && x < $0.frame.maxX }) else { return }
        UIDevice.current.playInputClick()
        onPick(items[i])
    }
}
