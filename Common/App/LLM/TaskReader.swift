import Foundation

/// The user's own words a task rests on, and where they sound.
struct TaskQuote: Codable, Hashable {
    var task: String
    var quote: String
    var start: Double?
}

/// Tasks out of a transcript. Asked for tasks along with everything else, a 2B model fills the list with advice and
/// with whatever stands in its instructions. So sentences that can hold a task are picked by grammar, the model only
/// points at the real ones, and a task that shares no words with its sentence is dropped.
enum TaskReader {
    struct Found: Equatable { var task: String; var later: Bool; var quote: String; var start: Double? }

    static let system = """
    Тебе дают фразы из голосовой заметки, у каждой номер. Выбери только те, где говорящий сам собирается что-то сделать, его просят что-то сделать или назначено событие на определённый день.
    "do" — дело: начни с глагола (Позвонить, Купить, Спросить). "watch" — событие или то, чего надо дождаться.
    Пиши коротко и только то, что есть во фразе: не додумывай имена, причины и сроки.
    Не выбирай: рассуждения о жизни, людях и отношениях; советы другим людям; рассказы о прошлом; что сделают другие; примеры, шутки и чужую речь. Чаще всего подходящих фраз нет совсем.

    1. Надо завтра забрать посылку на почте.
    2. Люди должны сами отвечать за свои поступки.
    3. А он мне говорит, я тебе всё верну.
    4. В четверг в девять приём у зубного.
    5. Женщине нужно внимание, а мужчине нужен покой.
    {"items": [{"n": 1, "kind": "do", "task": "Забрать завтра посылку на почте"}, {"n": 4, "kind": "watch", "task": "В четверг в девять приём у зубного"}]}

    1. Надо понимать, что никто никому ничего не должен.
    2. Если ты сделаешь по-другому, она скажет, что ты плохой.
    {"items": []}
    """

    static let english = """
    You are given sentences from a voice note, each with a number. Pick only those where the speaker is going to do something, is asked to do something, or an event is set for a certain day.
    "do" is something to do: start with a verb (Call, Buy, Ask). "watch" is an event or something to wait for.
    Write briefly and only what the sentence says: do not make up names, reasons or dates.
    Do not pick: thoughts about life, people and relationships; advice to others; stories about the past; what others will do; examples, jokes and other people's words. Often no sentence fits at all.

    1. I have to pick up the parcel tomorrow.
    2. People should answer for what they do.
    3. And he tells me, I'll pay you back.
    4. Dentist appointment on Thursday at nine.
    5. You need to give everyone some space.
    6. Buy stamps.
    {"items": [{"n": 1, "kind": "do", "task": "Pick up the parcel tomorrow"}, {"n": 4, "kind": "watch", "task": "Dentist appointment on Thursday at nine"}, {"n": 6, "kind": "do", "task": "Buy stamps"}]}

    1. You have to understand that nobody owes you anything.
    2. If you do it differently, she'll say you're a bad person.
    {"items": []}
    """

