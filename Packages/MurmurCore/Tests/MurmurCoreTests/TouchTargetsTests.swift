import CoreGraphics
import XCTest
@testable import MurmurCore

final class TouchTargetsTests: XCTestCase {
    // Two keys 33.5 pt wide, 39.5 pt apart (the system keyboard's pitch on a 402-pt phone).
    let pitch = CGSize(width: 39.5, height: 54)
    var keys: [(letter: Character, frame: CGRect)] {
        [("q", CGRect(x: 0, y: 0, width: 33.5, height: 42)),
         ("u", CGRect(x: 39.5, y: 0, width: 33.5, height: 42))]
    }

    func testCentreAlwaysWins() {
        // Even with the strongest prior against it, the middle of a key types that key.
        let prior: [Character: Float] = ["q": -5, "u": 5]
        XCTAssertEqual(TouchTargets.choose(CGPoint(x: 16.75, y: 21), keys: keys, prior: prior, pitch: pitch), 0)
        // And a fifth of the way in from the edge.
        XCTAssertEqual(TouchTargets.choose(CGPoint(x: 33.5 - 33.5 * 0.4, y: 21), keys: keys, prior: prior, pitch: pitch), 0)
    }

    func testEdgeGoesToLikelierLetter() {
        let edge = CGPoint(x: 34, y: 21)   // just right of q's frame, in the gap
        XCTAssertEqual(TouchTargets.choose(edge, keys: keys, prior: [:], pitch: pitch), 0)
        XCTAssertEqual(TouchTargets.choose(edge, keys: keys, prior: ["u": 2, "q": -2], pitch: pitch), 1)
        let inside = CGPoint(x: 31, y: 21)  // inside q, near its edge
        XCTAssertEqual(TouchTargets.choose(inside, keys: keys, prior: ["u": 2, "q": -2], pitch: pitch), 1)
    }

    func testInsideAKeyNeverGoesToAnotherRow() {
        // j over n, a row apart; a tap just inside j's bottom edge stays j whatever the prior.
        let rows: [(letter: Character, frame: CGRect)] = [
            ("j", CGRect(x: 0, y: 0, width: 33.5, height: 42)),
            ("n", CGRect(x: 0, y: 54, width: 33.5, height: 42)),
        ]
        let prior: [Character: Float] = ["j": -5, "n": 5]
        XCTAssertEqual(TouchTargets.choose(CGPoint(x: 16.75, y: 40.5), keys: rows, prior: prior, pitch: pitch), 0)
        // In the gap between them the likelier letter wins.
        XCTAssertEqual(TouchTargets.choose(CGPoint(x: 16.75, y: 45), keys: rows, prior: prior, pitch: pitch), 1)
        XCTAssertEqual(TouchTargets.choose(CGPoint(x: 16.75, y: 45), keys: rows, prior: [:], pitch: pitch), 0)
    }

    func testSpaceEdgeShiftStaysSmall() {
        XCTAssertEqual(TouchTargets.spaceEdgeShift(bias: 0), 0)
        XCTAssertEqual(TouchTargets.spaceEdgeShift(bias: 9), 5)
        XCTAssertEqual(TouchTargets.spaceEdgeShift(bias: -9), -5)
        XCTAssertGreaterThan(TouchTargets.slideThreshold(pitch: 39.5), 8)
    }

    func testSpaceBias() {
        XCTAssertLessThan(TouchTargets.spaceBias(word: "", isWord: false, canContinue: false), 0)
        XCTAssertLessThan(TouchTargets.spaceBias(word: "hel", isWord: false, canContinue: true), 0)
        XCTAssertGreaterThan(TouchTargets.spaceBias(word: "hello", isWord: true, canContinue: false), 0.5)
        XCTAssertGreaterThan(TouchTargets.spaceBias(word: "the", isWord: true, canContinue: true), 0)
        // A stray letter the checker happens to accept isn't a finished word.
        XCTAssertLessThan(TouchTargets.spaceBias(word: "b", isWord: true, canContinue: true), 0)
        XCTAssertGreaterThan(TouchTargets.spaceBias(word: "I", isWord: true, canContinue: true), 0)
        XCTAssertEqual(TouchTargets.spaceBias(word: "sesh", isWord: false, canContinue: false), 0)
    }

