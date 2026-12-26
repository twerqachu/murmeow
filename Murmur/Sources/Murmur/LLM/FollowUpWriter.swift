import Foundation

/// Finds out whether something important is left unsaid in an earlier recording, and asks about it.
enum FollowUpWriter {
    struct Note: Sendable {
        var text: String
        var recorded: Date
        /// What was asked before, with the answer if there was one.
        var asked: [(gap: FollowUp.Gap, question: String, answer: String?)] = []
        /// The last answer and when it was given.
        var latest: (text: String, date: Date)?
        /// People the user has already explained: nobody asks who they are.
        var known: [String] = []
        /// Questions about other recordings; the same one twice looks like a form.
        var elsewhere: [String] = []
    }

    /// In ten minutes of thinking aloud "завтра" is somewhere by chance, and the question came out as "что вы решили сделать
    /// с этим размышлением". Of a long note only the sentences with a plan or an errand are left; nil when there are none.
    static func focused(_ note: Note) -> Note? {
        guard note.text.split(whereSeparator: \.isWhitespace).count > 250 else { return note }
        let lines = PromiseFinder.sentences(Transcript(engineName: "", modelID: "", language: "", segments: [.init(start: 0, end: 0, text: note.text)]))
        let picked = TaskReader.candidates(lines, said: note.recorded, speaker: .me).suffix(4)
        guard !picked.isEmpty else { return nil }
        var out = note
        // The sentence before says what it is about.
        out.text = Set(picked.flatMap { [max(0, $0 - 1), $0] }).sorted().map { lines[$0].text }.joined(separator: " ")
        return out
    }

    /// Too short to be about anything, or in a language the questions are not written in.
    static func canAsk(_ text: String) -> Bool {
        text.split(whereSeparator: \.isWhitespace).count >= 8 && (AnalysisService.matchesLanguage(text, code: "ru") || English.speaks(text))
    }

    private static let russian = """
    Человек давно записал заметку. Реши, осталось ли в ней важное недосказанное, и если да, задай ему один короткий вопрос.
    outcome — он чего-то ждал или собирался сделать, и неизвестно, чем кончилось.
    reason — он что-то решил или сделал, и непонятно почему.
    who — важный человек или вещь названы, но непонятно, кто это или что это.
    plan — есть трудность или идея, и неизвестно, что он будет делать дальше.
    feeling — случилось важное для него событие, а что он чувствовал, не сказано.
    none — всё сказано: законченная история, рецепт, список, справка, мелочь. Тогда вопрос не нужен.
    Спрашивай на «вы», называй предмет словами заметки, не спрашивай о том, что уже сказано.

    Заметка (дней назад: 5): Завтра собеседование в архитектурном бюро, очень хочу туда попасть, готовил портфолио всю неделю.
    {"gap": "outcome", "question": "Как прошло собеседование в архитектурном бюро?"}

    Заметка (дней назад: 14): Блины: два яйца, стакан муки, два стакана молока, щепотка соли. Жарить на сильном огне.
    {"gap": "none"}

    Заметка (дней назад: 9): Размер ноги у Пети тридцать четыре, рост сто тридцать, полис лежит в синей папке.
    {"gap": "none"}

    Заметка (дней назад: 30): Решил больше не вести группу по вторникам, сказал об этом Марату.
    {"gap": "reason", "question": "Почему вы решили больше не вести группу по вторникам?"}

    Заметка (дней назад: 3): Ходили с детьми в зоопарк, видели жирафа, поели мороженого и вернулись довольные.
    {"gap": "none"}

    Заметка (дней назад: 7): Начальник снова отклонил мой проект, уже третий раз.
    {"gap": "plan", "question": "Что вы решили насчёт проекта, который отклонил начальник?"}
    """

