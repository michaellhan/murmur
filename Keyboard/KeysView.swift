import SwiftUI
import UIKit

/// What the keys show, beyond their layout.
struct KeyLabels: Equatable {
    var shift: ShiftState
    var mode: TypingMode
    var returnLabel: String
}

/// Touch events the key grid reports.
struct KeyEvents {
    /// A key was committed: on lift for most keys, on touch-down for shift and delete.
    var key: (KeyKind) -> Void
    /// The space bar was dragged; move the cursor this many characters.
    var moveCursor: (Int) -> Void
}

/// The key grid, in UIKit so typing works like the system keyboard: several fingers at once
/// (a new touch commits the previous key), taps in the gaps go to the nearest key, a letter can
/// be corrected by sliding before lifting, and dragging the space bar moves the cursor.
final class KeysView: UIView {
    var events = KeyEvents(key: { _ in }, moveCursor: { _ in })
    weak var inputController: UIInputViewController?

    private var rows: [[KeySpec]] = []
    private var labels = KeyLabels(shift: .off, mode: .english, returnLabel: "return")
    private var caps: [[KeyCap]] = []
    private var globeButton: UIButton?
    private let callout = Callout()

    private struct Tracked {
        var row: Int
        var col: Int
        var startX: CGFloat
        var cursorSteps = 0
        var dragging = false
    }
    private var tracked: [ObjectIdentifier: Tracked] = [:]
    private var deleteTimer: Timer?