    func testTouchBiasLearnsASteadyMiss() {
        var bias = TouchBias()
        // Before anything is learned, taps are taken to land a little low.
        XCTAssertEqual(bias.correction(leftHalf: true).height, 3.5, accuracy: 0.01)
        XCTAssertEqual(bias.correction(leftHalf: true).width, 0, accuracy: 0.01)
        XCTAssertEqual(bias.bottomDrop, 3.5, accuracy: 0.01)
        // A few dozen taps are enough to correct nearly all of a steady miss.
        for _ in 0..<60 { bias.learn(offset: CGSize(width: 3, height: 8), leftHalf: true, pitch: pitch) }
        XCTAssertEqual(bias.correction(leftHalf: true).height, 7.25, accuracy: 0.05)
        for _ in 0..<300 { bias.learn(offset: CGSize(width: 3, height: 8), leftHalf: true, pitch: pitch) }
        let fix = bias.correction(leftHalf: true)
        XCTAssertEqual(fix.width, 3, accuracy: 0.15)
        XCTAssertEqual(fix.height, 8, accuracy: 0.2)
        // The other thumb and the space bar are untouched.
        XCTAssertEqual(bias.correction(leftHalf: false).height, 3.5, accuracy: 0.01)
        XCTAssertEqual(bias.bottomDrop, 3.5, accuracy: 0.01)
        // Taps that land a whole key off teach nothing: they were meant for the next key.
        var other = TouchBias()
        for _ in 0..<300 { other.learn(offset: CGSize(width: 35, height: 0), leftHalf: false, pitch: pitch) }
        for _ in 0..<300 { other.learn(offset: CGSize(width: 0, height: -40), leftHalf: false, pitch: pitch) }
        XCTAssertEqual(other.right.count, 0)
        // A large miss is followed step by step, and never corrected past the limit.
        for step in 1...40 {
            for _ in 0..<40 {
                other.learn(offset: CGSize(width: -Double(step), height: Double(step)), leftHalf: false, pitch: pitch)
            }
        }
        XCTAssertEqual(other.correction(leftHalf: false).width, -TouchBias.halfLimit.width)
        XCTAssertEqual(other.correction(leftHalf: false).height, TouchBias.halfLimit.height)
        // The space bar keeps its own height.
        for _ in 0..<200 { bias.learnBottom(dy: -6, pitch: pitch) }
        XCTAssertEqual(bias.bottomDrop, -6, accuracy: 0.6)
        // It survives a round trip through storage, and reads what older versions stored.
        let data = try! JSONEncoder().encode(bias)
        XCTAssertEqual(try! JSONDecoder().decode(TouchBias.self, from: data), bias)
        let old = #"{"left":{"count":99,"dx":0.79,"dy":6.32},"right":{"count":99,"dx":-3.26,"dy":3.12}}"#
        let stored = try! JSONDecoder().decode(TouchBias.self, from: Data(old.utf8))
        XCTAssertEqual(stored.correction(leftHalf: true).height, 6.0, accuracy: 0.1)
        XCTAssertEqual(stored.correction(leftHalf: false).width, -2.9, accuracy: 0.1)
    }

