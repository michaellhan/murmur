import MurmurCore
import SwiftUI
import UIKit

/// What the keys show, beyond their layout.
struct KeyLabels: Equatable {
    var shift: ShiftState
    var mode: TypingMode
    var layer: KeyLayer
    var returnLabel: String
    var micEnabled: Bool
}

/// Touch events the key grid reports.
struct KeyEvents {
    /// A key was committed: on lift for most keys, on touch-down for shift, delete and layers.
    var key: (KeyKind) -> Void
    /// The space bar was dragged; move the cursor this many characters.
    var moveCursor: (Int) -> Void
    /// Delete held long enough to go word by word.
    var deleteWord: () -> Void
    /// How likely each letter is to come next (log scale), read on touch-down to size the
    /// letter keys' hit targets.
    var letterPrior: () -> [Character: Float] = { [:] }
}

/// Geometry of the key grid, measured against the system keyboard.
enum GridMetrics {
    // Measured from the iOS 26 system keyboard on a 402-pt-wide iPhone (3x screenshots):
    // keys 33.5 × 42.3 pt, 6 pt apart, rows 54 pt apart, 6.7 pt side margins.
    /// Left and right margin.
    static let edge: CGFloat = 6.67
    /// Space between keys in a row.
    static let gap: CGFloat = 6
    /// Space between rows (portrait; landscape uses `rowGapCompact`). Apple's measures 34 px
    /// at 3x on the phone.
    static let rowGap: CGFloat = 11.33
    /// Apple's row pitch in portrait. Taps split between rows where Apple's do (halfway across
    /// Apple's gap), even though iOS won't let our bottom row reach as low as Apple's.
    static let applePitch: CGFloat = 54
    static let rowGapCompact: CGFloat = 6
    static let corner: CGFloat = 8
    static let letterFont: CGFloat = 25.5
    static let symbolFont: CGFloat = 22
    static let functionFont: CGFloat = 16
}

/// The key grid, in UIKit so typing works like the system keyboard: several fingers at once
/// (a new touch commits the previous key), taps in the gaps go to the nearest key, a letter can
/// be corrected by sliding before lifting, holding a letter offers accents, sliding off shift or
/// 123 onto a key types it, holding delete speeds up to whole words, and dragging the space bar
/// moves the cursor.
final class KeysView: UIView {
    var events = KeyEvents(key: { _ in }, moveCursor: { _ in }, deleteWord: {})
    var haptics = false
    weak var inputController: UIInputViewController?

    private var rows: [[KeySpec]] = []
    private var labels = KeyLabels(shift: .off, mode: .english, layer: .letters, returnLabel: "return", micEnabled: true)
    private var caps: [[KeyCap]] = []
    private let balloon = Balloon()
    private let alternates = AlternatesPopup()
    private let feedback = UIImpactFeedbackGenerator(style: .light)

    private enum Origin {
        case normal
        /// Started on shift: lifting over a letter types it.
        case shift
        /// Started on 123 / ABC / #+=: lifting over a key types it, then goes back.
        case layer(back: KeyLayer)
    }

    private struct Tracked {
        var row: Int
        var col: Int
        /// The key drawn under the finger when it came down (`row`/`col` may differ: the hit
        /// target of a likelier letter can reach past its drawn edge).
        var drawnRow: Int
        var drawnCol: Int
        var startX: CGFloat
        var origin: Origin = .normal
        var cursorSteps = 0
        var dragging = false
        var moved = false
        var holdTimer: Timer?
        var showingAlternates = false
    }
    private var tracked: [ObjectIdentifier: Tracked] = [:]
    private var deleteTimer: Timer?
    private var deleteCount = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = false
        backgroundColor = .clear
        balloon.isHidden = true
        alternates.isHidden = true
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(rows newRows: [[KeySpec]], labels newLabels: KeyLabels) {
        if newRows != rows {
            rows = newRows
            labels = newLabels
            rebuild()
        } else if newLabels != labels {
            labels = newLabels
            for (r, row) in rows.enumerated() {
                for (c, spec) in row.enumerated() { caps[r][c].configure(spec, labels) }
            }
        }
    }

