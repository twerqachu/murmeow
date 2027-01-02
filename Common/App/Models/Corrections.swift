import Foundation

/// What can be corrected in an analysis.
enum CorrectionField: String, Codable { case entity, tag, emotion }

/// One mistake of the model and what the user said it should have been.
struct Correction: Codable, Hashable, Identifiable {
    var id = UUID()
    var date = Date()
    var field: CorrectionField
    /// What the model wrote.
    var from: String
    /// What it should be; nil when it should not be there at all.
    var to: String?
    /// Set when the user changed the type of an entity.
    var kind: RecordingAnalysis.EntityKind?
    /// Set when the user said who or what it is.
    var detail: String?
    /// The word itself was misheard: what to write instead in transcripts and summaries.
    var textTo: String?
    /// Only for this recording; nil means everywhere.
    var recordingID: UUID?

    /// `textTo`, unless the word is one like "я". Such a rule may have been kept by an older version.
    var fixInText: String? { CorrectionBook.isPronoun(from) ? nil : textTo }
}

/// Everything the user has corrected. Applied to every new analysis, so a mistake the
/// model repeats never reaches the screen, and shown to the model as examples to learn from.
struct CorrectionBook: Codable {
    private(set) var items: [Correction] = []

    init(_ items: [Correction] = []) { self.items = items }

    static func key(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t")).lowercased().replacingOccurrences(of: "ё", with: "е")
    }

    /// "Я → Дима" is right about who that is, but in the text it would put a name for every "я" of the library.
    static func isPronoun(_ s: String) -> Bool { pronouns.contains(key(s)) }
    private static let pronouns = Set("""
    я меня мне мной мною ты тебя тебе тобой тобою он его него ему нему им ним нем она ее нее ей ней ею нею оно мы нас нам нами вы вас вам вами \
    они их них ими ними себя себе собой мой моя мое мои твой твоя твое твои наш наша наше наши ваш ваша ваше ваши свой своя свое свои кто что это \
    i me my mine myself you your yours he him his she her hers it its we us our ours they them their theirs who this that
    """.split(whereSeparator: \.isWhitespace).map(String.init))

    // MARK: Learning

    mutating func add(_ new: Correction) {
        var new = new
        new.from = new.from.trimmingCharacters(in: .whitespacesAndNewlines)
        new.to = new.to?.trimmingCharacters(in: .whitespacesAndNewlines)
        let from = Self.key(new.from)
        guard !from.isEmpty, new.to?.isEmpty != true else { return }
        // "Олег → Олег Петров" would grow with every pass over the text.
        new.textTo = new.fixInText
        if let t = new.textTo, Self.fix(t, from: new.from, to: t) != t { new.textTo = nil }

        if new.recordingID == nil {
            // "Алег → Олег" followed by "Олег → Олег Петров": the first one must lead to the end.
            for i in items.indices where items[i].field == new.field && items[i].to.map(Self.key) == from && Self.key(items[i].from) != from {
                items[i].to = new.to
                if new.to == nil { items[i].textTo = nil } else if items[i].textTo != nil, let t = new.textTo { items[i].textTo = t }
            }
            // A name the user types themselves is welcome again.
            if let to = new.to {
                items.removeAll { $0.field == new.field && $0.to == nil && Self.key($0.from) == Self.key(to) }
            }
        }
        items.removeAll { $0.field == new.field && Self.key($0.from) == from && $0.recordingID == new.recordingID }
        // Renamed there and back again: nothing to remember.
        items.removeAll { $0.from == $0.to && $0.kind == nil && $0.detail == nil }
        if new.from != new.to || new.kind != nil || new.detail != nil { items.append(new) }

        // Removed from two different recordings: it is noise everywhere.
        if new.to == nil, new.recordingID != nil {
            let same = items.filter { $0.field == new.field && $0.to == nil && $0.recordingID != nil && Self.key($0.from) == from }
            if Set(same.map(\.recordingID)).count >= 2 {
                items.removeAll { $0.field == new.field && $0.to == nil && Self.key($0.from) == from }
                var general = new
                general.recordingID = nil
                items.append(general)
            }
        }
    }

