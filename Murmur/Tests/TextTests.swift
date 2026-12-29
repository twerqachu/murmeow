import XCTest
@testable import Murmur

final class CondenseTests: XCTestCase {
    func testTheEndOfALongRecordingIsRead() async throws {
        let text = (0..<2000).map { "[\($0)] line number \($0) with some words in it" }.joined(separator: "\n")
        // A talkative model: notes of a third of what it reads.
        let out = try await AnalysisService.condense(text, limit: 7000) { p, _, _, _ in
            let l = p.split(separator: "\n")
            return Swift.stride(from: 0, to: l.count, by: 3).map { String(l[$0]) }.joined(separator: "\n") + "\n" + (l.last.map(String.init) ?? "")
        }
        XCTAssertLessThanOrEqual(out.count, 7000)
        XCTAssertTrue(out.contains("[1999]"))
        XCTAssertTrue(out.contains("[0]"))
    }

    func testAModelThatOnlyRepeatsStillLeavesEveryPart() async throws {
        let text = (0..<1000).map { "[\($0)] the same line again and again" }.joined(separator: "\n")
        let out = try await AnalysisService.condense(text, limit: 5000) { p, _, _, _ in p }
        XCTAssertLessThanOrEqual(out.count, 5000)
        XCTAssertTrue(out.contains("[0]"))
        XCTAssertTrue(out.split(separator: "\n").contains { Int($0.dropFirst().prefix { $0.isNumber }).map { $0 > 850 } ?? false })
    }

    func testShortTextIsLeftAlone() async throws {
        let out = try await AnalysisService.condense("short", limit: 100) { _, _, _, _ in XCTFail(); return "" }
        XCTAssertEqual(out, "short")
    }
}

final class AskTests: XCTestCase {
    private let now = ISO8601DateFormatter().date(from: "2026-12-25T12:00:00Z")!
    private func doc(_ title: String, daysAgo: Double, people: [String] = [], tldr: String = "", _ lines: [String], promises: [String] = []) -> LibraryAsker.Doc {
        .init(id: UUID(), title: title, date: now.addingTimeInterval(-daysAgo * 86_400), people: people, tldr: tldr,
              lines: lines.enumerated().map { .init(start: Double($0.offset) * 5, text: $0.element) }, promises: promises.map { .init(start: 0, text: $0) })
    }
    private var library: [LibraryAsker.Doc] {
        [doc("Ремонт", daysAgo: 3, people: ["Аня"], ["Созвонились с Аней.", "Смета вышла на двести тысяч.", "Плитку везут в среду."], promises: ["Вы → Аня: скинуть смету"]),
         doc("Отпуск", daysAgo: 40, people: ["Олег"], ["Едем в Казань поездом.", "Олег берёт билеты."]),
         doc("Dentist", daysAgo: 1, ["The dentist said the crown costs four hundred.", "Next visit in March."])]
    }

    func testNamesAndWordsAreFoundInAnyForm() {
        let s = LibraryAsker.find("Что я обещал Ане?", in: library, now: now)
        XCTAssertTrue(s.contains { $0.text.contains("скинуть смету") })
        XCTAssertFalse(s.contains { $0.title == "Отпуск" || $0.title == "Dentist" })
        XCTAssertTrue(LibraryAsker.find("сколько стоила смета", in: library, now: now).contains { $0.text.contains("двести тысяч") })
        XCTAssertTrue(LibraryAsker.find("How much does the crown cost?", in: library, now: now).allSatisfy { $0.title == "Dentist" })
        XCTAssertTrue(LibraryAsker.find("рецепт борща", in: library, now: now).isEmpty)
    }

    func testDaysNarrowTheLibrary() {
        XCTAssertEqual(LibraryAsker.find("Что было вчера?", in: library, now: now).map(\.title), ["Dentist"])
        XCTAssertTrue(LibraryAsker.find("что про Казань вчера", in: library, now: now).isEmpty)
    }

    func testAQuestionAboutEverythingGetsEveryRecording() {
        let all = library.map { d in var d = d; d.tldr = "О чём: " + d.title; return d }
        for q in ["О чём я чаще всего говорю?", "What are my recordings about?"] { XCTAssertEqual(LibraryAsker.find(q, in: all, now: now).count, 3, q) }
    }

    func testWordsInTheLanguageOfTheRecordingsAreFound() {
        XCTAssertTrue(LibraryAsker.find("What about the estimate?", in: library, now: now).isEmpty)
        XCTAssertTrue(LibraryAsker.find("What about the estimate?", in: library, also: ["смета", "расчёт"], now: now).contains { $0.text.contains("двести тысяч") })
    }

