import Foundation
import FoundationModels

/// Apple's on-device foundation model with guided (schema-constrained) generation.
final class AppleIntelligenceEngine: LLMEngine {
    let displayName = "Apple Intelligence"
    let maxInputChars = 7_000

    @Generable
    struct GSentiment {
        @Guide(description: "From -1.0 (very negative) to 1.0 (very positive)")
        var score: Double
        @Guide(description: "One or two words describing the overall mood")
        var label: String
        @Guide(description: "Up to 4 emotions detected", .maximumCount(4))
        var emotions: [String]
    }

    @Generable
    struct GPerson {
        var name: String
        @Guide(description: "Who they are or how they relate to the speaker")
        var role: String
    }

    @Generable
    struct GEntity {
        @Guide(description: "One of: person, organization, place, product, event, date, other")
        var type: String
        var name: String
        @Guide(description: "Short context")
        var detail: String
    }

    @Generable
    struct GMoment {
        @Guide(description: "Timestamp from the transcript in m:ss format")
        var time: String
        var text: String
    }

    @Generable
    struct GAnalysis {
        @Guide(description: "Short catchy title, max 7 words")
        var title: String
        @Guide(description: "One or two sentence TL;DR")
        var tldr: String
        @Guide(description: "3-5 summary bullet points", .maximumCount(5))
        var summary: [String]
        var sentiment: GSentiment
        @Guide(description: "How important this recording is, 1-10", .range(1...10))
        var importance: Int
        @Guide(.maximumCount(8))
        var people: [GPerson]
        @Guide(.maximumCount(6))
        var key_moments: [GMoment]
        @Guide(description: "Named people, organizations, places, products, events and dates mentioned", .maximumCount(15))
        var entities: [GEntity]
        @Guide(description: "Concrete tasks, starting with a verb", .maximumCount(6))
        var action_items: [String]
        @Guide(description: "Things to check on, reply to or revisit later", .maximumCount(5))
        var follow_ups: [String]
        @Guide(description: "3-5 short lowercase tags", .maximumCount(5))
        var tags: [String]
        @Guide(description: "Psychologist's perspective, 2-4 sentences")
        var psychologist: String
        @Guide(description: "Doctor's perspective, 2-4 sentences")
        var doctor: String
        @Guide(description: "Conversation partner's perspective, 2-4 sentences")
        var interlocutor: String
    }

    private func ensureAvailable() throws {
        switch SystemLanguageModel.default.availability {
        case .available: return
        case .unavailable(.deviceNotEligible): throw LLMError.unavailable(loc("Это устройство не поддерживает Apple Intelligence. Скачайте модель Qwen в «Настройках» → «Модели»."))
        case .unavailable(.appleIntelligenceNotEnabled): throw LLMError.unavailable(loc("Включите Apple Intelligence в Настройках или выберите модель Qwen."))
        case .unavailable(.modelNotReady): throw LLMError.unavailable(loc("Apple Intelligence ещё загружается. Попробуйте позже."))
        default: throw LLMError.unavailable(loc("Apple Intelligence недоступен."))
        }
    }

    func complete(system: String, user: String, json: Bool, maxTokens: Int, onProgress: @escaping @Sendable (LLMProgress) -> Void) async throws -> String {
        try ensureAvailable()
        let session = LanguageModelSession(instructions: system)
        do {
            let response = try await session.respond(to: user, options: GenerationOptions(temperature: 0.3, maximumResponseTokens: maxTokens))
            return response.content
        } catch let e as LanguageModelSession.GenerationError {
            throw Self.friendly(e)
        }
    }

    func analyze(system: String, user: String, onProgress: @escaping @Sendable (LLMProgress) -> Void) async throws -> [String: Any] {
        try ensureAvailable()
        let session = LanguageModelSession(instructions: system)
        let r: GAnalysis
        do {
            r = try await session.respond(to: user, generating: GAnalysis.self, options: GenerationOptions(temperature: 0.3)).content
        } catch let e as LanguageModelSession.GenerationError {
            throw Self.friendly(e)
        }
        return [
            "title": r.title, "tldr": r.tldr, "summary": r.summary,
            "sentiment": ["score": r.sentiment.score, "label": r.sentiment.label, "emotions": r.sentiment.emotions],
            "importance": r.importance,
            "people": r.people.map { ["name": $0.name, "role": $0.role] },
            "key_moments": r.key_moments.map { ["time": $0.time, "text": $0.text] },
            "entities": r.entities.map { ["type": $0.type, "name": $0.name, "detail": $0.detail] },
            "action_items": r.action_items, "follow_ups": r.follow_ups, "tags": r.tags,
            "psychologist": r.psychologist, "doctor": r.doctor, "interlocutor": r.interlocutor,
        ]
    }

    func unload() async {}

    private static func friendly(_ e: LanguageModelSession.GenerationError) -> Error {
        switch e {
        case .unsupportedLanguageOrLocale:
            LLMError.unavailable(loc("Apple Intelligence пока не понимает этот язык (например, русский). Скачайте Qwen 3.5 в «Настройках» → «Модели» и выберите её."))
        case .exceededContextWindowSize:
            LLMError.unavailable(loc("Запись слишком длинная для Apple Intelligence. Выберите модель Qwen в «Настройках» → «Модели»."))
        case .guardrailViolation:
            LLMError.unavailable(loc("Apple Intelligence отказалась анализировать эту запись. Попробуйте модель Qwen."))
        default:
            e
        }
    }
}