    /// The user added it by hand: stop hiding it.
    mutating func welcome(_ field: CorrectionField, _ name: String) {
        items.removeAll { $0.field == field && $0.to == nil && Self.key($0.from) == Self.key(name) }
    }

    mutating func remove(_ id: UUID) { items.removeAll { $0.id == id } }

    /// People the user has taken out of this recording, or out of all.
    func gone(from recording: UUID) -> [String] {
        items.filter { $0.field == .entity && $0.to == nil && ($0.recordingID == nil || $0.recordingID == recording) && PersonName.isKnown(PersonName.base($0.from)) }.map { PersonName.base($0.from) }
    }

    // MARK: Applying

    private func find(_ field: CorrectionField, _ name: String, _ recording: UUID?) -> Correction? {
        let k = Self.key(name)
        let hits = items.filter { $0.field == field && Self.key($0.from) == k && ($0.recordingID == nil || $0.recordingID == recording) }
        return hits.first { $0.recordingID != nil } ?? hits.first
    }

    /// The corrected name with everything known about it, or nil when it must go.
    func resolve(_ field: CorrectionField, _ name: String, in recording: UUID?) -> (name: String, kind: RecordingAnalysis.EntityKind?, detail: String?)? {
        guard let c = find(field, name, recording) else { return (name, nil, nil) }
        guard let to = c.to else { return nil }
        // What was said about the right name also holds for its misspellings.
        let known = Self.key(to) == Self.key(c.from) ? nil : find(field, to, recording)
        if let known, known.to == nil { return nil }
        return (to, c.kind ?? known?.kind, c.detail ?? known?.detail)
    }

    func apply(to a: inout RecordingAnalysis, recording: UUID?) {
        var seen = Set<String>()
        a.entities = a.entities.compactMap { e in
            guard let r = resolve(.entity, e.name, in: recording) else { return nil }
            var e = e
            e.name = r.name
            e.kind = r.kind ?? e.kind
            e.detail = r.detail ?? e.detail
            return seen.insert(Self.key(e.name)).inserted ? e : nil
        }
        seen = []
        a.people = a.people.compactMap { p in
            guard let r = resolve(.entity, p.name, in: recording), r.kind == nil || r.kind == .person else { return nil }
            return seen.insert(Self.key(r.name)).inserted ? .init(name: r.name, role: r.detail ?? p.role) : nil
        }
        a.tags = names(.tag, a.tags, recording)
        a.sentiment.emotions = names(.emotion, a.sentiment.emotions, recording)
        for c in items where c.recordingID == nil || c.recordingID == recording { if let to = c.fixInText { a.replaceText { Self.fix($0, from: c.from, to: to) } } }
    }

    private func names(_ field: CorrectionField, _ list: [String], _ recording: UUID?) -> [String] {
        var seen = Set<String>()
        return list.compactMap { resolve(field, $0, in: recording)?.name }.filter { seen.insert(Self.key($0)).inserted }
    }

    private var textFixes: [Correction] { items.filter { $0.fixInText != nil && $0.recordingID == nil } }

    func fixed(_ s: String) -> String { textFixes.reduce(s) { Self.fix($0, from: $1.from, to: $1.textTo!) } }

    func apply(to t: inout Transcript) {
        for c in textFixes { t.replaceWord(c.from, with: c.textTo!) }
    }

    // MARK: For the model

