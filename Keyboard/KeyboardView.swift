import MurmurCore
import SwiftUI
import UIKit

struct KeyboardView: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        VStack(spacing: 8) {
            preview
            HStack(alignment: .center) {
                Button(action: model.cycleLanguage) {
                    Text(model.languageMode.shortLabel)
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 56, height: 36)
                        .background(KeyStyle.secondaryKey, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.primary)
                }
                .disabled(!model.hasFullAccess)
                .accessibilityLabel("Language: \(model.languageMode.rawValue)")

                Spacer()
                MicButton(phase: model.displayPhase, enabled: model.hasFullAccess, action: model.micTapped)
                Spacer()

                Button(action: model.cancelTapped) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 56, height: 36)
                        .background(KeyStyle.secondaryKey, in: RoundedRectangle(cornerRadius: 8))
                        .foregroundStyle(.primary)
                }
                .opacity(model.displayPhase == .recording ? 1 : 0)
                .disabled(model.displayPhase != .recording)
                .accessibilityLabel("Cancel dictation")
            }
            .padding(.horizontal, 6)

            HStack(spacing: 6) {
                if model.showsGlobe {
                    GlobeKey(controller: model.inputController)
                        .frame(width: 44, height: 44)
                        .background(KeyStyle.secondaryKey, in: RoundedRectangle(cornerRadius: 6))
                }
                Key(label: "space", style: KeyStyle.primaryKey, action: model.space)
                RepeatingDeleteKey(action: model.deleteBackward)
                    .frame(width: 64)
                Key(label: model.returnLabel, style: KeyStyle.secondaryKey, action: model.returnKey)
                    .frame(width: 88)
            }
            .frame(height: 44)
        }
        .padding(.horizontal, 4)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }

    /// Lyric fill: settled words in cobalt, words Whisper may still change in grey.
    private var previewText: Text {
        let live = (model.displayPhase == .recording || model.displayPhase == .finishing) && !model.partialText.isEmpty
        guard live else { return Text(model.statusText).foregroundStyle(.secondary) }
        let (settled, open) = LyricSplit.split(model.partialText, stable: model.partialStable)
        return Text(settled).foregroundStyle(KeyStyle.cobalt) + Text(open).foregroundStyle(KeyStyle.lyric)
    }

    private var preview: some View {
        ScrollViewReader { proxy in
            ScrollView {
                previewText
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .id("text")
            }
            .onChange(of: model.partialText) { _, _ in proxy.scrollTo("text", anchor: .bottom) }
        }
        .frame(height: 64)
        .background(KeyStyle.preview, in: RoundedRectangle(cornerRadius: 10))
    }
}

enum KeyStyle {
    static let cobalt = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.42, green: 0.51, blue: 1, alpha: 1) : UIColor(red: 0.169, green: 0.294, blue: 1, alpha: 1) })
    static let lyric = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(red: 0.55, green: 0.57, blue: 0.62, alpha: 1) : UIColor(red: 0.45, green: 0.47, blue: 0.52, alpha: 1) })
    static let primaryKey = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : .white })
    static let secondaryKey = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.28, alpha: 1) : UIColor(red: 0.67, green: 0.70, blue: 0.74, alpha: 1) })
    static let preview = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.18, alpha: 1) : UIColor(white: 1, alpha: 0.7) })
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
                    .frame(width: 76, height: 76)
                    .shadow(color: .black.opacity(0.15), radius: 2, y: 1)
                if phase == .finishing {
                    ProgressView().tint(.white)
                } else {
                    Image(systemName: phase == .recording ? "stop.fill" : "mic.fill")
                        .font(.system(size: 30, weight: .semibold))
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

private struct Key: View {
    let label: String
    let style: Color
    let action: () -> Void

    var body: some View {
        Button {
            UIDevice.current.playInputClick()
            action()
        } label: {
            Text(label)
                .font(.system(size: 16))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(style, in: RoundedRectangle(cornerRadius: 6))
                .foregroundStyle(.primary)
        }
        .buttonStyle(.plain)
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
            .background(KeyStyle.secondaryKey, in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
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
