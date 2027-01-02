import CryptoKit
import Foundation

/// A shelf over the recordings: one can lie in several notebooks, like under several tags, and stays where it is
/// when a notebook goes. In a book about a life every recording also becomes a chapter.
struct Notebook: Codable, Hashable, Identifiable {
    struct Entry: Codable, Hashable, Identifiable {
        var id: UUID { recording }
        var recording: UUID
        var added = Date()
        var chapter: Chapter?
    }

    struct Page: Codable, Hashable, Identifiable {
        var id: UUID { note }
        var note: UUID
        var added = Date()
    }

    var id = UUID()
    var name: String
    var isLife = false
    var created = Date()
    var entries: [Entry] = []
    var cover: NotebookCover?
    /// Notes beside the recordings. nil from a Murmeow that does not know of them.
    var notes: [Page]?
    /// The notebook it lies in. Its own id: on the shelf, by choice. nil: nobody has said, or a Murmeow that does not know of it.
    var parent: UUID?

    /// The book reads from the beginning of the life; what has no year yet comes last, in the order it was told.
    var chapters: [Entry] {
        entries.filter { $0.chapter != nil }.sorted { ($0.chapter?.year ?? .max, $0.added) < ($1.chapter?.year ?? .max, $1.added) }
    }
}

extension Notebook {
    /// The notebook of a path of documents. Its id follows from the path, so that devices and the web, each for itself, make
    /// the same one. `Common/Docs/PROTOCOL.md` has the rule.
    init(path: String, created: Date) {
        self.init(id: Self.id(path: path), name: path.split(separator: "/").joined(separator: " / "), created: created)
    }

    /// Which notebook lies in which, as far as it holds: one that is gone holds nothing, and of two devices that put notebooks
    /// into each other neither wins, those in the ring lie on the shelf.
    static func places(_ all: [Notebook]) -> [UUID: UUID] {
        let said = Dictionary(all.map { ($0.id, $0.parent) }, uniquingKeysWith: { a, _ in a })
        func above(_ id: UUID) -> UUID? { said[id].flatMap(\.self).flatMap { $0 != id && said[$0] != nil ? $0 : nil } }
        var out: [UUID: UUID] = [:]
        for n in all {
            guard let first = above(n.id) else { continue }
            var at = first, seen: Set<UUID> = [first]
            while at != n.id, let next = above(at), seen.insert(next).inserted || next == n.id { at = next }
            if at != n.id { out[n.id] = first }
        }
        return out
    }

    static func id(path: String) -> UUID {
        let h = Array(SHA256.hash(data: Data("murmeow-notebook:\(path.precomposedStringWithCanonicalMapping.lowercased())".utf8)))
        return UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]))
    }
}

/// One memory, written down from what was said and then filled in with the answers to its questions.
struct Chapter: Codable, Hashable {
    struct Question: Codable, Hashable, Identifiable {
        var id = UUID()
        var aspect: Aspect
        var text: String
        var skipped = false
        /// The recording with the answer.
        var answer: UUID?
        var isOpen: Bool { !skipped && answer == nil }
    }

    /// What makes a memory alive. Asked in this order.
    enum Aspect: String, Codable, CaseIterable {
        case time, feeling, detail, meaning

        /// For when the model has nothing better to ask, in the language of the story.
        func spare(russian: Bool) -> [String] {
            switch self {
            case .time: russian ? ["Когда это было? Сколько вам тогда было лет?"]
                : ["When was it? How old were you then?"]
            case .feeling: russian ? ["Что вы чувствовали в тот момент?", "Как это чувство отзывалось в теле: что было с дыханием, с руками, с голосом?", "Что вы чувствуете сейчас, когда вспоминаете об этом?"]
                : ["What did you feel at that moment?", "Where in your body did you feel it: in your breath, your hands, your voice?", "What do you feel now, as you remember it?"]
            case .detail: russian ? ["Что было вокруг: какие звуки, запахи, свет вы помните?", "Кто был рядом и как этот человек выглядел?", "Какая мелочь из того дня запомнилась лучше всего?"]
                : ["What was around you: which sounds, smells and light do you remember?", "Who was there, and what did they look like?", "Which small detail of that day has stayed with you?"]
            case .meaning: russian ? ["Что изменилось в вас после этого?", "Что бы вы сказали себе тогдашнему?", "Почему вы помните это до сих пор?"]
                : ["What changed in you after that?", "What would you say to yourself back then?", "Why do you still remember it?"]
            }
        }
    }