    /// Past mistakes as examples. A name goes in only when this transcript has it: a small model retells the rest.
    /// What was said about this very recording goes in whatever its text is.
    func promptHints(for text: String, recording: UUID? = nil, limit: Int = 12) -> String {
        let text = Self.key(text)
        let ranked = items.filter { ($0.recordingID == nil || $0.recordingID == recording) && $0.field != .emotion }
            .map { c in (c, c.recordingID != nil || text.contains(Self.key(c.from)) || c.to.map { text.contains(Self.key($0)) } == true) }
            .filter { $0.1 || $0.0.field == .tag }
            .sorted { ($0.1 ? 1 : 0, $0.0.date) > ($1.1 ? 1 : 0, $1.0.date) }
            .prefix(limit).map(\.0)
        guard !ranked.isEmpty else { return "" }
        var lines: [String] = []
        for c in ranked where c.field == .entity {
            guard let to = c.to else { lines.append("- \"\(c.from)\" is not an entity: leave it out."); continue }
            var line = Self.key(to) == Self.key(c.from) ? "- \"\(to)\"" : "- \"\(c.from)\" is wrong, the right name is \"\(to)\""
            if let k = c.kind { line += ", type \(k.rawValue)" }
            if let d = c.detail, !d.isEmpty { line += ", who or what it is: \(d)" }
            lines.append(line + ".")
        }
        for c in ranked where c.field == .tag {
            lines.append(c.to.map { "- Tag \"\(c.from)\" should be \"\($0)\"." } ?? "- Tag \"\(c.from)\" is useless: leave it out.")
        }
        return "\nThe user corrected these mistakes in your earlier work. Do not repeat them:\n" + lines.joined(separator: "\n")
    }

    // MARK: Text

    /// Replaces a whole word. When both names decline the same way the ending is kept: "Алегу" → "Олегу".
    static func fix(_ text: String, from: String, to: String) -> String {
        guard !from.isEmpty, from != to else { return text }
        var stem = from, target = to, endings = ""
        if let a = from.lowercased().last, let b = to.lowercased().last, !from.contains(" "), !to.contains(" ") {
            if a == b, let set = ["а": "а|ы|и|е|у|ой|ою", "я": "я|и|е|ю|ей|ею", "й": "й|я|ю|ем|е|и"][String(a)] {
                stem = String(from.dropLast()); target = String(to.dropLast()); endings = set
            } else if consonants.contains(a), consonants.contains(b) {
                endings = "|а|у|ом|ем|е|ы|и"
            }
        }
        let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: stem) + "(\(endings))(?![\\p{L}\\p{N}])"
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return text }
        return re.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                           withTemplate: NSRegularExpression.escapedTemplate(for: target) + "$1")
    }

    private static let consonants = Set("бвгджзклмнпрстфхцчшщ")

    /// A small difference means a misheard word rather than a different name for it.
    static func looksMisheard(_ a: String, _ b: String) -> Bool {
        let x = Array(key(a)), y = Array(key(b))
        guard x != y, !x.isEmpty, !y.isEmpty else { return false }
        // "Казани → Казань" is another case of the same word; the text is right as it is.
        let common = zip(x, y).prefix { $0 == $1 }.count
        if common >= 3, common >= max(x.count, y.count) - 2 { return false }
        var row = Array(0...y.count)
        for i in 1...x.count {
            var diagonal = row[0]
            row[0] = i
            for j in 1...y.count {
                let cost = min(diagonal + (x[i - 1] == y[j - 1] ? 0 : 1), row[j] + 1, row[j - 1] + 1)
                diagonal = row[j]
                row[j] = cost
            }
        }
        return row[y.count] <= max(1, max(x.count, y.count) / 3)
    }
}

extension RecordingAnalysis {
    /// Rewrites every piece of prose, but not names and tags.
    mutating func replaceText(_ f: (String) -> String) {
        title = f(title)
        tldr = f(tldr)
        summary = summary.map(f)
        actionItems = actionItems.map(f)
        followUps = followUps.map(f)
        taskQuotes = taskQuotes?.map { .init(task: f($0.task), quote: $0.quote, start: $0.start) }
        for i in keyMoments.indices { keyMoments[i].text = f(keyMoments[i].text) }
        for i in perspectives.indices { perspectives[i].text = f(perspectives[i].text) }
    }
}

extension Transcript {
    mutating func replaceWord(_ from: String, with to: String) {
        for i in segments.indices {
            let fixed = CorrectionBook.fix(segments[i].text, from: from, to: to)
            guard fixed != segments[i].text else { continue }
            segments[i].text = fixed
            if from.contains(" ") || to.contains(" ") {
                // Word timings no longer line up with the text.
                segments[i].words = nil
            } else {
                segments[i].words = segments[i].words?.map { w in
                    var w = w
                    w.text = CorrectionBook.fix(w.text, from: from, to: to)
                    return w
                }
            }
        }
    }
}
