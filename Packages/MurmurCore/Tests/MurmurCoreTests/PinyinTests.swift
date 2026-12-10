import XCTest
@testable import MurmurCore

final class PinyinTests: XCTestCase {
    /// The real bundled dictionary, read from the repo.
    static let dict: PinyinDictionary = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Keyboard/Resources/pinyin.tsv")
        return try! PinyinDictionary(contentsOf: url)
    }()

    /// The dictionary with the bundled word-pair model, as the keyboard runs it.
    static let withModel: PinyinDictionary = {
        let res = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Keyboard/Resources")
        let model = try! PinyinLanguageModel(contentsOf: res.appendingPathComponent("pinyin-lm.bin"))
        return try! PinyinDictionary(contentsOf: res.appendingPathComponent("pinyin.tsv"), model: model)
    }()

    private func lm(_ input: String, _ n: Int = 1, context: String = "") -> [String] {
        Array(Self.withModel.candidates(for: input, context: context).prefix(n).map(\.text))
    }

    func testModelPhrases() {
        let first: [(String, String)] = [
            ("wysjl", "我要睡觉了"), ("woysjl", "我要睡觉了"), ("woyaoshuijiaole", "我要睡觉了"),
            ("nhm", "你好吗"), ("wzdl", "我知道了"), ("nzgsm", "你在干什么"), ("wbzd", "我不知道"),
            ("xxn", "谢谢你"), ("dbq", "对不起"), ("wxhn", "我喜欢你"), ("tbl", "太棒了"), ("wll", "我来了"),
            ("zmyl", "怎么样了"), ("mgxd", "没关系的"), ("hd", "好的"), ("wzzl", "我在这里"),
            ("wmmtjqcfb", "我们明天就去吃饭吧"),
            ("jintiantianqihenhao", "今天天气很好"), ("woaini", "我爱你"), ("nihaoma", "你好吗"),
            ("wojuedezhegebucuo", "我觉得这个不错"), ("xianzaijidianle", "现在几点了"),
            ("tamenzaiganshenme", "他们在干什么"), ("woxiangchifan", "我想吃饭"), ("dajiahao", "大家好"),
            ("meiguanxi", "没关系"), ("xiexieni", "谢谢你"), ("wohenxiangni", "我很想你"),
        ]
        for (input, want) in first {
            XCTAssertEqual(lm(input).first, want, "\(input): \(lm(input, 3))")
        }
        for (input, want) in [("zgr", "中国人"), ("hhxx", "好好学习"), ("nqnl", "你去哪了")] {
            XCTAssertTrue(lm(input, 3).contains(want), "\(input): \(lm(input, 3))")
        }
    }

    func testLearnedPhraseComesFirst() {
        let d = Self.dict
        let picked = d.candidates(for: "wysjl").first { $0.isPhrase }
        XCTAssertNotNil(picked)
        XCTAssertFalse(d.candidates(for: "ni").first!.isPhrase)
        d.learnedPhrases = [PinyinDictionary.phraseKey("WYSJL"): "我要睡觉了"]
        XCTAssertEqual(top("wysjl"), ["我要睡觉了"])
        XCTAssertTrue(d.candidates(for: "wysjl").first!.isPhrase)
        d.learnedPhrases = [:]
    }

    func testModelUsesTextBefore() {
        XCTAssertEqual(lm("shi", context: "我"), ["是"])
        XCTAssertEqual(lm("ma", context: "你好"), ["吗"])
        XCTAssertEqual(lm("le", context: "吃饭"), ["了"])
        // Typing in an empty field, or after punctuation or English, starts a sentence.
        XCTAssertEqual(lm("wysjl", context: "OK. "), ["我要睡觉了"])
    }

    private func top(_ input: String, _ n: Int = 1) -> [String] {
        Array(Self.dict.candidates(for: input).prefix(n).map(\.text))
    }

    func testLoads() {
        XCTAssertGreaterThan(Self.dict.count, 50_000)
    }

    func testCommonWords() {
        XCTAssertEqual(top("nihao"), ["你好"])
        XCTAssertEqual(top("zhongguo"), ["中国"])
        XCTAssertEqual(top("ni"), ["你"])
        XCTAssertEqual(top("wo"), ["我"])
        XCTAssertEqual(top("nv"), ["女"])
    }

    func testSentence() {
        XCTAssertEqual(top("jintiantianqihenhao"), ["今天天气很好"])
        XCTAssertEqual(top("woaini"), ["我爱你"])
    }

    func testUnfinishedLastSyllable() {
        XCTAssertEqual(top("zhongg"), ["中国"])
        XCTAssertTrue(top("nih", 3).contains("你好"))
    }

    func testInitialsOnly() {
        XCTAssertTrue(top("zg", 5).contains("中国"), "\(top("zg", 5))")
    }

    func testInitialsSentence() {
        XCTAssertEqual(top("nhm"), ["你好吗"])
        XCTAssertEqual(top("dbq"), ["对不起"])
        XCTAssertEqual(top("hhxx"), ["好好学习"])
        XCTAssertEqual(top("zmyl"), ["怎么样了"])
        XCTAssertEqual(top("wxhn"), ["我喜欢你"])
        // Close calls: among the first three.
        for (input, want) in [("wzdl", "我知道了"), ("wbzd", "我不知道"), ("xxn", "谢谢你"), ("tbl", "太棒了")] {
            XCTAssertTrue(top(input, 3).contains(want), "\(input): \(top(input, 3))")
        }
        // Initials only make up whole-input guesses; full spellings still win when typed.
        XCTAssertEqual(top("nihaoma"), ["你好吗"])
        XCTAssertEqual(top("woxiangchifan"), ["我想吃饭"])
    }

    func testInitialsSpeed() {
        let start = Date()
        for input in ["wysjl", "jttqhh", "wmmtjqcfb", "jintiantianqihenhaowomenqupashanba"] {
            _ = Self.dict.candidates(for: input)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }

    func testApostropheBreak() {
        XCTAssertEqual(top("xi'an"), ["西安"])
        XCTAssertTrue(top("xian", 5).contains("先"))
    }

    func testPartialCoverageComesAfterWhole() {
        let c = Self.dict.candidates(for: "nihao")
        XCTAssertEqual(c.first?.consumed, 5)
        XCTAssertTrue(c.contains { $0.text == "你" && $0.consumed == 2 })
        // Coverage never goes back up after the whole-input block.
        let tail = c.drop { $0.consumed == 5 }
        XCTAssertEqual(tail.map(\.consumed), tail.map(\.consumed).sorted(by: >))
    }

    func testSegmented() {
        XCTAssertEqual(Self.dict.segmented("nihaoma"), "ni hao ma")
        XCTAssertEqual(Self.dict.segmented("zhongg"), "zhong g")
        XCTAssertEqual(Self.dict.segmented("xi'an"), "xi an")
    }

    func testBoostPromotesPickedWord() {
        let d = Self.dict
        let before = d.candidates(for: "shi").map(\.text)
        let target = before[3]
        d.boost = [target: 20]
        XCTAssertEqual(d.candidates(for: "shi").first?.text, target)
        d.boost = [:]
    }

    func testComposerPicksInSteps() {
        var c = PinyinComposer()
        "nihao".forEach { c.type($0) }
        XCTAssertNil(c.choose(PinyinCandidate(text: "你", consumed: 2)))
        XCTAssertEqual(c.pending, "hao")
        XCTAssertEqual(c.choose(PinyinCandidate(text: "好", consumed: 3)), "你好")
        XCTAssertFalse(c.isComposing)
    }

    func testComposerBackspaceUndoesPick() {
        var c = PinyinComposer()
        "nihao".forEach { c.type($0) }
        _ = c.choose(PinyinCandidate(text: "你", consumed: 2))
        "".forEach { _ in }
        c.backspace(); c.backspace(); c.backspace()
        XCTAssertEqual(c.pending, "")
        c.backspace()
        XCTAssertEqual(c.pending, "ni")
        XCTAssertTrue(c.picked.isEmpty)
    }

    func testComposerCommitRaw() {
        var c = PinyinComposer()
        "xi'an".forEach { c.type($0) }
        XCTAssertEqual(c.commitRaw(), "xian")
    }

    func testSpeed() {
        let start = Date()
        for input in ["jintiantianqihenhao", "zhonghuarenmingongheguo", "zgrmyh", "shi", "w"] {
            _ = Self.dict.candidates(for: input)
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
    }
}
