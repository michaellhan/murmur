import MurmurCore
import SwiftUI
import UIKit

/// A full typing keyboard with dictation built in, so Murmur can be the only keyboard:
/// letters, numbers and symbols like the system keyboard, plus a large mic key in the
/// bottom row. While dictating, the letter rows give way to the live transcript.
struct KeyboardView: View {
    static let stripHeight: CGFloat = 44
    static let rowHeight: CGFloat = 54
    static let keyHeight: CGFloat = 42
    static let height: CGFloat = stripHeight + rowHeight * 4 + 4

    @ObservedObject var model: KeyboardModel

    var body: some View {
        GeometryReader { geo in
            let unit = geo.size.width / 10
            VStack(spacing: 0) {
                strip
                    .frame(height: Self.stripHeight)
                Group {
                    if model.isDictating {
                        DictationPanel(model: model)
                            .padding(.horizontal, 3)
                            .padding(.vertical, 6)
                    } else {
                        keyRows(unit: unit)
                    }
                }
                .frame(height: Self.rowHeight * 3)
                bottomRow(unit: unit)
                    .frame(height: Self.rowHeight)
            }
        }
    }

    // MARK: Strip above the keys

    private var strip: some View {
        HStack(spacing: 10) {
            Button(action: model.cycleLanguage) {
                Text(model.languageMode.shortLabel)
                    .font(.system(size: 15, weight: .semibold))
                    .frame(minWidth: 52, minHeight: 30)
                    .padding(.horizontal, 4)
                    .background(KeyStyle.secondaryKey, in: Capsule())
                    .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)
            .disabled(!model.hasFullAccess)
            .opacity(model.hasFullAccess ? 1 : 0.5)
            .accessibilityLabel("Dictation language: \(model.languageMode.rawValue)")

            if model.isDictating {
                dictationStatus
                Spacer(minLength: 0)
                Button(action: model.cancelTapped) {
                    Label("Cancel", systemImage: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 12)
                        .frame(minHeight: 30)
                        .background(KeyStyle.secondaryKey, in: Capsule())
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
                .disabled(model.displayPhase != .recording)
                .opacity(model.displayPhase == .recording ? 1 : 0.4)
                .accessibilityLabel("Cancel dictation")
            } else if let hint = model.hintText {
                HStack(spacing: 6) {
                    Circle()
                        .fill(hintDotColor)
                        .frame(width: 8, height: 8)
                    Text(hint)
                        .font(.system(size: 14))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 6)
    }

    private var dictationStatus: some View {
        HStack(spacing: 6) {
            if model.displayPhase == .finishing {
                ProgressView().controlSize(.small)
                Text("Finishing…")
            } else {
                Image(systemName: "waveform")
                    .foregroundStyle(.red)
                    .symbolEffect(.variableColor.iterative, isActive: true)
                Text("Listening · tap stop to insert")
            }
        }
        .font(.system(size: 14, weight: .medium))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }

    private var hintDotColor: Color {
        if !model.hasFullAccess { return .orange }
        return model.displayPhase == .live ? .green : .gray
    }

    // MARK: Letter, number and symbol rows

    @ViewBuilder
    private func keyRows(unit: CGFloat) -> some View {
        let rows = Layout.rows(for: model.page)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(rows.0, id: \.self) { charKey($0, width: unit) }
            }
            HStack(spacing: 0) {
                if rows.1.count == 9 {
                    // Letters: the margins beside a and l still type them.
                    ForEach(Array(rows.1.enumerated()), id: \.offset) { index, key in
                        switch index {
                        case 0: charKey(key, width: unit * 1.5, visualWidth: unit, alignment: .trailing)
                        case rows.1.count - 1: charKey(key, width: unit * 1.5, visualWidth: unit, alignment: .leading)
                        default: charKey(key, width: unit)
                        }
                    }
                } else {
                    ForEach(rows.1, id: \.self) { charKey($0, width: unit) }
                }
            }
            HStack(spacing: 0) {
                if model.page == .letters {
                    ShiftKey(state: model.shift, width: unit * 1.5, visualWidth: unit * 1.3, action: model.shiftTapped)
                    ForEach(rows.2, id: \.self) { charKey($0, width: unit) }
                } else {
                    FunctionKey(width: unit * 1.5, visualWidth: unit * 1.3, alignment: .leading, action: model.toggleSymbols) {
                        Text(model.page == .symbols ? "123" : "#+=").font(.system(size: 16))
                    }
                    ForEach(rows.2, id: \.self) { charKey($0, width: unit * 1.4) }
                }
                RepeatingDeleteKey(width: unit * 1.5, visualWidth: unit * 1.3, action: model.deleteBackward)
            }
        }
    }

    private func charKey(_ key: String, width: CGFloat, visualWidth: CGFloat? = nil, alignment: Alignment = .center) -> some View {
        let label = (model.page == .letters && model.shift != .off) ? key.uppercased() : key
        return CharKey(label: label, width: width, visualWidth: visualWidth, alignment: alignment) {
            model.typeKey(key)
        }
    }

    // MARK: Bottom row

    private func bottomRow(unit: CGFloat) -> some View {
        let pageWidth = unit * 1.25
        let globeWidth = model.showsGlobe ? unit * 1.25 : 0
        let extraWidth = unit * CGFloat(model.extraKeys.count)
        let micWidth = unit * 1.6
        let returnWidth = unit * 2
        let spaceWidth = max(unit * 2, unit * 10 - pageWidth - globeWidth - extraWidth - micWidth - returnWidth)

        return HStack(spacing: 0) {
            FunctionKey(width: pageWidth, action: model.togglePage) {
                Text(model.page == .letters ? "123" : "ABC").font(.system(size: 16))
            }
            .accessibilityLabel(model.page == .letters ? "Numbers" : "Letters")
            if model.showsGlobe {
                GlobeKeyCell(controller: model.inputController, width: globeWidth)
            }
            FunctionKey(width: spaceWidth, fill: KeyStyle.primaryKey, pressedFill: KeyStyle.secondaryKey, action: model.space) {
                Text("space").font(.system(size: 16))
            }
            ForEach(model.extraKeys, id: \.self) { key in
                CharKey(label: key, width: unit) { model.typeKey(key) }
            }
            MicKey(phase: model.displayPhase, enabled: model.hasFullAccess, width: micWidth, action: model.micTapped)
            FunctionKey(
                width: returnWidth,
                fill: model.returnIsProminent ? KeyStyle.mic : KeyStyle.secondaryKey,
                pressedFill: KeyStyle.primaryKey,
                action: model.returnKey
            ) {
                Text(model.returnLabel)
                    .font(.system(size: 16, weight: model.returnIsProminent ? .semibold : .regular))
                    .foregroundStyle(model.returnIsProminent ? Color.white : Color.primary)
            }
        }
    }
}

private enum Layout {
    static let letters = (
        ["q", "w", "e", "r", "t", "y", "u", "i", "o", "p"],
        ["a", "s", "d", "f", "g", "h", "j", "k", "l"],
        ["z", "x", "c", "v", "b", "n", "m"]
    )
    static let numbers = (
        ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0"],
        ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""],
        [".", ",", "?", "!", "'"]
    )
    static let symbols = (
        ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="],
        ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"],
        [".", ",", "?", "!", "'"]
    )

