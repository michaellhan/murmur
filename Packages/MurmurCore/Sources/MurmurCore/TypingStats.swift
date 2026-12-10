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
    /// Touches heard through the gesture recognizer, and through the view's own touch methods.
    public var viaRecognizer = 0
    public var viaView = 0
    /// The learned thumb offsets at the time of the last save.
    public var aim = TouchBias()

    public init() {}

    public mutating func noteDelivery(ms: Double, edge isEdge: Bool, viaRecognizer recognizer: Bool) {
        if isEdge { edge.note(ms) } else { middle.note(ms) }
        if recognizer { viaRecognizer += 1 } else { viaView += 1 }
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
        middle.add(other.middle)
        viaRecognizer += other.viaRecognizer
        viaView += other.viaView
    }
}