    func testNumbersInFrontAndEndlessAnswersArePutRight() {
        let s = [source(1, "Плитку везут в среду."), source(2, "Смета вышла на двести тысяч.")]
        XCTAssertEqual(LibraryAsker.read("[1] Плитку везут в среду. [2] Смета вышла на двести тысяч.", s).text, "Плитку везут в среду. [1] Смета вышла на двести тысяч. [2]")
        XCTAssertEqual(LibraryAsker.read("Плитку везут в среду [1]. Смета вышла на", s).text, "Плитку везут в среду [1].")
        let theme = LibraryAsker.read("Чаще всего вы говорите о ремонте.", s, everything: true)
        XCTAssertEqual(theme.text, "Чаще всего вы говорите о ремонте."); XCTAssertEqual(theme.sources.count, 2)
        let long = LibraryAsker.read(String(repeating: "Плитку везут в среду [1]. ", count: 12), s).text ?? ""
        XCTAssertEqual(long.components(separatedBy: "[1]").count - 1, 6)
    }

    private func source(_ id: Int, _ text: String) -> LibraryAsker.Source { .init(id: id, recording: UUID(), title: "Talk", date: now, start: nil, text: text) }

    func testAnAnswerNeedsASource() {
        let s = [source(1, "Плитку везут в среду."), source(2, "Смета вышла на двести тысяч.")]
        XCTAssertEqual(LibraryAsker.read("Смета — двести тысяч [2].", s).text, "Смета — двести тысяч [2].")
        // Without a number, but the excerpt says it.
        XCTAssertEqual(LibraryAsker.read("Смета — двести тысяч.", s).text, "Смета — двести тысяч. [2]")
        XCTAssertNil(LibraryAsker.read("Погода хорошая.", s).text)
        XCTAssertEqual(LibraryAsker.read("Погода хорошая. Плитку везут в среду [1].", s).text, "Плитку везут в среду [1].")
        XCTAssertEqual(LibraryAsker.read("The estimate is two hundred thousand [2].", s).sources.map(\.id), [2])
        XCTAssertNil(LibraryAsker.read("Рецепт борща простой [99].", s).text)
        XCTAssertNil(LibraryAsker.read("НЕТ ОТВЕТА", s).text)
        XCTAssertNil(LibraryAsker.read("[1] No answer", s).text)
    }

    func testAWrongNumberIsPutRight() {
        let s = [source(1, "Tiles arrive on Wednesday."), source(2, "I promise to send you the new estimate by Friday.")]
        let a = LibraryAsker.read("You promised to send the new estimate by Friday. [1] The tiles arrive on Wednesday [1].", s)
        XCTAssertEqual(a.text, "You promised to send the new estimate by Friday. [2] The tiles arrive on Wednesday [1].")
        XCTAssertEqual(a.sources.map(\.id), [1, 2])
        XCTAssertEqual(LibraryAsker.read("It costs 2.5 thousand, tiles arrive on Wednesday [1].", s).text, "It costs 2.5 thousand, tiles arrive on Wednesday [1].")
    }
}

final class VoiceTests: XCTestCase {
    private func turns() throws -> VoiceTurns {
        var a = [Float](repeating: 0, count: 256), b = a
        a[0] = 1; b[1] = 1
        return try XCTUnwrap(VoiceTurns([
            .init(voice: .init(vector: a, seconds: 20), at: [0..<10, 20..<30]),
            .init(voice: .init(vector: b, seconds: 15), at: [10..<20]),
        ], length: 30))
    }

    func testLinesGetTheirVoice() throws {
        let t = Transcript(engineName: "", modelID: "", language: "ru", segments: [
            .init(start: 1, end: 4, text: "раз"), .init(start: 11, end: 14, text: "два"), .init(start: 22, end: 25, text: "три")])
        XCTAssertEqual(try turns().label(t, ["A", "B"]).segments.map(\.speaker), ["A", "B", "A"])
    }

    func testALineIsCutWhereTheVoiceChanges() throws {
        let words = [("Ты", 8.0), ("придёшь?", 9.0), ("Да,", 10.2), ("приду", 11.0)].map { TranscriptWord(text: $0.0, start: $0.1, end: $0.1 + 0.8) }
        let t = Transcript(engineName: "", modelID: "", language: "ru", segments: [.init(start: 8, end: 12, text: "Ты придёшь? Да, приду", words: words)])
        let out = try turns().label(t, ["A", "B"])
        XCTAssertEqual(out.segments.map(\.text), ["Ты придёшь?", "Да, приду"])
        XCTAssertEqual(out.segments.map(\.speaker), ["A", "B"])
        XCTAssertEqual(out.plainText, t.plainText)
        XCTAssertTrue(out.timestampedText.contains("B: Да"))
    }

