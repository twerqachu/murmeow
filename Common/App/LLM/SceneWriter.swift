import Foundation

/// Turns a recording into one simple scene in English, which is all the drawing model understands.
enum SceneWriter {
    static let system = """
    You invent ONE simple picture that shows the main idea of a voice note. A tiny image model will draw it, so describe only what is seen.
    Rules: English only. The scene has 6 to 16 words: one main character or object, one clear action, one or two objects around it. The place has 3 to 10 words: one simple background, bright and cosy. \
    Turn abstract ideas into a visible scene or a simple metaphor. Say "a man", "a woman", "a child" instead of names. \
    No text, letters, numbers, screens with writing, brands, style words, blood or nudity.

    Note: Опять не выспался, весь день созвоны, к вечеру голова не варит.
    {"scene": "a sleepy man with a melting head sitting at a desk with a huge coffee cup", "place": "a small blue office with shelves"}

    Note: Договорились с Леной, что в субботу везём кота к ветеринару, надо купить переноску.
    {"scene": "a woman carrying a worried cat in a pet carrier", "place": "a sunny street with green trees"}

    Note: Думаю, стоит ли менять работу: здесь спокойно, но скучно, а там интересно и страшно.
    {"scene": "a man standing at a fork in the road between a sofa and a mountain", "place": "a green valley under a pink sunset sky"}
    """

    /// Another way to look at the same note. Asked just for "another idea", a small model repeats itself;
    /// how the answer has to begin leaves it no choice.
    enum Angle {
        case plain, animal, thing, metaphor

        static let others: [Angle] = [.animal, .thing, .metaphor]

        var hint: String {
            switch self {
            case .plain: ""
            case .animal: "\nThis time a funny animal does it instead of a person."
            case .thing: "\nThis time draw only things, with nobody in the picture."
            case .metaphor: "\nThis time draw a visual metaphor: a tiny person next to something huge that stands for the main idea."
            }
        }

        var start: String {
            switch self {
            case .plain: "[a-z]"
            case .animal: #""a " ("cat" | "bear" | "fox" | "dog" | "owl" | "rabbit" | "hedgehog") " ""#
            case .thing: #""a " ("big" | "small" | "broken" | "lonely" | "old" | "shiny") " ""#
            case .metaphor: #""a tiny " ("man" | "woman" | "person") " ""#
            }
        }
    }

    /// Only plain letters: a Russian word cannot get in.
    static func grammar(_ angle: Angle) -> String { #"root ::= "{\"scene\": \"" "# + angle.start + #" [a-zA-Z ,'-]{15,140} "\", \"place\": \"" "a " [a-z ,'-]{10,70} "\"}""# }

    /// What the note is about, short enough for a small model to grasp at once.
    static func material(transcript: Transcript?, analysis: RecordingAnalysis?) -> String {
        guard let a = analysis, !a.tldr.isEmpty else { return String((transcript?.plainText ?? "").prefix(1500)) }
        return ([a.title, a.tldr] + a.summary.prefix(3)).joined(separator: " ")
    }

    /// `old` is the scene the user did not like, `author` is who speaks, when known: "a man", "a woman".
    static func scene(for material: String, author: String? = nil, instead old: String? = nil, engine: LLMEngine) async throws -> String {
        let note = "Note: \(material)" + (author.map { "\nThe author of the note is \($0)." } ?? "")
        var last = ""
        for angle in old == nil ? [.plain] : Angle.others.shuffled() {
            last = try await engine.complete(system: system, user: note + angle.hint, grammar: grammar(angle), maxTokens: 110)
            let answer = JSONExtractor.object(from: last)
            let scene = ["scene", "place"].compactMap { (answer?[$0] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: " .,\n")) }.filter { !$0.isEmpty }.joined(separator: ", ")
            if scene.contains(" "), scene.allSatisfy(\.isASCII), scene != old { return scene }
        }
        throw LLMError.badOutput(last)
    }
}