    private func rebuild() {
        // Keep touches that are still down (a layer key switches the layout under the finger).
        let keepTracking = tracked
        caps.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        subviews.filter { $0 is UIButton }.forEach { $0.removeFromSuperview() }
        caps = rows.map { row in
            row.map { spec in
                let cap = KeyCap()
                cap.configure(spec, labels)
                cap.isHidden = spec.isSpacer
                // Touches go to this view, except the globe's button, which the system drives.
                cap.isUserInteractionEnabled = spec.kind == .globe
                addSubview(cap)
                return cap
            }
        }
        for (r, row) in rows.enumerated() {
            for (c, spec) in row.enumerated() where spec.kind == .globe {
                let button = UIButton(type: .custom)
                if let controller = inputController {
                    button.addTarget(controller, action: #selector(UIInputViewController.handleInputModeList(from:with:)),
                                     for: .allTouchEvents)
                }
                caps[r][c].addSubview(button)
            }
        }
        addSubview(balloon)
        addSubview(alternates)
        balloon.isHidden = true
        tracked = keepTracking.filter { _, t in
            if case .layer = t.origin { return true }
            return false
        }
        setNeedsLayout()
        layoutIfNeeded()
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !rows.isEmpty else { return }
        let width = bounds.width - GridMetrics.edge * 2
        let unit = (width + GridMetrics.gap) / 10   // one letter key plus its gap
        let rowGap = bounds.height > 170 ? GridMetrics.rowGap : GridMetrics.rowGapCompact
        let rowHeight = (bounds.height - rowGap * CGFloat(rows.count - 1)) / CGFloat(rows.count)

        for (r, row) in rows.enumerated() {
            let fixed = row.reduce(CGFloat(0)) { sum, spec in
                if case .units(let u) = spec.width { return sum + u }
                return sum
            }
            let hasFlex = row.contains { $0.width == .flex }
            let flexUnits = hasFlex ? max(1, 10 - fixed) : 0
            let used = fixed + flexUnits
            var x = GridMetrics.edge + (10 - used) / 2 * unit
            let y = CGFloat(r) * (rowHeight + rowGap)
            for (c, spec) in row.enumerated() {
                let units: CGFloat
                switch spec.width {
                case .units(let u): units = u
                case .flex: units = flexUnits
                }
                let w = units * unit - GridMetrics.gap
                caps[r][c].frame = CGRect(x: x, y: y, width: max(0, w), height: rowHeight)
                caps[r][c].subviews.compactMap { $0 as? UIButton }.forEach { $0.frame = caps[r][c].bounds }
                x += units * unit
            }
        }
    }

    // MARK: Hit testing

    /// The key for a point: the row whose band holds it, then the key whose frame holds it or,
    /// failing that, the nearest key in that row (so taps in gaps and margins still land).
    private func key(at point: CGPoint) -> (row: Int, col: Int)? {
        guard !rows.isEmpty, caps.count == rows.count else { return nil }
        var row = rows.count - 1
        let frames = caps.map { $0.first(where: { !$0.isHidden })?.frame ?? .zero }
        let portrait = bounds.height > 170
        for r in 0..<rows.count {
            var boundary = frames[r].maxY + GridMetrics.rowGap / 2
            if portrait, r + 1 < rows.count {
                let apple = frames[0].minY + CGFloat(r + 1) * GridMetrics.applePitch - GridMetrics.rowGap / 2
                boundary = min(max(apple, frames[r].maxY), frames[r + 1].minY)
            }
            if point.y < boundary { row = r; break }
        }
        var best: (col: Int, distance: CGFloat)?
        for (c, cap) in caps[row].enumerated() where !rows[row][c].isSpacer {
            let f = cap.frame
            let d: CGFloat = point.x < f.minX ? f.minX - point.x : (point.x > f.maxX ? point.x - f.maxX : 0)
            if best == nil || d < best!.distance { best = (c, d) }
        }
        return best.map { (row, $0.col) }
    }

