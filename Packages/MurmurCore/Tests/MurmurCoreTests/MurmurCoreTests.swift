import XCTest
@testable import MurmurCore

final class TextJoinTests: XCTestCase {
    func testLatinGetsSpace() {
        XCTAssertEqual(TextJoin.join("Hello there", " how are you"), "Hello there how are you")
    }

    func testCJKNoSpace() {
        XCTAssertEqual(TextJoin.join("你好", "我很好"), "你好我很好")
        XCTAssertEqual(TextJoin.join("我用", "iPhone"), "我用iPhone")
    }

    func testPunctuationAttaches() {
        XCTAssertEqual(TextJoin.join("Hello", ", world"), "Hello, world")
        XCTAssertEqual(TextJoin.join("你好", "。"), "你好。")
    }

    func testEmptyParts() {
        XCTAssertEqual(TextJoin.join(["", " a ", "", "b"]), "a b")
    }
}

final class TextInsertionTests: XCTestCase {
    func testEmptyFieldKeepsCapital() {
        XCTAssertEqual(TextInsertion.prepare("Hello there.", before: nil), "Hello there.")
        XCTAssertEqual(TextInsertion.prepare("Hello there.", before: ""), "Hello there.")
    }

    func testAddsSpaceAfterSentence() {
        XCTAssertEqual(TextInsertion.prepare("See you soon.", before: "Okay."), " See you soon.")
    }

    func testNoDoubleSpace() {
        XCTAssertEqual(TextInsertion.prepare("See you soon.", before: "Okay. "), "See you soon.")
    }

    func testMidSentenceLowercases() {
        XCTAssertEqual(TextInsertion.prepare("Tomorrow works.", before: "I think"), " tomorrow works.")
        XCTAssertEqual(TextInsertion.prepare("Tomorrow works.", before: "Sure, "), "tomorrow works.")
    }

    func testMidSentenceKeepsIAndProperNouns() {
        XCTAssertEqual(TextInsertion.prepare("I can.", before: "yes"), " I can.")
        XCTAssertEqual(TextInsertion.prepare("I'm in.", before: "ok"), " I'm in.")
        XCTAssertEqual(TextInsertion.prepare("NASA did it.", before: "so"), " NASA did it.")
        XCTAssertEqual(TextInsertion.prepare("iPhone is here.", before: "my"), " iPhone is here.")
    }

    func testChineseNoSpace() {
        XCTAssertEqual(TextInsertion.prepare("明天见。", before: "好的"), "明天见。")
        XCTAssertEqual(TextInsertion.prepare("Okay.", before: "好的。"), "Okay.")
    }

    func testAfterOpeningBracketNoSpace() {
        XCTAssertEqual(TextInsertion.prepare("maybe", before: "("), "maybe")
    }

    func testWhitespaceOnlyInput() {
        XCTAssertEqual(TextInsertion.prepare("   ", before: "hi"), "")
    }
}

final class StreamingConfirmerTests: XCTestCase {
    func testKeepsNewestSegmentOpen() {
        var c = StreamingConfirmer()
        c.update(with: [TranscriptSegment(start: 0, end: 1.5, text: " Hello there.")], windowSamples: 32_000)
        XCTAssertEqual(c.confirmedText, "")
        XCTAssertEqual(c.confirmedSamples, 0)
        XCTAssertEqual(c.currentText, "Hello there.")
    }