    private static let english = """
    Someone recorded a note a while ago. Decide whether something important is left unsaid in it, and if so, ask them one short question.
    outcome — they were waiting for something or going to do it, and nobody knows how it ended.
    reason — they decided or did something, and it is not clear why.
    who — an important person or thing is named, but it is not clear who or what it is.
    plan — there is a difficulty or an idea, and it is unknown what they will do next.
    feeling — something that matters to them happened, and what they felt is not said.
    none — everything is said: a finished story, a recipe, a list, a fact, a trifle. No question is needed.
    Speak to them as "you", name the subject in the words of the note, never ask what has been said already.

    Note (days ago: 5): Interview at the architecture studio tomorrow, I really want to get in, I spent the whole week on my portfolio.
    {"gap": "outcome", "question": "How did the interview at the architecture studio go?"}

    Note (days ago: 14): Pancakes: two eggs, a glass of flour, two glasses of milk, a pinch of salt. Fry on high heat.
    {"gap": "none"}

    Note (days ago: 9): Pete's shoe size is two, he is four foot three, his insurance card is in the blue folder.
    {"gap": "none"}

    Note (days ago: 30): I decided to stop running the Tuesday group and told Mark about it.
    {"gap": "reason", "question": "Why did you decide to stop running the Tuesday group?"}

    Note (days ago: 3): Took the kids to the zoo, saw a giraffe, had ice cream and came home happy.
    {"gap": "none"}

    Note (days ago: 7): My boss turned down my project again, for the third time.
    {"gap": "plan", "question": "What have you decided about the project your boss turned down?"}
    """

    /// How a question may begin. Left to itself the model asks "Что вы собираетесь делать с…" about everything.
    private static func heads(_ g: FollowUp.Gap, _ russian: Bool) -> [String] {
        switch g {
        case .outcome: russian ? ["Как прош", "Чем закончил", "Удалось ли ", "Что в итоге "] : ["How did ", "Did ", "What came of "]
        case .reason: russian ? ["Почему вы "] : ["Why did you "]
        case .who: russian ? ["Кто такой ", "Кто такая ", "Кто такие ", "Что такое ", "Кем вам приходится "] : ["Who is ", "Who are ", "What is "]
        case .plan: russian ? ["Что вы решили насчёт ", "Что мешает ", "Какой следующий шаг "] : ["What have you decided about ", "What keeps you from ", "What is the next step "]
        case .feeling: russian ? ["Что вы почувствовали, когда ", "Что для вас значит "] : ["What did you feel when ", "What does it mean to you that "]
        }
    }