    static let grammar = #"""
    root ::= "{\"items\": [" (item (", " item){0,9})? "]}"
    item ::= "{\"n\": " [1-9] [0-9]? ", \"kind\": \"" ("do" | "watch") "\", \"task\": \"" [^"\\\x7F\x00-\x1F]{4,110} "\"}"
    """#

    static func read(_ t: Transcript, said: Date, speaker: Speaker?, engine: LLMEngine) async throws -> [Found] {
        let lines = PromiseFinder.sentences(t)
        let picked = candidates(lines, said: said, speaker: speaker)
        let system = English.speaks(t.plainText) ? english : system
        var out: [Found] = []
        for start in stride(from: 0, to: picked.count, by: 14) {
            let page = Array(picked[start..<min(picked.count, start + 14)])
            let list = page.enumerated().map { "\($0.offset + 1). \(lines[$0.element].text)" }.joined(separator: "\n")
            out += settle(try await engine.complete(system: system, user: list, grammar: grammar, maxTokens: 500), page.map { lines[$0] })
        }
        // "Суд во вторник" and "завтра спрошу адвоката" need no judge.
        for i in picked where !out.contains(where: { $0.quote == lines[i].text }) {
            if let later = certain(lines[i].text, said: said, speaker: speaker) { out.append(Found(task: PromiseFinder.tidy(lines[i].text), later: later, quote: lines[i].text, start: lines[i].start)) }
        }
        for i in out.indices where English.reads(out[i].task) { out[i].task = English.hour(out[i].later ? out[i].task : English.bare(out[i].task)) }
        out.sort { ($0.start ?? 0) < ($1.start ?? 0) }
        var kept: [Found] = []
        for f in out where !kept.contains(where: { same($0.task, f.task) }) { kept.append(f) }
        return Array(kept.prefix(8))
    }

    // MARK: By grammar

    /// Sentences saying what the speaker has to do or will do, or naming a day ahead. Strict on purpose: "надо понимать,
    /// что…" fills any monologue, and the model takes half of it for errands.
    static func candidates(_ lines: [PromiseFinder.Sentence], said: Date, speaker: Speaker?) -> [Int] {
        lines.indices.filter { i in
            let w = PromiseRules.words(lines[i].text)
            if English.reads(lines[i].text) {
                let before = i > 0 && lines[i - 1].opens ? PromiseRules.words(lines[i - 1].text) : []
                return English.isTask(lines[i].text, said: said, speaker: speaker, retold: before.last.map { ["said", "says", "like", "goes"].contains($0) } ?? false)
            }
            guard (2...28).contains(w.count), !w.contains("если"), !w.contains("бы") else { return false }
            // Someone's words retold: "я говорю, я приеду".
            func retold(_ s: PromiseFinder.Sentence) -> Bool {
                s.text.contains("\"") || PromiseRules.words(s.text).contains { x in ["говорю", "говорит", "говорят", "говорил", "сказал", "спрашива", "типа"].contains { x.hasPrefix($0) } }
            }
            if retold(lines[i]) || i > 0 && lines[i - 1].opens && retold(lines[i - 1]) { return false }
            func has(_ x: String...) -> Bool { w.contains(where: x.contains) }
            if w.contains(where: { $0.hasPrefix("напомни") }) || zip(w, w.dropFirst()).contains(where: { $0 == "не" && $1.hasPrefix("забу") || $0 == "не" && $1 == "забыть" }) { return true }
            if let due = DueDate.parse(lines[i].text, said: said), due > said, !has("вчера", "позавчера") { return true }
            // "Какую-то задачу надо решить" names nothing to do.
            if has("какой", "какую", "какие", "какое") { return false }
            for (n, x) in w.enumerated() where n == 0 || !["не", "давай", "давайте"].contains(w[n - 1]) {
                if PromiseRules.promises(x, as: .me), !x.hasPrefix("скаж"), !["узнаем", "дадим"].contains(x) { return true }
                // A plain errand: "надо купить". Whose it is matters: "ему надо подать" is not the user's.
                if ["надо", "нужно", "должен", "должна", "планирую", "собираюсь", "обещаю", "пора", "хочу"].contains(x), w[n...].prefix(6).prefix(while: { $0 != "чтобы" }).contains(where: errand),
                   !has("ему", "ей", "им", "тебе", "вам", "он", "она", "они", "ты", "вы") || has("мне", "нам", "я") { return true }
            }
            // Someone else asks the user: "пришли", "посмотрите".
            if case .person = speaker { return w.contains(where: PromiseRules.asks) || w.contains { PromiseRules.promises($0, as: .you) } }
            return false
        }
    }

    /// Infinitives of things that get done and are over with.
    private static func errand(_ w: String) -> Bool { PromiseRules.isInfinitive(w) && errands.contains { w.hasPrefix($0) } }

    private static let errands = """
    позвон созвон купи закупи заказа забра отда отнес отвез привез принес съезд сходи зайти заеха запис написа напиш отпис ответи отправ посла прислат перевест оплат заплат внест верну
    вернут найти поеха собра подпис реши убра почини сдела додела сдать состав встрет спрос узна уточни выясни провер оформ продл подать получ постав поменя обнов подготов приготов забронир
    договор обсуд показа рассказа расскаж сообщ предупред поздрав заверш законч начать выбра посмотр прочита скача установ загруз поговор помоч пригото сфотограф напомнит распечат
    """.split(whereSeparator: \.isWhitespace).map(String.init)

    // MARK: Proof

    static func settle(_ raw: String, _ page: [PromiseFinder.Sentence]) -> [Found] {
        guard let items = JSONExtractor.object(from: raw)?["items"] as? [[String: Any]] else { return [] }
        return items.compactMap { o in
            guard let n = (o["n"] as? NSNumber)?.intValue, page.indices.contains(n - 1), let s = o["task"] as? String else { return nil }
            let task = s.trimmingCharacters(in: CharacterSet(charactersIn: " .,;:«»\"")).capitalizedFirst
            let quote = page[n - 1].text
            guard rests(task, on: quote), task.split(separator: " ").filter({ $0.count > 2 }).count > 1 else { return nil }
            return Found(task: faithful(task, to: quote) ? task : PromiseFinder.tidy(quote), later: o["kind"] as? String == "watch", quote: page[n - 1].text, start: page[n - 1].start)
        }
    }

    /// Whether the sentence itself is a plan with a day: true for an event, false for something to do.
    private static func certain(_ text: String, said: Date, speaker: Speaker?) -> Bool? {
        if English.reads(text) { return English.certain(text, said: said, speaker: speaker) }
        guard let due = DueDate.parse(text, said: said), due > said else { return nil }
        let w = PromiseRules.words(text)
        guard w.count <= 14 else { return nil }
        if w.contains(where: { x in events.contains { x.hasPrefix($0) && x.count <= $0.count + 3 } }) { return true }
        return w.contains { PromiseRules.promises($0, as: .me) } ? false : nil
    }

    private static let events = ["суд", "слушани", "прием", "встреч", "созвон", "собесед", "экзамен", "рейс", "вылет", "поезд", "операци", "совещани", "концерт", "свадьб", "собрани", "дедлайн"]

    /// The same verb and the same day: "пришли фото" must not become "прийти с фото", nor "через две недели" "на две недели".
    private static func faithful(_ task: String, to quote: String) -> Bool {
        if English.reads(quote) { return English.keeps(task, quote) && (!DueDate.isTime(task) || DueDate.parse(task, said: .now) == DueDate.parse(quote, said: .now)) }
        let words = PromiseRules.words(quote)
        if let verb = PromiseRules.words(task).first, PromiseRules.isInfinitive(verb) {
            let root = verb.prefix(verb.count > 5 ? 4 : 3)
            if !words.contains(where: { $0.hasPrefix(root) }) { return false }
        }
        return !DueDate.isTime(task) || DueDate.parse(task, said: .now) == DueDate.parse(quote, said: .now)
    }

    /// Most of the task's words come from the sentence; the rest is grammar.
    static func rests(_ task: String, on text: String) -> Bool {
        let a = stems(task), b = stems(text)
        return !a.isEmpty && Double(a.intersection(b).count) / Double(a.count) >= 0.6
    }

    /// One thing said twice in slightly different words.
    static func same(_ a: String, _ b: String) -> Bool { Stems(a).same(Stems(b)) }

    /// A task taken apart once, to be compared with many.
    struct Stems {
        private let key: String, stems: Set<String>
        init(_ s: String) { (key, stems) = (CorrectionBook.key(s), TaskReader.stems(s)) }

        func same(_ o: Stems) -> Bool {
            guard !stems.isEmpty, !o.stems.isEmpty else { return key == o.key }
            return Double(stems.intersection(o.stems).count) / Double(max(stems.count, o.stems.count)) >= 0.7
        }
    }

    /// Longer beginnings than a promise compares: "суд" must not meet "судьба".
    static func stems(_ s: String) -> Set<String> {
        if English.reads(s) { return Set(CorrectionBook.key(s).split { !$0.isLetter && !$0.isNumber }.filter { ($0.count > 2 || $0.first?.isNumber == true) && !English.small.contains(String($0)) }.map { String($0.prefix(max(3, $0.count - 3)).prefix(5)) }) }
        return Set(CorrectionBook.key(s).split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 || $0.first?.isNumber == true }.map { String($0.prefix(max(4, $0.count - 3))).prefix(5) }.map(String.init))
    }
}