    static func rows(for page: KeyPage) -> ([String], [String], [String]) {
        switch page {
        case .letters: return letters
        case .numbers: return numbers
        case .symbols: return symbols
        }
    }
}

enum KeyStyle {
    static let primaryKey = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.42, alpha: 1) : .white })
    static let secondaryKey = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.28, alpha: 1) : UIColor(red: 0.67, green: 0.70, blue: 0.74, alpha: 1) })
    static let preview = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.18, alpha: 1) : UIColor(white: 1, alpha: 0.75) })
    /// Murmur's purple, the app's accent colour (the extension has no asset catalog).
    static let mic = Color(red: 0.486, green: 0.353, blue: 0.957)
    static let shadow = Color.black.opacity(0.3)
}

/// A key's hit area is its whole cell, so there are no dead gaps between keys; the
/// visible key sits inside it. Keys fire on release, like the system keyboard.
private struct KeyCell<Content: View>: View {
    let width: CGFloat
    var visualWidth: CGFloat?
    var alignment: Alignment = .center
    let content: Content

    var body: some View {
        ZStack(alignment: alignment) {
            Color.clear
            content
                .frame(width: max(0, (visualWidth ?? width) - 6), height: KeyboardView.keyHeight)
                .padding(.horizontal, 3)
        }
        .frame(width: width, height: KeyboardView.rowHeight)
        .contentShape(Rectangle())
    }
}

private struct CharKey: View {
    let label: String
    let width: CGFloat
    var visualWidth: CGFloat?
    var alignment: Alignment = .center
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        KeyCell(width: width, visualWidth: visualWidth, alignment: alignment, content:
            RoundedRectangle(cornerRadius: 5)
                .fill(KeyStyle.primaryKey)
                .shadow(color: KeyStyle.shadow, radius: 0, y: 1)
                .overlay(Text(label).font(.system(size: 23)).foregroundStyle(.primary))
                .overlay(alignment: .bottom) {
                    if pressed { Callout(label: label) }
                }
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressed else { return }
                    pressed = true
                    UIDevice.current.playInputClick()
                }
                .onEnded { _ in
                    pressed = false
                    action()
                }
        )
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isKeyboardKey)
        .accessibilityAction { action() }
    }
}

/// The enlarged letter shown above a key while it's held.
private struct Callout: View {
    let label: String

    var body: some View {
        GeometryReader { geo in
            VStack(spacing: 0) {
                Text(label)
                    .font(.system(size: 34))
                    .foregroundStyle(.primary)
                    .frame(height: 50)
                Spacer(minLength: 0)
            }
            .frame(width: geo.size.width + 12, height: KeyboardView.keyHeight + 46)
            .background(KeyStyle.primaryKey, in: RoundedRectangle(cornerRadius: 9))
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            .offset(x: -6, y: -46)
        }
        .allowsHitTesting(false)
    }
}

