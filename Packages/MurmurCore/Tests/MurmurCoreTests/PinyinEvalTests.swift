import XCTest
@testable import MurmurCore

/// Held-out accuracy of whole-sentence guesses. Runs only when PINYIN_EVAL names a file of
/// "full pinyin<TAB>initials<TAB>hanzi" lines; PINYIN_LMS lists models to compare ("none" = no model).
final class PinyinEvalTests: XCTestCase {
    func testHeldOutAccuracy() throws {
        let env = ProcessInfo.processInfo.environment
        guard let evalPath = env["PINYIN_EVAL"] else { throw XCTSkip("set PINYIN_EVAL") }
        let tsv = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Keyboard/Resources/pinyin.tsv")
        let rows = try String(contentsOfFile: evalPath, encoding: .utf8)
            .split(separator: "\n").map { $0.split(separator: "\t").map(String.init) }
        for lm in (env["PINYIN_LMS"] ?? "none").split(separator: ",").map(String.init) {
            let model = lm == "none" ? nil : try PinyinLanguageModel(contentsOf: URL(fileURLWithPath: lm))
            let dict = try PinyinDictionary(contentsOf: tsv, model: model)
            var full1 = 0, full3 = 0, ini1 = 0, ini3 = 0
            let start = Date()
            for r in rows {
                let f = dict.candidates(for: r[0], context: "").prefix(3).map(\.text)
                let i = dict.candidates(for: r[1], context: "").prefix(3).map(\.text)
                if f.first == r[2] { full1 += 1 }; if f.contains(r[2]) { full3 += 1 }
                if i.first == r[2] { ini1 += 1 }; if i.contains(r[2]) { ini3 += 1 }
            }
            let ms = Date().timeIntervalSince(start) * 1000 / Double(rows.count * 2)
            print(String(format: "EVAL %@: full top1 %d top3 %d | initials top1 %d top3 %d | of %d | %.1f ms/query",
                         (lm as NSString).lastPathComponent, full1, full3, ini1, ini3, rows.count, ms))
        }
    }
}