    func testConfirmsOnlyWhenTwoPassesAgree() {
        var c = StreamingConfirmer()
        let first: [TranscriptSegment] = [
            .init(start: 0, end: 2.0, text: " Hello there."),
            .init(start: 2.0, end: 3.0, text: " How are"),
        ]
        c.update(with: first, windowSamples: 64_000)  // 4 s window
        XCTAssertEqual(c.confirmedText, "", "a single pass never confirms")
        XCTAssertEqual(c.currentText, "Hello there. How are")

        c.update(with: [
            .init(start: 0, end: 2.1, text: " Hello, there!"),
            .init(start: 2.1, end: 3.6, text: " How are you?"),
            .init(start: 3.6, end: 4.2, text: " Good"),
        ], windowSamples: 72_000)
        XCTAssertEqual(c.confirmedText, "Hello, there!")
        XCTAssertEqual(c.confirmedSamples, 33_600)
        XCTAssertEqual(c.currentText, "Hello, there! How are you? Good")

        // Times now relative to 2.1 s. "How are you?" agrees with the re-based previous pass.
        c.update(with: [
            .init(start: 0, end: 1.5, text: " How are you?"),
            .init(start: 1.5, end: 2.5, text: " Good, thanks."),
        ], windowSamples: 64_000)
        XCTAssertEqual(c.confirmedText, "Hello, there! How are you?")
        XCTAssertEqual(c.confirmedSamples, 33_600 + 24_000)

        let final = c.finish(with: [.init(start: 0, end: 1.2, text: " Good, thanks.")])
        XCTAssertEqual(final, "Hello, there! How are you? Good, thanks.")
    }

    func testDisagreementOrRecentSegmentsStayOpen() {
        var c = StreamingConfirmer()
        // Early garbage, then corrected: nothing is frozen.
        c.update(with: [.init(start: 0, end: 1.0, text: "你继绣一下"), .init(start: 1.0, end: 1.2, text: "我")], windowSamples: 32_000)
        c.update(with: [.init(start: 0, end: 1.0, text: "你明天下午"), .init(start: 1.0, end: 2.5, text: "有空吗")], windowSamples: 48_000)
        XCTAssertEqual(c.confirmedText, "")
        XCTAssertEqual(c.currentText, "你明天下午有空吗")

        // Agreeing segment that ends within the stable margin of the window end stays open.
        var d = StreamingConfirmer()
        let segs: [TranscriptSegment] = [.init(start: 0, end: 2.6, text: " Hi."), .init(start: 2.6, end: 3, text: " So")]
        d.update(with: segs, windowSamples: 48_000)
        d.update(with: segs, windowSamples: 48_000)
        XCTAssertEqual(d.confirmedText, "")
    }

    func testForcesConfirmationOnLongWindows() {
        var c = StreamingConfirmer()
        c.update(with: [
            .init(start: 0, end: 30, text: " a"),
            .init(start: 30, end: 31, text: " b"),
        ], windowSamples: 16_000 * 21)
        XCTAssertEqual(c.confirmedText, "a")
        XCTAssertEqual(c.confirmedSamples, 16_000 * 21, "never advances past the window")
    }

    func testDropsLoopsAndHighCompression() {
        XCTAssertTrue(Hallucination.isRepetitive("你先下午有后,你先下午有后,你先下午有后,你先下午有后"))
        XCTAssertTrue(Hallucination.isRepetitive("晚晚晚晚晚晚晚晚晚"))
        XCTAssertFalse(Hallucination.isRepetitive("你明天下午有空吗?我想我们可以去学校附近那家新开的餐厅吃午饭。"))
        XCTAssertFalse(Hallucination.isRepetitive("ha ha ha"))
        var c = StreamingConfirmer()
        c.update(with: [.init(start: 0, end: 1, text: " ok ok ok", compressionRatio: 3.1)], windowSamples: 32_000)
        XCTAssertEqual(c.currentText, "")
    }

    func testDropsJunkSegments() {
        var c = StreamingConfirmer()
        c.update(with: [
            TranscriptSegment(start: 0, end: 1, text: " [BLANK_AUDIO]"),
            TranscriptSegment(start: 1, end: 2, text: " 字幕由Amara.org社区提供"),
        ], windowSamples: 32_000)
        XCTAssertEqual(c.currentText, "")
        XCTAssertEqual(c.finish(with: []), "")
    }