    static let edge: CGFloat = 3
    static let gap: CGFloat = 6

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        clipsToBounds = false
        backgroundColor = .clear
        callout.isHidden = true
        callout.isUserInteractionEnabled = false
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
        subviews.forEach { $0.removeFromSuperview() }
        globeButton = nil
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
                globeButton = button
            }
        }
        addSubview(callout)
        tracked.removeAll()
        stopDeleteRepeat()
        setNeedsLayout()
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !rows.isEmpty else { return }
        let width = bounds.width - Self.edge * 2
        let unit = (width + Self.gap) / 10   // one letter key plus its gap
        let rowGap: CGFloat = bounds.height > 170 ? 11 : 6
        let rowHeight = (bounds.height - rowGap * CGFloat(rows.count - 1)) / CGFloat(rows.count)

        for (r, row) in rows.enumerated() {
            let fixed = row.reduce(CGFloat(0)) { sum, spec in
                if case .units(let u) = spec.width { return sum + u }
                return sum
            }
            let hasFlex = row.contains { $0.width == .flex }
            let flexUnits = hasFlex ? max(1, 10 - fixed) : 0
            let used = fixed + flexUnits
            var x = Self.edge + (10 - used) / 2 * unit
            let y = CGFloat(r) * (rowHeight + rowGap)
            for (c, spec) in row.enumerated() {
                let units: CGFloat
                switch spec.width {
                case .units(let u): units = u
                case .flex: units = flexUnits
                }
                let w = units * unit - Self.gap
                caps[r][c].frame = CGRect(x: x, y: y, width: max(0, w), height: rowHeight).integral
                caps[r][c].subviews.compactMap { $0 as? UIButton }.forEach { $0.frame = caps[r][c].bounds }
                x += units * unit
            }
        }
    }

    // MARK: Hit testing

    /// The key for a point: the row whose band holds it, then the key whose frame (widened by
    /// half a gap) holds it, else the nearest key in that row.
    private func key(at point: CGPoint) -> (row: Int, col: Int)? {
        guard !rows.isEmpty else { return nil }
        var row = rows.count - 1
        for r in 0..<rows.count {
            let frame = caps[r].first(where: { !$0.isHidden })?.frame ?? .zero
            if point.y < frame.maxY + Self.gap { row = r; break }
        }
        var best: (col: Int, distance: CGFloat)?
        for (c, cap) in caps[row].enumerated() where !rows[row][c].isSpacer {
            let f = cap.frame
            let d: CGFloat = point.x < f.minX ? f.minX - point.x : (point.x > f.maxX ? point.x - f.maxX : 0)
            if best == nil || d < best!.distance { best = (c, d) }
        }
        return best.map { (row, $0.col) }
    }

    private func spec(_ t: Tracked) -> KeySpec { rows[t.row][t.col] }

    // MARK: Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let (r, c) = key(at: touch.location(in: self)) else { continue }
            let spec = rows[r][c]
            if spec.kind == .globe { continue }
            // Rolling over: a new finger commits whatever the other finger is on.
            for (id, t) in tracked where !isRepeating(t) {
                commit(t)
                tracked[id] = nil
            }
            UIDevice.current.playInputClick()
            switch spec.kind {
            case .shift:
                events.key(.shift)
            case .delete:
                events.key(.delete)
                startDeleteRepeat()
                tracked[ObjectIdentifier(touch)] = Tracked(row: r, col: c, startX: touch.location(in: self).x)
                setPressed(r, c, true)
            default:
                tracked[ObjectIdentifier(touch)] = Tracked(row: r, col: c, startX: touch.location(in: self).x)
                setPressed(r, c, true)
            }
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let id = ObjectIdentifier(touch)
            guard var t = tracked[id] else { continue }
            let point = touch.location(in: self)
            switch spec(t).kind {
            case .space:
                let dx = point.x - t.startX
                if !t.dragging, abs(dx) > 12 { t.dragging = true }
                if t.dragging {
                    let steps = Int(dx / 9)
                    if steps != t.cursorSteps {
                        events.moveCursor(steps - t.cursorSteps)
                        t.cursorSteps = steps
                    }
                }
                tracked[id] = t
            case .char:
                // Slide to a neighbouring letter before lifting.
                if let (r, c) = key(at: point), case .char = rows[r][c].kind, (r, c) != (t.row, t.col) {
                    setPressed(t.row, t.col, false)
                    t.row = r
                    t.col = c
                    setPressed(r, c, true)
                    tracked[id] = t
                }
            default:
                break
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
            setPressed(t.row, t.col, false)
            if spec(t).kind == .delete { stopDeleteRepeat() }
        }
    }

    private func isRepeating(_ t: Tracked) -> Bool { spec(t).kind == .delete }

    private func commit(_ t: Tracked) {
        guard t.row < rows.count, t.col < rows[t.row].count else { return }
        setPressed(t.row, t.col, false)
        let kind = spec(t).kind
        switch kind {
        case .delete:
            stopDeleteRepeat()
        case .space where t.dragging:
            break
        default:
            events.key(kind)
        }
    }

    private func startDeleteRepeat() {
        stopDeleteRepeat()
        deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in
            self?.deleteTimer = Timer.scheduledTimer(withTimeInterval: 0.085, repeats: true) { _ in
                self?.events.key(.delete)
            }
        }
    }

    private func stopDeleteRepeat() {
        deleteTimer?.invalidate()
        deleteTimer = nil
    }

    private func setPressed(_ r: Int, _ c: Int, _ pressed: Bool) {
        guard r < caps.count, c < caps[r].count else { return }
        let cap = caps[r][c]
        cap.pressed = pressed
        if case .char(let s) = rows[r][c].kind, pressed {
            callout.show(text: cap.displayText ?? s, over: cap.frame, in: self)
        } else if case .char = rows[r][c].kind, !pressed, callout.anchor == cap.frame {
            callout.isHidden = true
        }
    }
}

/// One key: a rounded cap with a hairline shadow, a text or symbol label.
private final class KeyCap: UIView {
    private let label = UILabel()
    private let icon = UIImageView()
    private var tone: KeyTone = .letter
    private(set) var displayText: String?

