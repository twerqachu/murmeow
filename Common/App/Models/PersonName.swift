import Foundation

/// Brings a name back to how a person is called: "Марины", "Марине" and "Мариной" are one Марина.
enum PersonName {
    private static let known: [String: String] = {
        let names = """
        Марина Анна Аня Елена Лена Ольга Оля Наталья Наташа Татьяна Таня Ирина Ира Светлана Света Екатерина Катя Мария Маша Юлия Юля Анастасия Настя \
        Дарья Даша Виктория Вика Ксения Ксюша Полина Поля Алина Кристина Вера Надежда Надя Любовь Люба Людмила Люда Галина Галя Валентина Нина Лариса Лара \
        Алла Яна Диана Маргарита Рита Евгения Женя Елизавета Лиза София Софья Соня Алиса Варвара Варя Василиса Арина Ульяна Милана Мила Карина Эльвира Регина \
        Инна Инга Жанна Зоя Лида Лидия Тамара Тома Раиса Рая Вероника Ника Антонина Тоня Зинаида Зина Ева Кира Майя Олеся Оксана Снежана Эмма Лилия Лиля Лейла Амина \
        Александра Валерия Александр Саша Алексей Лёша Андрей Антон Артём Тёма Борис Боря Вадим Валентин Валерий Валера Василий Вася Виктор Витя Виталий Владимир Вова Володя \
        Владислав Влад Вячеслав Слава Геннадий Гена Георгий Гоша Глеб Григорий Гриша Даниил Данил Даня Денис Дмитрий Дима Евгений Егор Иван Ваня Игорь Илья Кирилл \
        Константин Костя Лев Лёва Леонид Лёня Максим Макс Марк Матвей Михаил Миша Никита Николай Коля Олег Павел Паша Пётр Петя Роман Рома Руслан Семён Сёма \
        Сергей Серёжа Станислав Стас Степан Стёпа Тимофей Тимур Фёдор Федя Филипп Эдуард Эдик Юрий Юра Ярослав Ярик Арсений Богдан Герман Давид Захар Клим Рустам \
        Ринат Марат Арсен Артур Толя Анатолий Тарас Савелий Мирон Марсель Камиль Аркадий Яков Яша Альберт
        Нурлан Ержан Данияр Азамат Айгуль Айгерим Гульнара Зарина Тигран Ашот Карен Гарик Ибрагим Мурат
        """
        return Dictionary(names.split(whereSeparator: \.isWhitespace).map { (CorrectionBook.key(String($0)), String($0)) }) { a, _ in a }
    }()

    /// "маме", "мамой" → "Мама". Not first names, so "тётя Оля" stays one person.
    private static let kin: [String: String] = {
        var out: [String: String] = [:]
        for w in ["мам", "сестр", "тет", "бабушк", "дочк", "жен", "пап", "дедушк", "дяд"] {
            let soft = w == "тет" || w == "дяд"
            let name = ["тет": "Тётя", "дяд": "Дядя"][w] ?? w.prefix(1).uppercased() + w.dropFirst() + "а"
            for e in soft ? ["я", "и", "е", "ю", "ей"] : ["а", "ы", "и", "е", "у", "ой"] { out[w + e] = name }
        }
        for (w, name) in [("брат", "Брат"), ("сын", "Сын"), ("муж", "Муж")] { for e in ["", "а", "у", "ом", "ем", "е"] { out[w + e] = name } }
        return out
    }()

    static func isKin(_ name: String) -> Bool { kin[CorrectionBook.key(name)] != nil || English.Names.kin[name.lowercased()] != nil }

    static func isKnown(_ first: String) -> Bool { known[CorrectionBook.key(first)] != nil || English.Names.isFirst(first.lowercased()) }

    /// "Анной Олегом" is two people the recogniser lost an "и" between: nobody has two first names here.
    static func split(_ name: String) -> [String] {
        // "Taylor Scott" is one.
        if English.reads(name) { return [base(name)] }
        let words = name.split(separator: " ").map { base(String($0)) }
        return words.count > 1 && words.allSatisfy(isKnown) ? words : [base(name)]
    }

    /// "Олегом Северовым" is Олег Северов, "Анной Северовой" is Анна Северова.
    private static func full(_ name: String) -> String {
        let words = name.split(separator: " ").map(String.init)
        guard words.count == 2 else { return name }
        let first = base(words[0]), last = words[1]
        guard isKnown(first), last.first?.isUppercase == true else { return name }
        // "Ольгой Сергеевной" is Ольга Сергеевна, "Петру Ильичу" Пётр Ильич.
        for (root, endings, tail) in [("вн", ["ой", "е", "у", "ы", "а"], "а"), ("ичн", ["ой", "е", "у", "ы", "а"], "а"), ("ич", ["ем", "у", "а", "е", ""], "")] {
            for e in endings where last.hasSuffix(root + e) && last.count > root.count + e.count + 2 { return first + " " + last.dropLast(e.count) + tail }
        }
        let woman = (first.hasSuffix("а") || first.hasSuffix("я")) && !men.contains(CorrectionBook.key(first))
        for root in ["ов", "ев", "ёв", "ин", "ын"] {
            for ending in woman ? ["ой", "у"] : ["ым", "а", "у", "е"] where last.hasSuffix(root + ending) && last.count > root.count + ending.count + 1 {
                return first + " " + last.dropLast(ending.count) + (woman ? "а" : "")
            }
        }
        return first + " " + last
    }

