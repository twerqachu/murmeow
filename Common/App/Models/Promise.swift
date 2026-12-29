import Foundation

/// Whose voice is in a recording. Decides who "я" and "ты" are in a promise.
enum Speaker: Hashable {
    case me, person(String)
    /// A conversation: without telling voices apart nobody knows who promised.
    case several

    init?(raw: String?) {
        switch raw {
        case nil, "": return nil
        case "me": self = .me
        case "several": self = .several
        case let s?: self = .person(s.hasPrefix("person:") ? String(s.dropFirst(7)) : s)
        }
    }

    var raw: String {
        switch self {
        case .me: "me"
        case .several: "several"
        case .person(let n): "person:" + n
        }
    }

    var name: String? { if case .person(let n) = self { n } else { nil } }

    var label: String {
        switch self {
        case .me: loc("Я")
        case .several: loc("Несколько человек")
        case .person(let n): n
        }
    }
}

/// Something one person said they would do for the other, with the words that prove it.
struct Promise: Codable, Hashable, Identifiable {
    var id = UUID()
    /// True when the user owes it, false when it is owed to the user.
    var mine: Bool
    /// The other side; empty when it is not clear who that is.
    var person: String
    /// What was promised, in the speaker's own words.
    var text: String
    var due: Date?
    /// Exact words from the transcript, and where they sound.
    var quote: String
    var start: Double?
    var end: Double?

    /// States are kept by identifier: the text may be corrected later.
    var stateKey: String { id.uuidString }

    /// "Вы → Марина", "Олег → вам".
    var who: String {
        if mine { return person.isEmpty ? loc("Вы обещали") : loc("Вы → \(person)") }
        return loc("\((person.isEmpty ? loc("кто-то") : person).capitalizedFirst) → вам")
    }

    /// "Скинуть смету" as a task repeats "Скину смету Марине" as a promise.
    func covers(_ task: String) -> Bool {
        let mine = Self.stems(text), other = Self.stems(task)
        guard !mine.isEmpty, !other.isEmpty else { return false }
        return Double(mine.intersection(other).count) / Double(min(mine.count, other.count)) >= 0.5
    }

    /// Beginnings of the meaningful words, so endings don't matter.
    static func stems(_ s: String) -> Set<String> {
        Set(CorrectionBook.key(s).split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }.map { String($0.prefix(3)) })
    }
}

/// Whole days: "до пятницы" does not name an hour.
enum DueDate {
    private static let weekdays = [("понедельник", 2), ("вторник", 3), ("сред", 4), ("четверг", 5), ("пятниц", 6), ("суббот", 7), ("воскресен", 1)]
    private static let months = ["январ", "феврал", "март", "апрел", "ма", "июн", "июл", "август", "сентябр", "октябр", "ноябр", "декабр"]
    private static let numbers = ["один": 1, "одну": 1, "два": 2, "две": 2, "пару": 2, "три": 3, "четыре": 4, "пять": 5, "шесть": 6, "семь": 7, "десять": 10]

