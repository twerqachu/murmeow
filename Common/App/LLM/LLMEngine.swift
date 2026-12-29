import Foundation

/// How far a generation has got.
struct LLMProgress: Sendable {
    var tokens: Int
    /// The part of the analysis JSON being written, when the engine can tell.
    var field: String?
}

/// Any on-device text generator.
protocol LLMEngine: AnyObject {
    var displayName: String { get }
    /// How much transcript text fits in one call before we switch to map-reduce.
    var maxInputChars: Int { get }
    /// Free-form completion. `json` asks the engine to constrain output to a JSON object.
    func complete(system: String, user: String, json: Bool, maxTokens: Int, onProgress: @escaping @Sendable (LLMProgress) -> Void) async throws -> String
    /// Structured analysis. Engines with native guided generation override this.
    func analyze(system: String, user: String, onProgress: @escaping @Sendable (LLMProgress) -> Void) async throws -> [String: Any]
    /// An answer in exactly the given shape (GBNF), the likeliest one every time. Engines without grammars get the plain JSON mode.
    func complete(system: String, user: String, grammar: String, maxTokens: Int) async throws -> String
    /// Can answer the separate question about names well (see `NameReader`).
    var readsNames: Bool { get }
    func unload() async
}

extension LLMEngine {
    var readsNames: Bool { false }

    func complete(system: String, user: String, grammar: String, maxTokens: Int) async throws -> String {
        try await complete(system: system, user: user, json: true, maxTokens: maxTokens, onProgress: { _ in })
    }

    func analyze(system: String, user: String, onProgress: @escaping @Sendable (LLMProgress) -> Void) async throws -> [String: Any] {
        // Small models now and then ramble past the end of the JSON; asked again, they rarely do it twice.
        var raw = ""
        for _ in 0..<2 {
            raw = try await complete(system: system, user: user, json: true, maxTokens: 2000, onProgress: onProgress)
            if let obj = JSONExtractor.object(from: raw) { return obj }
        }
        throw LLMError.badOutput(raw)
    }
}

enum LLMError: LocalizedError {
    case modelNotInstalled(String)
    case unavailable(String)
    case loadFailed
    case badOutput(String)

    var errorDescription: String? {
        switch self {
        case .modelNotInstalled(let n): loc("Модель «\(n)» не загружена. Откройте «Настройки» → «Модели».")
        case .unavailable(let why): why
        case .loadFailed: loc("Не удалось загрузить языковую модель (возможно, не хватает памяти).")
        case .badOutput: loc("Модель вернула неожиданный ответ. Попробуйте ещё раз или выберите модель побольше.")
        }
    }
}

enum JSONExtractor {
    /// Finds the outermost JSON object in model output (skipping <think> blocks, code fences, chatter).
    static func object(from text: String) -> [String: Any]? {
        var s = text.replacingOccurrences(of: "<think>[\\s\\S]*?</think>", with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: "```json", with: "").replacingOccurrences(of: "```", with: "")
        guard let start = s.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escape = false
        var end: String.Index?
        for i in s[start...].indices {
            let c = s[i]
            if escape { escape = false; continue }
            if c == "\\" { escape = true; continue }
            if c == "\"" { inString.toggle(); continue }
            if inString { continue }
            if c == "{" { depth += 1 }
            if c == "}" { depth -= 1; if depth == 0 { end = i; break } }
        }
        var candidate = end.map { String(s[start...$0]) } ?? String(s[start...]) + "}"
        if let obj = parse(candidate) { return obj }
        // Small models sometimes leave trailing commas.
        candidate = candidate.replacingOccurrences(of: ",\\s*([}\\]])", with: "$1", options: .regularExpression)
        return parse(candidate)
    }

    private static func parse(_ s: String) -> [String: Any]? {
        guard let data = s.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

@MainActor
enum LLMEngineFactory {
    static func make(for model: ModelDescriptor, manager: ModelManager) throws -> LLMEngine {
        switch model.runtime {
        case .appleFoundation:
            return AppleIntelligenceEngine()
        case .llamaCpp:
            guard let url = manager.localURL(for: model.id) else { throw LLMError.modelNotInstalled(model.name) }
            #if canImport(llama)
            return LlamaEngine(modelURL: url, displayName: model.name)
            #else
            _ = url
            throw LLMError.unavailable(loc("llama.cpp недоступен в симуляторе. Запустите на iPhone или Mac, или выберите Apple Intelligence."))
            #endif
        default:
            throw LLMError.modelNotInstalled(model.name)
        }
    }
}
