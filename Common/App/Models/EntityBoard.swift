import Foundation

/// Everyone and everything the recordings speak of, put in order: what matters now first, what
/// was said about it last, what it goes together with and which days lie ahead. Everything shown is
/// somebody's own sentence, so there is nothing to make up.
struct EntityBoard: Sendable {
    typealias Kind = RecordingAnalysis.EntityKind

    struct Source: Sendable {
        var id: UUID
        var title: String
        var date: Date
        var transcript: Data?
        var entities: [RecordingAnalysis.Entity]
        /// Changes when any of the above does.
        var key: Int
    }

    struct Quote: Hashable, Sendable { var recording: UUID; var date: Date; var start: Double?; var text: String }

    struct Thing: Identifiable, Hashable, Sendable {
        /// The name without case, the same in every recording.
        var id: String
        var name: String
        var kind: Kind
        /// Other spellings the recordings hold: "Маяку" for Маяк.
        var also: Set<String> = []
        var detail = ""
        var recordings: [UUID] = []
        var last = Date.distantPast
        /// The latest sentence with the name in it.
        var quote: Quote?
        /// Said in the same sentences, most often first.
        var near: [String] = []
        /// Neither new, nor repeated, nor about to happen.
        var minor = false
    }

    /// A day ahead that was spoken of.
    struct Day: Identifiable, Hashable, Sendable {
        var id: String { "\(quote.recording)-\(Int(day.timeIntervalSince1970))-\(quote.text)" }
        var day: Date
        var quote: Quote
        var title: String
        var names: [String]
    }

    /// One recording, read once.
    struct Part: Sendable {
        var key: Int
        /// Beginnings of the words, to know at once which names cannot be here.
        var stems: Set<String> = []
        /// Names from other recordings it was read with.
        var borrowed: [String] = []
        var quotes: [String: Quote] = [:]
        var near: [[String]] = []
        var days: [Day] = []
    }

    private(set) var things: [Thing] = []
    private(set) var days: [Day] = []
    private(set) var parts: [UUID: Part] = [:]
    private var byID: [String: Int] = [:]

    init() {}