    var pressed = false { didSet { applyColors() } }

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 8.5
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        layer.shadowOpacity = 0.3
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        icon.contentMode = .center
        icon.tintColor = .label
        addSubview(label)
        addSubview(icon)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 2, dy: 0)
        icon.frame = bounds
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        applyColors()
    }

    func configure(_ spec: KeySpec, _ labels: KeyLabels) {
        tone = spec.tone
        label.text = nil
        label.attributedText = nil
        icon.image = nil
        displayText = nil
        let symbol = UIImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        switch spec.kind {
        case .char(let s):
            let shown = labels.shift == .off || s.count > 1 ? s : s.uppercased()
            displayText = shown
            label.text = shown
            let isLetter = s.count == 1 && s.first!.isLetter && s.first!.isASCII
            label.font = .systemFont(ofSize: isLetter ? 23 : 21, weight: .regular)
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
        case .layer(let target):
            label.text = target == .letters ? (labels.mode == .pinyin ? "拼音" : "ABC") : (target == .numbers ? "123" : "#+=")
            label.font = .systemFont(ofSize: 16)
        case .mode:
            // Both scripts on the key, the active one solid.
            let on = UIColor.label, off = UIColor.secondaryLabel
            let font = UIFont.systemFont(ofSize: 17, weight: .medium)
            let small = UIFont.systemFont(ofSize: 13, weight: .regular)
            let text = NSMutableAttributedString()
            text.append(NSAttributedString(string: "中", attributes: [.font: labels.mode == .pinyin ? font : small,
                                                                     .foregroundColor: labels.mode == .pinyin ? on : off]))
            text.append(NSAttributedString(string: "/", attributes: [.font: small, .foregroundColor: off]))
            text.append(NSAttributedString(string: "EN", attributes: [.font: labels.mode == .english ? font : small,
                                                                      .foregroundColor: labels.mode == .english ? on : off]))
            label.attributedText = text
        case .space:
            label.text = labels.mode == .pinyin ? "空格" : "space"
            label.font = .systemFont(ofSize: 16)
        case .ret:
            label.text = labels.returnLabel
            label.font = .systemFont(ofSize: 16)
        case .spacer:
            break
        }
        applyColors()
    }

    private func applyColors() {
        let dark = traitCollection.userInterfaceStyle == .dark
        let letter = dark ? UIColor(white: 0.42, alpha: 1) : .white
        let function = dark ? UIColor(white: 0.28, alpha: 1) : UIColor(red: 0.67, green: 0.70, blue: 0.74, alpha: 1)
        let cobalt = dark ? UIColor(red: 0.42, green: 0.51, blue: 1, alpha: 1) : UIColor(red: 0.169, green: 0.294, blue: 1, alpha: 1)
        switch tone {
        case .letter:
            backgroundColor = pressed ? function : letter
            label.textColor = .label
        case .function:
            backgroundColor = pressed ? letter : function
            label.textColor = .label
        case .action:
            backgroundColor = pressed ? cobalt.withAlphaComponent(0.75) : cobalt
            label.textColor = .white
        }
        layer.shadowOpacity = dark ? 0.5 : 0.3
    }
}

/// The enlarged letter shown above a pressed key.
private final class Callout: UIView {
    private let label = UILabel()
    private(set) var anchor: CGRect = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        layer.cornerRadius = 10
        layer.cornerCurve = .continuous
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOpacity = 0.25
        layer.shadowRadius = 3
        layer.shadowOffset = CGSize(width: 0, height: 1)
        label.textAlignment = .center
        label.font = .systemFont(ofSize: 34)
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.5
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(text: String, over key: CGRect, in parent: UIView) {
        anchor = key
        let dark = traitCollection.userInterfaceStyle == .dark
        backgroundColor = dark ? UIColor(white: 0.42, alpha: 1) : .white
        label.textColor = .label
        label.text = text
        let w = key.width + 18
        let h = key.height * 1.15
        var x = key.midX - w / 2
        x = min(max(x, 0), parent.bounds.width - w)
        frame = CGRect(x: x, y: key.minY - h - 4, width: w, height: h)
        label.frame = bounds.insetBy(dx: 4, dy: 2)
        parent.bringSubviewToFront(self)
        isHidden = false
    }
}

/// SwiftUI wrapper.
struct KeysGrid: UIViewRepresentable {
    let rows: [[KeySpec]]
    let labels: KeyLabels
    let events: KeyEvents
    weak var controller: UIInputViewController?

    func makeUIView(context: Context) -> KeysView {
        let view = KeysView()
        view.inputController = controller
        return view
    }

    func updateUIView(_ view: KeysView, context: Context) {
        view.events = events
        view.inputController = controller
        view.update(rows: rows, labels: labels)
    }
}
