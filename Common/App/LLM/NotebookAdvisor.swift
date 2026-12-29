import Foundation

/// Which notebook a recording belongs in. The model reads the recording with its analysis and names the subject, a notebook
/// for it and a name for a new one. Until it has, and where it is not there, what the recording shares with the ones
/// already in a notebook decides.
enum NotebookAdvisor {
    struct Page: Sendable {
        var id: UUID
        var title: String
        var text: String
        var tags: [String]
        var names: [String]
        /// The short version from the analysis; long recordings are judged by it.
        var gist = ""
    }

    /// What the model thought of a recording.
    struct Guess: Codable, Equatable {
        /// nil when none of them fits.
        var notebook: UUID?
        /// What the recording is about, in a few words.
        var topic: String
        /// One that came to mind, but the model was not sure of it.
        var second: UUID?
        /// For a new notebook.
        var name: String
        /// The notebooks there were to choose from; with others the answer may be another.
        var shelves: String
    }

    static func shelves(_ notebooks: [Notebook]) -> String { notebooks.filter { !$0.isLife }.map { "\($0.id.uuidString.prefix(8)) \($0.name)" }.sorted().joined(separator: "|") }

    enum Advice: Equatable {
        case existing(UUID, why: String)
        case new(String, isLife: Bool)
    }

    /// The best place first, then another one worth offering.
    static func offers(_ page: Page, notebooks: [Notebook], pages: [UUID: Page], guess: Guess? = nil) -> [Advice] {
        let memory = isMemory(page.text), shared = shared(page, notebooks: notebooks, pages: pages, memory: memory)
        guard let guess else { return (shared?.advice ?? fresh(page.tags, notebooks, memory)).map { [$0] } ?? [] }
        // A story from long ago belongs in the book about a life, whatever it is about.
        if memory { return [shared?.isLife == true ? shared?.advice : notebooks.contains { $0.isLife } ? nil : .new(loc("Книга о жизни"), isLife: true), found(guess, notebooks)].compactMap { $0 } }
        let new = fresh([guess.name], notebooks, false)
        guard let best = found(guess, notebooks) else {
            // The name of one that is there already: a new one was not needed after all.
            let same = notebooks.first { !$0.isLife && CorrectionBook.key($0.name) == CorrectionBook.key(guess.name) }.map { Advice.existing($0.id, why: "") }
            return [new ?? same, other(guess, notebooks)].compactMap { $0 }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        }
        return [best, other(guess, notebooks) ?? new].compactMap { $0 }
    }

    static func advise(_ page: Page, notebooks: [Notebook], pages: [UUID: Page], guess: Guess? = nil) -> Advice? { offers(page, notebooks: notebooks, pages: pages, guess: guess).first }

    private static func found(_ g: Guess, _ notebooks: [Notebook]) -> Advice? { place(g.notebook, notebooks) }
    private static func other(_ g: Guess, _ notebooks: [Notebook]) -> Advice? { g.second == g.notebook ? nil : place(g.second, notebooks) }

    private static func place(_ id: UUID?, _ notebooks: [Notebook]) -> Advice? {
        id.flatMap { id in notebooks.contains { $0.id == id && !$0.isLife } ? .existing(id, why: "") : nil }
    }