    /// The key a new touch means: the drawn key, unless it is a letter near the edge of a
    /// letter that is likelier to come next (see `TouchTargets`).
    private func letterKey(at point: CGPoint, near drawn: (row: Int, col: Int)) -> (row: Int, col: Int) {
        guard labels.layer == .letters, case .char = rows[drawn.row][drawn.col].kind else { return drawn }
        let prior = events.letterPrior()
        guard !prior.isEmpty else { return drawn }
        var keys: [(letter: Character, frame: CGRect)] = []
        var places: [(Int, Int)] = []
        for r in max(0, drawn.row - 1)...min(rows.count - 1, drawn.row + 1) {
            for (c, spec) in rows[r].enumerated() {
                guard case .char(let text) = spec.kind, text.count == 1,
                      let letter = text.lowercased().first, letter.isASCII, letter.isLetter else { continue }
                keys.append((letter, caps[r][c].frame))
                places.append((r, c))
            }
        }
        let width = (bounds.width - GridMetrics.edge * 2 + GridMetrics.gap) / 10
        var height: CGFloat = 54
        if rows.count > 1, let top = caps[0].first(where: { !$0.isHidden }),
           let next = caps[1].first(where: { !$0.isHidden }) {
            height = next.frame.minY - top.frame.minY
        }
        guard let i = TouchTargets.choose(point, keys: keys, prior: prior,
                                          pitch: CGSize(width: width, height: height)) else { return drawn }
        return places[i]
    }

