import MurmurCore
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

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
    /// How likely a space is next, from -1 (makes no sense here) to 1 (the word is finished),
    /// read on touch-down to place the edge between the bottom letters and the space bar.
    var spaceBias: () -> Float = { 0 }
    /// A finger is resting on shift (letters typed meanwhile are all capitals), or has left it.
    var shiftHeld: (Bool) -> Void = { _ in }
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
    /// How far into return (pt) a tap still types space.
    static let returnGiveway: CGFloat = 10
    static let corner: CGFloat = 8
    static let letterFont: CGFloat = 25.5
    static let symbolFont: CGFloat = 22
    static let functionFont: CGFloat = 16
}

/// The key grid, in UIKit so typing works like the system keyboard: several fingers at once
/// (a new touch commits the previous key), taps in the gaps go to the nearest key, a letter can
/// be corrected by sliding before lifting, holding a letter offers accents, sliding off shift or
/// 123 onto a key types it, holding shift types capitals, holding delete speeds up to whole
/// words, and holding the space bar turns it into a trackpad for the cursor.
final class KeysView: UIView {
    var events = KeyEvents(key: { _ in }, moveCursor: { _ in }, deleteWord: {})
    var haptics = false
    weak var inputController: UIInputViewController?
    /// Room above the top row that still belongs to it: taps there type the top row instead of
    /// falling between the keys and the bar.
    var topInset: CGFloat = 0 {
        didSet { if topInset != oldValue { setNeedsLayout() } }
    }

    private var bias = KeysView.loadAim()
    private var cursorMode = false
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
        /// Where the finger came down, as it landed (before any aim correction).
        var start: CGPoint
        /// Space bar: where cursor steering counts from, and the finger's latest x.
        var anchorX: CGFloat
        var lastX: CGFloat
        var origin: Origin = .normal
        var cursorSteps = 0
        /// Space bar: the cursor has actually been moved (so lifting must not type a space).
        var steered = false
        var dragging = false
        var moved = false
        /// Crossed onto another key without travelling far enough to count as a slide.
        var drifted = false
        /// 123 / #+= held while another finger typed a key: letting go returns to the old layer.
        var chorded = false
        var downAt = CACurrentMediaTime()
        /// Fingers already down when this one landed (for the tap log).
        var others = 0
        var holdTimer: Timer?
        var showingAlternates = false
        /// Accent popup: where the finger was when it opened, and whether it has slid since
        /// (until it does, lifting types the plain key).
        var alternatesAt = CGPoint.zero
        var choosing = false
        /// The finger's latest position, as it landed.
        var at = CGPoint.zero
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
        let forwarder = TouchForwarder(target: nil, action: nil)
        forwarder.keys = self
        addGestureRecognizer(forwarder)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(rows newRows: [[KeySpec]], labels newLabels: KeyLabels) {
        if newRows != rows {
            let previous = rows
            rows = newRows
            labels = newLabels
            rebuild(from: previous)
        } else if newLabels != labels {
            labels = newLabels
            for (r, row) in rows.enumerated() {
                for (c, spec) in row.enumerated() { caps[r][c].configure(spec, labels) }
            }
        }
    }

    private func rebuild(from previous: [[KeySpec]]) {
        let held = tracked
        tracked = [:]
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
        alternates.isHidden = true
        cursorMode = false
        setNeedsLayout()
        layoutIfNeeded()
        // Fingers still down when the layout changes under them. A held delete or shift lets
        // go; a finger on 123, or one that landed on a key just as the layer switched back to
        // letters (the letter after ", " or an apostrophe, typed before the last thumb lifts),
        // now rests on the key in the same place.
        for (id, var t) in held {
            t.holdTimer?.invalidate()
            t.holdTimer = nil
            let was = t.row < previous.count && t.col < previous[t.row].count ? previous[t.row][t.col].kind : nil
            if t.showingAlternates { continue }
            if was == .delete {
                stopDeleteRepeat()
                continue
            }
            if was == .shift {
                // After this view update, which can't change what the keys show midway.
                let events = events
                DispatchQueue.main.async { events.shiftHeld(false) }
                continue
            }
            let point = aim(t.at)
            guard let drawn = key(at: point) else { continue }
            if case .normal = t.origin, let was, was == .space || was == .ret {
                // Space or return still under the finger (the letter after an apostrophe on the
                // numbers layer brings the letters back while a thumb is already on the bar): it
                // is typed on lift as usual. A thumb steering the cursor lets go.
                guard rows[drawn.row][drawn.col].kind == was, !t.dragging else { continue }
                if was == .space { t.holdTimer = cursorTimer(for: id) }
                t.row = drawn.row
                t.col = drawn.col
                t.drawnRow = drawn.row
                t.drawnCol = drawn.col
                tracked[id] = t
                setPressed(t.row, t.col, true)
                continue
            }
            if was == .space { continue }
            var place = drawn
            if case .normal = t.origin {
                guard case .char = was else { continue }
                place = letterKey(at: point, near: drawn)
                guard case .char = rows[place.row][place.col].kind else { continue }
                t.holdTimer = alternatesTimer(for: id)
                t.drifted = false
            }
            t.row = place.row
            t.col = place.col
            t.drawnRow = drawn.row
            t.drawnCol = drawn.col
            tracked[id] = t
            if case .normal = t.origin { setPressed(t.row, t.col, true) }
        }
    }

    // MARK: Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !rows.isEmpty else { return }
        defer { placeLetterCentres() }
        let width = bounds.width - GridMetrics.edge * 2
        let unit = (width + GridMetrics.gap) / 10   // one letter key plus its gap
        let rowGap = bounds.height > 170 ? GridMetrics.rowGap : GridMetrics.rowGapCompact
        let rowHeight = (bounds.height - topInset - rowGap * CGFloat(rows.count - 1)) / CGFloat(rows.count)