    func testChineseSegmentsJoinWithoutSpaces() {
        var c = StreamingConfirmer()
        c.update(with: [
            TranscriptSegment(start: 0, end: 1, text: "我明天"),
            TranscriptSegment(start: 1, end: 2, text: "有空。"),
        ], windowSamples: 32_000)
        XCTAssertEqual(c.currentText, "我明天有空。")
    }
}

final class HallucinationTests: XCTestCase {
    func testTagsAreJunk() {
        XCTAssertTrue(Hallucination.isJunk("(upbeat music)"))
        XCTAssertTrue(Hallucination.isJunk("[laughs]"))
        XCTAssertTrue(Hallucination.isJunk("   "))
        XCTAssertFalse(Hallucination.isJunk("Thank you."))
        XCTAssertFalse(Hallucination.isJunk("Let's meet at 5."))
    }

    func testStockPhraseOnlyDroppedWhenQuiet() {
        XCTAssertEqual(Hallucination.filterFinal("Thank you.", peakRMS: 0.001), "")
        XCTAssertEqual(Hallucination.filterFinal("Thank you.", peakRMS: 0.2), "Thank you.")
        XCTAssertEqual(Hallucination.filterFinal("谢谢观看", peakRMS: 0.001), "")
    }

    func testPeakRMS() {
        let silence = [Float](repeating: 0, count: 16_000)
        XCTAssertEqual(AudioLevels.peakRMS(silence), 0)
        var loud = silence
        for i in 8_000..<9_600 { loud[i] = 0.5 }
        XCTAssertEqual(AudioLevels.peakRMS(loud), 0.5, accuracy: 0.001)
    }
}

final class LanguageTests: XCTestCase {
    func testFixedModes() {
        XCTAssertEqual(LanguagePicker.pick(mode: .english, probabilities: ["zh": 0.9]), "en")
        XCTAssertEqual(LanguagePicker.pick(mode: .chinese, probabilities: ["en": 0.9]), "zh")
    }

    func testAutoOnlyEnglishOrChinese() {
        XCTAssertEqual(LanguagePicker.pick(mode: .auto, probabilities: ["ja": 0.8, "zh": 0.15, "en": 0.05]), "zh")
        XCTAssertEqual(LanguagePicker.pick(mode: .auto, probabilities: ["de": 0.8, "en": 0.1, "zh": 0.05]), "en")
        // Log-probabilities compare the same way.
        XCTAssertEqual(LanguagePicker.pick(mode: .auto, probabilities: ["en": -0.2, "zh": -3]), "en")
        XCTAssertEqual(LanguagePicker.pick(mode: .auto, probabilities: nil), "en")
    }

    func testScriptNormalisation() {
        XCTAssertEqual(ChineseText.normalize("我們明天見", to: .simplified), "我们明天见")
        XCTAssertEqual(ChineseText.normalize("我们明天见", to: .traditional), "我們明天見")
        XCTAssertEqual(ChineseText.normalize("Hello", to: .traditional), "Hello")
    }

    func testPrompt() {
        XCTAssertNil(PromptBuilder.prompt(language: "en", script: .simplified, vocabulary: []))
        XCTAssertEqual(PromptBuilder.prompt(language: "en", script: .simplified, vocabulary: ["Arav", " Thayer ", ""]), "Arav, Thayer.")
        XCTAssertNil(PromptBuilder.prompt(language: "zh", script: .simplified, vocabulary: ["王伟"], audioSeconds: 1.5))
        let zh = PromptBuilder.prompt(language: "zh", script: .simplified, vocabulary: ["王伟"])!
        XCTAssertTrue(zh.hasPrefix("以下是普通话"))
        XCTAssertTrue(zh.hasSuffix("王伟。"))
    }

    func testModeCycle() {
        XCTAssertEqual(LanguageMode.auto.next, .english)
        XCTAssertEqual(LanguageMode.english.next, .chinese)
        XCTAssertEqual(LanguageMode.chinese.next, .auto)
    }
}