    private func spec(_ t: Tracked) -> KeySpec? {
        guard t.row < rows.count, t.col < rows[t.row].count else { return nil }
        return rows[t.row][t.col]
    }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let drawn = key(at: touch.location(in: self)) else { continue }
            let (r, c) = letterKey(at: touch.location(in: self), near: drawn)
            let spec = rows[r][c]
            if spec.kind == .globe { continue }
            // Rolling over: a new finger commits whatever another finger is on.
            for (id, t) in tracked {
                guard let s = self.spec(t), s.kind != .delete, !t.showingAlternates else { continue }
                if case .layer = t.origin, s.kind == spec.kind { continue }
                commit(t)
                tracked[id] = nil
            }
            UIDevice.current.playInputClick()
            if haptics { feedback.impactOccurred(intensity: 0.7) }
            let x = touch.location(in: self).x
            var t = Tracked(row: r, col: c, drawnRow: drawn.row, drawnCol: drawn.col, startX: x)
            switch spec.kind {
            case .shift:
                events.key(.shift)
                t.origin = .shift
            case .delete:
                events.key(.delete)
                startDeleteRepeat()
            case .layer(let target) where target != .letters || labels.layer != .letters:
                let back = labels.layer
                events.key(.layer(target))
                t.origin = .layer(back: back)
                // The layout changed under the finger; it now rests on the key in the same place.
                if let (nr, nc) = key(at: touch.location(in: self)) {
                    t.row = nr; t.col = nc; t.drawnRow = nr; t.drawnCol = nc
                }
            case .char:
                scheduleAlternates(for: ObjectIdentifier(touch))
            default:
                break
            }
            tracked[ObjectIdentifier(touch)] = t
            setPressed(t.row, t.col, true)
            if case .char = spec.kind, let id = Optional(ObjectIdentifier(touch)) {
                tracked[id]?.holdTimer = pendingHoldTimer
                pendingHoldTimer = nil
            }
        }
        feedback.prepare()
    }

    private var pendingHoldTimer: Timer?

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard var t = tracked[id], let current = spec(t) else { continue }
            let point = touch.location(in: self)
            if t.showingAlternates {
                alternates.select(at: convert(point, to: alternates))
                continue
            }
            switch current.kind {
            case .space:
                let dx = point.x - t.startX
                if !t.dragging, abs(dx) > 12 { t.dragging = true }
                if t.dragging {
                    let steps = Int(dx / 8)
                    if steps != t.cursorSteps {
                        events.moveCursor(steps - t.cursorSteps)
                        t.cursorSteps = steps
                    }
                }
                tracked[id] = t
            case .delete:
                break
            default:
                // Slide onto another key: for letters (fixing a miss), and from shift or a layer key.
                // A slide counts once the finger reaches another drawn key.
                guard let (r, c) = key(at: point), (r, c) != (t.drawnRow, t.drawnCol),
                      (r, c) != (t.row, t.col) else { continue }
                let next = rows[r][c]
                let canSlide: Bool
                switch t.origin {
                case .normal:
                    if case .char = current.kind, case .char = next.kind { canSlide = true } else { canSlide = false }
                case .shift, .layer:
                    if case .char = next.kind { canSlide = true } else { canSlide = false }
                }
                guard canSlide else { continue }
                t.holdTimer?.invalidate()
                setPressed(t.row, t.col, false)
                t.row = r
                t.col = c
                t.drawnRow = r
                t.drawnCol = c
                t.moved = true
                tracked[id] = t
                setPressed(r, c, true)
                scheduleAlternates(for: id)
                tracked[id]?.holdTimer = pendingHoldTimer
                pendingHoldTimer = nil
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let t = tracked[id] else { continue }
            tracked[id] = nil
            commit(t)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard let t = tracked[id] else { continue }
            tracked[id] = nil
            t.holdTimer?.invalidate()
            setPressed(t.row, t.col, false)
            alternates.isHidden = true
            if spec(t)?.kind == .delete { stopDeleteRepeat() }
        }
    }

    private func commit(_ t: Tracked) {
        t.holdTimer?.invalidate()
        setPressed(t.row, t.col, false)
        if t.showingAlternates {
            if let choice = alternates.selected { events.key(.char(choice)) }
            alternates.isHidden = true
            return
        }
        guard let kind = spec(t)?.kind else { return }
        switch (kind, t.origin) {
        case (.delete, _):
            stopDeleteRepeat()
        case (.space, _) where t.dragging:
            break
        case (.shift, _), (.layer, .layer):
            // Already acted on touch-down.
            break
        case (.char, .layer(let back)):
            events.key(kind)
            events.key(.layer(back))
        default:
            if case .layer = kind {
                // ABC on a symbol layer acts on lift (it wasn't handled on touch-down).
                events.key(kind)
            } else {
                events.key(kind)
            }
        }
    }

    // MARK: Long press for accents

    private func scheduleAlternates(for id: ObjectIdentifier) {
        pendingHoldTimer = Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
            self?.showAlternates(for: id)
        }
    }

    private func showAlternates(for id: ObjectIdentifier) {
        guard var t = tracked[id], let spec = spec(t), case .char(let base) = spec.kind else { return }
        let options = Alternates.options(for: base, mode: labels.mode, layer: labels.layer)
        guard !options.isEmpty else { return }
        let upper = labels.shift != .off && labels.layer == .letters
        let shown = options.map { upper ? $0.uppercased() : $0 }
        balloon.isHidden = true
        alternates.show(options: shown, over: caps[t.row][t.col].frame, in: self)
        t.showingAlternates = true
        tracked[id] = t
        if haptics { feedback.impactOccurred(intensity: 0.5) }
    }

    // MARK: Delete

    private func startDeleteRepeat() {
        stopDeleteRepeat()
        deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.repeatDelete()
        }
    }

    /// Letters every 0.085 s, then after about 1.7 s, whole words every 0.25 s.
    private func repeatDelete() {
        deleteCount += 1
        if deleteCount > 15 {
            events.deleteWord()
            deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: false) { [weak self] _ in self?.repeatDelete() }
        } else {
            events.key(.delete)
            deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: false) { [weak self] _ in self?.repeatDelete() }
        }
    }

    private func stopDeleteRepeat() {
        deleteTimer?.invalidate()
        deleteTimer = nil
        deleteCount = 0
    }

    private func setPressed(_ r: Int, _ c: Int, _ pressed: Bool) {
        guard r < caps.count, c < caps[r].count else { return }
        let cap = caps[r][c]
        if case .char(let s) = rows[r][c].kind {
            // Letters keep their colour and pop up a balloon instead, as on the system keyboard.
            if pressed {
                balloon.show(text: cap.displayText ?? s, key: cap.frame, in: self, color: cap.backgroundColor)
                cap.alpha = 0
            } else {
                cap.alpha = 1
                if balloon.anchor == cap.frame { balloon.isHidden = true }
            }
        } else {
            cap.pressed = pressed
        }
    }
}