    /// The day meant by words said on `said`; nil when they don't name one.
    /// With several days named, the last one counts: nothing is overdue before it.
    static func parse(_ text: String, said: Date, calendar cal: Calendar = LibraryIndex.calendar) -> Date? {
        if English.reads(text) { return English.due(text, said: said, cal) }
        let words = CorrectionBook.key(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let today = cal.startOfDay(for: said)
        func day(_ n: Int) -> Date? { cal.date(byAdding: .day, value: n, to: today) }
        func at(_ i: Int, _ w: String) -> Date? {
            let next = i + 1 < words.count ? words[i + 1] : ""
            if w == "послезавтра" { return day(2) }
            if w == "завтра" { return day(1) }
            if w == "сегодня" || w == "вечером" && words.count == 1 { return today }
            if w == "через" {
                var n = 1, unit = next
                if let k = Int(next) ?? numbers[next] { n = k; unit = i + 2 < words.count ? words[i + 2] : "" }
                if unit.hasPrefix("д") { return day(n) }
                if unit.hasPrefix("недел") { return day(7 * n) }
                if unit.hasPrefix("месяц") { return cal.date(byAdding: .month, value: n, to: today) }
                if unit.hasPrefix("час") || unit.hasPrefix("минут") { return today }
            }
            // "15 января" and "пятнадцатого января", but not "15 тысяч".
            if let d = Int(w) ?? ordinal(w, after: i > 0 ? words[i - 1] : ""), (1...31).contains(d), let m = month(next) {
                var c = cal.dateComponents([.year], from: today)
                c.month = m; c.day = d
                guard let date = cal.date(from: c), cal.component(.day, from: date) == d else { return nil }
                return date < today ? cal.date(byAdding: .year, value: 1, to: date) : date
            }
            // "Среди ночи" and "среднее" are not Wednesday.
            if let (_, wd) = weekdays.first(where: { w.hasPrefix($0.0) && w.count <= $0.0.count + 3 && ($0.1 != 4 || ["а", "ы", "е", "у", "ой", "ам"].contains(w.dropFirst(4))) }) {
                let ahead = (wd - cal.component(.weekday, from: today) + 7) % 7
                return day(ahead == 0 ? 7 : ahead)
            }
            // "До конца недели" and "на неделе" both end on Sunday.
            if w.hasPrefix("недел"), i > 0 {
                let left = (8 - cal.component(.weekday, from: today)) % 7
                if words[i - 1].hasPrefix("следующ") { return day(left + 7) }
                if ["конца", "этой", "на", "конце"].contains(words[i - 1]) { return day(left) }
            }
            if w == "конца" || w == "конце", next.hasPrefix("месяц") { return cal.dateInterval(of: .month, for: today).flatMap { cal.date(byAdding: .day, value: -1, to: $0.end) } }
            return nil
        }
        return words.enumerated().compactMap { at($0.offset, $0.element) }.max()
    }

    // MARK: Words of a date

    private static let ordinals = ["перв", "втор", "треть", "четверт", "пят", "шест", "седьм", "восьм", "девят", "десят", "одиннадцат", "двенадцат", "тринадцат", "четырнадцат", "пятнадцат",
                                   "шестнадцат", "семнадцат", "восемнадцат", "девятнадцат", "двадцат"]

    /// "пятнадцатого" is 15, "восьмого" after "двадцать" is 28.
    private static func ordinal(_ w: String, after: String) -> Int? {
        guard let ending = ["ого", "его", "ому", "ему", "ое", "е"].first(where: w.hasSuffix) else { return nil }
        let stem = String(w.dropLast(ending.count))
        if stem == "тридцат" { return 30 }
        guard let n = ordinals.firstIndex(of: stem).map({ $0 + 1 }) else { return nil }
        return n < 10 ? n + (after == "двадцать" ? 20 : after == "тридцать" ? 30 : 0) : n
    }

    /// How many words from the first one on name a day; nil when they don't.
    static func count(_ words: ArraySlice<String>) -> Int? {
        if let x = words.first, English.reads(x) { return English.days(Array(words.prefix(7))).first { $0.lowerBound == 0 }?.count }
        let w = words.prefix(3).map(CorrectionBook.key)
        guard let first = w.first else { return nil }
        if ["сегодня", "завтра", "послезавтра", "вчера", "позавчера"].contains(first) { return 1 }
        if w.count > 2, ["двадцать", "тридцать"].contains(first), ordinal(w[1], after: "") != nil, month(w[2]) != nil { return 3 }
        if w.count > 1, Int(first) != nil || ordinal(first, after: "") != nil, month(w[1]) != nil { return 2 }
        return first.first?.isLetter == true && parse(first, said: .now) != nil ? 1 : nil
    }

    /// Unlike `parse` it looks back as well.
    static func day(_ text: String, said: Date, calendar cal: Calendar = LibraryIndex.calendar) -> Date? {
        if English.reads(text) { return English.anyDay(text, said: said, cal) }
        let back = ["вчера": -1, "позавчера": -2][CorrectionBook.key(text)]
        return back.flatMap { cal.date(byAdding: .day, value: $0, to: cal.startOfDay(for: said)) } ?? parse(text, said: said, calendar: cal)
    }

    /// The names model takes "прод" for a date now and then: something in it must be about time.
    static func isTime(_ text: String) -> Bool {
        if English.reads(text) { return English.isTime(text) }
        let stems = ["год", "лет", "месяц", "недел", "день", "дня", "дне", "дни", "сут", "час", "минут", "утр", "вечер", "ноч", "полдень", "полноч", "половин", "зим", "весн", "осен", "выходн", "праздник", "майск", "январск",
                     "вчера", "завтра", "сегодня", "квартал", "век", "полугод", "числ", "каникул", "семидесят", "восьмидесят", "девяност", "нулев"]
        let words = CorrectionBook.key(text).split { !$0.isLetter && !$0.isNumber }.map(String.init)
        // "Утром", "неделю", "месяц" alone say how or how long, not when.
        if words.count == 1, ["год", "лет", "месяц", "недел", "день", "дня", "дне", "дни", "час", "минут", "сут", "утр", "вечер", "ноч"].contains(where: words[0].hasPrefix), words[0] != "летом" { return false }
        return words.contains { w in
            Int(w) != nil || month(w) != nil || ordinal(w, after: "") != nil || stems.contains(where: w.hasPrefix) || weekdays.contains { w.hasPrefix($0.0) }
        }
    }

    private static func month(_ w: String) -> Int? {
        if ["мая", "май", "мае"].contains(w) { return 5 }
        return months.firstIndex { $0 != "ма" && w.hasPrefix($0) }.map { $0 + 1 }
    }

    /// "сегодня", "завтра", "в пт", "26 дек"; nothing here says how it was worded.
    static func label(_ due: Date, now: Date = .now, calendar cal: Calendar = LibraryIndex.calendar) -> String {
        switch days(due, now: now, calendar: cal) {
        case ..<0: loc("просрочено, \(due.formatted(.dateTime.day().month(.abbreviated).locale(LibraryIndex.locale)))")
        case 0: loc("сегодня")
        case 1: loc("завтра")
        default: loc("до \(due.formatted(.dateTime.day().month(.abbreviated).locale(LibraryIndex.locale)))")
        }
    }

    static func days(_ due: Date, now: Date = .now, calendar cal: Calendar = LibraryIndex.calendar) -> Int {
        cal.dateComponents([.day], from: cal.startOfDay(for: now), to: cal.startOfDay(for: due)).day ?? 0
    }
}
