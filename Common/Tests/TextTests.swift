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

final class NameProofTests: XCTestCase {
    private let spoken = "Сегодня приходил Андрей, Андрей Клюев. Хочу, чтобы запомнилось. Милы посидели, поговорили, работа, Дима и вот это всё. Потом сходили в зал."
    private let people = ["Андрей Клюев", "Дима"]

    func testAMisheardWordIsNobody() {
        XCTAssertEqual(NameProof.doubtful(in: spoken, people: people).map(\.name), ["Мила"])
        XCTAssertEqual(NameProof.strangers(in: "Андрей встретился с Димой и Милой, они посидели вместе.", heard: spoken, people: people), ["Мила"])
        XCTAssertEqual(NameProof.strangers(in: "Дмитрий и Андрей Клюев сходили в зал. Вера в себя.", heard: spoken, people: people), [])
        // Heard in the middle of a sentence, she is there whatever the list of names says.
        XCTAssertEqual(NameProof.strangers(in: "Автор видел Милу.", heard: "Вчера видел Милу в зале.", people: []), [])
    }

    func testAGenitiveDoesNothingInThePlural() {
        XCTAssertEqual(NameProof.misheard(in: spoken, heard: spoken), ["Мила"])
        XCTAssertEqual(NameProof.misheard(in: "Был в гостях. Милы хорошо посидели.", heard: ""), ["Мила"])
        for s in ["Маше позвонили вечером.", "Вику встретили у школы.", "Кати не было дома.", "Марии подарили цветы.", "Мила пришла, посидели.", "Саши нет, решили без него."] {
            XCTAssertEqual(NameProof.misheard(in: s, heard: s), [], s)
        }
    }

    func testSomebodyIsTakenOutOfASentence() {
        XCTAssertEqual(NameProof.without("Мила", in: "Андрей встретился с Димой и Милой, они посидели вместе."), "Андрей встретился с Димой, они посидели вместе.")
        XCTAssertEqual(NameProof.without("Мила", in: "Мила и Дима сходили в зал."), "Дима сходили в зал.")
        XCTAssertEqual(NameProof.without("Мила", in: "Сходили в зал. Мила осталась дома."), "Сходили в зал.")
        XCTAssertEqual(NameProof.without("Мила", in: "Миланский вокзал и Дима."), "Миланский вокзал и Дима.")
    }

    func testWhoWasNotThere() {
        XCTAssertEqual(NameProof.denied(in: "Милы там не было", heard: spoken), ["Мила"])
        XCTAssertEqual(NameProof.denied(in: "Это не Мила, а Миша. Мы были втроём.", heard: spoken), ["Мила"])
        XCTAssertEqual(NameProof.denied(in: "С нами был ещё Миша, не хотел уходить.", heard: spoken), [])
    }

    func testAnEditTeaches() {
        let was = ["Андрей встретился с Димой и Милой, они посидели вместе и пошли в зал.", "Совместное времяпровождение с Димой и Милой."]
        let gone = SummaryLesson(was: was, now: ["Андрей встретился с Димой, они посидели вместе и пошли в зал.", "Совместное времяпровождение с Димой."], heard: spoken)
        XCTAssertEqual(gone.gone, ["Мила"])
        XCTAssertFalse(gone.isRewritten)
        let other = SummaryLesson(was: was, now: was.map { $0.replacingOccurrences(of: "Милой", with: "Мишей") }, heard: spoken)
        XCTAssertEqual(other.renamed, [.init(from: "Мила", to: "Миша")])
        // Дима was there; leaving him out is a matter of taste.
        XCTAssertEqual(SummaryLesson(was: ["Андрей и Дима сходили в зал."], now: ["Андрей сходил в зал."], heard: spoken).gone, [])
    }

    func testTasteNeedsMoreThanOneShortLine() {
        let long = "Автор встретился с Андреем, они посидели вместе, поговорили о работе и затем отправились в зал."
        let own = OwnSummary(tldr: "Мы с Андреем сходили в зал.", summary: [], modelTldr: long, modelSummary: [])
        XCTAssertNil(SummaryTaste([own]).most)
        XCTAssertTrue(SummaryTaste([own]).firstPerson)
        XCTAssertEqual(SummaryTaste([own, own]).most, 6)
        XCTAssertTrue(SummaryTaste([own, own], since: .now.addingTimeInterval(60)).isEmpty)
    }

    func testAPronounIsNeverReplacedInTheText() throws {
        let text = "Я не знаю, зачем я живу."
        var t = Transcript(engineName: "", modelID: "", language: "ru", segments: [.init(start: 0, end: 2, text: text)])
        // Kept by an older version, so not by way of `add`.
        let old = Correction(field: .entity, from: "Я", to: "Дима", textTo: "Дима"), book = CorrectionBook([old])
        book.apply(to: &t)
        XCTAssertEqual(t.segments[0].text, text)
        XCTAssertEqual(book.fixed(text), text)
        XCTAssertEqual(book.resolve(.entity, "я", in: nil)?.name, "Дима")
        var new = CorrectionBook()
        new.add(old)
        XCTAssertEqual(new.items.map(\.textTo), [nil])
        new.add(Correction(field: .entity, from: "Алег", to: "Олег", textTo: "Олег"))
        XCTAssertEqual(new.fixed("Я видел Алега."), "Я видел Олега.")
    }

