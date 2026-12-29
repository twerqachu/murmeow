import Foundation

/// What the user told about themselves. Everything is optional.
struct UserProfile: Codable, Equatable {
    /// Russian verbs have a gender, and a name does not tell it.
    enum Form: String, Codable, CaseIterable {
        case he, she
        var title: String { self == .he ? loc("он сделал") : loc("она сделала") }
    }

    enum Tone: String, Codable, CaseIterable {
        case brief, warm, direct
        var title: String {
            switch self {
            case .brief: loc("Коротко и по делу")
            case .warm: loc("Тепло, с поддержкой")
            case .direct: loc("Прямо, без смягчений")
            }
        }
        var prompt: String {
            switch self {
            case .brief: "Be brief and to the point, no pleasantries."
            case .warm: "Be warm and supportive."
            case .direct: "Be direct and candid, do not soften things."
            }
        }
    }

    struct Person: Codable, Equatable, Identifiable {
        var id = UUID()
        var name = ""
        var role = ""
    }

    var name = ""
    var form: Form?
    var occupations: [String] = []
    var work = ""
    var people: [Person] = []
    var focus = ""
    var tone: Tone?

    var isEmpty: Bool { self == UserProfile() }

    var occupation: String { (occupations + [work]).filter { !$0.isEmpty }.joined(separator: ", ") }

    /// Without stray spaces and half-filled rows.
    var tidy: UserProfile {
        func t(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
        var p = self
        p.name = t(name); p.work = t(work); p.focus = t(focus)
        p.people = people.map { Person(id: $0.id, name: t($0.name), role: t($0.role)) }.filter { !$0.name.isEmpty }
        return p
    }

    // MARK: For the model

    /// Background for one recording. A small model retells whatever it is given ("Приезжай в Тверь" became a trip
    /// to learn Spanish), so the name, the people and the goals go in only when the recording itself speaks of them.
    func background(for text: String, mine: Bool) -> String {
        var lines: [String] = []
        // In the user's own note the same name is someone else.
        if !mine, !name.isEmpty, PersonName.isNamed(name, in: text) { lines.append("- The voice message is to the user, whose name is \(name). \(name) is not the speaker") }
        // Named once in twenty minutes, a friend from the profile became the one who tells the story.
        let parts = stride(from: 0, to: max(1, text.count), by: 4000).map { String(text.dropFirst($0).prefix(4000)) }
        for p in people where !p.role.isEmpty && parts.filter({ PersonName.isNamed(p.name, in: $0) }).count * 2 >= parts.count { lines.append(GraphQuestion.isRole(p.role) ? "- \(p.name) is the user's \(p.role.prefix(60))" : "- \(p.name): \(p.role.prefix(60))") }
        let goals = goals(in: text)
        if !goals.isEmpty { lines.append("- What the user wants (a plan, not done yet): \(goals.joined(separator: ", ").prefix(240))") }
        guard !lines.isEmpty else { return "" }
        return "About the user, who owns this app (background only: helps to understand the recording, never repeat it):\n" + lines.joined(separator: "\n") + "\n\n"
    }

    /// The goals this recording touches: of "выучить испанский и пробежать марафон" only the marathon for a note about running.
    func goals(in text: String) -> [String] {
        let common = ["жизни", "жизнь", "заметки", "записи", "больше", "меньше", "хочется", "сейчас", "сделать", "начать", "просто", "каждый", "каждую", "который"]
        let parts = focus.replacingOccurrences(of: " и ", with: ",").components(separatedBy: CharacterSet(charactersIn: ",.;\n"))
        return parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { part in
            CorrectionBook.key(part).split { !$0.isLetter }.map(String.init).contains { $0.count > 4 && !common.contains($0) && AnalysisService.isMentioned($0, in: text) }
        }
    }

    /// For the views of the psychologist, the doctor and the companion.
    /// The occupation is left out: told to mention it only when it matters, the model mentioned it every time.
    var guidance: String {
        [tone?.prompt ?? "", form.map { "Write about the user in the \($0 == .he ? "masculine" : "feminine") grammatical form." } ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Who these people are is known now, so the model's guess gives way.
    func apply(to a: inout RecordingAnalysis) {
        for p in people where !p.role.isEmpty {
            for i in a.entities.indices where a.entities[i].kind == .person && Self.same(a.entities[i].name, p.name) { a.entities[i].detail = p.role }
            for i in a.people.indices where Self.same(a.people[i].name, p.name) { a.people[i].role = p.role }
        }
    }

    /// In someone else's message the user's own name is the user, not one more person.
    func dropSelf(from a: inout RecordingAnalysis) {
        guard !name.isEmpty else { return }
        a.entities.removeAll { $0.kind == .person && Self.same($0.name, name) }
        a.people.removeAll { Self.same($0.name, name) }
    }

    private static func same(_ a: String, _ b: String) -> Bool {
        CorrectionBook.key(PersonName.base(a)) == CorrectionBook.key(PersonName.base(b))
    }
}