final class PolicyTests: XCTestCase {
    func testHistoryCapAndOrder() {
        var h: [HistoryEntry] = []
        for i in 0..<60 { h = History.adding(HistoryEntry(text: "\(i)"), to: h) }
        XCTAssertEqual(h.count, 50)
        XCTAssertEqual(h.first?.text, "59")
        XCTAssertEqual(History.adding(HistoryEntry(text: "  "), to: h).count, 50)
    }

    func testFallback() {
        let now = Date()
        XCTAssertFalse(FallbackPolicy.shouldFallBack(kills: [now, now], now: now))
        XCTAssertTrue(FallbackPolicy.shouldFallBack(kills: [now, now, now], now: now))
        let old = now.addingTimeInterval(-25 * 3600)
        XCTAssertFalse(FallbackPolicy.shouldFallBack(kills: [old, old, now], now: now))
    }

    func testModelVariant() {
        XCTAssertEqual(ModelChoice.auto.variant(fallbackActive: false), ModelChoice.largeVariant)
        XCTAssertEqual(ModelChoice.auto.variant(fallbackActive: true), ModelChoice.smallVariant)
        XCTAssertEqual(ModelChoice.large.variant(fallbackActive: true), ModelChoice.largeVariant)
    }

    func testMicButton() {
        let now = Date()
        XCTAssertEqual(MicButtonPolicy.action(for: SharedState(), now: now), .openApp)
        XCTAssertEqual(MicButtonPolicy.action(for: SharedState(phase: .live, heartbeat: now), now: now), .send(.start))
        XCTAssertEqual(MicButtonPolicy.action(for: SharedState(phase: .recording, heartbeat: now), now: now), .send(.stop))
        // Stale heartbeat: app was suspended or killed, so open it.
        let stale = SharedState(phase: .live, heartbeat: now.addingTimeInterval(-10))
        XCTAssertEqual(MicButtonPolicy.action(for: stale, now: now), .openApp)
    }
}

final class StoreTests: XCTestCase {
    func testRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(directory: dir)

        XCTAssertEqual(store.state, SharedState())
        XCTAssertEqual(store.settings, MurmurSettings())

        var s = SharedState(phase: .recording, heartbeat: Date(timeIntervalSince1970: 100), partialText: "hi")
        s.final = FinalText(text: "done", createdAt: Date(timeIntervalSince1970: 101))
        store.writeState(s)
        XCTAssertEqual(store.state, s)

        let cmd = CommandMessage(command: .stop, sentAt: Date(timeIntervalSince1970: 5))
        store.writeCommand(cmd)
        XCTAssertEqual(store.command, cmd)

        var settings = MurmurSettings()
        settings.vocabulary = ["Arav"]
        settings.languageMode = .chinese
        store.writeSettings(settings)
        XCTAssertEqual(store.settings, settings)
    }

    func testSettingsToleratesMissingAndUnknownFields() throws {
        let json = #"{"languageMode":"chinese","modelChoice":"somethingNew","extra":1}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(MurmurSettings.self, from: json)
        XCTAssertEqual(s.languageMode, .chinese)
        XCTAssertEqual(s.modelChoice, .auto)
        XCTAssertEqual(s.sessionMinutes, 10)
    }
}

