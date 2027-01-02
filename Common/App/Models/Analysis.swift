import Foundation

/// Everything the on-device LLM extracts from a recording.
struct RecordingAnalysis: Codable, Hashable {
    struct Sentiment: Codable, Hashable {
        /// -1 (very negative) … +1 (very positive)
        var score: Double
        var label: String
        var emotions: [String]
    }

    struct Person: Codable, Hashable, Identifiable {
        var id: String { name }
        var name: String
        var role: String
    }

    struct Moment: Codable, Hashable, Identifiable {
        var id: String { "\(time ?? -1)-\(text)" }
        var time: Double?
        var text: String
    }

    enum PerspectiveKind: String, Codable, CaseIterable, Identifiable {
        case psychologist, doctor, interlocutor
        var id: String { rawValue }

        var title: String {
            switch self {
            case .psychologist: loc("Психолог")
            case .doctor: loc("Доктор")
            case .interlocutor: loc("Собеседник")
            }
        }

        var symbol: String {
            switch self {
            case .psychologist: "brain.head.profile"
            case .doctor: "stethoscope"
            case .interlocutor: "bubble.left.and.text.bubble.right"
            }
        }

        var promptRole: String {
            switch self {
            case .psychologist:
                "a caring clinical psychologist: emotional state, stress or anxiety markers, thinking patterns, needs behind the words, one gentle suggestion"
            case .doctor:
                "an attentive physician: any mentions of health, symptoms, sleep, energy, medication or habits, and what might be worth checking. Never diagnose; if nothing health-related is present, say so briefly"
            case .interlocutor:
                "a thoughtful conversation partner: how the message comes across, the speaker's intent and expectations, communication style, and how best to reply"
            }
        }
    }

    struct Perspective: Codable, Hashable, Identifiable {
        var id: String { kind.rawValue }
        var kind: PerspectiveKind
        var text: String
    }

    enum EntityKind: String, Codable, CaseIterable, Identifiable {
        case person, organization, place, product, event, date, other
        var id: String { rawValue }

        var title: String {
            switch self {
            case .person: loc("Люди")
            case .organization: loc("Организации")
            case .place: loc("Места")
            case .product: loc("Продукты и проекты")
            case .event: loc("События")
            case .date: loc("Даты и сроки")
            case .other: loc("Другое")
            }
        }

        /// "Это …?"
        var one: String {
            switch self {
            case .person: loc("человек")
            case .organization: loc("организация")
            case .place: loc("место")
            case .product: loc("продукт или проект")
            case .event: loc("событие")
            case .date: loc("дата или срок")
            case .other: loc("что-то другое")
            }
        }

        var symbol: String {
            switch self {
            case .person: "person"
            case .organization: "building.2"
            case .place: "mappin"
            case .product: "shippingbox"
            case .event: "calendar"
            case .date: "clock"
            case .other: "number"
            }
        }

        /// Lenient mapping of whatever word the model used.
        static func parse(_ raw: String) -> EntityKind {
            let s = raw.lowercased()
            if s.contains("person") || s.contains("people") || s.contains("name") || s.contains("человек") || s.contains("люд") { return .person }
            if s.contains("org") || s.contains("company") || s.contains("компан") || s.contains("организ") { return .organization }
            if s.contains("place") || s.contains("loc") || s.contains("city") || s.contains("country") || s.contains("мест") || s.contains("город") { return .place }
            if s.contains("product") || s.contains("project") || s.contains("tool") || s.contains("brand") || s.contains("продукт") || s.contains("проект") { return .product }
            if s.contains("event") || s.contains("meeting") || s.contains("событ") || s.contains("встреч") { return .event }
            if s.contains("date") || s.contains("time") || s.contains("deadline") || s.contains("дата") || s.contains("срок") { return .date }
            return .other
        }
    }

    struct Entity: Codable, Hashable, Identifiable {
        var id: String { kind.rawValue + ":" + name.lowercased() }
        var kind: EntityKind
        var name: String
        /// Role, relation or short context ("коллега", "город встречи").
        var detail: String
    }

    var title: String
    var tldr: String
    var summary: [String]
    var sentiment: Sentiment
    /// 1…10
    var importance: Int
    var people: [Person]
    var keyMoments: [Moment]
    var actionItems: [String]
    var tags: [String]
    var perspectives: [Perspective]
    // Added later: optional so older saved analyses still decode.
    var entitiesStore: [Entity]?
    var followUpsStore: [String]?
    /// What each task rests on; nil in analyses made before tasks had to prove themselves.
    var taskQuotes: [TaskQuote]?
    /// Set when the user has rewritten the summary themselves.
    var own: OwnSummary?

    /// Named entities; falls back to `people` for analyses made before entity extraction.
    var entities: [Entity] {
        get { entitiesStore ?? people.map { Entity(kind: .person, name: $0.name, detail: $0.role) } }
        set { entitiesStore = newValue }
    }

    /// Things to check on, reply to or come back to later (distinct from concrete tasks).
    var followUps: [String] {
        get { followUpsStore ?? [] }
        set { followUpsStore = newValue }
    }

    func quote(for task: String) -> TaskQuote? { taskQuotes?.first { $0.task == task } }

    var modelName: String
    var createdAt = Date()
    var language: String

    var moodEmoji: String {
        switch sentiment.score {
        case ..<(-0.6): "😣"
        case ..<(-0.2): "😕"
        case ..<0.2: "😐"
        case ..<0.6: "🙂"
        default: "😄"
        }
    }

    func perspective(_ kind: PerspectiveKind) -> Perspective? {
        perspectives.first { $0.kind == kind }
    }
}

extension RecordingAnalysis {
    private static let emotionRU: [String: String] = [
        "joy": "радость", "happiness": "радость", "optimism": "оптимизм", "relief": "облегчение",
        "calm": "спокойствие", "focused": "сосредоточенность", "focus": "сосредоточенность",
        "gratitude": "благодарность", "excitement": "воодушевление", "pride": "гордость", "hope": "надежда",
        "anticipation": "ожидание", "curiosity": "любопытство", "confidence": "уверенность",
        "sadness": "грусть", "anger": "злость", "fear": "страх", "anxiety": "тревога", "anxious": "тревога",
        "stress": "стресс", "stressful": "стресс", "frustration": "раздражение", "overwhelmed": "перегруженность",
        "tiredness": "усталость", "fatigue": "усталость", "tired": "усталость", "disconnection": "отчуждение",
        "loneliness": "одиночество", "disappointment": "разочарование", "worry": "беспокойство",
        "skepticism": "скепсис", "confusion": "растерянность", "boredom": "скука", "neutral": "нейтрально",
        "professional": "деловитость", "surprise": "удивление", "guilt": "вина", "shame": "стыд",
    ]

    /// Keeps chips in the analysis language: known English emotions are translated,
    /// anything else in the wrong script is dropped.
    static func localized(_ items: [String], language: String) -> [String] {
        guard language.hasPrefix("ru") else { return items }
        var seen = Set<String>()
        return items.compactMap { raw in
            let s = raw.trimmingCharacters(in: .whitespaces)
            let value: String?
            if s.unicodeScalars.contains(where: { (0x0400...0x04FF).contains($0.value) }) {
                value = s.lowercased()
            } else {
                value = emotionRU[s.lowercased()]
            }
            guard let value, seen.insert(value).inserted else { return nil }
            return value
        }
    }
}
