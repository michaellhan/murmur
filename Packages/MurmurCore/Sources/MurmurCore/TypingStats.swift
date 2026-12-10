import Foundation

/// Counts of how typing on the keyboard is going, kept on the phone (in the app's shared folder)
/// so a problem that only shows with real fingers can be measured afterwards. Numbers only:
/// nothing that was typed is recorded.
public struct TypingStats: Codable, Equatable, Sendable {
    /// How long touches took to reach the keyboard after the finger came down.
    public struct Delivery: Codable, Equatable, Sendable {
        public var count = 0
        public var totalMs = 0.0
        public var maxMs = 0.0
        /// Touches that arrived more than 50 ms late (a lag a person can feel).
        public var late = 0

        public init() {}

        mutating func note(_ ms: Double) {
            count += 1
            totalMs += ms
            maxMs = max(maxMs, ms)
            if ms > 50 { late += 1 }
        }

        mutating func add(_ other: Delivery) {
            count += other.count
            totalMs += other.totalMs
            maxMs = max(maxMs, other.maxMs)
            late += other.late
        }
    }

    /// Taps by where they were on the keyboard: how many, how many were deleted straight
    /// after, and how far below the middle of their key they landed (sum and sum of squares, pt).
    public struct Cell: Codable, Equatable, Sendable {
        public var count = 0
        public var deleted = 0
        public var sumDy = 0.0
        public var sumDy2 = 0.0
        public var sumDx = 0.0
        public var sumDx2 = 0.0

        public init() {}

        mutating func add(_ other: Cell) {
            count += other.count
            deleted += other.deleted
            sumDy += other.sumDy
            sumDy2 += other.sumDy2
            sumDx += other.sumDx
            sumDx2 += other.sumDx2
        }
    }
    /// Eight cells: the three letter rows then the space bar, each split left half / right half
    /// (`row * 2 + (rightHalf ? 1 : 0)`).
    public var cells = [Cell](repeating: Cell(), count: 8)

    public static func cell(row: Int, rightHalf: Bool) -> Int { min(3, max(0, row)) * 2 + (rightHalf ? 1 : 0) }

    public mutating func noteTap(cell: Int, dx: Double, dy: Double) {
        guard cells.indices.contains(cell) else { return }
        cells[cell].count += 1
        cells[cell].sumDx += dx
        cells[cell].sumDx2 += dx * dx
        cells[cell].sumDy += dy
        cells[cell].sumDy2 += dy * dy
    }

    public mutating func noteDeleted(cell: Int) {
        guard cells.indices.contains(cell) else { return }
        cells[cell].deleted += 1
    }

    public var since: Date?
    public var letters = 0
    public var spaces = 0
    /// Presses of delete (a held delete counts once).
    public var deletes = 0
    /// Deletes pressed straight after a letter, or after a space: roughly, slips.
    public var deletedLetters = 0
    public var deletedSpaces = 0
    /// Letters where a tap near an edge went to the likelier neighbour, and how many of those
    /// were deleted straight away (the lean was wrong).
    public var leaned = 0
    public var leanedDeleted = 0
    /// Taps that drifted over an edge before lifting but kept the key they landed on, and how
    /// many of those were deleted straight away.
    public var drifted = 0
    public var driftedDeleted = 0
    /// Space taps where the thumb slid more than 12 pt (once dropped as a cursor drag).
    public var slidSpaces = 0
    /// Touches within 24 pt of the screen's left or right edge, and the rest.
    public var edge = Delivery()
    public var middle = Delivery()
    /// Touches heard through the key grid's gesture recognizer, through the one on the
    /// keyboard's root view, and through the view's own touch methods.
    public var viaRecognizer = 0
    public var viaRoot = 0
    public var viaView = 0
    /// The same, for touches within 24 pt of the screen's edge only.
    public var edgeViaRecognizer = 0
    public var edgeViaRoot = 0
    public var edgeViaView = 0
    /// Where touches came down across the keyboard: counts per 10 pt of width from the left
    /// edge. Shows whether touches right at the screen's edges arrive at all.
    public var across = [Int](repeating: 0, count: 45)
    /// The learned thumb offsets at the time of the last save.
    public var aim = TouchBias()

    public init() {}

    public mutating func noteDelivery(ms: Double, edge isEdge: Bool, viaRecognizer recognizer: Bool) {
        noteDelivery(ms: ms, edge: isEdge, source: recognizer ? 0 : 2)
    }

    /// `source`: 0 the key grid's recognizer, 1 the root view's, 2 the view's own touch methods.
    public mutating func noteDelivery(ms: Double, edge isEdge: Bool, source: Int, x: Double? = nil) {
        if let x { across[min(across.count - 1, max(0, Int(x / 10)))] += 1 }
        if isEdge { edge.note(ms) } else { middle.note(ms) }
        switch source {
        case 0: viaRecognizer += 1; if isEdge { edgeViaRecognizer += 1 }
        case 1: viaRoot += 1; if isEdge { edgeViaRoot += 1 }
        default: viaView += 1; if isEdge { edgeViaView += 1 }
        }
    }

    /// Adds another stretch of typing to these totals (`since` and `aim` are left alone).
    public mutating func add(_ other: TypingStats) {
        letters += other.letters
        spaces += other.spaces
        deletes += other.deletes
        deletedLetters += other.deletedLetters
        deletedSpaces += other.deletedSpaces
        leaned += other.leaned
        leanedDeleted += other.leanedDeleted
        drifted += other.drifted
        driftedDeleted += other.driftedDeleted
        slidSpaces += other.slidSpaces
        edge.add(other.edge)
        if across.count == other.across.count { for i in across.indices { across[i] += other.across[i] } }
        middle.add(other.middle)
        viaRecognizer += other.viaRecognizer
        viaView += other.viaView
        viaRoot += other.viaRoot
        edgeViaRecognizer += other.edgeViaRecognizer
        edgeViaRoot += other.edgeViaRoot
        edgeViaView += other.edgeViaView
        for i in cells.indices where i < other.cells.count { cells[i].add(other.cells[i]) }
    }
}
