import Foundation

/// Which notebook a recording belongs in. What it shares with the recordings already there decides, and is shown as the
/// reason; the model is asked only when nothing is shared.
enum NotebookAdvisor {
    struct Page: Sendable {
        var id: UUID
        var title: String
        var text: String
        var tags: [String]
        var names: [String]
    }

    enum Advice: Equatable {
        case existing(UUID, why: String)
        case new(String, isLife: Bool)
    }

    static func advise(_ page: Page, notebooks: [Notebook], pages: [UUID: Page], guess: UUID?? = nil, turnedDown: Set<UUID> = []) -> Advice? {
        let memory = isMemory(page.text)
        let mine = stems(page.title + " " + page.tags.joined(separator: " ")), tags = Set(page.tags.map(CorrectionBook.key)), names = Set(page.names.map(CorrectionBook.key))
        let said = stems(page.text)
        var best: (Notebook, Double, String)?
        for n in notebooks where !turnedDown.contains(n.id) {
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
        if let best { return .existing(best.0.id, why: best.2) }
        if let g = guess ?? nil, notebooks.contains(where: { $0.id == g && ($0.isLife == false || memory) }), !turnedDown.contains(g) { return .existing(g, why: "") }
        if memory { return notebooks.contains { $0.isLife } ? nil : .new(loc("Книга о жизни"), isLife: true) }
        guard let tag = page.tags.map({ $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }).first(where: { $0.count > 2 && $0.count < 30 }) else { return nil }
        let name = tag.replacingOccurrences(of: "_", with: " ").capitalizedFirst
        return notebooks.contains { CorrectionBook.key($0.name) == CorrectionBook.key(name) } ? nil : .new(name, isLife: false)
    }

    /// Something lived through long ago rather than done today.
    static func isMemory(_ text: String) -> Bool {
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

    static let system = """
    Ты раскладываешь голосовые заметки по блокнотам. Тебе дают заметку и список блокнотов с номерами. Назови номер блокнота, в который она подходит по теме. Если не подходит ни один, ответь 0.
    Подходит — значит, заметка прямо об этом. Сны, шутки и случайные мысли чаще всего не подходят никуда.
    """

    /// nil when none of them fits.
    static func ask(_ page: Page, notebooks: [Notebook], pages: [UUID: Page], engine: LLMEngine) async throws -> UUID? {
        let list = notebooks.filter { !$0.isLife }.prefix(9)
        guard !list.isEmpty else { return nil }
        let shelves = list.enumerated().map { i, n in
            let inside = n.entries.suffix(4).compactMap { pages[$0.recording]?.title }.joined(separator: "; ")
            return "\(i + 1). \(n.name)" + (inside.isEmpty ? "" : " (в нём: \(inside))")
        }.joined(separator: "\n")
        let raw = try await engine.complete(system: system, user: "Заметка: \(page.title). \(page.text.prefix(700))\n\nБлокноты:\n\(shelves)\n0. Ни один",
                                            grammar: "root ::= \"{\\\"n\\\": \" [0-\(list.count)] \"}\"", maxTokens: 12)
        guard let n = (JSONExtractor.object(from: raw)?["n"] as? NSNumber)?.intValue, n > 0, n <= list.count else { return nil }
        return Array(list)[n - 1].id
    }
}