    func testTouchBiasLearnsEachKey() {
        let pitch = CGSize(width: 39, height: 54)
        let q = CGPoint(x: 23, y: 30), w = CGPoint(x: 62, y: 30), z = CGPoint(x: 82, y: 138)
        let letters: [(letter: Character, centre: CGPoint)] = [("q", q), ("w", w), ("z", z)]
        // With nothing learned per key, it is the thumb's correction alone.
        XCTAssertEqual(TouchBias().correction(at: q, letters: letters, midX: 201, pitch: pitch),
                       TouchBias().correction(leftHalf: true))
        // The top row hit low and the bottom row hit high: each gets its own correction, which
        // one average for the thumb can't give.
        var bias = TouchBias()
        // Practice teaches how far across; real typing how far down (see `TouchBias.Side.vcount`).
        for _ in 0..<30 {
            bias.train(letter: "q", offset: CGSize(width: 0, height: 9), leftHalf: true)
            bias.train(letter: "w", offset: CGSize(width: 0, height: 9), leftHalf: true)
            bias.train(letter: "z", offset: CGSize(width: -4, height: -7), leftHalf: true)
        }
        XCTAssertEqual(bias.practised, 90)
        XCTAssertEqual(bias.keys["q"]?.vcount, 0)
        let untaught = bias.correction(letter: "q", centre: q, midX: 201, pitch: 39).height
        XCTAssertEqual(untaught, bias.correction(atX: q.x, midX: 201, pitch: 39).height, accuracy: 0.01)
        for _ in 0..<30 {
            for (letter, dy) in [("q", 9.0), ("w", 9.0), ("z", -7.0)] as [(Character, Double)] {
                bias.learn(offset: CGSize(width: letter == "z" ? -4 : 0, height: dy), leftHalf: true, pitch: pitch,
                           letter: letter, applied: bias.correction(letter: letter, centre: letter == "z" ? z : q,
                                                                      midX: 201, pitch: 39))
            }
        }
        let top = bias.correction(at: CGPoint(x: q.x, y: q.y + 9), letters: letters, midX: 201, pitch: pitch)
        XCTAssertEqual(top.height, 9, accuracy: 1.2)
        let low = bias.correction(at: CGPoint(x: z.x - 4, y: z.y - 7), letters: letters, midX: 201, pitch: pitch)
        XCTAssertEqual(low.height, -7, accuracy: 1.5)
        XCTAssertEqual(low.width, -4, accuracy: 1.2)
        XCTAssertEqual(bias.correction(letter: "z", centre: z, midX: 201, pitch: 39).height, low.height, accuracy: 0.3)
        // A tap far from every letter (on the space bar) takes the nearest key's.
        let far = bias.correction(at: CGPoint(x: 200, y: 200), letters: letters, midX: 201, pitch: pitch)
        XCTAssertEqual(far.height, low.height, accuracy: 4)
        // A key whose taps land most of a key away is corrected in full, up to about half a key.
        let p = CGPoint(x: 379, y: 30)
        for _ in 0..<40 { bias.train(letter: "p", offset: CGSize(width: -19, height: 16), leftHalf: false) }
        for _ in 0..<40 {
            bias.learn(offset: CGSize(width: -19, height: 16), leftHalf: false, pitch: pitch, letter: "p",
                       applied: bias.correction(letter: "p", centre: p, midX: 201, pitch: 39))
        }
        let wide = bias.correction(letter: "p", centre: p, midX: 201, pitch: 39)
        XCTAssertEqual(wide.width, -18.5, accuracy: 0.6)
        XCTAssertEqual(wide.height, 16, accuracy: 0.6)
        // Everyday typing keeps each key's average too, and it survives storage.
        bias.learn(offset: CGSize(width: 0, height: 9), leftHalf: true, pitch: pitch, letter: "e",
                   applied: CGSize(width: 0, height: 5))
        XCTAssertEqual(bias.keys["e"]?.count, 1)
        let data = try! JSONEncoder().encode(bias)
        XCTAssertEqual(try! JSONDecoder().decode(TouchBias.self, from: data), bias)
    }

    func testOlderAimForgetsPracticeHeights() {
        // Stored before practice and real typing were told apart (the phone's, 2026-12-11).
        let old = #"{"left":{"count":400,"dx":2.7,"dy":3.8},"right":{"count":400,"dx":-0.9,"dy":3.9},"#
            + #""bottom":{"count":396,"dx":0,"dy":-10.3},"practised":1057,"#
            + #""keys":{"g":{"count":56,"dx":-8.9,"dy":15.2},"p":{"count":44,"dx":-19.2,"dy":11.5}}}"#
        let bias = try! JSONDecoder().decode(TouchBias.self, from: Data(old.utf8))
        let g = CGPoint(x: 179, y: 84)
        let c = bias.correction(letter: "g", centre: g, midX: 201, pitch: 39)
        // Across, g keeps what practice taught; down, only the thumb's own 3.8 pt.
        XCTAssertLessThan(c.width, -7)
        XCTAssertEqual(c.height, bias.correction(atX: g.x, midX: 201, pitch: 39).height, accuracy: 0.01)
        XCTAssertEqual(bias.correction(leftHalf: true).height, 3.8, accuracy: 0.6)
        // The space bar keeps a little of its height, and real typing takes over fast.
        XCTAssertEqual(bias.bottom.vcount, 8)
        var b = bias
        for _ in 0..<20 { b.learnBottom(dy: -6, pitch: CGSize(width: 39, height: 54)) }
        XCTAssertEqual(b.bottomDrop, -4, accuracy: 1)
    }