    /// `old` spares reading the recordings that have not changed.
    init(_ sources: [Source], old: [UUID: Part] = [:], now: Date = .now, calendar: Calendar = LibraryIndex.calendar) {
        let today = calendar.startOfDay(for: now)
        var found: [String: Thing] = [:], kinds: [String: [Kind: Int]] = [:], near: [String: [String: Int]] = [:]
        // A name found in one recording is looked for in all the others: the model skips some now and then.
        var library: [String: RecordingAnalysis.Entity] = [:]
        for s in sources.sorted(by: { $0.date > $1.date }) { for e in s.entities where e.kind != .date && e.name.count > 1 { library[CorrectionBook.key(e.name)] = library[CorrectionBook.key(e.name)] ?? e } }
        let alias = Self.aliases(library)
        let stems = library.filter { alias[$0.key] == nil }.mapValues { EntityModel.words($0.name).first.map { [name = $0.name] r in Self.stem(String(name[r])) } ?? "" }

        for s in sources.sorted(by: { $0.date > $1.date }) {
            // What has been read so far is in `parts`; the rest of the board is not finished.
            if Task.isCancelled { return }
            let mine = Set(s.entities.map { CorrectionBook.key($0.name) }.map { alias[$0] ?? $0 })
            var part = old[s.id].flatMap { $0.key == s.key ? $0 : nil }
            let has = part?.stems ?? Self.stems(s)
            let borrowed = stems.filter { !mine.contains($0.key) && has.contains($0.value) }.map(\.key).sorted()
            if part == nil || part?.borrowed != borrowed {
                part = Self.read(s, own: mine.compactMap { library[$0] }, borrowed: borrowed.compactMap { library[$0] })
                part?.stems = has; part?.borrowed = borrowed
            }
            guard let part else { continue }
            parts[s.id] = part
            var seen = Set<String>()
            let guests = borrowed.filter { part.quotes[$0] != nil }.compactMap { library[$0] }
            for e in s.entities + guests where e.kind != .date {
                let said = CorrectionBook.key(e.name), id = alias[said] ?? said
                guard id.count > 1 else { continue }
                if said != id { found[id]?.also.insert(e.name) }
                guard seen.insert(id).inserted, let known = library[id] else { continue }
                var t = found[id] ?? Thing(id: id, name: known.name, kind: known.kind)
                if said != id { t.also.insert(e.name) }
                t.recordings.append(s.id)
                t.last = max(t.last, s.date)
                if t.detail.isEmpty { t.detail = e.detail }
                if t.quote == nil { t.quote = part.quotes[id] }
                found[id] = t
                // A guest and a misspelling have no opinion of their own.
                if said == id, mine.contains(id) { kinds[id, default: [:]][e.kind, default: 0] += 1 }
            }
            for group in part.near { for a in group { for b in group where a != b { near[a, default: [:]][b, default: 0] += 1 } } }
            days += part.days.filter { $0.day >= today }
        }
        days.sort { ($0.day, $1.quote.date) < ($1.day, $0.quote.date) }
        let soon = Set(days.flatMap(\.names))
        for (id, var t) in found {
            // One recording that calls Самара a company does not make it one. The latest wins a draw.
            if let most = kinds[id]?.values.max(), kinds[id]?[t.kind] != most, let k = kinds[id]?.first(where: { $0.value == most })?.key { t.kind = k }
            t.near = (near[id] ?? [:]).filter { found[$0.key] != nil }.sorted { ($0.value, found[$1.key]!.name) > ($1.value, found[$0.key]!.name) }.map(\.key)
            t.minor = t.recordings.count < 2 && !soon.contains(id) && t.last < calendar.date(byAdding: .day, value: -7, to: today) ?? today
            found[id] = t
        }
        // Being talked about often and lately count together: ten recordings a year ago weigh less than two this week.
        let date = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.date) })
        func weight(_ t: Thing) -> Double {
            t.recordings.reduce(soon.contains(t.id) ? 1.0 : 0) { $0 + exp(-max(0, now.timeIntervalSince(date[$1] ?? now)) / 86_400 / 45) }
        }
        let weights = found.mapValues(weight)
        things = found.values.sorted { (weights[$0.id]!, $0.last, $1.name) > (weights[$1.id]!, $1.last, $0.name) }
        byID = Dictionary(uniqueKeysWithValues: things.enumerated().map { ($0.element.id, $0.offset) })
    }

    subscript(name: String) -> Thing? { byID[CorrectionBook.key(name)].map { things[$0] } }

    func near(_ name: String) -> [Thing] { (self[name]?.near ?? []).compactMap { byID[$0].map { things[$0] } } }
    func days(of name: String) -> [Day] { let id = CorrectionBook.key(name); return days.filter { $0.names.contains(id) } }

    /// "Андрей" next to the only "Андрей Смирнов": most likely one person under two names.
    func twins(of name: String) -> [Thing] {
        guard let t = self[name] else { return [] }
        let same = things.filter { $0.id != t.id && $0.kind == t.kind && EntityFinder.same($0.name, t.name) }
        return same.count > 2 ? [] : same
    }

    // MARK: Reading

    private static func stem(_ w: String) -> String { String(CorrectionBook.key(w).prefix(3)) }

    private static func stems(_ s: Source) -> Set<String> {
        guard let t = s.transcript.flatMap({ try? JSONDecoder().decode(Transcript.self, from: $0) })?.plainText else { return [] }
        return Set(EntityModel.words(t).map { stem(String(t[$0])) })
    }

    /// "Маяку" next to "Маяк" is the same word in another case. Not for names of people: "Мира" is not a form of "Мир".
    private static func aliases(_ library: [String: RecordingAnalysis.Entity]) -> [String: String] {
        let single = library.filter { !$0.key.contains(" ") && $0.key.count > 3 && !PersonName.isKnown(PersonName.base($0.value.name)) && !PersonName.isKin($0.value.name) }
        let byStem = Dictionary(grouping: single.keys) { stem($0) }
        var out: [String: String] = [:]
        for (id, e) in single where ["у", "ю", "ом", "ем", "ой", "ей", "е", "ы", "и"].contains(where: id.hasSuffix) {
            let base = (byStem[stem(id)] ?? []).filter { b in b != id && !["у", "ю", "ом", "ем", "ой", "е", "ы", "и"].contains(where: b.hasSuffix) && EntityLinks.same(e.name, library[b]!.name, .product) }.min { $0.count < $1.count }
            if let base { out[id] = base }
        }
        return out
    }

    private static func read(_ s: Source, own: [RecordingAnalysis.Entity], borrowed: [RecordingAnalysis.Entity]) -> Part {
        var part = Part(key: s.key)
        let t = s.transcript.flatMap { try? JSONDecoder().decode(Transcript.self, from: $0) }
        // Only the names that can be in the sentence: most sentences have none.
        let known = (own + borrowed).filter { $0.kind != .date }.map { e in (e, EntityModel.words(e.name).first.map { stem(String(e.name[$0])) } ?? "") }
        let mine = Set(own.map { CorrectionBook.key($0.name) }), guests = Set(borrowed.map { CorrectionBook.key($0.name) })
        for line in t.map(PromiseFinder.sentences) ?? [] {
            let here = Set(EntityModel.words(line.text).map { stem(String(line.text[$0])) })
            let links = EntityLinks.find(in: line.text, .init(known: known.filter { here.contains($0.1) || PersonName.isKnown($0.0.name) }.map(\.0)), model: nil, head: nil)
            var names: [String] = []
            let chars = Array(line.text)
            for l in links where l.kind != .date {
                let id = CorrectionBook.key(l.name)
                // "Октябрь" the cinema is not "в октябре" of another recording: a capital inside the sentence, or nothing.
                guard mine.contains(id) || guests.contains(id) && l.range.lowerBound > 0 && chars[l.range.lowerBound].isUppercase else { continue }
                if !names.contains(id) { names.append(id) }
            }
            let quote = Quote(recording: s.id, date: s.date, start: line.start, text: PromiseFinder.tidy(line.text))
            // The longest of the sentences says the most, up to a point: "Привет, Рома" tells nothing about Рома.
            for id in names where part.quotes[id].map({ worth(quote.text) > worth($0.text) }) ?? true { part.quotes[id] = quote }
            if names.count > 1 { part.near.append(names) }
            for l in links where l.kind == .date && !past(l, in: line.text) {
                guard let day = DueDate.day(l.name, said: s.date), !part.days.contains(where: { $0.day == day && $0.quote.text == quote.text }) else { continue }
                part.days.append(Day(day: day, quote: quote, title: s.title, names: names))
            }
        }
        return part
    }

    private static func worth(_ s: String) -> Int { min(s.count, 90) }

    /// "В среду ходили в кино": the day that was, not the next one.
    static func past(_ l: EntityLinks.Link, in text: String) -> Bool {
        if English.reads(text) { return English.passed(l, in: text) }
        let word = CorrectionBook.key(l.name)
        guard ["понедельник", "вторник", "сред", "четверг", "пятниц", "суббот", "воскресен"].contains(where: word.hasPrefix) else { return false }
        let chars = Array(text)
        let marks: Set<Character> = [",", ".", ";", "!", "?", "—"]
        let from = chars[..<l.range.lowerBound].lastIndex { marks.contains($0) }.map { $0 + 1 } ?? 0
        let to = chars[l.range.upperBound...].firstIndex { marks.contains($0) } ?? chars.count
        let before = CorrectionBook.key(String(chars[from..<l.range.lowerBound])).split { !$0.isLetter }.map(String.init)
        if before.last?.hasPrefix("прошл") == true { return true }
        // "Купил билеты на пятницу", "просили к пятнице": bought and asked, but the day is ahead.
        guard ["в", "во"].contains(before.last ?? "") else { return false }
        let clause = CorrectionBook.key(String(chars[from..<to])).split { !$0.isLetter }.map(String.init)
        return clause.contains { w in w.count > 3 && ["ал", "ил", "ел", "ул", "ял", "ыл", "ала", "ила", "ела", "ула", "яла", "ыла", "али", "или", "ели", "ули", "яли", "ыли", "лся", "лась", "лись", "шел", "шла", "шли"].contains(where: w.hasSuffix) && !["если", "или", "мили"].contains(w) }
    }
}
