import Foundation

/// Grammar that tells a promise from everything else. Russian verbs name their subject in the
/// ending ("пришлю", "пришлёшь", "пришлёт"), so who promises can simply be read off.
enum PromiseRules {
    enum Subject: Equatable { case me, you, third }

    struct Candidate: Equatable {
        var line: Int
        var subject: Subject
        /// The other side, when the rules know it already; English ones do.
        var person: String?
    }

    /// `strict`: the user turns down nearly everything found, so in their own notes only a named day or an outright promise counts.
    static func candidates(_ lines: [PromiseFinder.Sentence], speaker: Speaker, people: [String], strict: Bool = false) -> [Candidate] {
        var out: [Candidate] = []
        for (i, line) in lines.enumerated() {
            if English.reads(line.text) {
                for f in English.promises(lines, i, speaker: speaker, people: people, strict: strict) { out.append(Candidate(line: i, subject: f.subject, person: f.person)) }
                continue
            }
            let before = i > 0 && lines[i - 1].opens ? words(lines[i - 1].text) : []
            let w = words(line.text)
            let outright = w.contains { x in ["обеща", "пообеща", "договорил"].contains { x.hasPrefix($0) } }
            // Thinking aloud goes on for lines and is full of "если".
            if !outright, w.count > 26 || w.contains("если") || strict && speaker == .me && DueDate.parse(line.text, said: .now) == nil { continue }
            for s in subjects(w, question: line.text.hasSuffix("?"), before: before, speaker: speaker, people: people) {
                out.append(Candidate(line: i, subject: s))
            }
        }
        return out
    }

    static func words(_ s: String) -> [String] {
        CorrectionBook.key(s).replacingOccurrences(of: "’", with: "'").split { !$0.isLetter && !$0.isNumber && $0 != "'" }.map(String.init)
    }

    // MARK: One line

    private static func subjects(_ w: [String], question: Bool, before: [String], speaker: Speaker, people: [String]) -> [Subject] {
        let text = " " + w.joined(separator: " ") + " "
        func has(_ list: [String]) -> Bool { list.contains { text.contains(" " + $0) } }
        // "Не обещаю", "может быть, приду", "помогла бы".
        if has(["не обеща", "может быть ", "может я ", "бы ", "если получится "]) { return [] }
        let agreed = has(agreement) || before.contains { b in agreement.contains { b.hasPrefix($0) } }
        if question && !agreed { return [] }

        var found: [Subject] = []
        for (i, word) in w.enumerated() where !(i > 0 && ["не", "давай", "давайте"].contains(w[i - 1])) {
            guard let form = form(word) else { continue }
            let known = roots.contains { word.hasPrefix($0) } && !(word == "скажу" && w.contains("честно"))
            switch form {
            case .me:
                guard known || (agreed && word.hasPrefix("плачу")) else { continue }
                // A message is meant for its listener; in a note to oneself it takes someone else to promise to.
                if speaker != .me || agreed || has(others) || before.contains { ["ребят", "всем", "коллеги", "друзья"].contains($0.hasPrefix("ребят") ? "ребят" : $0) } || mentions(w, people) { add(.me) }
            case .you:
                if agreed, known { add(.you) }
            case .third:
                guard known else { continue }
                // "Она проверяет, куда уйти" is how things are, not a promise: it takes a name or someone it is made to.
                guard perfective(word) else { continue }
                if agreed || has(["мне ", "нам "]) || w[..<i].contains(where: { names($0, people) }) { add(.third) }
            }
        }
        if has(["беру на себя ", "с меня "]) { add(.me) }
        if has(["с тебя ", "берешь на себя "]) { add(.you) }
        if !found.isEmpty { return found }

        // "Обещал прислать", "должен показать": the verb itself says nothing, the subject stands before it.
        guard let at = w.firstIndex(where: { x in commitments.contains { x.hasPrefix($0) } }),
              w[at...].dropFirst().contains(where: isInfinitive) || w[at].hasPrefix("должн") || w[at].hasPrefix("должен") && has(["за "]) else { return [] }
        let head = w[..<at]
        // "Поводок должен быть короткий": an obligation is a promise only when it is clear whose.
        if w[at].hasPrefix("долж"), !head.isEmpty, !head.contains(where: { ["я", "ты", "вы", "он", "она", "они"].contains($0) || names($0, people) }) { return [] }
        // "Герой обещает жене вернуться" is a story; "он обещает мне" is not.
        if form(w[at]) == .third { return has(["мне ", "нам "]) ? [.third] : [] }
        if w[at] == "обещаю" || w[at] == "пообещаю" || head.contains("я") { return [.me] }
        if head.contains("ты") || head.contains("вы") { return [.you] }
        if head.contains("он") || head.contains("она") || head.contains("они") { return [.third] }
        // "Олег обещал", but "Маме пообещал": the one who gets it is in another case.
        if head.contains(where: { names($0, people) }) { return [.third] }
        // "Обещал маме приехать" in a note, "спасибо, что согласился" in a message.
        if case .person = speaker { return has(["спасибо", "здорово", "класс", "круто", "хорошо что", "рад"]) ? [.you] : [.me] }
        return [head.contains("мне") ? .third : .me]

        func add(_ s: Subject) { if !found.contains(s) { found.append(s) } }
    }

    // MARK: Words

