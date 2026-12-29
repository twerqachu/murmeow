import Foundation

/// Turns a told memory into a chapter and asks about what is missing from it. The words stay the teller's: a small model
/// likes to make things up, so every sentence that says more than was said is thrown out.
enum ChapterWriter {
    struct Answer: Sendable { var question: String; var text: String }

    // MARK: The text

    static func system(female: Bool?) -> String {
        """
        Ты редактор книги воспоминаний. Тебе дают расшифровку устного рассказа. Перепиши её связным письменным текстом от первого лица\(female.map { $0 ? ", в женском роде" : ", в мужском роде" } ?? "").
        Убери повторы, оговорки и слова-паразиты, поставь знаки препинания, раздели на абзацы. Пиши на языке рассказа. Сохрани все события, имена, чувства и живые выражения рассказчика. Порядок событий — как в жизни.
        Не превращай косвенную речь в прямую. Не меняй, кто что сделал и сказал. Ничего не пропускай.
        Ничего не добавляй от себя: ни событий, ни чувств, ни описаний, ни выводов. Не пиши заголовок и пояснения, только текст.
        """
    }

    /// Any text at all; what matters is that with a grammar the likeliest word is taken every time, and invention is unlikely.
    private static let plain = "root ::= [^\\x00]+"

    private static func trace(_ what: String, _ raw: String) {
        #if DEBUG
        if UserDefaults.standard.string(forKey: "MurmurNotebooks") != nil { print("[Murmur] raw \(what):", raw) }
        #endif
    }

    static func write(story: String, female: Bool?, engine: LLMEngine) async throws -> String {
        var out: [String] = []
        for piece in split(story) {
            let raw = try await engine.complete(system: system(female: female), user: "Рассказ:\n\(piece)", grammar: plain, maxTokens: min(2600, 200 + piece.count / 2))
            trace("chapter", raw)
            out.append(honest(clean(raw), piece: piece))
        }
        return out.joined(separator: "\n\n")
    }

    /// Only what was really said, and all of it. If too little is left, the teller's own words are better.
    static func honest(_ text: String, piece: String) -> String {
        let own = tidy(piece)
        guard AnalysisService.matchesLanguage(text, code: AnalysisService.matchesLanguage(piece, code: "ru") ? "ru" : "en") else { return own }
        var seen = Set<String>()
        var kept = text.components(separatedBy: "\n").map { sentences($0).filter { isSaid($0, in: piece, atLeast: 0.8) && seen.insert(CorrectionBook.key($0)).inserted } }.filter { !$0.isEmpty }
        let all = TaskReader.stems(piece), has = TaskReader.stems(kept.joined().joined(separator: " "))
        guard !all.isEmpty, Double(all.intersection(has).count) / Double(all.count) >= 0.5 else { return own }
        // A sentence the model has skipped goes back to where it was said.
        var at = (0, -1)
        for s in sentences(piece) {
            let mine = TaskReader.stems(s)
            guard !mine.isEmpty else { continue }
            func shared(_ x: String) -> Double { Double(mine.intersection(TaskReader.stems(x)).count) / Double(mine.count) }
            if let best = kept.indices.flatMap({ p in kept[p].indices.map { (p, $0) } }).max(by: { shared(kept[$0.0][$0.1]) < shared(kept[$1.0][$1.1]) }), shared(kept[best.0][best.1]) >= 0.34 { at = best }
            guard mine.count > 1, Double(mine.intersection(has).count) / Double(mine.count) < 0.75 else { continue }
            // Whatever is only a part of it goes: the same thing twice is worse than plain words.
            let part = kept[at.0].indices.filter { let x = TaskReader.stems(kept[at.0][$0]); return !x.isEmpty && Double(x.intersection(mine).count) / Double(x.count) >= 0.7 }
            let place = part.first ?? at.1 + 1
            for i in part.reversed() { kept[at.0].remove(at: i) }
            kept[at.0].insert(tidy(s), at: min(place, kept[at.0].count))
            at.1 = min(place, kept[at.0].count - 1)
        }
        return kept.map { $0.joined(separator: " ") }.joined(separator: "\n\n")
    }

    // MARK: Answers

