import UIKit

enum TypingMode: String {
    case english
    case pinyin
}

enum KeyLayer {
    case letters
    case numbers
    case symbols
}

enum ShiftState {
    case off
    case on
    case locked
}

enum KeyKind: Equatable {
    case char(String)
    case shift
    case delete
    case layer(KeyLayer)
    case mode
    case space
    case ret
    case globe
    case emoji
    /// Murmur's dictation mic, bottom right where the system's sits.
    case mic
    /// Empty room between keys (row 3's gaps beside shift and delete).
    case spacer
}

enum KeyWidth: Equatable {
    /// Multiples of a letter key (a 10-key row is 10 units).
    case units(CGFloat)
    /// Takes whatever the row has left (the space bar).
    case flex
}

enum KeyTone {
    case letter
    case function
    case action
}

struct KeySpec: Equatable {
    let kind: KeyKind
    let width: KeyWidth
    var tone: KeyTone = .letter

    var isSpacer: Bool { kind == .spacer }
}

/// Everything the layout depends on.
struct KeyboardLayoutInput: Equatable {
    var mode: TypingMode
    var layer: KeyLayer
    var keyboardType: UIKeyboardType
    var showsGlobe: Bool
    var returnIsAction: Bool
}

/// iPhone portrait layouts modelled on the system keyboard: ten-unit rows, row 2 inset half a
/// key, shift and delete at the ends of row 3, and a bottom row of 123 · emoji · space · return.
enum KeyLayout {
    static func rows(_ input: KeyboardLayoutInput) -> [[KeySpec]] {
        let chinese = input.mode == .pinyin
        var rows: [[KeySpec]]
        switch input.layer {
        case .letters:
            rows = [
                chars("qwertyuiop"),
                chars("asdfghjkl"),
                [fn(.shift, 1.29), gap(0.21)] + chars("zxcvbnm") + [gap(0.21), fn(.delete, 1.29)],
            ]
        case .numbers:
            let second = chinese
                ? ["-", "/", "：", "；", "（", "）", "¥", "@", "“", "”"]
                : ["-", "/", ":", ";", "(", ")", "$", "&", "@", "\""]
            let third = chinese ? ["。", "，", "、", "？", "！"] : [".", ",", "?", "!", "'"]
            rows = [
                chars("1234567890"),
                second.map { char($0) },
                [fn(.layer(.symbols), 1.29), gap(0.21)] + third.map { char($0, 1.4) } + [gap(0.21), fn(.delete, 1.29)],
            ]
        case .symbols:
            let first = chinese
                ? ["【", "】", "｛", "｝", "#", "%", "^", "*", "+", "="]
                : ["[", "]", "{", "}", "#", "%", "^", "*", "+", "="]
            let second = chinese
                ? ["_", "—", "\\", "|", "～", "《", "》", "$", "&", "·"]
                : ["_", "\\", "|", "~", "<", ">", "€", "£", "¥", "•"]
            let third = chinese ? ["…", "，", "^_^", "？", "！"] : [".", ",", "?", "!", "'"]
            rows = [
                first.map { char($0) },
                second.map { char($0) },
                [fn(.layer(.numbers), 1.29), gap(0.21)] + third.map { char($0, 1.4) } + [gap(0.21), fn(.delete, 1.29)],
            ]
        }

        // 123 · emoji · 中/EN · space · return, as Apple's (Murmur's mic is in the bar above, so
        // there's only the system's mic below the keys, not two). Address fields swap emoji for their own keys
        // (@ and . or / and .) but keep 中/EN, so searches can be typed in either language.
        let address: [String]?
        switch input.keyboardType {
        case .emailAddress: address = ["@", "."]
        case .URL: address = ["/", "."]
        // A search-or-address bar (Safari's) mostly takes words: just ".", as Apple's does.
        case .webSearch: address = ["."]
        default: address = nil
        }
        // Apple's row is 123 1.25 · emoji 1.25 · space 5 · return 2.5; 中/EN takes its room from
        // space, so 123, emoji and return sit exactly where Apple's do.
        var bottom: [KeySpec] = [fn(.layer(input.layer == .letters ? .numbers : .letters), 1.25)]
        if input.showsGlobe { bottom.append(fn(.globe, 1.0)) }
        if address == nil { bottom.append(fn(.emoji, 1.25)) }
        // (中/EN is in the bar's left corner, not here: beside the space bar it took the left
        // thumb's share of space and was hit by mistake. This row is now exactly Apple's.)
        bottom.append(KeySpec(kind: .space, width: .flex))
        if let address { bottom += address.map { char($0) } }
        bottom.append(KeySpec(kind: .ret, width: .units(2.5), tone: input.returnIsAction ? .action : .function))
        rows.append(bottom)
        return rows
    }

    private static func chars(_ s: String) -> [KeySpec] { s.map { char(String($0)) } }
    private static func char(_ s: String, _ w: CGFloat = 1) -> KeySpec { KeySpec(kind: .char(s), width: .units(w)) }
    private static func fn(_ k: KeyKind, _ w: CGFloat) -> KeySpec { KeySpec(kind: k, width: .units(w), tone: .function) }
    private static func gap(_ w: CGFloat) -> KeySpec { KeySpec(kind: .spacer, width: .units(w)) }
}