    /// Someone called this is in the text: "Жене" for Женя, but never "женщина". A capital letter is needed, and at
    /// the start of a sentence, where any word has one, the plain form of the name.
    static func isNamed(_ name: String, in text: String) -> Bool {
        let first = CorrectionBook.key(base(String(name.split(separator: " ").first ?? "")))
        guard !first.isEmpty else { return false }
        var opens = true, found = false
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { w, r, whole, stop in
            guard let w else { return }
            let b = base(w)
            if w.first?.isUppercase == true, CorrectionBook.key(b) == first, !opens || CorrectionBook.key(w) == first { found = true; stop = true }
            opens = text[r.upperBound..<whole.upperBound].contains { ".!?…".contains($0) }
        }
        return found
    }

    /// "Дима" for "Дмитрий": one person under two names, which are no names of two people.
    static func isShort(_ a: String, for b: String) -> Bool {
        let a = CorrectionBook.key(a), b = CorrectionBook.key(b)
        return a == b || shorts.contains { $0.contains(a) && $0.contains(b) }
    }

    private static let shorts: [Set<String>] = """
    аня анна; лена елена; оля ольга; наташа наталья; таня татьяна; ира ирина; света светлана; катя екатерина; маша мария; юля юлия; настя анастасия; даша дарья; вика виктория; ксюша ксения; поля полина; надя надежда; люба любовь; \
    люда людмила; галя галина; рита маргарита; женя евгения евгений; лиза елизавета; соня софия софья; варя варвара; мила милана людмила; лида лидия; тома тамара; рая раиса; ника вероника; тоня антонина; зина зинаида; саша александр александра; \
    леша алексей; тема артем; боря борис; валера валерий; вася василий; витя виктор; вова володя владимир; влад владислав; слава вячеслав владислав ярослав святослав; гена геннадий; гоша георгий; гриша григорий; даня данил даниил; дима дмитрий; \
    ваня иван; костя константин; лева лев; леня леонид; макс максим; миша михаил; коля николай; паша павел; петя петр; рома роман; сережа сергей; стас станислав; степа степан; федя федор; эдик эдуард; юра юрий; ярик ярослав; толя анатолий; яша яков
    """.split(separator: ";").map { Set($0.split(whereSeparator: \.isWhitespace).map(String.init)) }

    private static let men: Set<String> = Set("""
    саша леша тема боря валера вася витя вова володя слава гена гоша гриша даня дима женя ваня илья костя лева леня миша никита коля паша петя рома сема \
    сережа стас степа федя юра толя яша
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    static func base(_ name: String) -> String {
        if name.contains(" ") { return full(name) }
        let k = CorrectionBook.key(name)
        if let n = English.Names.kin[k] { return n }
        guard !k.contains(" "), k.unicodeScalars.allSatisfy({ $0.value > 0x400 }), k.count > 2 else { return name }
        // "Петр" is written as people call him, "Пётр".
        if let n = known[k] { return n }
        if let n = kin[k] { return n }
        if k == "петра" || k == "петру" || k == "петром" { return "Пётр" }
        if k == "павла" || k == "павлу" || k == "павлом" { return "Павел" }
        if k == "льва" || k == "льву" { return "Лев" }
        for ending in ["ой", "ей", "ем", "ом", "ою", "а", "я", "е", "у", "ю", "ы", "и"] where k.hasSuffix(ending) {
            let stem = String(k.dropLast(ending.count))
            // The endings themselves tell a woman's name from a man's; "е" fits both, so ask for her first.
            let feminine = ["ы", "и", "е", "ой", "ей", "ою"].contains(ending)
            for tail in feminine ? ["а", "я", "", "й", "ь"] : ending == "у" || ending == "ю" ? ["", "й", "ь", "а", "я"] : ["", "й", "ь"] {
                if let n = known[stem + tail] { return n }
            }
        }
        // No name in the singular ends in "ы".
        return k.hasSuffix("ы") ? name.dropLast() + "а" : name
    }
}

extension RecordingAnalysis {
    /// People under one name each, whatever case they were mentioned in.
    mutating func settleNames() {
        var seen = Set<String>()
        entities = entities.flatMap { e -> [Entity] in
            guard e.kind == .person else { return [e] }
            let names = PersonName.split(e.name)
            // What was said of "two in one" is true of neither.
            return names.map { .init(kind: .person, name: $0, detail: names.count > 1 ? "" : e.detail) }
        }
        .filter { seen.insert(CorrectionBook.key($0.name)).inserted }
        seen = []
        people = people.flatMap { p -> [Person] in
            let names = PersonName.split(p.name)
            return names.map { .init(name: $0, role: names.count > 1 ? "" : p.role) }
        }
        .filter { seen.insert(CorrectionBook.key($0.name)).inserted }
    }
}