    /// "Да, очень" says nothing without its question, so a short answer is made into a sentence.
    static func statement(_ a: Answer, female: Bool?, engine: LLMEngine?) async -> String {
        let own = tidy(a.text)
        guard let engine, a.text.split(whereSeparator: \.isWhitespace).count < 60 else { return own }
        let gender = female.map { $0 ? " Рассказывает женщина." : " Рассказывает мужчина." } ?? ""
        let system = """
        Человек ответил на вопрос о своём воспоминании. Запиши его ответ одним-тремя предложениями от первого лица так, чтобы он был понятен без вопроса.\(gender) Используй только слова ответа и вопроса, ничего не придумывай. Напиши только сам текст.

        Вопрос: Что вы почувствовали, когда отец ушёл?
        Ответ: ну, пустоту какую-то
        Когда отец ушёл, я почувствовал какую-то пустоту.
        """
        guard let raw = try? await engine.complete(system: system, user: "Вопрос: \(a.question)\nОтвет: \(a.text)", grammar: plain, maxTokens: 60 + a.text.count) else { return own }
        trace("answer", raw)
        let text = clean(raw).replacingOccurrences(of: "\n+", with: " ", options: .regularExpression)
        let said = TaskReader.stems(a.text).subtracting(TaskReader.stems("конечно наверное просто наверно вообще какой-то какую-то какая-то")), has = TaskReader.stems(text)
        // Everything answered is there, nothing else is, and it is not the question again.
        guard !text.isEmpty, !text.contains("?"), said.isEmpty || Double(said.intersection(has).count) / Double(said.count) >= 0.75,
              sentences(text).allSatisfy({ isSaid($0, in: a.text + " " + a.question, atLeast: 0.8) }),
              !text.lowercased().split(whereSeparator: { !$0.isLetter }).contains(where: { ["вы", "вас", "вам", "вами"].contains($0) }) else { return own }
        return text
    }