/// Accented and related characters offered on a long press.
enum Alternates {
    static func options(for key: String, mode: TypingMode, layer: KeyLayer) -> [String] {
        if layer == .letters, mode == .pinyin { return [] }
        return table[key] ?? []
    }

    private static let table: [String: [String]] = [
        "a": ["à", "á", "â", "ä", "æ", "ã", "å", "ā"],
        "c": ["ç", "ć", "č"],
        "e": ["è", "é", "ê", "ë", "ē", "ė", "ę"],
        "i": ["î", "ï", "í", "ī", "į", "ì"],
        "l": ["ł"],
        "n": ["ñ", "ń"],
        "o": ["ô", "ö", "ò", "ó", "œ", "ø", "ō", "õ"],
        "s": ["ß", "ś", "š"],
        "u": ["û", "ü", "ù", "ú", "ū"],
        "y": ["ÿ"],
        "z": ["ž", "ź", "ż"],
        "0": ["°"],
        "-": ["–", "—", "•"],
        "/": ["\\"],
        "$": ["₽", "¥", "€", "¢", "£", "₩"],
        "&": ["§"],
        "\"": ["„", "“", "”", "«", "»"],
        ".": ["…"],
        "?": ["¿"],
        "!": ["¡"],
        "'": ["‘", "’", "`"],
        "%": ["‰"],
    ]
}

/// One key: a rounded cap with a hairline shadow, a text or symbol label.
final class KeyCap: UIView {
    private let label = UILabel()
    private let icon = UIImageView()
    private var tone: KeyTone = .letter
    private var kind: KeyKind = .spacer
    private(set) var displayText: String?

    var pressed = false { didSet { applyColors() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = GridMetrics.corner
        layer.cornerCurve = .continuous
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        icon.contentMode = .center
        addSubview(label)
        addSubview(icon)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 2, dy: 0)
        // Lowercase letters sit a touch high in their box; nudge them to the optical centre.
        if case .char(let s) = kind, s.count == 1, s.first!.isLowercase {
            label.frame = label.frame.offsetBy(dx: 0, dy: -1.5)
        }
        icon.frame = bounds
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        applyColors()
    }

