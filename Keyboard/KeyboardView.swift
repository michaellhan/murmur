import MurmurCore
import SwiftUI
import UIKit

/// Typing: a suggestion bar (English suggestions, pinyin candidates, or the dictation mic) over
/// four rows of keys. Dictating: the live words fill the keyboard, with stop and cancel below.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel
    @ObservedObject var typist: Typist

    var body: some View {
        Group {
            if model.isDictating {
                dictation
            } else {
                VStack(spacing: 0) {
                    TopBar(model: model, typist: typist)
                        .frame(height: 44)
                    if typist.candidatesExpanded {
                        CandidateGrid(typist: typist)
                    } else {
                        KeysGrid(rows: KeyLayout.rows(layoutInput),
                                 labels: KeyLabels(shift: typist.shift, mode: typist.mode, returnLabel: model.returnLabel),
                                 events: KeyEvents(key: { typist.key($0) }, moveCursor: { typist.moveCursor($0) }),
                                 controller: model.inputController)
                            .padding(.top, 4)
                            .padding(.bottom, 4)
                    }
                }
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.isDictating)
    }

    private var layoutInput: KeyboardLayoutInput {
        KeyboardLayoutInput(mode: typist.mode, layer: typist.layer, keyboardType: typist.keyboardType,
                            showsGlobe: model.showsGlobe, returnIsAction: model.returnIsAction)
    }

    private var dictation: some View {
        VStack(spacing: 0) {
            LyricStrip(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack {
                Pill(action: model.cycleLanguage) {
                    Text(model.languageMode.shortLabel)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                }
                .accessibilityLabel("Language: \(model.languageMode.rawValue)")
                Spacer()
                MicButton(phase: model.displayPhase, enabled: model.hasFullAccess, action: model.micTapped)
                Spacer()
                Pill(action: model.cancelTapped) {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .bold))
                }
                .opacity(model.displayPhase == .recording ? 1 : 0)
                .disabled(model.displayPhase != .recording)
                .accessibilityLabel("Cancel dictation")
            }
            .frame(height: 96)
        }
        .padding(.horizontal, KeyStyle.edge)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

/// The strip above the keys. Composing pinyin: the pinyin and its candidates. Typing English: up
/// to three suggestions. Otherwise: the dictation language and the mic.
private struct TopBar: View {
    @ObservedObject var model: KeyboardModel
    @ObservedObject var typist: Typist

    var body: some View {
        HStack(spacing: 0) {
            if typist.composer.isComposing {
                composition
                expandButton
            } else {
                if typist.suggestions.isEmpty {
                    idle
                } else {
                    SuggestionRow(typist: typist)
                }
                mic
            }
        }
        .padding(.horizontal, 4)
    }

    private var composition: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(typist.compositionDisplay)
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.leading, 8)
            ScrollView(.horizontal) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(typist.candidates.prefix(60).enumerated()), id: \.offset) { index, candidate in
                        Button {
                            UIDevice.current.playInputClick()
                            typist.pick(candidate)
                        } label: {
                            Text(candidate.text)
                                .font(.system(size: 20, weight: index == 0 ? .semibold : .regular))
                                .foregroundStyle(index == 0 ? KeyStyle.cobalt : .primary)
                                .padding(.horizontal, 10)
                                .frame(maxHeight: .infinity)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    if typist.candidates.isEmpty {
                        Text(typist.dictionaryReady ? " " : "…")
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 10)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .id(typist.composer.pending + typist.composer.pickedText)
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
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(typist.candidatesExpanded ? "Fewer candidates" : "More candidates")
    }

    private var idle: some View {
        HStack(spacing: 8) {
            if model.hasFullAccess {
                Button(action: model.cycleLanguage) {
                    Text(model.languageMode.shortLabel)
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 12)
                        .frame(height: 30)
                        .background(KeyStyle.secondaryKey.opacity(0.6), in: Capsule())
                }
                .buttonStyle(KeyPress())
                .accessibilityLabel("Dictation language: \(model.languageMode.rawValue)")
                if let message = model.message, model.displayPhase == .idle {
                    Text(message)
                        .font(.system(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text("Allow Full Access to dictate")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 6)
    }

    private var mic: some View {
        Button(action: model.micTapped) {
            Image(systemName: "mic.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 52, height: 34)
                .background(KeyStyle.cobalt, in: Capsule())
                .contentShape(Rectangle())
        }
        .buttonStyle(KeyPress())
        .disabled(!model.hasFullAccess)
        .opacity(model.hasFullAccess ? 1 : 0.35)
        .padding(.leading, 6)
        .padding(.trailing, 2)
        .accessibilityLabel("Dictate")
    }
}

/// Up to three English suggestions in equal slots. A correction that space will apply sits in a
/// tinted slot; the word as typed shows in quotes beside it.
private struct SuggestionRow: View {
    @ObservedObject var typist: Typist

    var body: some View {
        let items = typist.suggestions
        let hasCorrection = items.contains { $0.kind == .correction }
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                if index > 0 {
                    Rectangle()
                        .fill(Color.secondary.opacity(0.3))
                        .frame(width: 1, height: 22)
                }
                Button {
                    UIDevice.current.playInputClick()
                    typist.pick(item)
                } label: {
                    Text(item.kind == .literal && hasCorrection ? "\u{201C}\(item.text)\u{201D}" : item.text)
                        .font(.system(size: 16, weight: item.kind == .correction ? .semibold : .regular))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .padding(.horizontal, 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(item.kind == .correction ? KeyStyle.secondaryKey.opacity(0.5) : .clear,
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
    @ObservedObject var typist: Typist

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 58), spacing: 0)], spacing: 0) {
                ForEach(Array(typist.candidates.enumerated()), id: \.offset) { index, candidate in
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Live words in large rounded type, settled in cobalt and still-changing in grey, fading out
/// at the top as they scroll. With nothing to show it holds one short centred hint.
private struct LyricStrip: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        if let text = model.liveText {
            lyrics(text)
        } else {
            hintView
        }
    }

    private func lyrics(_ text: String) -> some View {
        let (settled, open) = LyricSplit.split(text, stable: model.partialStable)
        return GeometryReader { geo in
            ScrollViewReader { proxy in
                ScrollView {
                    // At least as tall as the strip and bottom-aligned, so a short line sits just
                    // above the mic and a long one grows upward into the fade.
                    (Text(settled).foregroundStyle(KeyStyle.cobalt) + Text(open).foregroundStyle(KeyStyle.lyric))
                        .font(.system(size: 20, weight: .semibold, design: .rounded))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity, minHeight: geo.size.height, alignment: .bottomLeading)
                        .id("text")
                }
                .scrollIndicators(.hidden)
                .hidingSystemScrollEdgeEffect()
                .onAppear { proxy.scrollTo("text", anchor: .bottom) }
                .onChange(of: text) { _, _ in proxy.scrollTo("text", anchor: .bottom) }
            }
        }
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.25)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private var hintView: some View {
        let hint = model.hint
        return VStack(spacing: 4) {
            Text(hint.title)
                .font(.system(size: 17, weight: .semibold, design: .rounded))
                .foregroundStyle(.primary)
            if let detail = hint.detail {
                Text(detail)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .minimumScaleFactor(0.85)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private extension View {
    /// iOS 26+ blurs scroll content under a scroll view's edges; inside a keyboard that reads
    /// as smeared text. The strip does its own fade instead.
    @ViewBuilder func hidingSystemScrollEdgeEffect() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }
}

enum KeyStyle {
    static let keyHeight: CGFloat = 46
    static let gap: CGFloat = 6
    static let edge: CGFloat = 6
    static let keyShape = RoundedRectangle(cornerRadius: 9, style: .continuous)
    static let cobalt = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.42, green: 0.51, blue: 1, alpha: 1) : UIColor(red: 0.169, green: 0.294, blue: 1, alpha: 1) })
    static let lyric = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.55, green: 0.57, blue: 0.62, alpha: 1) : UIColor(red: 0.45, green: 0.47, blue: 0.52, alpha: 1) })
    static let primaryKey = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : .white })
    static let secondaryKey = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.28, alpha: 1) : UIColor(red: 0.67, green: 0.70, blue: 0.74, alpha: 1) })
}

private struct MicButton: View {
    let phase: Phase
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(fill)
                    .frame(width: 70, height: 70)
                if phase == .finishing {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: phase == .recording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(.white)
                        .symbolEffect(.pulse, isActive: phase == .recording)
                }
            }
        }
        .buttonStyle(.plain)
        .disabled(!enabled || phase == .finishing)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel(phase == .recording ? "Stop and insert" : "Start dictation")
    }

    private var fill: Color {
        switch phase {
        case .finishing: return KeyStyle.lyric
        default: return KeyStyle.cobalt
        }
    }
}


/// Small capsule beside the mic. Plain style, so the label never picks up the tint colour.
private struct Pill<Label: View>: View {
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button {
            UIDevice.current.playInputClick()
            action()
        } label: {
            label
                .foregroundStyle(.primary)
                .frame(width: 58, height: 36)
                .background(KeyStyle.secondaryKey, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(KeyPress())
    }
}

/// Darkens a key while it is held, the way system keys respond.
private struct KeyPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .brightness(configuration.isPressed ? -0.1 : 0)
    }
}