    /// Next to what the question was about; the rest of the chapter stays word for word as it was.
    static func weave(_ addition: String, about question: String, into text: String) -> String {
        var parts = text.components(separatedBy: "\n\n")
        let topic = TaskReader.stems(question)
        let best = parts.indices.map { ($0, topic.intersection(TaskReader.stems(parts[$0])).count) }.max { $0.1 < $1.1 }
        if let best, best.1 > 1 { parts.insert(addition, at: best.0 + 1) } else { parts.append(addition) }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Most of the words were spoken, and so was every name and number.
    static func isSaid(_ sentence: String, in source: String, atLeast share: Double = 0.6) -> Bool {
        let a = TaskReader.stems(sentence)
        guard !a.isEmpty else { return true }
        let b = TaskReader.stems(source)
        let words = sentence.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        for (i, w) in words.enumerated() where w.first?.isNumber == true || i > 0 && w.first?.isUppercase == true && w.count > 2 {
            if !AnalysisService.isMentioned(w, in: source) { return false }
        }
        return Double(a.intersection(b).count) / Double(a.count) >= share
    }

    static func sentences(_ s: String) -> [String] {
        var out: [String] = []
        s.enumerateSubstrings(in: s.startIndex..., options: .bySentences) { x, _, _, _ in
            if let x = x?.trimmingCharacters(in: .whitespacesAndNewlines), !x.isEmpty { out.append(x) }
        }
        return out
    }

    /// Without the model: the same words, minus the sounds between them.
    static func tidy(_ s: String) -> String {
        var t = s.replacingOccurrences(of: "(?i)(?<!\\p{L})(э+|м{2,}|ну вот|короче говоря|как бы|типа)(?!\\p{L}),?\\s*", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "[ \\t]+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespacesAndNewlines)
        return t.capitalizedFirst
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "<think>[\\s\\S]*?(</think>|$)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "(?m)^#+ .*$", with: "", options: .regularExpression)
            .replacingOccurrences(of: "**", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whole sentences, short enough for the model to rewrite without losing the thread.
    static func split(_ s: String, size: Int = 4000) -> [String] {
        guard s.count > size else { return [s] }
        var out = [""]
        for x in sentences(s) {
            if out[out.count - 1].count + x.count > size, !out[out.count - 1].isEmpty { out.append("") }
            out[out.count - 1] += (out[out.count - 1].isEmpty ? "" : " ") + x
        }
        return out
    }

    // MARK: The questions

    /// A 2B model left to itself asks "Как вы чувствовали, когда". It gets the beginning of each question and only
    /// says which moment it is about. The next time around the beginnings are others.
    static let rounds: [[Chapter.Aspect: String]] = [
        [.feeling: "Что вы почувствовали, когда ", .detail: "Что вы видели и слышали вокруг, когда ", .meaning: "Что изменилось для вас после того, как "],
        [.feeling: "Что вы чувствуете сейчас, когда вспоминаете, как ", .detail: "Какие запахи и мелочи вы помните из того дня, когда ", .meaning: "Почему вам так запомнилось, как "],
        [.feeling: "О чём вы думали в ту минуту, когда ", .detail: "Кто был рядом и что говорил, когда ", .meaning: "Что бы вы сказали себе тогдашнему о том дне, когда "],
    ]

    static let asking = """
    Ты бережный собеседник и помогаешь человеку записать книгу о его жизни. Тебе дают воспоминание и начала трёх вопросов. Закончи каждый вопрос: назови один конкретный момент из этого рассказа, лучше три разных. Пиши коротко, обращайся к рассказчику на «вы», а о других людях — как в рассказе. Бери только то, что в рассказе есть.

    Воспоминание: Отец учил меня плавать на Волге. Я нахлебался воды и вылез на берег, а он сказал, что завтра мы снова пойдём.
    feeling: Что вы почувствовали, когда …
    detail: Что вы видели и слышали вокруг, когда …
    meaning: Что изменилось для вас после того, как …
    {"feeling": "отец сказал, что завтра вы снова пойдёте", "detail": "вы вылезли на берег Волги", "meaning": "отец научил вас плавать"}
    """

    static let grammar = #"""
    root ::= "{\"feeling\": \"" q "\", \"detail\": \"" q "\", \"meaning\": \"" q "\"}"
    q ::= [^"\\?.!\x7F\x00-\x1F]{8,110}
    """#

    /// New questions, never one that was asked before.
    static func questions(about text: String, asked: [Chapter.Question], time: String, engine: LLMEngine?) async -> [Chapter.Question] {
        var out: [Chapter.Question] = []
        let russian = AnalysisService.matchesLanguage(text, code: "ru")
        if time.isEmpty, !asked.contains(where: { $0.aspect == .time }) { out.append(.init(aspect: .time, text: Chapter.Aspect.time.spare(russian: russian)[0])) }
        let round = asked.filter { $0.aspect == .feeling }.count, aspects: [Chapter.Aspect] = [.feeling, .detail, .meaning]
        var found: [String: Any] = [:]
        if let engine, round < rounds.count {
            let heads = aspects.map { "\($0.rawValue): \(rounds[round][$0]!)…" }.joined(separator: "\n")
            if let raw = try? await engine.complete(system: asking, user: "Воспоминание: \(text.prefix(5000))\n\(heads)", grammar: grammar, maxTokens: 220) { trace("questions", raw); found = JSONExtractor.object(from: raw) ?? [:] }
        }
        for aspect in aspects {
            let known = (asked + out).map(\.text)
            func isNew(_ q: String) -> Bool { !known.contains { CorrectionBook.key($0) == CorrectionBook.key(q) } }
            if let end = (found[aspect.rawValue] as? String).map(ending), isGood(end, about: text), isNew(rounds[round][aspect]! + end + "?") {
                out.append(.init(aspect: aspect, text: rounds[round][aspect]! + end + "?"))
            } else if let spare = aspect.spare(russian: russian).first(where: isNew) { out.append(.init(aspect: aspect, text: spare)) }
        }
        return out
    }

    private static func ending(_ s: String) -> String {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: " .,…"))
        // "Вы вылезли", but "Тамара отдала".
        return ["Вы", "Ваш", "Ваша", "Ваши"].contains(String(t.prefix { $0.isLetter })) ? t.prefix(1).lowercased() + t.dropFirst() : t
    }

    /// A moment of this very story, told to the one who lived it.
    static func isGood(_ end: String, about text: String) -> Bool {
        guard (8...80).contains(end.count), AnalysisService.matchesLanguage(end, code: "ru"), isSaid(end, in: text, atLeast: 0.7) else { return false }
        let own: Set = ["я", "мне", "меня", "мной", "мы", "нас", "нам", "нами", "мой", "моя", "мое", "мои", "наш", "наша", "ты", "тебя", "тебе", "твой", "когда", "как", "потому", "помните", "вспоминаете", "почувствовали"]
        return own.isDisjoint(with: PromiseRules.words(end)) && TaskReader.stems(end).count > 1
    }

    /// To begin with, when nothing comes to mind.
    static let openings = [
        loc("Расскажите о доме, в котором вы выросли."), loc("Какой день из детства вы помните лучше всего?"), loc("Кто научил вас чему-то важному и как это было?"),
        loc("Вспомните первую встречу с человеком, который изменил вашу жизнь."), loc("Когда вам было по-настоящему страшно?"), loc("Какое решение далось вам труднее всего?"),
        loc("Чем пахло у бабушки на кухне?"), loc("Каким был ваш первый рабочий день?"), loc("Когда вы смеялись до слёз?"), loc("О каком дне вы хотели бы рассказать внукам?"),
    ]
}
