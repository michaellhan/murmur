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
