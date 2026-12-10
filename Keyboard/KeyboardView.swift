import MurmurCore
import SwiftUI
import UIKit

/// Three bands, top to bottom: the lyric strip (takes whatever height is left, so there is
/// never dead space), the mic row, and one row of keys sized like the system keyboard's.
struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 0) {
            LyricStrip(model: model)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            controls
                .frame(height: 84)
            keys
                .frame(height: KeyStyle.keyHeight)
        }
        .padding(.horizontal, KeyStyle.edge)
        .padding(.top, 10)
        .padding(.bottom, 4)
    }

    private var controls: some View {
        HStack {
            Pill(action: model.cycleLanguage) {
                Text(model.languageMode.shortLabel)
                    .font(.system(size: 15, weight: .semibold, design: .rounded))
            }
            .disabled(!model.hasFullAccess)
            .opacity(model.hasFullAccess ? 1 : 0.4)
            .accessibilityLabel("Language: \(model.languageMode.rawValue)")

            Spacer()
            MicButton(phase: model.displayPhase, enabled: model.hasFullAccess, action: model.micTapped)
            Spacer()

            // Always laid out, so the mic stays centred; only visible while recording.
            Pill(action: model.cancelTapped) {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .bold))
            }
            .opacity(model.displayPhase == .recording ? 1 : 0)
            .disabled(model.displayPhase != .recording)
            .accessibilityLabel("Cancel dictation")
            .accessibilityHidden(model.displayPhase != .recording)
        }
        .animation(.easeOut(duration: 0.15), value: model.displayPhase)
    }

    private var keys: some View {
        HStack(spacing: KeyStyle.gap) {
            if model.showsGlobe {
                GlobeKey(controller: model.inputController)
                    .frame(width: 46)
                    .background(KeyStyle.secondaryKey, in: KeyStyle.keyShape)
            }
            Key(style: KeyStyle.primaryKey, action: model.space) {
                Text("space")
            }
            .accessibilityLabel("Space")
            RepeatingDeleteKey(action: model.deleteBackward)
                .frame(width: 64)
            Key(style: model.returnIsAction ? KeyStyle.cobalt : KeyStyle.secondaryKey,
                foreground: model.returnIsAction ? .white : .primary,
                action: model.returnKey) {
                Text(model.returnLabel)
            }
            .frame(width: 92)
        }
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

private struct Key<Label: View>: View {
    let style: Color
    var foreground: Color = .primary
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button {
            UIDevice.current.playInputClick()
            action()
        } label: {
            label
                .font(.system(size: 16))
                .foregroundStyle(foreground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(style, in: KeyStyle.keyShape)
                .contentShape(KeyStyle.keyShape)
        }
        .buttonStyle(KeyPress())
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

/// Deletes once on touch, then repeats while held (like the system keyboard).
private struct RepeatingDeleteKey: View {
    let action: () -> Void
    @State private var timer: Timer?
    @State private var pressed = false

    var body: some View {
        Image(systemName: pressed ? "delete.left.fill" : "delete.left")
            .font(.system(size: 18))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(.primary)
            .background(pressed ? KeyStyle.primaryKey : KeyStyle.secondaryKey, in: KeyStyle.keyShape)
            .contentShape(KeyStyle.keyShape)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard !pressed else { return }
                        pressed = true
                        UIDevice.current.playInputClick()
                        action()
                        timer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { _ in
                            timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { _ in action() }
                        }
                    }
                    .onEnded { _ in
                        pressed = false
                        timer?.invalidate()
                        timer = nil
                    }
            )
            .accessibilityLabel("Delete")
            .accessibilityAddTraits(.isButton)
    }
}

/// The system's input-mode switcher needs a UIKit control wired to handleInputModeList.
private struct GlobeKey: UIViewRepresentable {
    weak var controller: UIInputViewController?

    func makeUIView(context: Context) -> UIButton {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "globe"), for: .normal)
        button.tintColor = .label
        if let controller {
            button.addTarget(controller, action: #selector(UIInputViewController.handleInputModeList(from:with:)), for: .allTouchEvents)
        }
        return button
    }

    func updateUIView(_ button: UIButton, context: Context) {}
}
