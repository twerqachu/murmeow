import Foundation

/// Says in English what the drawing model should put on the cover of a notebook: one thing that stands for all of it.
enum CoverWriter {
    static let system = """
    You choose ONE thing to draw as the icon of a notebook with voice notes. You get the name of the notebook in Russian and some notes from it. Name one concrete object or animal that stands for the whole notebook and is recognised by its outline. If the notes speak of a certain thing or animal, take that very one. \
    English only, 1 to 4 words. No people, clothes, names, text, letters, places without a shape or abstract ideas: turn those into a thing.

    Notebook: Ремонт
    - Плитка. Выбрали серую плитку для ванной.
    {"thing": "a paint roller"}

    Notebook: Бабушка
    - Деревня. Вспоминала, как бабушка доила корову и пекла хлеб.
    {"thing": "a cow"}

    Notebook: Здоровье
    - Приём. Была у врача, он послушал сердце.
    {"thing": "a stethoscope"}

    Notebook: Планы на год
    {"thing": "a compass"}
    """

    /// What the user asked for in their own words.
    static let translator = """
    Say in English what the user wants to see drawn, in 1 to 8 words. Keep every thing they name and add nothing.

    старый маяк у моря
    {"thing": "an old lighthouse by the sea"}

    кот в очках
    {"thing": "a cat in glasses"}
    """

    /// Only plain letters: a Russian word cannot get in.
    private static func grammar(_ longest: Int, starts: String = "a-z") -> String { #"root ::= "{\"thing\": \"" ("a " | "an ") [\#(starts)] [a-z -]{1,\#(longest)} "\"}""# }

    static func thing(for name: String, notes: [(title: String, text: String)], not old: [String] = [], engine: LLMEngine) async throws -> String {
        let user = "Notebook: \(name)" + notes.suffix(6).map { "\n- \($0.title). \($0.text.prefix(200))" }.joined()
            + (old.isEmpty ? "" : "\nSomething else this time, not: \(old.suffix(6).joined(separator: ", ")).")
        // Asked for something else, a small model likes to repeat itself: the letters it began with are taken away.
        let used = Set(old.suffix(6).compactMap { $0.split(separator: " ").dropFirst().first?.first })
        return try await answer(system, user, grammar(30, starts: String("abcdefghijklmnopqrstuvwxyz".filter { !used.contains($0) })), engine)
    }

    static func translated(_ wish: String, engine: LLMEngine) async throws -> String { try await answer(translator, String(wish.prefix(200)), grammar(70), engine) }

    private static func answer(_ system: String, _ user: String, _ shape: String, _ engine: LLMEngine) async throws -> String {
        let raw = try await engine.complete(system: system, user: user, grammar: shape, maxTokens: 50)
        guard let t = (JSONExtractor.object(from: raw)?["thing"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: " -.")), t.count > 3, t.allSatisfy(\.isASCII) else { throw LLMError.badOutput(raw) }
        return t
    }

    static func prompt(_ thing: String) -> String { "\(thing), bold black ink drawing, thick outline, simple, side view, whole, isolated on white paper" }
    /// Things are often drawn on somebody: a belt comes with a body. Only a wish may bring people along.
    static func avoided(people: Bool) -> String { (people ? "" : "person, woman, man, body, skin, clothes, ") + inkOnly }
    private static let inkOnly = "naked, photo, circle, frame, shadow, scenery, text, watermark, nude, gray background, sketch, thin lines, crowd"
}
