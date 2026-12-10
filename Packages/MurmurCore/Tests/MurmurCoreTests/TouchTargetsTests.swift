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
        // Nothing is corrected until there's enough to go on.
        for _ in 0..<30 { bias.learn(offset: CGSize(width: 3, height: 8), leftHalf: true, pitch: pitch) }
        XCTAssertEqual(bias.correction(leftHalf: true), .zero)
        for _ in 0..<300 { bias.learn(offset: CGSize(width: 3, height: 8), leftHalf: true, pitch: pitch) }
        let fix = bias.correction(leftHalf: true)
        XCTAssertEqual(fix.width, 3 * 0.75, accuracy: 0.05)
        XCTAssertEqual(fix.height, 6, accuracy: 0.05)          // 8 × 0.75, right at the limit
        // The other thumb is untouched.
        XCTAssertEqual(bias.correction(leftHalf: false), .zero)
        // Slips (a whole key off) teach nothing.
        var other = TouchBias()
        for _ in 0..<300 { other.learn(offset: CGSize(width: 35, height: 0), leftHalf: false, pitch: pitch) }
        XCTAssertEqual(other.correction(leftHalf: false), .zero)
        // The correction never passes its limit however large the miss.
        for _ in 0..<400 { other.learn(offset: CGSize(width: -25, height: 30), leftHalf: false, pitch: pitch) }
        XCTAssertEqual(other.correction(leftHalf: false).width, -TouchBias.limit.width)
        XCTAssertEqual(other.correction(leftHalf: false).height, TouchBias.limit.height)
        // And it survives a round trip through storage.
        let data = try! JSONEncoder().encode(bias)
        XCTAssertEqual(try! JSONDecoder().decode(TouchBias.self, from: data), bias)
    }

    func testTypingStatsAddUp() {
        var a = TypingStats()
        a.letters = 10
        a.deletedLetters = 2
        a.noteDelivery(ms: 4, edge: true, viaRecognizer: true)
        a.noteDelivery(ms: 120, edge: true, viaRecognizer: true)
        a.noteDelivery(ms: 3, edge: false, viaRecognizer: false)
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