    /// What is not asked about any more cannot even be written.
    static func grammar(_ gaps: [FollowUp.Gap], russian: Bool, orNone: Bool = true) -> String {
        let kinds = gaps.map { g in "\"\(g.rawValue)\\\", \\\"question\\\": \\\"\" (" + heads(g, russian).map { "\"\($0)\"" }.joined(separator: " | ") + ")" }.joined(separator: " | ")
        return #"""
        root ::= "{\"gap\": \"" ( \#(orNone ? #""none\"}" | "# : "")( \#(kinds) ) q "?\"}" )
        q ::= [^"\\?!\x7F\x00-\x1F]{4,110}
        """#
    }

    /// nil when the recording is whole. Throws when the model could not answer, which decides nothing.
    static func next(_ note: Note, engine: LLMEngine, now: Date = .now, without: Set<FollowUp.Gap> = []) async throws -> FollowUp.Question? {
        guard let note = focused(note) else { return nil }
        let isRussian = AnalysisService.matchesLanguage(note.text, code: "ru")
        // How something ended is not known an hour later, and there is nothing to decide about a list of facts.
        let isOld = now.timeIntervalSince(note.recorded) > 20 * 3600, ahead = looksAhead(note.text), unsettled = isUnsettled(note.text), isFirst = note.asked.isEmpty
        var gaps = FollowUp.Gap.allCases.filter { g in !without.contains(g) && !note.asked.contains { $0.gap == g } && (g != .outcome || isOld) && (g != .plan || unsettled) }
        // A small model overlooks a plan in the middle of a note. The words for it are few, so they are looked for here.
        let sure: FollowUp.Gap? = !isFirst ? nil : isOld && ahead ? .outcome : unexplained(note.text)
        if let sure { gaps = [sure] }
        // The answer had something still to come itself: by now it may be known.
        let again = note.latest.map { looksAhead($0.text) } ?? false
        if again, let l = note.latest {
            guard now.timeIntervalSince(l.date) > 20 * 3600 else { return nil }
            gaps = [.outcome]
        }
        guard !gaps.isEmpty else { return nil }
        var user = isRussian ? "Заметка (\(age(note.recorded, now, true))): \(note.text.prefix(4000))" : "Note (\(age(note.recorded, now, false))): \(note.text.prefix(4000))"
        // Then only the answer matters, not where it all began.
        if again, let l = note.latest { user = isRussian ? "Заметка (\(age(l.date, now, true))): \(l.text)" : "Note (\(age(l.date, now, false))): \(l.text)" }
        for a in again ? [] : note.asked {
            user += isRussian ? "\nСпросили: \(a.question)\nОтветил: \(a.answer ?? "не захотел отвечать")" : "\nAsked: \(a.question)\nAnswered: \(a.answer ?? "did not want to say")"
        }
        let raw = try await engine.complete(system: isRussian ? russian : english, user: user, grammar: grammar(gaps, russian: isRussian, orNone: sure == nil && !again), maxTokens: 120)
        #if DEBUG
        if UserDefaults.standard.string(forKey: "MurmurNotebooks") != nil { print("[Murmur] raw follow-up:", raw) }
        #endif
        guard let o = JSONExtractor.object(from: raw), let gap = (o["gap"] as? String).flatMap(FollowUp.Gap.init) else { return nil }
        guard let q = (o["question"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), isGood(q, note) else { return nil }
        if gap == .who, note.known.contains(where: { PersonName.isNamed($0, in: q) }) { return try await next(note, engine: engine, now: now, without: without.union([.who])) }
        return gaps.contains(gap) ? .init(gap: gap, text: q.capitalizedFirst) : nil
    }

    /// An idea, a wish or a trouble without an end.
    static func isUnsettled(_ text: String) -> Bool {
        CorrectionBook.key(text).range(of: "(?<!\\p{L})(?:иде[яиюей]+|хочу|хотел|хотим|мечта|не знаю|не понимаю|не могу|думаю|подумать|решить|решил|откладыва|проблем|опять|снова|поруг|поссор|отклонил|отказал|сомнева|idea|want|wish|dream|don't know|not sure|can't|thinking|decided?|putting off|problem|again|argued|fight|turned down|refused)", options: .regularExpression) != nil
    }

    /// The surest of those words: a decision without a reason, a trouble without a way out.
    private static func unexplained(_ text: String) -> FollowUp.Gap? {
        let s = CorrectionBook.key(text)
        func has(_ p: String) -> Bool { s.range(of: "(?<!\\p{L})(?:\(p))", options: .regularExpression) != nil }
        if has("не знаю, (?:как|что)|идея(?!\\p{L})|откладываю|поругал|поссорил|don't know (?:what|how)|my idea|argued with") { return .plan }
        if has("решила? |решили не |отказал(?:ся|ась) |i decided|we decided not"), !has("потому что|так как|поэтому|because|since ") { return .reason }
        return nil
    }

    /// Something was still to come when it was said.
    static func looksAhead(_ text: String) -> Bool {
        let s = CorrectionBook.key(text)
        func has(_ p: String, in s: String) -> Bool { s.range(of: "(?<!\\p{L})(?:\(p))", options: .regularExpression) != nil }
        if has("завтра|послезавтра|надеюсь|обещал|через (?:\\p{L}+ )?(?:день|дня|дней|недел|месяц)|на следующей неделе|в следующем|жду |ждем |ждём |собираюсь|собираемся|планирую|tomorrow|next (?:week|month)|waiting for|i hope|promised|i'm going to|we're going to", in: s) { return true }
        // "В субботу везём", but not "в субботу ходили".
        return s.components(separatedBy: CharacterSet(charactersIn: ".,;!?—")).contains { part in
            has("во? (?:понедельник|вторник|среду|четверг|пятницу|субботу|воскресенье)", in: part) && !has("\\p{L}+(?:л|ла|ло|ли|лся|лась|лись)(?!\\p{L})", in: part)
        }
    }

    /// Words of the questions themselves: they say nothing about the recording.
    private static let common: Set<String> = ["что", "как", "почему", "зачем", "кто", "вы", "вас", "вам", "ваш", "собираетесь", "делать", "дальше", "чувствовали", "прошла", "прошло", "прошел", "произошло", "когда", "чем", "кончилось", "закончилось", "такой", "такая", "решили", "насчет", "мешает", "следующий", "шаг", "удалось", "итоге", "почувствовали", "значит", "приходится", "what", "how", "why", "who", "did", "you", "your", "are", "going", "about", "the", "with", "feel", "decide", "when", "was", "that", "this", "happened", "decided", "have", "keeps", "from", "next", "step", "came", "mean", "does"]

    /// About this very recording, and new.
    static func isGood(_ q: String, _ note: Note) -> Bool {
        let known = note.text + " " + note.asked.map { $0.question + " " + ($0.answer ?? "") }.joined(separator: " ")
        guard (12...150).contains(q.count), q.hasSuffix("?"), AnalysisService.matchesLanguage(q, code: AnalysisService.matchesLanguage(note.text, code: "ru") ? "ru" : "en"),
              q.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.count > 2 && !common.contains(CorrectionBook.key(String($0))) && (AnalysisService.isMentioned(String($0), in: known) || !TaskReader.stems(String($0)).isDisjoint(with: TaskReader.stems(known))) }), !note.asked.contains(where: { TaskReader.same($0.question, q) }) else { return false }
        // "С этим разговором", "насчёт темы": about nothing in particular.
        guard CorrectionBook.key(q).range(of: "(?<!\\p{L})(?:(?:эт|ваш)\\p{L}+ (?:разговор|размышлен|запис|замет|мысл|рассужден|тем)|тем[аыуе](?!\\p{L})|вы думаете о том|(?:this|your) (?:conversation|note|recording|thought|reflection|topic))", options: .regularExpression) == nil,
              !note.elsewhere.contains(where: { TaskReader.same($0, q) }) else { return false }
        // No names out of thin air.
        return q.split { !$0.isLetter && !$0.isNumber }.map(String.init).enumerated().allSatisfy { i, w in
            i == 0 || !(w.first?.isUppercase == true && w.count > 2 || w.first?.isNumber == true) || AnalysisService.isMentioned(w, in: known)
        }
    }

    private static func age(_ d: Date, _ now: Date, _ russian: Bool) -> String {
        let days = Int(now.timeIntervalSince(d) / 86400)
        if days < 1 { return russian ? "сегодня" : "today" }
        return russian ? "дней назад: \(days)" : "days ago: \(days)"
    }

    // MARK: The language of the interface

    static func isCyrillic(_ s: String) -> Bool { s.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } }

    private static let toEnglish = """
    Translate the question into natural English. Keep the meaning and who it is about, write names in Latin letters. Speak to the person as "you". Write only the question.

    Как прошло собеседование в архитектурном бюро?
    How did the interview at the architecture studio go?

    Почему вы решили больше не вести группу с Маратом?
    Why did you decide to stop running the group with Marat?
    """

    private static let toRussian = """
    Переведи вопрос на естественный русский язык. Сохрани смысл и то, о ком он, имена пиши кириллицей. Обращайся к человеку на «вы». Напиши только сам вопрос.

    How did the interview at the architecture studio go?
    Как прошло собеседование в архитектурном бюро?

    Why did you decide to stop running the group with Mark?
    Почему вы решили больше не вести группу с Марком?
    """

    /// nil when what came out is not one question in the right letters.
    static func translate(_ q: String, russian: Bool, engine: LLMEngine) async -> String? {
        let letters = russian ? "[^A-Za-z?!\\x7F\\x00-\\x1F]" : #"[^\u0400-\u04FF?!\x7F\x00-\x1F]"#
        guard let raw = try? await engine.complete(system: russian ? toRussian : toEnglish, user: q, grammar: "root ::= \(letters){8,200} \"?\"", maxTokens: 120) else { return nil }
        #if DEBUG
        if UserDefaults.standard.string(forKey: "MurmurNotebooks") != nil { print("[Murmur] translated:", q, "→", raw) }
        #endif
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasSuffix("?"), t.count >= 8, isCyrillic(t) == russian else { return nil }
        return t.capitalizedFirst
    }

    // MARK: The answer

    /// "Да, взяли" says nothing without its question.
    static func fact(_ a: ChapterWriter.Answer, female: Bool?, engine: LLMEngine?) async -> String {
        guard AnalysisService.matchesLanguage(a.text, code: "ru") else { return ChapterWriter.tidy(a.text) }
        return await ChapterWriter.statement(a, female: female, engine: engine)
    }
}