    var text: String
    /// As it was told: "в детстве", "1987".
    var time = ""
    var year: Int?
    var questions: [Question] = []
    /// Written over by hand: nothing changes these words any more, answers are added below.
    var isEdited = false
    /// Answers already in the text.
    var used: [UUID] = []

    var openQuestions: [Question] { questions.filter(\.isOpen) }
}

/// When a memory happened, as far as the words say.
enum LifeTime {
    static func find(_ text: String, now: Date = .now) -> (label: String, year: Int?) {
        let s = CorrectionBook.key(text), thisYear = LibraryIndex.calendar.component(.year, from: now)
        func match(_ p: String) -> [String]? {
            guard let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
            return (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } ?? "" }
        }
        if let m = match("(?<!\\d)((?:19|20)\\d\\d)(?!\\d)"), let y = Int(m[1]), y <= thisYear { return (m[1], y) }
        // "В восемьдесят седьмом году", "в 87-м".
        if let m = match("в (\\d\\d)(?:-?(?:м|ом))? году"), let y = Int(m[1]) { let full = y > thisYear % 100 ? 1900 + y : 2000 + y; return ("\(full)", full) }
        let tens = ["двадцат": 20, "тридцат": 30, "сороков": 40, "пятидесят": 50, "шестидесят": 60, "семидесят": 70, "восьмидесят": 80, "девяност": 90, "нулев": 100]
        if let m = match("в (?:начале |конце |середине )?(двадцат|тридцат|сороков|пятидесят|шестидесят|семидесят|восьмидесят|девяност|нулев)(?:ых|ые)"), let t = tens[m[1]] { return (t == 100 ? "2000-е" : "19\(t)-е", 1900 + t) }
        let compound = ["сорок": 40, "пятьдесят": 50, "шестьдесят": 60, "семьдесят": 70, "восемьдесят": 80, "девяносто": 90]
        let ones = ["перв", "втор", "треть", "четверт", "пят", "шест", "седьм", "восьм", "девят"]
        if let m = match("(сорок|пятьдесят|шестьдесят|семьдесят|восемьдесят|девяносто) (перв|втор|треть|четверт|пят|шест|седьм|восьм|девят)(?:ом|ем|ой|ый|ий|ого|его|ьего|ьем) год(?:у|а)?(?!\\p{L})"), let t = compound[m[1]], let o = ones.firstIndex(of: m[2]) {
            return ("\(1900 + t + o + 1)", 1900 + t + o + 1)
        }
        if let m = match("мне (?:было|тогда было) (?:тогда |всего |где-то |примерно )?лет ([\\p{L}\\d-]+)") { return ("мне было \(m[1]) лет", nil) }
        if let m = match("мне было (?:лет |тогда |всего |где-то |примерно )*([\\p{L}\\d]+(?: [\\p{L}]+)?) (?:лет|год|года)(?!\\p{L})") { return ("мне было \(m[1])", nil) }
        for (stems, label) in [(["в детстве", "я был маленьк", "я была маленьк", "в детском саду", "в детсад"], "детство"), (["в школе", "в первом классе", "одноклассни", "школьн"], "школа"), (["в институт", "в университет", "студент", "на первом курсе", "в общежити"], "студенчество"),
                               (["в арми", "служил"], "армия"), (["в юности", "в молодости"], "молодость")] where stems.contains(where: { s.contains($0) }) { return (label, nil) }
        return ("", nil)
    }
}