    func testARuleForOneRecordingStaysThere() {
        let here = UUID()
        let book = CorrectionBook([Correction(field: .entity, from: "Мила", to: nil, recordingID: here)])
        XCTAssertTrue(book.promptHints(for: spoken, recording: here).contains("Мила"))
        XCTAssertEqual(book.promptHints(for: spoken, recording: UUID()), "")
        XCTAssertEqual(book.gone(from: here), ["Мила"])
        XCTAssertEqual(book.gone(from: UUID()), [])
    }

    func testAPlaceForMoreEndsTheBranch() {
        let a = UUID(), b = UUID(), to = ReplyTarget(recordingID: a, kind: .context, text: "context", sourceTitle: "")
        XCTAssertEqual(Branch(from: a, replies: [], adding: a) { _ in nil }.rows.map(\.kind), [.start(a), .add(a)])
        let rows = Branch(from: a, replies: [.init(id: b, to: to, date: .now)], adding: b) { _ in nil }.rows
        XCTAssertEqual(rows.map(\.kind), [.start(a), .question(to), .answer(b, to: to), .add(b)])
        XCTAssertEqual(rows.map(\.lane), [0, 1, 1, 2])
    }

    func testOwnWordsOutliveANewAnalysis() throws {
        var a = try JSONDecoder().decode(RecordingAnalysis.self, from: Data(#"{"title":"T","tldr":"Старое","summary":[],"sentiment":{"score":0,"label":"","emotions":[]},"importance":5,"people":[],"keyMoments":[],"actionItems":[],"tags":[],"perspectives":[],"modelName":"m","createdAt":0,"language":"ru"}"#.utf8))
        XCTAssertNil(a.own)
        a.keep(OwnSummary(tldr: "Моё", summary: ["Раз"], modelTldr: "Старое", modelSummary: []))
        let back = try JSONDecoder().decode(RecordingAnalysis.self, from: JSONEncoder().encode(a))
        XCTAssertEqual(back.tldr, "Моё")
        XCTAssertEqual(back.own?.modelTldr, "Старое")
    }
}

final class CatalogTests: XCTestCase {
    /// What a repository holds may be changed by whoever owns it; a commit may not.
    func testEveryModelIsPinned() throws {
        for m in ModelCatalog.speech + ModelCatalog.tinyPacks + ModelCatalog.language + ModelCatalog.image where m.repo != nil {
            XCTAssertNotNil(m.revision?.wholeMatch(of: /[0-9a-f]{40}/), m.id)
            if m.tokenizerRepo != nil { XCTAssertNotNil(m.tokenizerRevision?.wholeMatch(of: /[0-9a-f]{40}/), m.id) }
            if m.runtime == .llamaCpp { XCTAssertNotNil(m.sha256?.wholeMatch(of: /[0-9a-f]{64}/), m.id) }
        }
    }
}

@MainActor
final class RereadingTests: XCTestCase {
    func testReadingGoesOnWhereItStopped() {
        let l = EntityLearner.shared, ids = (0..<3).map { _ in UUID() }
        l.startReading()
        XCTAssertFalse(l.hasRead)
        l.markRead([ids[0]]); l.markRead([ids[1]])
        XCTAssertEqual(l.readSoFar, Set(ids.prefix(2)))
        l.markRead()
        XCTAssertTrue(l.hasRead)
        XCTAssertEqual(l.readSoFar, [])
        l.markRead([ids[2]]); l.startReading()
        XCTAssertFalse(l.hasRead)
        XCTAssertEqual(l.readSoFar, [])
    }

    func testABoardCutShortIsNotShownAsWhole() async {
        let s = EntityBoard.Source(id: UUID(), title: "a", date: .now, transcript: nil, entities: [.init(kind: .person, name: "Марина", detail: "")], key: 1)
        XCTAssertEqual(EntityBoard([s]).things.map(\.name), ["Марина"])
        let t = Task { while !Task.isCancelled { await Task.yield() }; return EntityBoard([s]) }
        t.cancel()
        let cut = await t.value
        XCTAssertTrue(cut.things.isEmpty && cut.parts.isEmpty)
    }

    func testARecordingReadElsewhereIsTheSame() throws {
        let r = Recording(title: "a", duration: 5, source: .recorded)
        r.transcript = Transcript(engineName: "x", modelID: "x", language: "ru", segments: [.init(start: 0, end: 5, text: "Я завтра пришлю Марине договор. Олег позвонит.")])
        let p = Promise(mine: true, person: "Марина", text: "Пришлю договор", due: nil, quote: "Я завтра пришлю Марине договор.")
        let no = Promise(mine: true, person: "Олег", text: "Нет", due: nil, quote: "Олег позвонит.")
        r.promises = [p, no]
        r.updateState(no) { $0.rating = -1 }
        let key = r.graphKey, g = RawRecording(r).graphSource
        XCTAssertEqual(g.promises.map(\.promise.id), [p.id])
        XCTAssertEqual(g.promises.map(\.open), [true])
        XCTAssertEqual(g.sentences.count, 2)
        r.updateState(p) { $0.done = true }
        XCTAssertNotEqual(r.graphKey, key)
        XCTAssertEqual(RawRecording(r).graphSource.promises.map(\.open), [false])
    }
}