    /// Who does it, by the ending. Imperatives ("пришли", "пришлите") and the past are not forms of a promise.
    static func form(_ w: String) -> Subject? {
        guard w.count > 3 else { return nil }
        let v = w.hasSuffix("ся") || w.hasSuffix("сь") ? String(w.dropLast(2)) : w
        if v.hasSuffix("дам") { return .me }
        if v.hasSuffix("даст") || v.hasSuffix("дадут") { return .third }
        if v.hasSuffix("шь") { return .you }
        if v.hasSuffix("ете") { return .you }
        if v.hasSuffix("у") || v.hasSuffix("ю") || v.hasSuffix("ем") || v.hasSuffix("им") { return ["посмотрим", "увидим", "узнаем", "скажем"].contains(w) ? nil : .me }
        if v.hasSuffix("ет") || v.hasSuffix("ит") || v.hasSuffix("ут") || v.hasSuffix("ют") || v.hasSuffix("ят") || v.hasSuffix("ат") { return .third }
        return nil
    }

    /// "Пришлю", "пришлёшь": a thing people do for each other, in the given person.
    static func promises(_ w: String, as s: Subject) -> Bool { form(w) == s && roots.contains { w.hasPrefix($0) } && perfective(w) }

    /// "Пришли", "посмотрите".
    static func asks(_ w: String) -> Bool { w.count > 4 && ["и", "ите", "й", "йте"].contains { w.hasSuffix($0) } && roots.contains { w.hasPrefix($0) } }

    /// "Проверяет", "приглашает" go on now; "сделает", "узнает" are still ahead.
    static func perfective(_ w: String) -> Bool {
        let v = w.hasSuffix("ся") || w.hasSuffix("сь") ? String(w.dropLast(2)) : w
        guard ["аю", "яю", "аешь", "яешь", "ает", "яет", "аем", "яем", "аете", "яете", "ают", "яют"].contains(where: v.hasSuffix) else { return true }
        return ["сдела", "додела", "узна", "передела", "подпиш"].contains { v.hasPrefix($0) } && !v.hasPrefix("узнав")
    }

    /// The word is somebody's name the way a subject stands: "Олег", "мама", not "Олегу".
    private static func names(_ w: String, _ people: [String]) -> Bool {
        people.contains { CorrectionBook.key($0).split(separator: " ").first.map(String.init) == w } || PersonName.isKnown(w) || PersonName.isKin(w) && CorrectionBook.key(PersonName.base(w)) == w
    }

    static func isInfinitive(_ w: String) -> Bool {
        let v = w.hasSuffix("ся") || w.hasSuffix("сь") ? String(w.dropLast(2)) : w
        return v.count > 3 && (v.hasSuffix("ть") || v.hasSuffix("ти") || v.hasSuffix("чь"))
    }

    /// Things people do for each other. Trips, sleep and work are left out on purpose.
    private static let roots = """
    пришл скин кину кинет отправл отправит отправят перешл вышл верн отда перевед заплач оплач оплат плачу привез принес довез отвез завез \
    подвез заед заеха забер встреч встрет позвон звякн перезвон набер напиш отпиш отвеч ответ сообщ расскаж покаж переда сдела \
    додела подготов приготов напомн узна выясн уточн провер посмотр глян погляж помог помож закаж купл купит купим найд поищ \
    договорю спрош спрос поговор запиш забронир бронир оформ подпиш созвон организу сдам сдаст доработ исправ поправ почин поменя выложу \
    выложит вылож загруж добавл добав подбер посиж приед прид одолж занес познаком направл направит предостав составл состав \
    закро закончу закончит скажу дам даст дад разбер реш свяж пригла подстрах выполн вынес постара поделю поделит
    """.split(whereSeparator: \.isWhitespace).map(String.init)

    private static let commitments = ["обеща", "пообеща", "согласил", "взялся", "взялась", "взялись", "договорил", "должен", "должна", "должны", "вызвал", "поклял"]
    private static let agreement = commitments + ["договар", "решили", "сказал", "говорил", "условил"]
    private static let others = ["ребят", "коллеги ", "его ", "ее ", "тебе ", "вам ", "тебя ", "вас ", "ему ", "ей ", "им ", "ней ", "ним ", "нему ", "него ", "нее "]

    static func pointsBack(_ line: String) -> Bool {
        let text = " " + words(line).joined(separator: " ") + " "
        return others.contains { text.contains(" " + $0) }
    }

    // MARK: People

    /// The relatives and roles people call by a common noun.
    private static let relations = [("мам", "Мама"), ("матер", "Мама"), ("пап", "Папа"), ("отц", "Папа"), ("сын", "Сын"), ("дочк", "Дочка"), ("дочер", "Дочка"),
                                    ("брат", "Брат"), ("сестр", "Сестра"), ("жен", "Жена"), ("муж", "Муж"), ("бабушк", "Бабушка"), ("дедушк", "Дедушка"),
                                    ("начальни", "Начальник"), ("шеф", "Шеф"), ("тещ", "Тёща"), ("свекров", "Свекровь"), ("тет", "Тётя"), ("дяд", "Дядя")]

    /// Known people named in the words, last one first.
    static func named(_ w: [String], _ people: [String]) -> [String] {
        w.reversed().compactMap { x in
            people.first { p in CorrectionBook.key(p).split(separator: " ").first.map { stem(String($0)) == stem(x) && !stem(x).isEmpty } == true }
                ?? relations.first { x.hasPrefix($0.0) && x.count <= $0.0.count + 3 }?.1
        }
    }

    private static func mentions(_ w: [String], _ people: [String]) -> Bool { !named(w, people).isEmpty }

    /// The word without its case ending: "Викой" and "Вике" both give "вик".
    static func stem(_ w: String) -> String {
        for ending in ["ой", "ей", "ом", "ем", "ою", "а", "я", "о", "е", "у", "ю", "ы", "и", "ь", "й"] where w.hasSuffix(ending) && w.count - ending.count > 1 {
            return String(w.dropLast(ending.count))
        }
        return w
    }
}