private struct FunctionKey<Label: View>: View {
    let width: CGFloat
    var visualWidth: CGFloat?
    var alignment: Alignment = .center
    var fill: Color = KeyStyle.secondaryKey
    var pressedFill: Color = KeyStyle.primaryKey
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var pressed = false

    var body: some View {
        KeyCell(width: width, visualWidth: visualWidth, alignment: alignment, content:
            RoundedRectangle(cornerRadius: 5)
                .fill(pressed ? pressedFill : fill)
                .shadow(color: KeyStyle.shadow, radius: 0, y: 1)
                .overlay(label().foregroundStyle(.primary))
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressed else { return }
                    pressed = true
                    UIDevice.current.playInputClick()
                }
                .onEnded { _ in
                    pressed = false
                    action()
                }
        )
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

private struct ShiftKey: View {
    let state: ShiftState
    let width: CGFloat
    let visualWidth: CGFloat
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        // Shift reacts on touch down so a quick double tap reads as caps lock.
        KeyCell(width: width, visualWidth: visualWidth, alignment: .leading, content:
            RoundedRectangle(cornerRadius: 5)
                .fill(state == .off ? KeyStyle.secondaryKey : KeyStyle.primaryKey)
                .shadow(color: KeyStyle.shadow, radius: 0, y: 1)
                .overlay(
                    Image(systemName: icon)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.primary)
                )
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressed else { return }
                    pressed = true
                    UIDevice.current.playInputClick()
                    action()
                }
                .onEnded { _ in pressed = false }
        )
        .accessibilityElement()
        .accessibilityLabel(state == .locked ? "Caps lock" : "Shift")
        .accessibilityValue(state == .off ? "off" : "on")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }

    private var icon: String {
        switch state {
        case .off: return "shift"
        case .on: return "shift.fill"
        case .locked: return "capslock.fill"
        }
    }
}

/// Deletes once on touch, then repeats while held (like the system keyboard).
private struct RepeatingDeleteKey: View {
    let width: CGFloat
    let visualWidth: CGFloat
    let action: () -> Void
    @State private var timer: Timer?
    @State private var pressed = false

    var body: some View {
        KeyCell(width: width, visualWidth: visualWidth, alignment: .trailing, content:
            RoundedRectangle(cornerRadius: 5)
                .fill(pressed ? KeyStyle.primaryKey : KeyStyle.secondaryKey)
                .shadow(color: KeyStyle.shadow, radius: 0, y: 1)
                .overlay(
                    Image(systemName: pressed ? "delete.left.fill" : "delete.left")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.primary)
                )
        )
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
        .onDisappear {
            timer?.invalidate()
            timer = nil
        }
        .accessibilityElement()
        .accessibilityLabel("Delete")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { action() }
    }
}

/// The dictation key: Murmur purple with a mic, red with a stop square while listening.
private struct MicKey: View {
    let phase: Phase
    let enabled: Bool
    let width: CGFloat
    let action: () -> Void
    @State private var pressed = false

    var body: some View {
        KeyCell(width: width, content:
            RoundedRectangle(cornerRadius: 5)
                .fill(fill)
                .brightness(pressed ? -0.12 : 0)
                .shadow(color: KeyStyle.shadow, radius: 0, y: 1)
                .overlay {
                    if phase == .finishing {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: phase == .recording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(enabled ? Color.white : Color.secondary)
                            .symbolEffect(.pulse, isActive: phase == .recording)
                    }
                }
        )
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard isActive, !pressed else { return }
                    pressed = true
                }
                .onEnded { _ in
                    guard pressed else { return }
                    pressed = false
                    action()
                }
        )
        .accessibilityElement()
        .accessibilityLabel(phase == .recording ? "Stop and insert" : "Dictate")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { if isActive { action() } }
    }

    private var isActive: Bool { enabled && phase != .finishing }

    private var fill: Color {
        guard enabled else { return KeyStyle.secondaryKey }
        switch phase {
        case .recording: return .red
        case .finishing: return .gray
        default: return KeyStyle.mic
        }
    }
}

/// The live transcript, shown in place of the letter rows while dictating.
private struct DictationPanel: View {
    @ObservedObject var model: KeyboardModel

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                Text(model.statusText)
                    .font(.system(size: 20))
                    .foregroundStyle(model.partialText.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .id("text")
            }
            .onChange(of: model.partialText) { _, _ in proxy.scrollTo("text", anchor: .bottom) }
        }
        .background(KeyStyle.preview, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// The system's input-mode switcher needs a UIKit control wired to handleInputModeList.
/// Only shown on iPhones without a globe below the keyboard.
private struct GlobeKeyCell: View {
    weak var controller: UIInputViewController?
    let width: CGFloat

    var body: some View {
        KeyCell(width: width, content:
            GlobeKey(controller: controller)
                .background(KeyStyle.secondaryKey, in: RoundedRectangle(cornerRadius: 5))
                .shadow(color: KeyStyle.shadow, radius: 0, y: 1)
        )
        .accessibilityLabel("Next keyboard")
    }
}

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