    func configure(_ spec: KeySpec, _ labels: KeyLabels) {
        tone = spec.tone
        kind = spec.kind
        label.text = nil
        label.attributedText = nil
        icon.image = nil
        icon.tintColor = .label
        displayText = nil
        let symbol = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
        switch spec.kind {
        case .char(let s):
            let shown = labels.shift == .off || labels.layer != .letters ? s : s.uppercased()
            displayText = shown
            label.text = shown
            let isLetter = s.count == 1 && s.first!.isLetter
            label.font = .systemFont(ofSize: isLetter ? GridMetrics.letterFont : GridMetrics.symbolFont, weight: .regular)
        case .shift:
            let name: String
            switch labels.shift {
            case .off: name = "shift"
            case .on: name = "shift.fill"
            case .locked: name = "capslock.fill"
            }
            icon.image = UIImage(systemName: name, withConfiguration: symbol)
        case .delete:
            icon.image = UIImage(systemName: "delete.left", withConfiguration: symbol)
        case .globe:
            icon.image = UIImage(systemName: "globe", withConfiguration: symbol)
        case .emoji:
            icon.image = Self.emojiGlyph
        case .mic:
            icon.image = UIImage(systemName: "mic.fill", withConfiguration: symbol)
            icon.tintColor = labels.micEnabled ? KeyCap.cobalt(for: traitCollection) : .tertiaryLabel
        case .layer(let target):
            switch target {
            case .letters: label.text = labels.mode == .pinyin ? "拼音" : "ABC"
            case .numbers: label.text = "123"
            case .symbols: label.text = "#+="
            }
            // Apple's 123 is larger than its other function labels (measured 18 pt).
            label.font = .systemFont(ofSize: 18)
        case .mode:
            // Both scripts on the key at one visual size (a Chinese character reads larger than
            // Latin capitals at the same point size), the active one solid, the other dimmed.
            let on = UIColor.label, off = UIColor.tertiaryLabel
            let zh = UIFont.systemFont(ofSize: 13, weight: .regular)
            let en = UIFont.systemFont(ofSize: 15, weight: .regular)
            let text = NSMutableAttributedString()
            text.append(NSAttributedString(string: "中", attributes: [.font: zh, .foregroundColor: labels.mode == .pinyin ? on : off]))
            text.append(NSAttributedString(string: "/", attributes: [.font: en, .foregroundColor: off]))
            text.append(NSAttributedString(string: "EN", attributes: [.font: en, .foregroundColor: labels.mode == .english ? on : off]))
            label.attributedText = text
        case .space:
            // The system keyboard leaves its space bar blank in English.
            label.text = labels.mode == .pinyin ? "空格" : nil
            label.font = .systemFont(ofSize: GridMetrics.functionFont)
        case .ret:
            if labels.returnLabel == "return" {
                icon.image = UIImage(systemName: "return.left", withConfiguration: symbol)
            } else {
                label.text = labels.returnLabel
                label.font = .systemFont(ofSize: GridMetrics.functionFont, weight: .medium)
            }
        case .spacer:
            break
        }
        applyColors()
        setNeedsLayout()
    }

    /// Apple's emoji key: a grinning face (open mouth, teeth), not SF Symbols' plain smile.
    static let emojiGlyph: UIImage = {
        let s: CGFloat = 19
        let image = UIGraphicsImageRenderer(size: CGSize(width: s, height: s)).image { context in
            let cg = context.cgContext
            UIColor.black.setStroke()
            UIColor.black.setFill()
            let face = UIBezierPath(ovalIn: CGRect(x: 0.85, y: 0.85, width: s - 1.7, height: s - 1.7))
            face.lineWidth = 1.6
            face.stroke()
            UIBezierPath(ovalIn: CGRect(x: 5.6, y: 5.4, width: 2.0, height: 3.1)).fill()
            UIBezierPath(ovalIn: CGRect(x: 11.4, y: 5.4, width: 2.0, height: 3.1)).fill()
            let mouth = UIBezierPath()
            mouth.move(to: CGPoint(x: 4.5, y: 10.4))
            mouth.addLine(to: CGPoint(x: 14.5, y: 10.4))
            mouth.addArc(withCenter: CGPoint(x: 9.5, y: 10.4), radius: 5, startAngle: 0, endAngle: .pi, clockwise: true)
            mouth.close()
            mouth.fill()
            // The teeth: a band cut out of the top of the mouth.
            cg.saveGState()
            mouth.addClip()
            cg.setBlendMode(.clear)
            cg.fill(CGRect(x: 5.6, y: 11.3, width: 7.8, height: 1.5))
            cg.restoreGState()
        }
        return image.withRenderingMode(.alwaysTemplate)
    }()

