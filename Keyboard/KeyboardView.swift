import MurmurCore
import SwiftUI
import UIKit

/// Typing: the shared typing surface. Dictating: the live words fill the keyboard, with the
/// language, stop, stop-and-send and cancel below.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel
    @ObservedObject var typist: Typist

    var body: some View {
        Group {
            if model.isDictating {
                dictation
            } else {
                TypingSurface(typist: typist,
                              dictation: DictationInfo(hasFullAccess: model.hasFullAccess,
                                                       languageLabel: model.languageMode.shortLabel,
                                                       message: model.displayPhase == .idle ? model.message : nil,
                                                       cycleLanguage: model.cycleLanguage),
                              returnLabel: model.returnLabel,
                              returnIsAction: model.returnIsAction,
                              showsGlobe: model.showsGlobe,
                              controller: model.inputController)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.isDictating)
    }

    private var dictation: some View {
        VStack(spacing: 0) {
            LyricStrip(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 12) {
                Pill(action: model.cycleLanguage) {
                    Text(model.languageMode.shortLabel)
                        .font(.system(size: 15, weight: .semibold, design: .rounded))
                }
                .accessibilityLabel("Language: \(model.languageMode.rawValue)")
                Spacer(minLength: 0)
                MicButton(phase: model.displayPhase, enabled: model.hasFullAccess, action: model.micTapped)
                if model.returnIsAction {
                    SendButton(label: model.returnLabel, enabled: model.displayPhase == .recording,
                               action: model.stopAndSend)
                }
                Spacer(minLength: 0)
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
        .padding(.horizontal, 6)
        .padding(.top, 10)
        .padding(.bottom, 8)
    }
}

/// Stop, insert, and press return in one tap. Only shown where return sends (send, go, search…).
private struct SendButton: View {
    let label: String
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 58, height: 58)
                    .background(KeyStyle.cobalt, in: Circle())
                Text(label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
        .accessibilityLabel("Stop and \(label)")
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