    func testPiecesOfAWordStayTogether() throws {
        let words = [("It", 8.0), ("was", 8.5), ("$2", 9.0), (",000.", 9.3), ("Fine", 10.5), ("then.", 11.2)].map { TranscriptWord(text: $0.0, start: $0.1, end: $0.1 + 0.5) }
        let t = Transcript(engineName: "", modelID: "", language: "en", segments: [.init(start: 8, end: 12, text: "It was $2,000. Fine then.", words: words)])
        XCTAssertEqual(try turns().label(t, ["A", "B"]).segments.map(\.text), ["It was $2,000.", "Fine then."])
    }

    func testRuns() { XCTAssertEqual(VoiceReader.runs([3, 4, 5, 9]), [3..<6, 9..<10]) }
}

final class RulesTests: XCTestCase {
    private let said = ISO8601DateFormatter().date(from: "2026-12-23T09:00:00Z")!  // a Wednesday
    private func promises(_ text: String, _ language: String, _ people: [String]) -> [Promise] {
        PromiseFinder.find(in: Transcript(engineName: "", modelID: "", language: language, segments: [.init(start: 0, end: 5, text: text)]), speaker: .me, said: said, people: people)
    }

    func testRussianPromise() {
        let p = promises("Я обещал Марине скинуть смету до пятницы.", "ru", ["Марина"])
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p.first?.person, "Марина")
        XCTAssertEqual(p.first?.mine, true)
        XCTAssertEqual(p.first?.due.map { Calendar.current.component(.weekday, from: $0) }, 6)
    }

    func testEnglishPromise() {
        let p = promises("I promised Kate to send the contract by Friday.", "en", ["Kate"])
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p.first?.person, "Kate")
        XCTAssertEqual(p.first?.due.map { Calendar.current.component(.weekday, from: $0) }, 6)
    }

    func testNoPromiseInPlainTalk() {
        XCTAssertTrue(promises("Сегодня хорошая погода, гуляли в парке.", "ru", []).isEmpty)
        XCTAssertTrue(promises("It was a nice day and we walked in the park.", "en", []).isEmpty)
    }

    func testJSONSurvivesChatter() {
        XCTAssertEqual(JSONExtractor.object(from: "<think>x</think> Sure: ```json\n{\"a\": [1,2,],}\n```")?["a"] as? [Int], [1, 2])
        XCTAssertNil(JSONExtractor.object(from: "no json"))
    }
}

final class FeelTests: XCTestCase {
    /// What the hand can tell apart: when each beat comes, and whether it is a tap or a hum, strong or weak, dull or crisp.
    private func shape(_ f: Feel) -> [String] {
        f.beats.map { "\(Int(($0.at * 20).rounded())) \($0.length > 0 ? "hum" : "tap") \(Int(($0.strength * 3).rounded())) \(Int(($0.sharpness * 2).rounded()))" }
    }

    func testEveryStageHasARhythmOfItsOwn() {
        let feels = WorkKind.allCases.compactMap(Feel.work) + [.failed]
        XCTAssertEqual(feels.count, WorkKind.allCases.count)
        XCTAssertEqual(Set(feels.map(shape)).count, feels.count)
        XCTAssertNil(Feel.work(.sync))
    }

    func testFeelsAreShortAndPlayable() {
        let swipes: [Feel] = [.grain, .shown, .notch, .armed, .grave, .released, .yes, .no, .wall]
        for f in WorkKind.allCases.compactMap(Feel.work) + [.failed] + swipes {
            XCTAssertFalse(f.beats.isEmpty, f.name)
            XCTAssertLessThan(f.duration, 0.9, f.name)
            XCTAssertTrue(f.beats.allSatisfy { (0...1).contains($0.strength) && (0...1).contains($0.sharpness) && $0.at >= 0 && $0.length >= 0 }, f.name)
        }
        // The grain stays under the button coming out.
        XCTAssertLessThan(Feel.grain.beats[0].strength * 2, Feel.shown.beats[0].strength)
        // Under a finger there is no time for a tune.
        for f in swipes { XCTAssertLessThan(f.duration, 0.2, f.name) }
    }
}
