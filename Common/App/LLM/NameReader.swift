import Foundation
import NaturalLanguage

/// Names in a transcript as the language model reads them, in a question of their own. Asked for
/// everything at once, a 2B model writes the list between a summary and advice and gets careless.
/// It finds nearly every name but also takes plain words for names, so each one has to prove itself.
enum NameReader {
    typealias Kind = RecordingAnalysis.EntityKind

    static let system = """
    Ты находишь имена собственные в расшифровке голосовой заметки и раскладываешь их по видам. Расшифровка сделана машиной: имя может быть написано с маленькой буквы.
    Пиши имена в именительном падеже, как называют: "Катей" → "Катя", "в Казани" → "Казань". У каждого имени "who" — кто или что это по тексту, 1-4 слова, или пустая строка.
    people: люди: имена, фамилии, прозвища, родственники.
    organizations: компании, банки, магазины, клиники, рестораны.
    places: города, страны, улицы, районы.
    products: приложения, сервисы, лекарства, машины, книги, фильмы, проекты, у которых есть название.
    events: конференции и праздники, у которых есть название.
    Обычные слова (врач, работа, сайт, квартира, отчёт, созвон, встреча) не имена. Чаще всего большая часть списков пустая.

    Текст: С Викой ездили в Суздаль. Она взяла билеты в сбере, а Нурофен забыла. Её брат Фёдор Гусев делает сервис Компас, покажет его на встрече.
    {"people": [{"name": "Вика", "who": "ездила в Суздаль"}, {"name": "Фёдор Гусев", "who": "брат Вики"}], "organizations": [{"name": "Сбер", "who": "банк"}], "places": [{"name": "Суздаль", "who": "место поездки"}], \
    "products": [{"name": "Нурофен", "who": "лекарство"}, {"name": "Компас", "who": "сервис Фёдора"}], "events": []}

    Текст: Весь день убирался, устал. Надо бы купить новый стол и наконец выспаться.
    {"people": [], "organizations": [], "places": [], "products": [], "events": []}
    """