    /// A new notebook under the first of the names that is not taken.
    private static func fresh(_ names: [String], _ notebooks: [Notebook], _ memory: Bool) -> Advice? {
        if memory { return notebooks.contains { $0.isLife } ? nil : .new(loc("Книга о жизни"), isLife: true) }
        guard let raw = names.map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: "# .«»")) }).first(where: { $0.count > 2 && $0.count < 30 }) else { return nil }
        let name = raw.replacingOccurrences(of: "_", with: " ").capitalizedFirst
        return notebooks.contains { CorrectionBook.key($0.name) == CorrectionBook.key(name) } ? nil : .new(name, isLife: false)
    }

    /// The notebook with most in common.
    private static func shared(_ page: Page, notebooks: [Notebook], pages: [UUID: Page], memory: Bool) -> (advice: Advice, isLife: Bool)? {
        let mine = stems(page.title + " " + page.tags.joined(separator: " ")), tags = Set(page.tags.map(CorrectionBook.key)), names = Set(page.names.map(CorrectionBook.key))
        let said = stems(page.text)
        var best: (Notebook, Double, String)?
        for n in notebooks {
            // A plan for tomorrow is not a chapter, whoever is in it.
            if n.isLife, !memory { continue }
            var score = 0.0, why: [String] = []
            let title = stems(n.name)
            if !n.isLife, !title.isEmpty, title.isSubset(of: said.union(mine)) { score += 3; why.append(n.name.lowercased()) }
            if n.isLife { score += 2.5; why.append(loc("воспоминание")) }
            var sameTags: [String: Int] = [:], sameNames: [String: Int] = [:], words: [String: Int] = [:]
            for p in n.entries.compactMap({ pages[$0.recording] }) {
                for t in p.tags where tags.contains(CorrectionBook.key(t)) { sameTags[t, default: 0] += 1 }
                for x in p.names where names.contains(CorrectionBook.key(x)) { sameNames[x, default: 0] += 1 }
                for w in stems(p.title + " " + p.tags.joined(separator: " ")) where mine.contains(w) { words[w, default: 0] += 1 }
            }
            score += Double(min(3, sameTags.count)) * 2 + Double(min(2, sameNames.count)) + Double(min(3, words.count))
            why += sameTags.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(2).map(\.key) + sameNames.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(2).map(\.key)
            if score >= 2, score > best?.1 ?? 0 { best = (n, score, why.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.prefix(2).joined(separator: ", ")) }
        }
        return best.map { (.existing($0.0.id, why: $0.2), $0.0.isLife) }
    }

    /// Something lived through long ago rather than done today.
    static func isMemory(_ text: String) -> Bool {
        if let known = memories.object(forKey: text as NSString) { return known.boolValue }
        let told = judge(text)
        memories.setObject(told as NSNumber, forKey: text as NSString)
        return told
    }

    /// Long texts take a while to look through, and the shelf asks with every redraw.
    nonisolated(unsafe) private static let memories: NSCache<NSString, NSNumber> = { let c = NSCache<NSString, NSNumber>(); c.countLimit = 300; return c }()

    private static func judge(_ text: String) -> Bool {
        let s = " " + CorrectionBook.key(text).replacingOccurrences(of: "\n", with: " ") + " "
        let strong = ["в детстве", "в молодости", "в юности", "в моем детстве", "когда я был маленьк", "когда я была маленьк", "когда мне было", "мне тогда было", "много лет назад", "когда я учился", "когда я училась", "когда я служил", "в те годы", "в то время мы", "до сих пор помню", "как сейчас помню", "хочу рассказать о том, как", "воспоминани"]
        let weak = ["помню", "вспомин", "вспомнил", "тогда", "бабушк", "дедушк", "в школе", "в арми", "в институте", "одноклассник", "был маленьк", "была маленьк", "родител", "познакомил"]
        var score = Double(strong.filter { s.contains($0) }.count) * 2 + Double(weak.filter { s.contains($0) }.count)
        if LifeTime.find(text).year.map({ $0 < LibraryIndex.calendar.component(.year, from: .now) - 1 }) == true { score += 1.5 }
        if LifeTime.find(text).label.hasPrefix("мне ") { score += 2 }
        // Told in the past, not planned for tomorrow.
        let words = PromiseRules.words(text)
        let past = words.filter { w in w.count > 3 && ["ла", "ло", "ли", "лся", "лась", "лись", "ал", "ил", "ел", "ыл", "ял", "шел"].contains { w.hasSuffix($0) } }.count
        let ahead = words.filter { ["завтра", "послезавтра", "надо", "нужно", "сегодня", "дедлайн"].contains($0) }.count
        return score >= 2.5 && past >= 3 && past > ahead * 3
    }

    private static func stems(_ s: String) -> Set<String> { TaskReader.stems(s) }

    // MARK: By meaning

    private static let russian = """
    Ты раскладываешь голосовые заметки по блокнотам. Тебе дают заметку и список блокнотов.
    topic — о чём заметка, 2–5 слов.
    notebook — блокнот, к теме которого заметка относится. Смотри на его название и на то, что в нём уже лежит. Если такого нет, ответь «нет». Общий человек, дом или планы ещё не общая тема.
    name — название нового блокнота для таких заметок: широкая тема, 1–2 слова, не пересказ.

    Заметка: Кран на кухне. Купить новый смеситель, старый капает.
    Блокноты:
    - Дача: Посадить яблони
    - Ремонт: Плитка для ванной; Смета
    {"topic": "замена смесителя на кухне", "notebook": "Ремонт", "name": "Ремонт"}

    Заметка: Сдать кровь. Завтра натощак сдать анализы, потом к терапевту.
    Блокноты:
    - Бизнес: Созвон с Олей; Отчёт
    - Дача: Посадить яблони
    {"topic": "анализы и визит к врачу", "notebook": "нет", "name": "Здоровье"}

    Заметка: Налоги за магазин. Бухгалтер ждёт документы до пятницы.
    Блокноты:
    - Музыка: Новая песня
    - Бизнес: Созвон с Олей; Отчёт
    {"topic": "документы для бухгалтера", "notebook": "Бизнес", "name": "Бизнес"}
    """

    private static let english = """
    You sort voice notes into notebooks. You get a note and a list of notebooks.
    topic — what the note is about, 2 to 5 words.
    notebook — the notebook whose subject the note belongs to. Look at its name and at what is in it already. If there is none, answer "none". The same person, home or plans are not yet the same subject.
    name — a name for a new notebook for notes like this: a broad subject, 1 or 2 words, not a summary.

    Note: Kitchen tap. Buy a new tap, the old one drips.
    Notebooks:
    - Garden: Plant apple trees
    - Renovation: Bathroom tiles; Estimate
    {"topic": "replacing the kitchen tap", "notebook": "Renovation", "name": "Renovation"}

    Note: Blood test. Tests tomorrow on an empty stomach, then the doctor.
    Notebooks:
    - Business: Call with Olivia; Report
    - Garden: Plant apple trees
    {"topic": "blood tests and a doctor", "notebook": "none", "name": "Health"}

    Note: Swimming lesson. Take Leo to the pool on Tuesday and buy him goggles.
    Notebooks:
    - Business: Call with Olivia; Report
    - Family: Birthday for Leo
    {"topic": "swimming lesson for a child", "notebook": "Family", "name": "Family"}
    """

    /// More notebooks than a small model keeps apart; the ones used last come first.
    private static let most = 20

    /// The subject comes first in the answer: having named it, a small model chooses better. It is asked twice,
    /// with the notebooks in turned order, because the place in the list sways it: what it says both times is the answer, and
    /// what it said only once is offered second. A single notebook gets another before it, or it takes nearly everything.
    static func ask(_ page: Page, notebooks: [Notebook], pages: [UUID: Page], russian ru: Bool, engine: LLMEngine) async throws -> Guess {
        let list = Array(notebooks.filter { !$0.isLife }.sorted { ($0.entries.last?.added ?? $0.created) > ($1.entries.last?.added ?? $1.created) }.prefix(most))
        // The model writes the name itself: with numbers a small one is often off by a line.
        let names = list.map { n in String(n.name.filter { $0 != "\"" && $0 != "\\" && !$0.isNewline }.prefix(40)).trimmingCharacters(in: .whitespaces) }
        let shelves = zip(list, names).map { n, name in
            let titles = n.entries.suffix(4).compactMap { pages[$0.recording]?.title.prefix(60) }.joined(separator: "; ")
            return "- " + name + (titles.isEmpty ? "" : ": " + titles)
        }
        let about = page.gist.isEmpty ? String(page.text.prefix(900)) : page.gist.prefix(600) + "\n" + page.text.prefix(400)
        let none = ru ? "нет" : "none"
        let shape = #"root ::= "{\"topic\": \"" text "\", \"notebook\": \"" book "\", \"name\": \"" name "\"}""#
            + "\nbook ::= " + (names.filter { !$0.isEmpty } + [none]).map { "\"\($0)\"" }.joined(separator: " | ")
            + "\n" + #"text ::= [^"\\\n]{3,60}"# + "\n" + #"name ::= [^"\\\n.,]{3,24}"#

        func read(_ shelves: [String]) async throws -> (topic: String, notebook: UUID?, name: String) {
            let raw = try await engine.complete(system: ru ? russian : english,
                                                user: (ru ? "Заметка: " : "Note: ") + "\(page.title). \(about)\n" + (ru ? "Блокноты:\n" : "Notebooks:\n") + (shelves.isEmpty ? "-" : shelves.joined(separator: "\n")),
                                                grammar: shape, maxTokens: 100)
            guard let o = JSONExtractor.object(from: raw), let chosen = o["notebook"] as? String else { throw LLMError.badOutput(raw) }
            func words(_ key: String) -> String { (o[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
            return (words("topic"), names.firstIndex(of: chosen).map { list[$0].id }, words("name"))
        }
        let one = try await read(list.count == 1 ? [ru ? "- Музыка: Новая песня" : "- Music: A new song"] + shelves : shelves)
        let two = list.count > 1 ? try await read(shelves.reversed()) : one
        // A name for a new notebook is best where none of the others came to mind.
        let named = one.notebook != nil && two.notebook == nil ? two : one
        let agreed = one.notebook == two.notebook
        return Guess(notebook: agreed ? one.notebook : nil, topic: one.topic, second: agreed ? nil : one.notebook ?? two.notebook, name: named.name, shelves: Self.shelves(notebooks))
    }
}