final class CleanupTests: XCTestCase {
    func body(_ r: Cleanup.Request) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: r.body) as? [String: Any])
    }

    func testHaikuRequest() throws {
        let r = Cleanup.request(text: "um so yeah", model: .haiku, apiKey: "k", vocabulary: ["Arav"])
        let b = try body(r)
        XCTAssertEqual(b["model"] as? String, "claude-haiku-5-5")
        XCTAssertEqual((b["thinking"] as? [String: String])?["type"], "disabled")
        XCTAssertEqual((b["output_config"] as? [String: String])?["effort"], "low")
        XCTAssertNil(b["temperature"])
        XCTAssertNil(b["fallbacks"])
        XCTAssertTrue((b["system"] as? String)?.contains("Arav") == true)
        XCTAssertEqual(r.headers["x-api-key"], "k")
        XCTAssertNil(r.headers["anthropic-beta"])
    }

    func testOpusRequestHasFallbackNoThinkingParam() throws {
        let r = Cleanup.request(text: "x", model: .opus, apiKey: "k", vocabulary: [])
        let b = try body(r)
        XCTAssertNil(b["thinking"])
        XCTAssertEqual(b["fallbacks"] as? String, "default")
        XCTAssertEqual(r.headers["anthropic-beta"], Cleanup.fallbackBeta)
    }

    func testParse() {
        let ok = #"{"type":"message","stop_reason":"end_turn","content":[{"type":"thinking","thinking":""},{"type":"text","text":" So yeah. "}]}"#
        XCTAssertEqual(Cleanup.parse(ok.data(using: .utf8)!, original: "um so yeah"), "So yeah.")

        let refusal = #"{"type":"message","stop_reason":"refusal","content":[]}"#
        XCTAssertNil(Cleanup.parse(refusal.data(using: .utf8)!, original: "x"))

        let err = #"{"type":"error","error":{"type":"overloaded_error"}}"#
        XCTAssertNil(Cleanup.parse(err.data(using: .utf8)!, original: "x"))

        let long = String(repeating: "word ", count: 50)
        let rambling = #"{"type":"message","stop_reason":"end_turn","content":[{"type":"text","text":"\#(long)"}]}"#
        XCTAssertNil(Cleanup.parse(rambling.data(using: .utf8)!, original: "short"))
    }
}

final class LyricSplitTests: XCTestCase {
    func testBacksOffToWordBoundary() {
        let n = LyricSplit.stableCount(previous: "Hey, are you free to...", current: "Hey, are you free tomorrow afternoon?")
        XCTAssertEqual(LyricSplit.split("Hey, are you free tomorrow afternoon?", stable: n).0, "Hey, are you free ")
    }
    func testUnchangedTextIsAllStable() {
        XCTAssertEqual(LyricSplit.stableCount(previous: "Sounds good.", current: "Sounds good."), 12)
        XCTAssertEqual(LyricSplit.stableCount(previous: "", current: "Hi"), 0)
    }
    func testChineseSplitsPerCharacter() {
        let n = LyricSplit.stableCount(previous: "你明天下午有后", current: "你明天下午有空吗")
        XCTAssertEqual(n, 6)
    }
}

final class ReturnURLTests: XCTestCase {
    func testDictateURLCarriesTheAppToGoBackTo() {
        let url = MurmurIDs.dictateURL(returningTo: "com.apple.MobileSMS")
        XCTAssertEqual(url.host, "dictate")
        XCTAssertEqual(MurmurIDs.returnBundleID(in: url), "com.apple.MobileSMS")
    }

    func testNoAppMeansThePlainURL() {
        XCTAssertEqual(MurmurIDs.dictateURL(returningTo: nil), MurmurIDs.dictateURL)
        XCTAssertEqual(MurmurIDs.dictateURL(returningTo: ""), MurmurIDs.dictateURL)
        XCTAssertNil(MurmurIDs.returnBundleID(in: MurmurIDs.dictateURL))
    }

    func testProcessIDTravelsToo() {
        let url = MurmurIDs.dictateURL(returningTo: nil, pid: 24122)
        XCTAssertNil(MurmurIDs.returnBundleID(in: url))
        XCTAssertEqual(MurmurIDs.returnPID(in: url), 24122)
        XCTAssertNil(MurmurIDs.returnPID(in: MurmurIDs.dictateURL))
        XCTAssertEqual(MurmurIDs.dictateURL(returningTo: nil, pid: 0), MurmurIDs.dictateURL)
    }

    func testNeverGoesBackToMurmurItself() {
        XCTAssertNil(MurmurIDs.returnBundleID(in: MurmurIDs.dictateURL(returningTo: "com.mhan.murmur")))
    }
}