    static func cobalt(for traits: UITraitCollection) -> UIColor {
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.42, green: 0.51, blue: 1, alpha: 1)
            : UIColor(red: 0.169, green: 0.294, blue: 1, alpha: 1)
    }

    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let letter = KeyColors.letter(dark)
        let function = KeyColors.function(dark)
        // iOS 26: every key, function keys included, is the same flat colour; held keys darken.
        switch tone {
        case .letter, .function:
            backgroundColor = pressed ? function : letter
            // The 中/EN label colours each half itself; a plain text colour would flatten that.
            if kind != .mode { label.textColor = .label }
            icon.tintColor = kind == .mic ? icon.tintColor : .label
        case .action:
            let cobalt = KeyCap.cobalt(for: traitCollection)
            backgroundColor = pressed ? cobalt.withAlphaComponent(0.75) : cobalt
            label.textColor = .white
            icon.tintColor = .white
        }
    }
}

enum KeyColors {
    // Sampled from the system keyboard in sRGB (UIColor(white:) renders lighter than its value).
    static func letter(_ dark: Bool) -> UIColor { dark ? UIColor(red: 0.332, green: 0.332, blue: 0.332, alpha: 1) : .white }
    /// Pressed keys.
    static func function(_ dark: Bool) -> UIColor {
        dark ? UIColor(red: 0.235, green: 0.235, blue: 0.235, alpha: 1) : UIColor(red: 0.80, green: 0.81, blue: 0.84, alpha: 1)
    }
}

/// The system keyboard's key pop-up: a wider head above the key, joined to it by a neck, with
/// the letter drawn large in the head.
private final class Balloon: UIView {
    private let shape = CAShapeLayer()
    private let label = UILabel()
    private(set) var anchor: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.addSublayer(shape)
        shape.shadowColor = UIColor.black.cgColor
        shape.shadowOpacity = 0.3
        shape.shadowRadius = 2
        shape.shadowOffset = CGSize(width: 0, height: 1)
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 36, weight: .regular)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(text: String, key: CGRect, in parent: UIView, color: UIColor?) {
        anchor = key
        let headW = key.width + 22
        var headH = key.height + 10
        var neck: CGFloat = 12
        let r: CGFloat = 10
        // A keyboard can't draw above its own view, so over the top row squash the balloon into
        // the room the suggestion bar leaves rather than lose its top.
        let ceiling = -parent.convert(CGPoint.zero, to: nil).y
        if key.minY - headH - neck < ceiling {
            neck = 4
            headH = max(key.minY - neck - ceiling, 30)
        }
        // Keep the head on screen at the edges, as the system does for q and p.
        var headX = key.midX - headW / 2
        headX = min(max(headX, 1), parent.bounds.width - headW - 1)
        let top = key.minY - headH - neck
        let bounds = CGRect(x: min(headX, key.minX), y: top,
                            width: max(headX + headW, key.maxX) - min(headX, key.minX), height: key.maxY - top)
        frame = bounds

        // Draw in local coordinates.
        let head = CGRect(x: headX - bounds.minX, y: 0, width: headW, height: headH)
        let k = CGRect(x: key.minX - bounds.minX, y: key.minY - bounds.minY, width: key.width, height: key.height)
        let path = UIBezierPath()
        path.move(to: CGPoint(x: head.minX + r, y: head.minY))
        path.addLine(to: CGPoint(x: head.maxX - r, y: head.minY))
        path.addQuadCurve(to: CGPoint(x: head.maxX, y: head.minY + r), controlPoint: CGPoint(x: head.maxX, y: head.minY))
        path.addLine(to: CGPoint(x: head.maxX, y: head.maxY - r))
        path.addCurve(to: CGPoint(x: k.maxX, y: k.minY + 4),
                      controlPoint1: CGPoint(x: head.maxX, y: head.maxY + neck * 0.3),
                      controlPoint2: CGPoint(x: k.maxX, y: k.minY - neck * 0.4))
        path.addLine(to: CGPoint(x: k.maxX, y: k.maxY - 8.5))
        path.addQuadCurve(to: CGPoint(x: k.maxX - 8.5, y: k.maxY), controlPoint: CGPoint(x: k.maxX, y: k.maxY))
        path.addLine(to: CGPoint(x: k.minX + 8.5, y: k.maxY))
        path.addQuadCurve(to: CGPoint(x: k.minX, y: k.maxY - 8.5), controlPoint: CGPoint(x: k.minX, y: k.maxY))
        path.addLine(to: CGPoint(x: k.minX, y: k.minY + 4))
        path.addCurve(to: CGPoint(x: head.minX, y: head.maxY - r),
                      controlPoint1: CGPoint(x: k.minX, y: k.minY - neck * 0.4),
                      controlPoint2: CGPoint(x: head.minX, y: head.maxY + neck * 0.3))
        path.addLine(to: CGPoint(x: head.minX, y: head.minY + r))
        path.addQuadCurve(to: CGPoint(x: head.minX + r, y: head.minY), controlPoint: CGPoint(x: head.minX, y: head.minY))
        path.close()

        shape.frame = self.bounds
        shape.path = path.cgPath
        shape.shadowPath = path.cgPath
        shape.fillColor = (color ?? .white).cgColor
        label.textColor = .label
        label.text = text
        label.frame = head.insetBy(dx: 4, dy: 4)
        parent.bringSubviewToFront(self)
        isHidden = false
    }
}