        for (r, row) in rows.enumerated() {
            let fixed = row.reduce(CGFloat(0)) { sum, spec in
                if case .units(let u) = spec.width { return sum + u }
                return sum
            }
            let hasFlex = row.contains { $0.width == .flex }
            let flexUnits = hasFlex ? max(1, 10 - fixed) : 0
            let used = fixed + flexUnits
            var x = GridMetrics.edge + (10 - used) / 2 * unit
            let y = topInset + CGFloat(r) * (rowHeight + rowGap)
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

    /// Where a touch is aimed: where it landed, less this person's usual miss (see `TouchBias`).
    /// The two thumbs' corrections blend across the middle key so there's no seam. It is learned
    /// from taps in portrait, so it is used only there.
    private func aim(_ raw: CGPoint) -> CGPoint {
        let c = miss(at: raw)
        var point = CGPoint(x: raw.x - c.width, y: raw.y - c.height)
        // A tap on the middle of a drawn key types that key, whatever has been learned. (Measured
        // from this user's stored aim, 2026-12-11: without this, 11% of the middle half of o typed
        // p. Nearer a key's edges the learned aim still decides.)
        if let core = core(at: raw) {
            point.x = min(max(point.x, core.minX), core.maxX)
            point.y = min(max(point.y, core.minY), core.maxY)
        }
        applied = CGSize(width: raw.x - point.x, height: raw.y - point.y)
        return point
    }

    /// The middle half (across and down) of the key drawn under `raw`, if the tap is inside it.
    private func core(at raw: CGPoint) -> CGRect? {
        guard caps.count == rows.count else { return nil }
        for (r, row) in caps.enumerated() {
            guard let y = row.first?.frame, raw.y >= y.minY, raw.y <= y.maxY else { continue }
            for (c, cap) in row.enumerated() where !rows[r][c].isSpacer {
                let f = cap.frame
                guard raw.x >= f.minX, raw.x <= f.maxX else { continue }
                let core = f.insetBy(dx: f.width / 4, dy: f.height / 4)
                return core.contains(raw) ? core : nil
            }
            return nil
        }
        return nil
    }

    /// What the last `aim` took off its tap (read when placing the edge above the bottom row).
    private var applied = CGSize.zero

    /// How far from the middle of the key it was meant for a tap here usually lands: each
    /// thumb's usual miss, adjusted by what the letter keys around the tap have each learned.
    private func miss(at raw: CGPoint) -> CGSize {
        let pitch = self.pitch
        guard pitch.width > 0, bounds.height > 170 else { return .zero }
        var c = bias.correction(at: raw, letters: letterCentres, midX: bounds.midX, pitch: pitch)
        // On the bottom row nothing is moved sideways. What's learned across comes from the
        // letters, and the nearest ones (c and v, which this user hits ~11 pt left) were moving
        // taps on the space bar up to 11 pt right and its right end ~4 pt into return.
        if let bottom = caps.last?.first(where: { !$0.isHidden })?.frame,
           raw.y >= bottom.minY - GridMetrics.rowGap / 2 {
            c.width = 0
        }
        return c
    }

    /// The middles of the letter keys as the letters layer draws them. They are the same
    /// whatever layer is showing: the aim goes by where on the keyboard a tap is.
    private var letterCentres: [(letter: Character, centre: CGPoint)] = []

    private func placeLetterCentres() {
        letterCentres = []
        guard caps.count >= 3, bounds.height > 170 else { return }
        let unit = (bounds.width - GridMetrics.edge * 2 + GridMetrics.gap) / 10
        let layout: [(String, CGFloat)] = [("qwertyuiop", 0), ("asdfghjkl", 0.5), ("zxcvbnm", 1.5)]
        for (r, (letters, start)) in layout.enumerated() {
            guard let y = caps[r].first(where: { !$0.isHidden })?.frame.midY else { continue }
            for (i, letter) in letters.enumerated() {
                let x = GridMetrics.edge + (start + CGFloat(i)) * unit + (unit - GridMetrics.gap) / 2
                letterCentres.append((letter, CGPoint(x: x, y: y)))
            }
        }
    }

    /// The key for a point: the row whose band holds it, then the key whose frame holds it or,
    /// failing that, the nearest key in that row (so taps in gaps and margins still land).
    private func key(at point: CGPoint) -> (row: Int, col: Int)? {
        guard !rows.isEmpty, caps.count == rows.count else { return nil }
        var row = rows.count - 1
        let frames = caps.map { $0.first(where: { !$0.isHidden })?.frame ?? .zero }
        let portrait = bounds.height > 170
        for r in 0..<rows.count {
            var boundary = frames[r].maxY + (portrait ? GridMetrics.rowGap : GridMetrics.rowGapCompact) / 2
            if portrait, r + 1 < rows.count {
                let apple = frames[0].minY + CGFloat(r + 1) * GridMetrics.applePitch - GridMetrics.rowGap / 2
                boundary = min(max(apple, frames[r].maxY), frames[r + 1].minY)
            }
            // The bottom row has its own usual miss (space is hit higher or lower than letters
            // are), so the edge above it sits halfway between where the two kinds of tap land.
            if portrait, r == rows.count - 2 {
                let apart = (bias.bottomDrop - applied.height) / 2
                boundary += min(8, max(-8, apart))
            }
            // Between the bottom letters and the space bar, the edge leans towards whichever
            // makes sense in the text: space after a finished word, a letter in the middle of one.
            if r == rows.count - 2, labels.layer == .letters,
               let c = rows[r + 1].firstIndex(where: { $0.kind == .space }) {
                let space = caps[r + 1][c].frame
                if point.x > space.minX - GridMetrics.gap / 2, point.x < space.maxX + GridMetrics.gap / 2 {
                    boundary -= TouchTargets.spaceEdgeShift(bias: events.spaceBias()) * (portrait ? 1 : 0.5)
                }
            }
            if point.y < boundary { row = r; break }
        }
        var best: (col: Int, distance: CGFloat)?
        for (c, cap) in caps[row].enumerated() where !rows[row][c].isSpacer {
            let f = cap.frame
            let d: CGFloat = point.x < f.minX ? f.minX - point.x : (point.x > f.maxX ? point.x - f.maxX : 0)
            if best == nil || d < best!.distance { best = (c, d) }
        }
        // Return gives its first few points to the space bar: return is a wide key, and a space
        // that turns into return sends the message, where the reverse costs one delete.
        if let b = best, row == rows.count - 1, rows[row][b.col].kind == .ret, b.col > 0,
           rows[row][b.col - 1].kind == .space,
           point.x < caps[row][b.col].frame.minX + GridMetrics.returnGiveway {
            return (row, b.col - 1)
        }
        return best.map { (row, $0.col) }
    }

    /// Distance from one letter key's centre to the next, across and down.
    private var pitch: CGSize {
        let width = (bounds.width - GridMetrics.edge * 2 + GridMetrics.gap) / 10
        var height: CGFloat = 54
        if rows.count > 1, caps.count > 1, let top = caps[0].first(where: { !$0.isHidden }),
           let next = caps[1].first(where: { !$0.isHidden }) {
            height = next.frame.minY - top.frame.minY
        }
        return CGSize(width: width, height: height)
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
        guard let i = TouchTargets.choose(point, keys: keys, prior: prior, pitch: pitch) else { return drawn }
        return places[i]
    }

    private func spec(_ t: Tracked) -> KeySpec? {
        guard t.row < rows.count, t.col < rows[t.row].count else { return nil }
        return rows[t.row][t.col]
    }

    // MARK: Touches (from `TouchForwarder`)

    // Each finger is known by an id (its UITouch, or a stand-in from the test page) and a point
    // in this view.

    /// A touch can reach the keys three ways: this view's own gesture recognizer (at once), one
    /// on the keyboard's root view (for touches the system hands to a view above this one, as
    /// it can near the screen's edges), and the view's own touch methods (which can come late).
    /// Whichever hears of a touch first owns it to the end; the others leave it alone.
    enum TouchSource { case recognizer, root, view }
    private var owners: [ObjectIdentifier: TouchSource] = [:]
    /// Touches that have ended: by which route, and the touch's own time stamp then. The view's
    /// touch methods can be told of a tap only after it is over (the system holds touches back
    /// from views, not from recognizers, while it rules out a swipe), by which time the
    /// recognizer has typed it; hearing of it again must not type it twice. A new finger in a
    /// reused touch object has a later time stamp, so it is never mistaken for one.
    private var finished: [ObjectIdentifier: (source: TouchSource, stamp: TimeInterval)] = [:]

    func began(_ touches: Set<UITouch>, from source: TouchSource) {
        // iOS reuses touch objects. A source never reports the start of the same touch twice, so
        // one that does is a new finger in an old touch whose lift went missing: let the old one
        // go (typing its key, as a new finger would) instead of ignoring the new tap.
        for touch in touches where touch.phase == .began && owners[ObjectIdentifier(touch)] == source {
            let id = ObjectIdentifier(touch)
            owners[id] = nil
            stats.staleTouches += 1
            if let old = tracked[id] {
                tracked[id] = nil
                commit(old)
            }
        }
        let fresh = touches.filter { touch in
            let id = ObjectIdentifier(touch)
            guard owners[id] == nil else { return false }
            if let done = finished[id], done.source != source, touch.timestamp <= done.stamp {
                stats.replayed += 1
                return false
            }
            return true
        }
        guard !fresh.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        for touch in fresh {
            owners[ObjectIdentifier(touch)] = source
            let x = touch.location(in: self).x
            stats.noteDelivery(ms: (now - touch.timestamp) * 1000, edge: x < 24 || x > bounds.width - 24,
                               source: source == .recognizer ? 0 : (source == .root ? 1 : 2), x: x)
        }
        // Fingers that land in the same instant come as a set: take them in the order they landed.
        touchBegan(fresh.sorted { $0.timestamp < $1.timestamp }.map { (ObjectIdentifier($0), $0.location(in: self)) })
    }

    func moved(_ touches: Set<UITouch>, from source: TouchSource) {
        for touch in touches where owners[ObjectIdentifier(touch)] == source {
            touchMoved(ObjectIdentifier(touch), at: touch.location(in: self))
        }
    }

    func ended(_ touches: Set<UITouch>, from source: TouchSource) {
        for touch in touches where owners[ObjectIdentifier(touch)] == source {
            owners[ObjectIdentifier(touch)] = nil
            finished[ObjectIdentifier(touch)] = (source, touch.timestamp)
            touchEnded(ObjectIdentifier(touch))
        }
    }

    func cancelled(_ touches: Set<UITouch>, from source: TouchSource) {
        for touch in touches where owners[ObjectIdentifier(touch)] == source {
            owners[ObjectIdentifier(touch)] = nil
            finished[ObjectIdentifier(touch)] = (source, touch.timestamp)
            touchCancelled(ObjectIdentifier(touch))
        }
    }

    /// Whether a touch that the system gave to some other view is still one for the keys: it is
    /// over the key grid (or just off its sides), and the view it went to is one the grid sits
    /// inside, not a button or panel of its own.
    func shouldAdopt(_ touch: UITouch, keyboardRoot: UIView?) -> Bool {
        guard window != nil, !isHidden, alpha > 0.01, owners[ObjectIdentifier(touch)] == nil else { return false }
        if let hit = touch.view, !(hit === self || isDescendant(of: hit) || hit.isDescendant(of: self)) {
            // Some other view: fine if it is the system's (outside the keyboard's own views),
            // not if it is one of the keyboard's own buttons or panels.
            guard let keyboardRoot, !hit.isDescendant(of: keyboardRoot) else { return false }
        }
        let p = touch.location(in: self)
        return p.y >= 0 && p.y <= bounds.height && p.x >= -40 && p.x <= bounds.width + 40
    }

    /// Counts touches that came down in the strip of bar just above the keys (see `TypingStats.barTouches`).
    func noteBarTouches(_ touches: Set<UITouch>) {
        guard window != nil, !isHidden else { return }
        for touch in touches {
            let p = touch.location(in: self)
            if p.y < 0, p.y > -12, p.x > 0, p.x < bounds.width - KeyMetrics.micTarget { stats.barTouches += 1 }
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) { began(touches, from: .view) }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) { moved(touches, from: .view) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { ended(touches, from: .view) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancelled(touches, from: .view) }

    func touchBegan(_ touches: [(id: ObjectIdentifier, point: CGPoint)]) {
        for (id, raw) in touches {
            let point = aim(raw)
            guard let landed = key(at: point) else { continue }
            let landedKind = rows[landed.row][landed.col].kind
            if landedKind == .globe { continue }
            // Rolling over: a new finger commits whatever another finger is on. This comes
            // before working out which key the new finger means, because that depends on the
            // text so far, and the key being committed is part of it.
            for (other, t) in tracked {
                guard let s = self.spec(t), s.kind != .delete, !t.showingAlternates else { continue }
                if case .layer = t.origin, case .layer = s.kind {
                    // 123 held down stays a modifier: hold it, tap a number, let go.
                    if case .char = landedKind { tracked[other]?.chorded = true }
                    continue
                }
                // Shift held down stays a modifier; a finger steering the cursor keeps steering
                // (one only resting on the bar, cursor not yet moved, types its space now).
                if case .shift = t.origin, s.kind == .shift { continue }
                if s.kind == .space, t.dragging, t.steered { continue }
                commit(t)
                tracked[other] = nil
            }
            guard let drawn = key(at: point) else { continue }
            let (r, c) = letterKey(at: point, near: drawn)
            let spec = rows[r][c]
            if spec.kind == .globe { continue }
            UIDevice.current.playInputClick()
            if haptics { feedback.impactOccurred(intensity: 0.7) }
            var t = Tracked(row: r, col: c, drawnRow: drawn.row, drawnCol: drawn.col, start: raw, anchorX: raw.x, lastX: raw.x)
            t.others = tracked.count
            switch spec.kind {
            case .shift:
                events.key(.shift)
                events.shiftHeld(true)
                t.origin = .shift
            case .delete:
                // The letter before a delete was probably a miss: don't learn aim from it.
                pendingSample = nil
                stats.deletes += 1
                if let last = lastTyped {
                    if last.letter { stats.deletedLetters += 1 } else { stats.deletedSpaces += 1 }
                    if last.leaned { stats.leanedDeleted += 1 }
                    if last.drifted { stats.driftedDeleted += 1 }
                    stats.noteDeleted(cell: last.cell)
                }
                lastTyped = nil
                logTap("delete", t)
                events.key(.delete)
                startDeleteRepeat()
            case .layer(let target) where target != .letters || labels.layer != .letters:
                let back = labels.layer
                events.key(.layer(target))
                t.origin = .layer(back: back)
                // The layout changed under the finger; it now rests on the key in the same place.
                if let (nr, nc) = key(at: point) {
                    t.row = nr; t.col = nc; t.drawnRow = nr; t.drawnCol = nc
                }
            case .char:
                t.holdTimer = alternatesTimer(for: id)
            case .space:
                // Held still, the space bar becomes a trackpad for the cursor, as Apple's does.
                t.holdTimer = cursorTimer(for: id)
            default:
                break
            }
            t.at = raw
            tracked[id] = t
            setPressed(t.row, t.col, true)
        }
        feedback.prepare()
    }

    func touchMoved(_ id: ObjectIdentifier, at raw: CGPoint) {
        do {
            guard var t = tracked[id], let current = spec(t) else { return }
            t.at = raw
            tracked[id] = t
            if t.showingAlternates {
                // The popup opens with nothing chosen; the finger has to slide to pick an accent.
                if !t.choosing {
                    guard hypot(raw.x - t.alternatesAt.x, raw.y - t.alternatesAt.y) > 8 else { return }
                    t.choosing = true
                    tracked[id] = t
                }
                alternates.select(at: convert(raw, to: alternates))
                return
            }
            switch current.kind {
            case .space:
                t.lastX = raw.x
                if !t.dragging, abs(raw.x - t.start.x) > 40 {
                    // A long, deliberate drag along the bar also starts moving the cursor. A
                    // thumb that merely slides as it taps does not: that tap is still a space.
                    t.holdTimer?.invalidate()
                    t.dragging = true
                    t.anchorX = raw.x
                    setCursorMode(true)
                } else if t.dragging {
                    let steps = Int((raw.x - t.anchorX) / 8)
                    if steps != t.cursorSteps {
                        events.moveCursor(steps - t.cursorSteps)
                        t.cursorSteps = steps
                        t.steered = true
                    }
                }
                tracked[id] = t
            case .delete:
                break
            default:
                // Slide onto another key: for letters (fixing a miss), and from shift or a layer
                // key. It counts once the finger has clearly travelled, not when it rolls a few
                // points across an edge during a tap.
                guard let (r, c) = key(at: aim(raw)), (r, c) != (t.drawnRow, t.drawnCol),
                      (r, c) != (t.row, t.col) else { return }
                if !t.moved, hypot(raw.x - t.start.x, raw.y - t.start.y) < TouchTargets.slideThreshold(pitch: pitch.width) {
                    if !t.drifted {
                        t.drifted = true
                        tracked[id] = t
                    }
                    return
                }
                let next = rows[r][c]
                let canSlide: Bool
                switch t.origin {
                case .normal:
                    if case .char = current.kind, case .char = next.kind { canSlide = true } else { canSlide = false }
                case .shift, .layer:
                    if case .char = next.kind { canSlide = true } else { canSlide = false }
                }
                guard canSlide else { return }
                // Sliding off shift types one capital; shift is no longer held as a modifier.
                if case .shift = t.origin, current.kind == .shift { events.shiftHeld(false) }
                t.holdTimer?.invalidate()
                setPressed(t.row, t.col, false)
                t.row = r
                t.col = c
                t.drawnRow = r
                t.drawnCol = c
                t.moved = true
                t.holdTimer = alternatesTimer(for: id)
                tracked[id] = t
                setPressed(r, c, true)
            }
        }
    }

    func touchEnded(_ id: ObjectIdentifier) {
        guard let t = tracked[id] else { return }
        tracked[id] = nil
        commit(t)
    }

    /// Touches near the screen's edges can be cancelled by iOS while it decides whether an edge
    /// swipe is starting. A quick tap that stayed put was a tap all the same: type it, as Apple's
    /// keyboard does, instead of losing it. Anything longer or that travelled is let go.
    private static let cancelledTapLimit: CFTimeInterval = 0.35

    func touchCancelled(_ id: ObjectIdentifier) {
        do {
            guard let t = tracked[id] else { return }
            stats.cancelled += 1
            if let kind = spec(t)?.kind, !t.moved, !t.dragging, !t.showingAlternates,
               CACurrentMediaTime() - t.downAt < Self.cancelledTapLimit,
               hypot(t.at.x - t.start.x, t.at.y - t.start.y) < TouchTargets.slideThreshold(pitch: pitch.width) {
                var typed = false
                switch kind {
                case .char, .space: typed = true
                default: break
                }
                if typed, case .normal = t.origin {
                    stats.cancelledTyped += 1
                    tracked[id] = nil
                    commit(t)
                    return
                }
            }
            tracked[id] = nil
            t.holdTimer?.invalidate()
            setPressed(t.row, t.col, false)
            alternates.isHidden = true
            switch spec(t)?.kind {
            case .delete: stopDeleteRepeat()
            case .shift: events.shiftHeld(false)
            case .space: if t.dragging { setCursorMode(false) }
            default: break
            }
        }
    }

    private func commit(_ t: Tracked) {
        t.holdTimer?.invalidate()
        setPressed(t.row, t.col, false)
        if t.showingAlternates {
            alternates.isHidden = true
            // Lifted without sliding to an accent: the plain key, as if the popup never opened.
            if let choice = alternates.selected {
                lastTyped = nil
                events.key(.char(choice))
                // Reached by sliding off 123: back to the letters, like any key typed that way.
                if case .layer(let back) = t.origin { events.key(.layer(back)) }
                return
            }
        }
        guard let kind = spec(t)?.kind else { return }
        if let practice {
            switch kind {
            case .char, .space:
                if t.dragging { setCursorMode(false) }
                practice(self, t.start, kind)
            case .delete:
                stopDeleteRepeat()
            case .shift:
                if case .shift = t.origin { events.shiftHeld(false) }
            default:
                break
            }
            return
        }
        switch (kind, t.origin) {
        case (.delete, _):
            stopDeleteRepeat()
        case (.space, _) where t.dragging:
            setCursorMode(false)
            // A slow press that never moved the cursor was still meant as a space.
            if !t.steered {
                learnAim()
                events.key(.space)
            }
        case (.shift, .shift):
            events.shiftHeld(false)
        case (.layer, .layer(let back)):
            // Acted on touch-down. Held while a key was typed (not just two quick taps that
            // overlapped), it was a modifier: go back to the layer it came from.
            if t.chorded, CACurrentMediaTime() - t.downAt > 0.35 { events.key(.layer(back)) }
        case (.shift, _):
            // Already acted on touch-down.
            break
        case (.char, .layer(let back)):
            events.key(kind)
            events.key(.layer(back))
        default:
            // (ABC on a symbol layer lands here too: it acts on lift, not touch-down.)
            learnAim()
            noteAim(t, kind)
            count(t, kind)
            events.key(kind)
        }
    }

    // MARK: Typing numbers (see `TypingStats`)

    /// Where the keyboard extension keeps its typing numbers; nil on the app's test page.
    var statsURL: URL?
    private var stats = TypingStats()
    private var lastTyped: (letter: Bool, leaned: Bool, drifted: Bool, cell: Int)?
    private var unsavedKeys = 0

    private func count(_ t: Tracked, _ kind: KeyKind) {
        switch kind {
        case .char(let s): logTap(s, t)
        case .space: logTap("space", t)
        default: logTap("other", t)
        }
        switch kind {
        case .char(let s) where labels.layer == .letters && s.count == 1 && s.first!.isASCII && s.first!.isLetter:
            let leaned = !t.moved && (t.row, t.col) != (t.drawnRow, t.drawnCol)
            stats.letters += 1
            if leaned { stats.leaned += 1 }
            if t.drifted, !t.moved { stats.drifted += 1 }
            lastTyped = (true, leaned, t.drifted && !t.moved, noteCell(t))
        case .space:
            stats.spaces += 1
            if abs(t.lastX - t.start.x) > 12 { stats.slidSpaces += 1 }
            lastTyped = (false, false, false, noteCell(t))
        default:
            lastTyped = nil
        }
        unsavedKeys += 1
        if unsavedKeys >= 60 { saveStats() }
    }

    /// Counts a tap by where it was (row, half) with how far from its key's middle it landed.
    private func noteCell(_ t: Tracked) -> Int {
        let cell = TypingStats.cell(row: t.row, rightHalf: t.start.x >= bounds.midX)
        guard !t.moved, t.row < caps.count, t.col < caps[t.row].count else { return cell }
        let frame = caps[t.row][t.col].frame
        // On the bottom row only the space bar is counted (the halves' cells): there, "across"
        // is from the bar's middle, to show where along it thumbs land.
        let dx = t.start.x - frame.midX
        stats.noteTap(cell: cell, dx: dx, dy: t.start.y - frame.midY)
        return cell
    }

    // MARK: Tap log (debug builds)

    // One line per key in taps.tsv beside the stats file: where the finger landed against the
    // key it typed, how long it was down and what it typed, so misses (a letter, a delete, then
    // the letter beside it) can be studied offline. It holds what was typed, so release builds
    // leave it out. Columns: time, key, x, y, key middle x, y, key width, height, row, col,
    // leaned, moved, drifted, held ms, fingers already down, keyboard width.
    #if DEBUG
    private var tapLines: [String] = []
    #endif

    private func logTap(_ what: String, _ t: Tracked) {
        #if DEBUG
        guard statsURL != nil else { return }
        var f = CGRect.zero
        if t.row < caps.count, t.col < caps[t.row].count { f = caps[t.row][t.col].frame }
        let leaned = !t.moved && (t.row, t.col) != (t.drawnRow, t.drawnCol)
        let numbers = String(format: "%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%.1f\t%d\t%d\t%d\t%d\t%d\t%.0f\t%d\t%.0f",
                             t.start.x, t.start.y, f.midX, f.midY, f.width, f.height, t.row, t.col,
                             leaned ? 1 : 0, t.moved ? 1 : 0, t.drifted ? 1 : 0,
                             (CACurrentMediaTime() - t.downAt) * 1000, t.others, bounds.width)
        tapLines.append(String(format: "%.3f", Date().timeIntervalSince1970) + "\t" + what + "\t" + numbers)
        #endif
    }

    private func flushTaps() {
        #if DEBUG
        guard let dir = statsURL?.deletingLastPathComponent(), !tapLines.isEmpty else { return }
        let url = dir.appendingPathComponent("taps.tsv")
        let data = Data((tapLines.joined(separator: "\n") + "\n").utf8)
        tapLines.removeAll()
        if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 4_000_000 {
            let old = dir.appendingPathComponent("taps.old.tsv")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            try? data.write(to: url)
        }
        #endif
    }

    private func saveStats() {
        unsavedKeys = 0
        flushTaps()
        guard let url = statsURL, stats != TypingStats() else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var total = (try? decoder.decode(TypingStats.self, from: Data(contentsOf: url))) ?? TypingStats()
        if total.since == nil { total.since = Date() }
        total.add(stats)
        total.aim = bias
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(total) { try? data.write(to: url, options: .atomic) }
        stats = TypingStats()
    }

    // MARK: Learning this person's aim

    /// The last plain letter tap, kept until the next key shows it wasn't deleted.
    private var pendingSample: (offset: CGSize, leftHalf: Bool, bottom: Bool, letter: Character?, applied: CGSize)?
    /// The test page sets the aim itself; then nothing is learned or stored.
    private var aimFrozen = false
    private var unsavedSamples = 0

    private func noteAim(_ t: Tracked, _ kind: KeyKind) {
        guard !aimFrozen, practice == nil, bounds.height > 170, case .normal = t.origin, !t.moved,
              t.row < caps.count, t.col < caps[t.row].count else { return }
        let frame = caps[t.row][t.col].frame
        let offset = CGSize(width: t.start.x - frame.midX, height: t.start.y - frame.midY)
        switch kind {
        case .space:
            pendingSample = (offset, false, true, nil, .zero)
        case .char(let s) where labels.layer == .letters && s.count == 1 && s.first!.isASCII && s.first!.isLetter:
            pendingSample = (offset, t.start.x < bounds.midX, false, s.lowercased().first, miss(at: t.start))
        default:
            break
        }
    }

    private func learnAim() {
        guard let sample = pendingSample else { return }
        pendingSample = nil
        if sample.bottom {
            bias.learnBottom(dy: sample.offset.height, pitch: pitch)
        } else {
            bias.learn(offset: sample.offset, leftHalf: sample.leftHalf, pitch: pitch,
                       letter: sample.letter, applied: sample.applied)
        }
        unsavedSamples += 1
        if unsavedSamples >= 40 { saveAim() }
    }

    // The aim is kept in the folder the keyboard and the app share, so the app's practice page
    // can teach it and the keyboard picks that up the next time it appears. (Where that folder
    // can't be written, in the keyboard's own settings as before.)
    private static let aimURL = FileManager.default
        .containerURL(forSecurityApplicationGroupIdentifier: MurmurIDs.appGroup)?
        .appendingPathComponent("Library/aim.json")
    private static let biasKey = "touchBias"
    /// When the stored aim was last read or written here.
    private var aimStamp: Date?

    /// Only the keyboard itself and the practice page store what they learn (the test page doesn't).
    private var storesAim: Bool { statsURL != nil || practice != nil }

    private func saveAim() {
        guard unsavedSamples > 0, storesAim, !aimFrozen else { return }
        unsavedSamples = 0
        guard let data = try? JSONEncoder().encode(bias) else { return }
        if let url = Self.aimURL, (try? data.write(to: url, options: .atomic)) != nil {
            aimStamp = Self.aimDate()
        } else {
            UserDefaults.standard.set(data, forKey: Self.biasKey)
        }
    }

    private static func aimDate() -> Date? {
        guard let url = aimURL else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    private static func loadAim() -> TouchBias {
        if let url = aimURL, let data = try? Data(contentsOf: url),
           let bias = try? JSONDecoder().decode(TouchBias.self, from: data) { return bias }
        guard let data = UserDefaults.standard.data(forKey: biasKey),
              let bias = try? JSONDecoder().decode(TouchBias.self, from: data) else { return TouchBias() }
        return bias
    }

    /// Reads the stored aim again if something else (the practice page) has changed it.
    func reloadAim() {
        guard !aimFrozen, let stored = Self.aimDate(), stored != aimStamp else { return }
        bias = Self.loadAim()
        aimStamp = stored
        pendingSample = nil
        unsavedSamples = 0
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            saveAim()
            saveStats()
        }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { reloadAim() }
    }

    // MARK: Practice (the app's practice page)

    /// Set by the practice page: it is told where each tap landed and what the keyboard made
    /// of it, and decides what was meant. Nothing is typed, counted or learned from the tap here.
    var practice: ((KeysView, CGPoint, KeyKind) -> Void)?

    /// The aim as it stands.
    var currentAim: TouchBias { bias }
    var keyPitch: CGSize { pitch }

    /// What a tap landing at `raw` would type with this aim.
    func typed(atRaw raw: CGPoint, aim other: TouchBias) -> KeyKind? {
        let keep = (bias, applied)
        bias = other
        defer { (bias, applied) = keep }
        return key(at: aim(raw)).map { rows[$0.row][$0.col].kind }
    }

    /// Learns from practice taps: where each landed, and the letter it was meant for (nil: the
    /// space bar). Stored at once.
    func train(_ taps: [(letter: Character?, raw: CGPoint)]) {
        guard bounds.height > 170 else { return }
        reloadAim()
        for tap in taps {
            if let letter = tap.letter {
                guard let centre = letterCentres.first(where: { $0.letter == letter })?.centre else { continue }
                bias.train(letter: letter, offset: CGSize(width: tap.raw.x - centre.x, height: tap.raw.y - centre.y),
                           leftHalf: tap.raw.x < bounds.midX)
            } else if let bar = keyFrame(of: "space") {
                bias.trainBottom(dy: tap.raw.y - bar.midY)
            }
        }
        unsavedSamples += taps.count
        saveAim()
    }

    /// Forgets everything learned about this person's aim.
    func forgetAim() {
        bias = TouchBias()
        unsavedSamples = 1
        saveAim()
    }

    /// Where a key is drawn ("a", "space", "shift", "delete", "123", "return").
    func keyFrame(of name: String) -> CGRect? {
        for (r, row) in rows.enumerated() {
            for (c, spec) in row.enumerated() {
                let match: Bool
                switch spec.kind {
                case .char(let s): match = s == name
                case .space: match = name == "space"
                case .shift: match = name == "shift"
                case .delete: match = name == "delete"
                case .ret: match = name == "return"
                case .layer(.numbers): match = name == "123"
                case .layer(.letters): match = name == "abc"
                case .layer(.symbols): match = name == "#+="
                default: match = false
                }
                if match { return caps[r][c].frame }
            }
        }
        return nil
    }

    // MARK: Space bar as a trackpad

    private func cursorTimer(for id: ObjectIdentifier) -> Timer {
        Timer.scheduledTimer(withTimeInterval: 0.4, repeats: false) { [weak self] _ in
            self?.startCursor(for: id)
        }
    }

    private func startCursor(for id: ObjectIdentifier) {
        guard var t = tracked[id], spec(t)?.kind == .space, !t.dragging else { return }
        t.dragging = true
        t.anchorX = t.lastX
        tracked[id] = t
        setCursorMode(true)
        if haptics { feedback.impactOccurred(intensity: 0.6) }
    }

    /// While the cursor is being steered the keys go blank, as on the system keyboard.
    private func setCursorMode(_ on: Bool) {
        guard on != cursorMode else { return }
        cursorMode = on
        UIView.animate(withDuration: 0.12) {
            self.caps.flatMap { $0 }.forEach { $0.blank = on }
        }
    }

    #if DEBUG
    /// For the test page: a fixed aim (nil: none at all), so taps land exactly where it says.
    func debugSetAim(_ fixed: TouchBias?) {
        var none = TouchBias()
        none.left = .init(dx: 0, dy: 0, count: 1_000_000)
        none.right = none.left
        none.bottom = none.left
        bias = fixed ?? none
        aimFrozen = true
        pendingSample = nil
    }

    /// For the test page: where a key is drawn.
    func debugFrame(of name: String) -> CGRect? { keyFrame(of: name) }
    #endif

    // MARK: Long press for accents

    private func alternatesTimer(for id: ObjectIdentifier) -> Timer {
        Timer.scheduledTimer(withTimeInterval: 0.42, repeats: false) { [weak self] _ in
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
        t.alternatesAt = t.at
        t.choosing = false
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
        // Each repeat clicks and taps, as on the system keyboard.
        UIDevice.current.playInputClick()
        if haptics { feedback.impactOccurred(intensity: 0.7) }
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
    /// Hides the label while the space bar is steering the cursor.
    var blank = false {
        didSet {
            label.alpha = blank ? 0 : 1
            icon.alpha = blank ? 0 : 1
        }
    }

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
            let isLetter = s.count == 1 && s.first!.isLetter
            let shown = labels.shift == .off || labels.layer != .letters || !isLetter ? s : s.uppercased()
            displayText = shown
            label.text = shown
            // (".com" and "^_^" at Apple's smaller size for words on keys.)
            let size = isLetter ? GridMetrics.letterFont : (s.count > 2 ? 20 : GridMetrics.symbolFont)
            label.font = .systemFont(ofSize: size, weight: .regular)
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
            if target == .symbols {
                // Its #+= is much smaller and spaced out (measured: 7.7 pt tall, 23.7 pt wide).
                label.attributedText = NSAttributedString(string: "#+=", attributes: [
                    .font: UIFont.systemFont(ofSize: 11, weight: .medium), .kern: 1.3])
            }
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

    /// The dark-mode emoji key: the same grinning face, solid, with the eyes and mouth cut out.
    static let emojiGlyphSolid: UIImage = {
        let s: CGFloat = 19
        let image = UIGraphicsImageRenderer(size: CGSize(width: s, height: s)).image { context in
            let cg = context.cgContext
            UIColor.black.setFill()
            UIBezierPath(ovalIn: CGRect(x: 0.1, y: 0.1, width: s - 0.2, height: s - 0.2)).fill()
            let mouth = UIBezierPath()
            mouth.move(to: CGPoint(x: 3.0, y: 10.0))
            mouth.addQuadCurve(to: CGPoint(x: 15.8, y: 10.0), controlPoint: CGPoint(x: 9.4, y: 11.0))
            mouth.addCurve(to: CGPoint(x: 9.4, y: 15.9), controlPoint1: CGPoint(x: 15.4, y: 13.5), controlPoint2: CGPoint(x: 12.6, y: 15.9))
            mouth.addCurve(to: CGPoint(x: 3.0, y: 10.0), controlPoint1: CGPoint(x: 6.2, y: 15.9), controlPoint2: CGPoint(x: 3.4, y: 13.5))
            mouth.close()
            cg.saveGState()
            cg.setBlendMode(.clear)
            UIBezierPath(ovalIn: CGRect(x: 5.27, y: 6.15, width: 2.54, height: 2.54)).fill()
            UIBezierPath(ovalIn: CGRect(x: 10.98, y: 6.15, width: 2.54, height: 2.54)).fill()
            mouth.fill()
            cg.restoreGState()
            // The teeth: a curved band across the top of the mouth.
            let teeth = UIBezierPath()
            teeth.move(to: CGPoint(x: 4.3, y: 11.1))
            teeth.addQuadCurve(to: CGPoint(x: 14.5, y: 11.1), controlPoint: CGPoint(x: 9.4, y: 12.0))
            teeth.addLine(to: CGPoint(x: 14.0, y: 12.5))
            teeth.addQuadCurve(to: CGPoint(x: 4.8, y: 12.5), controlPoint: CGPoint(x: 9.4, y: 13.5))
            teeth.close()
            teeth.fill()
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
        // Apple's emoji key is an outlined face in light mode and a solid one in dark.
        if kind == .emoji { icon.image = dark ? Self.emojiGlyphSolid : Self.emojiGlyph }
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
    // Dark re-measured on iOS 27 (2026-12-10): Apple's keys are 68/255 on a 32/255 backdrop.
    static func letter(_ dark: Bool) -> UIColor { dark ? UIColor(red: 0.267, green: 0.267, blue: 0.267, alpha: 1) : .white }
    /// Pressed keys.
    static func function(_ dark: Bool) -> UIColor {
        dark ? UIColor(red: 0.19, green: 0.19, blue: 0.19, alpha: 1) : UIColor(red: 0.80, green: 0.81, blue: 0.84, alpha: 1)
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
        // Nothing is chosen until the finger slides: a slow press types the key itself.
        selectedIndex = nil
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

/// Hands the key grid every touch the moment it lands. A view's own touch methods get touches
/// near the screen's edges late (the system holds them back while it decides whether an edge
/// swipe is starting), which made q, a, p, shift, delete and 123 lag; gesture recognizers are
/// told at once. It never recognizes anything itself, so it can't block or be blocked.
final class TouchForwarder: UIGestureRecognizer {
    weak var keys: KeysView?
    /// On the keyboard's root view: finds the key grid itself, and takes only touches that the
    /// system gave to a view above the grid.
    var findKeys: (() -> KeysView?)?
    weak var keyboardRoot: UIView?
    private var source: KeysView.TouchSource { findKeys == nil ? .recognizer : .root }
    private var target: KeysView? { keys ?? findKeys?() }

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let keys = target else { return }
        if findKeys != nil { keys.noteBarTouches(touches) }
        keys.began(findKeys == nil ? touches : touches.filter { keys.shouldAdopt($0, keyboardRoot: keyboardRoot) }, from: source)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { target?.moved(touches, from: source) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { target?.ended(touches, from: source) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { target?.cancelled(touches, from: source) }
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// SwiftUI wrapper.
struct KeysGrid: UIViewRepresentable {
    let rows: [[KeySpec]]
    let labels: KeyLabels
    let events: KeyEvents
    var haptics = false
    var topInset: CGFloat = 0
    var statsURL: URL?
    weak var controller: UIInputViewController?
    var practice: ((KeysView, CGPoint, KeyKind) -> Void)?
    /// Told once the key grid exists (the practice page keeps hold of it).
    var onReady: ((KeysView) -> Void)?

    func makeUIView(context: Context) -> KeysView {
        let view = KeysView()
        view.inputController = controller
        if let onReady { DispatchQueue.main.async { onReady(view) } }
        return view
    }

    func updateUIView(_ view: KeysView, context: Context) {
        view.events = events
        view.haptics = haptics
        view.topInset = topInset
        view.statsURL = statsURL
        view.practice = practice
        view.inputController = controller
        view.update(rows: rows, labels: labels)
    }
}