    /// The answer cannot take any other shape.
    static let grammar = #"""
    root ::= "{\"people\": " list ", \"organizations\": " list ", \"places\": " list ", \"products\": " list ", \"events\": " list "}"
    list ::= "[" (item (", " item){0,19})? "]"
    item ::= "{\"name\": \"" [^"\\\x7F\x00-\x1F]{2,60} "\", \"who\": \"" [^"\\\x7F\x00-\x1F]{0,60} "\"}"
    """#

    private static let fields: [(String, Kind)] = [("people", .person), ("organizations", .organization), ("places", .place), ("products", .product), ("events", .event)]

    static func read(_ text: String, engine: LLMEngine) async throws -> [RecordingAnalysis.Entity] {
        var out: [RecordingAnalysis.Entity] = []
        let english = English.speaks(text)
        // An hour of talk is read in ten bigger pages rather than thirty small ones.
        for part in parts(text, size: min(6000, max(1500, text.count / 10))) {
            out += parse(try await engine.complete(system: english ? English.Names.system : system, user: (english ? "Text: " : "Текст: ") + part, grammar: grammar, maxTokens: 900))
        }
        return out
    }

    /// Item by item: an answer cut short still gives what it had.
    static func parse(_ raw: String) -> [RecordingAnalysis.Entity] {
        var out: [RecordingAnalysis.Entity] = []
        let starts = fields.compactMap { f in raw.range(of: "\"\(f.0)\": [").map { ($0, f.1) } }
        for (i, (from, kind)) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1].0.lowerBound : raw.endIndex
            guard from.upperBound <= end, let re = try? NSRegularExpression(pattern: #"\{"name"[^{}]*\}"#) else { continue }
            for m in re.matches(in: raw, range: NSRange(from.upperBound..<end, in: raw)) {
                guard let r = Range(m.range, in: raw), let o = (try? JSONSerialization.jsonObject(with: Data(raw[r].utf8))) as? [String: String] else { continue }
                func t(_ k: String) -> String { (o[k] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: " .,;:«»\"")) }
                if t("name").count > 1 { out.append(.init(kind: kind, name: t("name"), detail: t("who"))) }
            }
        }
        return out
    }

    /// A page at a time: over a long text the list gets sketchy.
    static func parts(_ text: String, size: Int) -> [String] {
        var out: [String] = [], now = ""
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { s, _, _, _ in
            guard let s else { return }
            if now.count + s.count > size, !now.isEmpty { out.append(now); now = "" }
            now += s
        }
        return now.isEmpty ? out : out + [now]
    }

    // MARK: Proof

    /// Keeps the names that really are in the text and really are names, each called and sorted right,
    /// and adds the sure ones the model passed over. Dates are read by rule, not by the model.
    static func settle(_ found: [RecordingAnalysis.Entity], in text: String, model: EntityModel?, head: EntityModel.Head?) -> [RecordingAnalysis.Entity] {
        if English.speaks(text) { return English.Names.settle(found, in: text) }
        let chars = Array(text), ranges = EntityModel.words(text), words = ranges.map { String(text[$0]) }
        let at = ranges.map { text.distance(from: text.startIndex, to: $0.lowerBound) }
        let links = EntityLinks.find(in: text, model: model, head: head)
        let known = lemmas(text)
        func link(_ w: Range<Int>) -> EntityLinks.Link? { links.first { l in l.kind != .date && w.contains { l.range.contains(at[$0]) } } }
        func opens(_ i: Int) -> Bool { i == 0 || [".", "!", "?", "…"].contains(words[i - 1]) }

        var out: [RecordingAnalysis.Entity] = []
        func add(_ e: RecordingAnalysis.Entity) {
            if let i = out.firstIndex(where: { EntityFinder.same($0.name, e.name) }) {
                // "Андрей" and "Андрей Смирнов" are one; the full name stays.
                if e.kind == out[i].kind, e.name.count > out[i].name.count { out[i].name = e.name }
                if out[i].detail.isEmpty { out[i].detail = e.detail }
            } else { out.append(e) }
        }

        for e in found {
            var parts = EntityModel.words(e.name).map { String(e.name[$0]) }
            // "Проект Маяк" is called Маяк, "фонд Восток" is Восток.
            // "Планёрка по Маяку" is about Маяк.
            while parts.count > 1, titles.contains(CorrectionBook.key(parts[0])) || plain.contains(CorrectionBook.key(parts[0])) || ["по", "с", "в", "на", "о", "для"].contains(parts[0]) { parts.removeFirst() }
            guard let w = place(parts, words) else { continue }
            let l = link(w), first = w.lowerBound
            let heard = String(chars[at[first]..<(at[w.upperBound - 1] + words[w.upperBound - 1].count)])
            let single = w.count == 1 ? CorrectionBook.key(words[first]) : ""
            guard !plain.contains(single), !AnalysisService.isPlaceholder(heard) else { continue }
            let kin = PersonName.isKin(PersonName.base(heard))
            let capital = w.contains { words[$0].first?.isUppercase == true && !opens($0) }
            // A word no dictionary has: "инвитро", "конкор". Slang is not in them either, so events need a capital.
            let strange = e.kind != .event && w.contains { words[$0].count > 3 && !known.contains(at[$0]) }
            guard kin || capital || l != nil || strange else { continue }

            var kind = e.kind
            if let l {
                kind = l.kind
            } else if let told = clues.first(where: { c in EntityModel.words(e.detail).contains { e.detail[$0].lowercased().hasPrefix(c.0) } }) {
                // "Дюна" among the events but described as a film: the description is right more often.
                kind = told.1
            }
            if kin || (w.count == 1 && l == nil && PersonName.isKnown(PersonName.base(heard))) { kind = .person }
            // Not a name anyone has heard and the small model is silent: the kind is only a guess, and a person is the worst one.
            if kind == .person, l == nil, !kin, !capital { continue }
            let name: String
            if kind == .person {
                let base = PersonName.base(heard)
                // The model's own form is good when it differs only in the ending.
                name = base != heard || PersonName.isKnown(base) ? base : parts.joined(separator: " ")
            } else {
                var called = KnownNames.kind(of: heard) != nil ? l?.name ?? parts.joined(separator: " ") : parts.joined(separator: " ")
                // "На Хайлоаде" left as it was said: a word no dictionary has is taken for a masculine one.
                if w.count == 1, called == heard, heard.hasSuffix("е"), first > 0, ["в", "во", "на", "о", "об"].contains(CorrectionBook.key(words[first - 1])), !known.contains(at[first]) { called.removeLast() }
                // "Октавию", "на Соколе": the dictionary knows how it is called. Only for a word left as it was heard.
                if w.count == 1, called == heard, l == nil || KnownNames.kind(of: heard) == nil {
                    let base = EntityFinder.base(heard, .place, in: text)
                    // "Патриаршие" is not "Патриарший".
                    if heard.hasSuffix("ию") { called = heard.dropLast() + "я" } else if !base.hasSuffix("ий"), !base.hasSuffix("ый"), CorrectionBook.key(base).dropLast(2) == CorrectionBook.key(heard).prefix(max(0, base.count - 2)) || CorrectionBook.key(heard).hasPrefix(CorrectionBook.key(base)) { called = base }
                }
                name = called
            }
            add(.init(kind: kind, name: name.prefix(1).uppercased() + name.dropFirst(), detail: says(e.detail) ? e.detail : ""))
        }

        // What the model passed over, when there is no doubt.
        for l in links where l.kind != .date {
            let first = l.name.split(separator: " ").first.map(String.init) ?? l.name
            let sure = l.kind == .person ? PersonName.isKnown(first) || PersonName.isKin(l.name) : KnownNames.kind(of: l.name) == l.kind
            if sure { add(.init(kind: l.kind, name: l.name.prefix(1).uppercased() + l.name.dropFirst(), detail: "")) }
        }
        // Relatives are a short list of words: no reason to miss any.
        for w in words where PersonName.isKin(w) { add(.init(kind: .person, name: PersonName.base(w), detail: "")) }
        var seen = Set<String>()
        for l in links where l.kind == .date {
            // How long, not when: "залог за два месяца", "закрываем квартал".
            if l.name.range(of: #"^(два|две|три|четыре|пять|шесть|\d+) (дня|дней|недели|недель|месяца|месяцев|года|лет)$|^квартал$"#, options: [.regularExpression, .caseInsensitive]) != nil { continue }
            let name = day(l.name)
            if seen.insert(CorrectionBook.key(name)).inserted { out.append(.init(kind: .date, name: name, detail: "")) }
        }
        return out
    }

    /// "Пятницу" is Пятница and "следующей неделе" Следующая неделя; "12 апреля" and "до конца месяца" stay as they are.
    static func day(_ said: String) -> String {
        var w = EntityModel.words(said).map { String(said[$0]).lowercased() }
        let bare = w.count == 1 || w.count == 2 && next.contains { w[0].hasPrefix($0.0) }
        // "Двадцатого", "первому июня": the day is Двадцатое, Первое июня. "Конца месяца" is Конец месяца.
        if let f = w.first, w.count <= 3, f.count > 5, f.hasSuffix("ого") || f.hasSuffix("ому") || f.hasSuffix("ьего") || f.hasSuffix("ьему") {
            w[0] = f.hasSuffix("ьего") || f.hasSuffix("ьему") ? f.dropLast(3) + "е" : f.dropLast(3) + "ое"
        }
        if w.count == 3, ["двадцать", "тридцать"].contains(w[0]), w[1].hasSuffix("ого") || w[1].hasSuffix("ому") || w[1].hasSuffix("ьего") || w[1].hasSuffix("ьему") {
            w[1] = w[1].dropLast(3) + (w[1].hasSuffix("ьего") || w[1].hasSuffix("ьему") ? "е" : "ое")
            let out = w.joined(separator: " ")
            return out.prefix(1).uppercased() + out.dropFirst()
        }
        if w.first == "конца" || w.first == "концу" { w[0] = "конец" }
        if w[0] != CorrectionBook.key(EntityModel.words(said).first.map { String(said[$0]) } ?? ""), !bare || w.count == 1 {
            let out = w.joined(separator: " ")
            return out.prefix(1).uppercased() + out.dropFirst()
        }
        guard bare, let last = w.last, let d = days.first(where: { last.hasPrefix($0.0) }) else { return said.prefix(1).uppercased() + said.dropFirst() }
        w[w.count - 1] = d.1
        if w.count == 2, let n = next.first(where: { w[0].hasPrefix($0.0) }) { w[0] = n.1 + (d.1.last == "а" || d.1.last == "я" || d.1 == "осень" ? "ая" : ["лето", "утро"].contains(d.1) ? "ее" : d.1 == "выходные" ? "ие" : n.0 == "прошл" ? "ый" : "ий") }
        let out = w.joined(separator: " ").replacingOccurrences(of: "прошлее", with: "прошлое").replacingOccurrences(of: "прошлие", with: "прошлые")
        return out.prefix(1).uppercased() + out.dropFirst()
    }

    private static let next = [("следующ", "следующ"), ("прошл", "прошл"), ("ближайш", "ближайш")]
    private static let days = [("понедельник", "понедельник"), ("вторник", "вторник"), ("сред", "среда"), ("четверг", "четверг"), ("пятниц", "пятница"), ("суббот", "суббота"), ("воскресень", "воскресенье"),
        ("январ", "январь"), ("феврал", "февраль"), ("март", "март"), ("апрел", "апрель"), ("мая", "май"), ("мае", "май"), ("июн", "июнь"), ("июл", "июль"), ("август", "август"), ("сентябр", "сентябрь"),
        ("октябр", "октябрь"), ("ноябр", "ноябрь"), ("декабр", "декабрь"), ("недел", "неделя"), ("месяц", "месяц"), ("год", "год"), ("осен", "осень"), ("весн", "весна"), ("зим", "зима"), ("лет", "лето"), ("выходн", "выходные")]

    /// Where the name stands in the text, whatever its ending.
    private static func place(_ parts: [String], _ words: [String]) -> Range<Int>? {
        guard !parts.isEmpty, parts.count <= words.count else { return nil }
        func near(_ a: String, _ b: String) -> Bool {
            let x = CorrectionBook.key(a), y = CorrectionBook.key(b)
            if x == y || CorrectionBook.key(PersonName.base(a)) == CorrectionBook.key(PersonName.base(b)) { return true }
            let common = zip(x, y).prefix { $0 == $1 }.count
            return common >= 3 && common >= max(x.count, y.count) - 3
        }
        return (0...(words.count - parts.count)).first { i in parts.indices.allSatisfy { near(words[i + $0], parts[$0]) } }.map { $0..<($0 + parts.count) }
    }

    /// Where the words of the dictionary stand.
    private static func lemmas(_ text: String) -> Set<Int> {
        let t = NLTagger(tagSchemes: [.lemma])
        t.string = text
        t.setLanguage(.russian, range: text.startIndex..<text.endIndex)
        var out = Set<Int>()
        t.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .lemma, options: [.omitWhitespace, .omitPunctuation]) { tag, r in
            if let v = tag?.rawValue, !v.isEmpty { out.insert(text.distance(from: text.startIndex, to: r.lowerBound)) }
            return true
        }
        return out
    }

    private static let titles: Set = ["проект", "фонд", "компания", "фирма", "приложение", "сервис", "банк", "город", "клиника", "кафе", "ресторан", "фильм", "книга", "магазин", "улица", "агентство", "лекарство", "студия"]

    /// "С кем говорили" and "место поездки" repeat the question; "инвестор" and "брат Вики" answer it.
    private static func says(_ who: String) -> Bool {
        !["с кем", "кто", "кому", "кого", "куда", "где", "место", "о ком", "о чем", "о чём", "чей", "имя", "человек", "неизвестно"].contains(where: who.lowercased().hasPrefix)
    }

    private static let clues: [(String, Kind)] = [
        ("фильм", .product), ("книг", .product), ("сериал", .product), ("лекарств", .product), ("препарат", .product), ("приложени", .product), ("сервис", .product), ("программ", .product), ("проект", .product),
        ("конференци", .event), ("фестивал", .event), ("банк", .organization), ("компани", .organization), ("клиник", .organization), ("магазин", .organization), ("ресторан", .organization), ("кинотеатр", .organization),
        ("город", .place), ("стран", .place), ("район", .place), ("улиц", .place),
    ]

    /// Not in the dictionary, and still not names.
    private static let plain: Set = Set("""
    созвон созвона созвону созвоны деплой релиз бэкенд фронтенд фронт митинг дедлайн стартап лендинг фидбек фоллоуап апдейт прод стендап ретро планерка планерки спринт бриф мудборд \
    копирайтер рекрутер маркетолог сммщик тимлид айтишник фрилансер коворкинг каршеринг плейлист подкаст ютубер блогер чат чатик бот ботик врач доктор юрист агент клиент инвестор
    """.split(whereSeparator: \.isWhitespace).map(String.init))
}