    func testTypingStatsFromAnOlderBuildKeepTheirTotals() throws {
        let old = #"{"letters": 411, "spaces": 61, "deletes": 190, "since": "2026-12-10T18:27:45Z"}"#
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let stats = try decoder.decode(TypingStats.self, from: Data(old.utf8))
        XCTAssertEqual(stats.letters, 411)
        XCTAssertEqual(stats.deletes, 190)
        XCTAssertNotNil(stats.since)
        XCTAssertEqual(stats.cancelled, 0)
        XCTAssertEqual(stats.cells.count, 8)
        XCTAssertEqual(stats.across.count, 45)
    }

    func testTypingStatsAddUp() {
        var a = TypingStats()
        a.letters = 10
        a.deletedLetters = 2
        a.noteDelivery(ms: 4, edge: true, viaRecognizer: true)
        a.noteDelivery(ms: 120, edge: true, viaRecognizer: true)
        a.noteDelivery(ms: 3, edge: false, viaRecognizer: false)
        a.noteTap(cell: TypingStats.cell(row: 2, rightHalf: true), dx: 1, dy: 4)
        a.noteDeleted(cell: TypingStats.cell(row: 2, rightHalf: true))
        var total = TypingStats()
        total.add(a)
        total.add(a)
        XCTAssertEqual(total.letters, 20)
        XCTAssertEqual(total.deletedLetters, 4)
        XCTAssertEqual(total.edge.count, 4)
        XCTAssertEqual(total.edge.late, 2)
        XCTAssertEqual(total.edge.maxMs, 120)
        XCTAssertEqual(total.middle.count, 2)
        XCTAssertEqual(total.viaRecognizer, 4)
        XCTAssertEqual(total.viaView, 2)
        XCTAssertEqual(total.cells[5].count, 2)
        XCTAssertEqual(total.cells[5].deleted, 2)
        XCTAssertEqual(total.cells[5].sumDy2, 32)
        let data = try! JSONEncoder().encode(total)
        XCTAssertEqual(try! JSONDecoder().decode(TypingStats.self, from: data), total)
    }

    func testEnglishPrior() {
        let prior = TouchTargets.english(prefix: "th", completions: ["the", "that", "this", "they", "there", "then"])
        XCTAssertGreaterThan(prior["e"]!, prior["r"]!)
        XCTAssertGreaterThan(prior["a"]!, 0)
        XCTAssertLessThan(prior["z"]!, 0)
        let start = TouchTargets.english(prefix: "", completions: [])
        XCTAssertGreaterThan(start["t"]!, start["z"]!)
        XCTAssertTrue(TouchTargets.english(prefix: "xq", completions: []).isEmpty)
    }

    func testPinyinPrior() {
        let dict = PinyinDictionary(tsv: """
        zhong guo\t中国\t100
        zhang\t张\t40
        ni hao\t你好\t80
        wo\t我\t200
        shi\t是\t150
        """)
        let afterZh = dict.nextLetterPrior(after: "zh")
        XCTAssertGreaterThan(afterZh["o"]!, afterZh["e"]!)
        XCTAssertGreaterThan(afterZh["a"]!, afterZh["q"]!)
        // "zhong" is whole: a new syllable may start, or it may go on (no syllable does here).
        let afterZhong = dict.nextLetterPrior(after: "zhong")
        XCTAssertGreaterThan(afterZhong["w"]!, afterZhong["q"]!)
        XCTAssertFalse(dict.nextLetterPrior(after: "").isEmpty)
    }
}
