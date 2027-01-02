import Foundation

/// People in what the model wrote who are not in the recording. "Мило посидели", heard as "Милы посидели", became Мила
/// who came along: the list of names had thrown her out, the summary had not.
enum NameProof {
    private struct Word { var said: String; var name: String; var opens: Bool; var sentence: Int }

    /// Words with a capital that are first names in some form.
    private static func names(in text: String, also: Set<String> = []) -> [Word] {
        var out: [Word] = [], opens = true, sentence = 0
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { w, r, whole, _ in
            guard let w else { return }
            let base = PersonName.base(w)
            if w.first?.isUppercase == true, w.count > 2, FollowUpWriter.isCyrillic(w) && PersonName.isKnown(base) || also.contains(CorrectionBook.key(base)) {
                out.append(Word(said: w, name: base, opens: opens, sentence: sentence))
            }
            opens = text[r.upperBound..<whole.upperBound].contains { ".!?…\n".contains($0) }
            if opens { sentence += 1 }
        }
        return out
    }

    private static func keys(_ names: [String]) -> Set<String> {
        Set(names.flatMap { $0.split(separator: " ") }.map { CorrectionBook.key(PersonName.base(String($0))) })
    }

    /// Words at the start of a sentence that only look like a name: every word has a capital there.
    static func doubtful(in spoken: String, people: [String]) -> [(word: String, name: String)] {
        let known = keys(people)
        var seen = Set<String>()
        return names(in: spoken).filter { !known.contains(CorrectionBook.key($0.name)) && !PersonName.isNamed($0.name, in: spoken) && seen.insert($0.said).inserted }.map { ($0.said, $0.name) }
    }

    /// "Милы посидели" is "мило посидели": of a woman's name in the genitive nothing can be said in the plural.
    /// "Маше позвонили", "Вику встретили" and "Кати не было" are people.
    static func misheard(in spoken: String, heard: String) -> [String] {
        let all = Array(spoken.matches(of: /[\p{L}]+|[.!?…,]/).map { String($0.output) })
        var out: [String] = []
        for (i, w) in all.enumerated() where i == 0 || ".!?…".contains(all[i - 1]) {
            let low = CorrectionBook.key(w), name = PersonName.base(w)
            guard low.hasSuffix("ы") || low.hasSuffix("и") && !low.hasSuffix("ии"), CorrectionBook.key(name) != low, PersonName.isKnown(name), !PersonName.isNamed(name, in: heard) else { continue }
            let next = all[(i + 1)...].prefix(2).map(CorrectionBook.key)
            if next.first?.hasSuffix("ли") == true || next.count == 2 && !["не", "нет", ","].contains(next[0]) && next[1].hasSuffix("ли") { out.append(name) }
        }
        return out
    }

    /// People this text speaks of though nobody named them. `denied`: the user has said they were not there.
    static func strangers(in text: String, heard: String, people: [String], denied: [String] = []) -> [String] {
        let known = keys(people), denied = keys(denied)
        var seen = Set<String>()
        return names(in: text, also: denied).filter { w in
            let k = CorrectionBook.key(w.name)
            if denied.contains(k) { return true }
            // "Вера в себя" opens a sentence and is nobody; the other forms of a name do not stand there by themselves.
            if w.opens, CorrectionBook.key(w.said) != k || words.contains(k) { return false }
            return !known.contains(k) && !known.contains { PersonName.isShort(k, for: $0) } && !PersonName.isNamed(w.name, in: heard)
        }
        .map(\.name).filter { seen.insert(CorrectionBook.key($0)).inserted }
    }

    private static let words: Set = ["вера", "надежда", "любовь", "слава", "роман", "лев", "марк", "майя", "роза", "лада", "поля"]

    /// "Не Мила, а Миша", "Милы там не было": said by the user about what the app had written.
    static func denied(in told: String, heard: String) -> [String] {
        var out: [String] = []
        for s in told.components(separatedBy: CharacterSet(charactersIn: ".!?\n;")) {
            let low = CorrectionBook.key(s)
            for w in names(in: "— " + s) where !PersonName.isNamed(w.name, in: heard) {
                let k = NSRegularExpression.escapedPattern(for: CorrectionBook.key(w.said))
                let not = "(?<!\\p{L})(не|никакой|никакая|никаких|нет|без)\\s+\(k)(?!\\p{L})", away = "(?<!\\p{L})\(k)(?!\\p{L})[^,]*\\s(не было|нет|ни при чем|не существует)(?!\\p{L})"
                if low.range(of: not, options: .regularExpression) != nil || low.range(of: away, options: .regularExpression) != nil { out.append(w.name) }
            }
        }
        return out
    }

    /// The text without this person: "с Димой и Милой" is "с Димой"; where that cannot be done the whole sentence goes.
    static func without(_ name: String, in text: String) -> String {
        let key = CorrectionBook.key(name)
        var text = text
        for form in Set(names(in: text, also: [key]).filter { CorrectionBook.key($0.name) == key }.map(\.said)) {
            let f = NSRegularExpression.escapedPattern(for: form) + "(?![\\p{L}\\p{N}])"
            text = text.replacingOccurrences(of: "(?:\\s*,|\\s+и|\\s+and)\\s+(?:с\\s+)?" + f, with: "", options: .regularExpression)
            text = text.replacingOccurrences(of: "(?<![\\p{L}\\p{N}])" + f + "\\s+(?:и|and)\\s+(?:с\\s+)?(?=\\p{Lu})", with: "", options: .regularExpression)
        }
        guard names(in: text, also: [key]).contains(where: { CorrectionBook.key($0.name) == key }) else { return text.trimmingCharacters(in: .whitespaces) }
        var kept = ""
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { s, _, _, _ in
            if let s, !names(in: s, also: [key]).contains(where: { CorrectionBook.key($0.name) == key }) { kept += s }
        }
        return kept.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension RecordingAnalysis {
    /// Everything written in sentences.
    var prose: String { ([title, tldr] + summary + keyMoments.map(\.text) + perspectives.map(\.text)).joined(separator: "\n") }

    /// Takes people out of every sentence. A title is never left empty.
    mutating func leaveOut(_ names: [String]) {
        for n in names {
            let f = { NameProof.without(n, in: $0) }
            let t = f(title)
            if !t.isEmpty { title = t }
            tldr = f(tldr)
            summary = summary.map(f).filter { !$0.isEmpty }
            for i in keyMoments.indices { keyMoments[i].text = f(keyMoments[i].text) }
            for i in perspectives.indices { perspectives[i].text = f(perspectives[i].text) }
            keyMoments.removeAll { $0.text.isEmpty }
            perspectives.removeAll { $0.text.isEmpty }
            let k = CorrectionBook.key(n)
            entities.removeAll { $0.kind == .person && CorrectionBook.key($0.name) == k }
            people.removeAll { CorrectionBook.key($0.name) == k }
        }
        if tldr.isEmpty { tldr = summary.first ?? "" }
    }
}