/// The row of accents offered by a long press; the finger slides to choose.
private final class AlternatesPopup: UIView {
    private var labels: [UILabel] = []
    private var options: [String] = []
    private(set) var selectedIndex: Int?
    var selected: String? { selectedIndex.map { options[$0] } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.3
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(options: [String], over key: CGRect, in parent: UIView) {
        self.options = options
        labels.forEach { $0.removeFromSuperview() }
        let cell = max(key.width, 30)
        let w = cell * CGFloat(options.count) + 8
        let h = key.height + 8
        var x = key.minX - 4
        if x + w > parent.bounds.width - 2 { x = key.maxX + 4 - w }
        x = max(2, x)
        frame = CGRect(x: x, y: key.minY - h - 6, width: w, height: h)
        backgroundColor = KeyColors.letter(traitCollection.userInterfaceStyle == .dark)
        labels = options.enumerated().map { i, s in
            let l = UILabel(frame: CGRect(x: 4 + CGFloat(i) * cell, y: 4, width: cell, height: h - 8))
            l.text = s
            l.textAlignment = .center
            l.font = .systemFont(ofSize: 24)
            l.layer.cornerRadius = 7
            l.layer.masksToBounds = true
            addSubview(l)
            return l
        }
        // Start on the accent nearest the key, as the system does.
        let local = parent.convert(CGPoint(x: key.midX, y: key.midY), to: self)
        select(at: CGPoint(x: local.x, y: bounds.midY))
        parent.bringSubviewToFront(self)
        isHidden = false
    }

    func select(at point: CGPoint) {
        guard !labels.isEmpty else { return }
        let cell = labels[0].bounds.width
        let i = Int((point.x - 4) / cell)
        let index = min(max(i, 0), labels.count - 1)
        selectedIndex = index
        let cobalt = KeyCap.cobalt(for: traitCollection)
        for (j, l) in labels.enumerated() {
            l.backgroundColor = j == index ? cobalt : .clear
            l.textColor = j == index ? .white : .label
        }
    }
}

/// SwiftUI wrapper.
struct KeysGrid: UIViewRepresentable {
    let rows: [[KeySpec]]
    let labels: KeyLabels
    let events: KeyEvents
    var haptics = false
    weak var controller: UIInputViewController?

    func makeUIView(context: Context) -> KeysView {
        let view = KeysView()
        view.inputController = controller
        return view
    }

    func updateUIView(_ view: KeysView, context: Context) {
        view.events = events
        view.haptics = haptics
        view.inputController = controller
        view.update(rows: rows, labels: labels)
    }
}
