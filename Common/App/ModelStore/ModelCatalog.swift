import Foundation

/// Describes a model the app can run. Built-in entries ship in `ModelCatalog`; users add
/// their own from any Hugging Face repo, a direct URL or a local file.
struct ModelDescriptor: Codable, Identifiable, Hashable {
    enum Kind: String, Codable { case speech, language, image }

    enum Runtime: String, Codable {
        case appleSpeech        // SpeechAnalyzer, iOS/macOS 26, system-managed assets
        case whisperKit         // CoreML Whisper via WhisperKit
        case tinyASR            // Telegram's TinyASR, a pack per group of languages, see `TinyASREngine`
        case gigaAM             // CoreML GigaAM, Russian only, see `GigaAMEngine`
        case appleFoundation    // Apple Intelligence on-device model
        case llamaCpp           // any GGUF via llama.cpp
        case diffusion          // CoreML Stable Diffusion, see `ImageEngine`

        var label: String {
            switch self {
            case .appleSpeech: "Apple Speech"
            case .whisperKit: "WhisperKit · CoreML"
            case .tinyASR: "TinyASR"
            case .gigaAM: "GigaAM · CoreML"
            case .appleFoundation: "Apple Intelligence"
            case .llamaCpp: "llama.cpp · GGUF"
            case .diffusion: "Stable Diffusion · CoreML"
            }
        }

        /// The model is a whole folder rather than one file.
        var isFolder: Bool { self == .whisperKit || self == .tinyASR || self == .gigaAM || self == .diffusion }
    }

    var id: String
    var name: String
    var subtitle: String
    var kind: Kind
    var runtime: Runtime
    /// Hugging Face repo, e.g. "argmaxinc/whisperkit-coreml".
    var repo: String?
    /// For WhisperKit: folder inside the repo. For GGUF: the file path inside the repo. For TinyASR: the pack. Empty: the whole repo.
    var path: String?
    /// Commit to download; nil is the latest. Every model of the catalog has one, so that nobody can put something else in its place.
    var revision: String?
    /// Of the file, for a model that is one: what the server says about it is not taken on trust.
    var sha256: String?
    /// Direct download URL (alternative to `repo`).
    var directURL: URL?
    /// Whisper tokenizer repo, downloaded next to the model so it works fully offline.
    var tokenizerRepo: String?
    var tokenizerRevision: String?
    var approxSizeMB: Int
    var languages: String
    var minRAMGB: Int
    var isRecommended = false
    var isCustom = false

    var isBuiltIn: Bool { runtime == .appleSpeech || runtime == .appleFoundation }
    var sizeLabel: String {
        if isBuiltIn { return loc("Встроена") }
        return approxSizeMB >= 1000 ? loc("\(Double(approxSizeMB) / 1000, specifier: "%.1f") ГБ") : loc("\(approxSizeMB) МБ")
    }
}

enum ModelCatalog {
    static let appleSpeechID = "apple-speech"
    static let appleIntelligenceID = "apple-intelligence"
    static let tinyID = "tinyasr"
    /// What GigaAM hands other languages to when no Whisper is on the device.
    static let defaultWhisperID = "whisper-small"
    #if arch(arm64)
    static let defaultSpeechID = tinyID
    #else
    static let defaultSpeechID = defaultWhisperID
    #endif
    static let defaultLanguageID = "qwen3.5-2b"
    static let defaultImageID = "dreamshaper-8-lcm"

    static let speech: [ModelDescriptor] = (defaultSpeechID == tinyID ? [
        tiny(tinyID, "TinyASR", loc("Маленькая и быстрая, от Telegram. Другие языки докачает сама"), pack: "en-ru-uk", mb: 40, languages: "RU · EN · UK · +8", rec: true),
    ] : []) + [
        whisper("whisper-tiny", "Whisper Tiny", loc("Самая лёгкая, для проверки"), folder: "openai_whisper-tiny", tok: "openai/whisper-tiny", at: "169d4a4341b33bc18d8881c4b69c2e104e1cc0af", mb: 77, ram: 2),
        whisper("whisper-base", "Whisper Base", loc("Лёгкая и быстрая"), folder: "openai_whisper-base", tok: "openai/whisper-base", at: "e37978b90ca9030d5170a5c07aadb050351a65bb", mb: 147, ram: 3),
        whisper("whisper-small", "Whisper Small", loc("Хороший баланс для русского"), folder: "openai_whisper-small_216MB", tok: "openai/whisper-small", at: "973afd24965f72e36ca33b3055d56a652f456b4d", mb: 217, ram: 4),
        whisper("whisper-large-v3-turbo", "Whisper Large v3 Turbo", loc("Лучшее качество. Для iPhone Pro, iPad и Mac"),
                folder: "openai_whisper-large-v3-v20240930_turbo_632MB", tok: "openai/whisper-large-v3", at: "06f233fe06e710322aca913c1bc4249a0d71fce1", mb: 646, ram: 6, rec: true),
        .init(id: "gigaam-v4", name: "GigaAM v4", subtitle: loc("Точнее всех на русском. Другие языки распознает Whisper"), kind: .speech, runtime: .gigaAM,
              repo: "smkrv/gigaam-v4-e2e-rnnt-coreml", path: "", revision: "bf15fb5fa968c9ebcb02f443707ae8e4209868b6",
              approxSizeMB: 483, languages: "RU", minRAMGB: 4, isRecommended: true),
        .init(id: appleSpeechID, name: "Apple Speech", subtitle: loc("Закрытая системная модель Apple. Не нужно скачивать"),
              kind: .speech, runtime: .appleSpeech, approxSizeMB: 0, languages: "RU · EN · 40+", minRAMGB: 0, isRecommended: false),
    ]

    /// Further languages of TinyASR, downloaded when a recording needs them. Each works only next to `tinyID`, which has the shared files.
    static let tinyPacks: [ModelDescriptor] = [("fr-de", 32), ("en-es-it-pt", 32), ("tr-az", 31), ("zh", 37), ("ja", 39)].map { pack, mb in
        let languages = pack.split(separator: "-").map { $0.uppercased() }.filter { $0 != "EN" && $0 != "AZ" }.joined(separator: " · ")
        return tiny(tinyID + "-" + pack, "TinyASR · " + languages, loc("Ещё языки для TinyASR"), pack: pack, mb: mb, languages: languages)
    }

    /// The part of TinyASR that knows the language.
    static func tinyPack(for language: SpeechLanguage) -> ModelDescriptor? {
        (speech.filter { $0.runtime == .tinyASR } + tinyPacks).first { $0.path?.split(separator: "-").contains { $0 == language.rawValue } == true }
    }

    /// The files of a pack in the repository, all of them packed with gzip.
    static func tinyFiles(_ m: ModelDescriptor) -> [String] {
        ["\(m.path ?? "").tzf.gz"] + (m.id == tinyID ? ["silero_vad.onnx.gz", "tinylid.bin.gz"] : [])
    }

    static let language: [ModelDescriptor] = [
        gguf("qwen3.5-0.8b", "Qwen 3.5 · 0.8B", loc("Самая быстрая, но чаще ошибается в фактах"), repo: "unsloth/Qwen3.5-0.8B-GGUF", file: "Qwen3.5-0.8B-Q8_0.gguf",
             at: "6ab461498e2023f6e3c1baea90a8f0fe38ab64d0", sha256: "0ad885ffd4bb022fc4f0d33a3308fa108ef8613159d3b3a67e23abca056b7a6c", mb: 812, ram: 4),
        gguf("qwen3.5-2b", "Qwen 3.5 · 2B", loc("Рекомендуем: заметно точнее, понимает русский"), repo: "unsloth/Qwen3.5-2B-GGUF", file: "Qwen3.5-2B-Q4_K_M.gguf",
             at: "f6d5376be1edb4d416d56da11e5397a961aca8ae", sha256: "aaf42c8b7c3cab2bf3d69c355048d4a0ee9973d48f16c731c0520ee914699223", mb: 1281, ram: 6, rec: true),
        gguf("gemma3-1b", "Gemma 3 · 1B", loc("Модель Google, хороший английский"), repo: "unsloth/gemma-3-1b-it-GGUF", file: "gemma-3-1b-it-Q4_K_M.gguf",
             at: "f0b45be0aac41bd6a100a4b5734cad5f67255bfb", sha256: "8270790f3ab69fdfe860b7b64008d9a19986d8df7e407bb018184caa08798ebd", mb: 806, ram: 4),
        gguf("llama3.2-1b", "Llama 3.2 · 1B", loc("Модель Meta, компактная"), repo: "bartowski/Llama-3.2-1B-Instruct-GGUF", file: "Llama-3.2-1B-Instruct-Q4_K_M.gguf",
             at: "067b946cf014b7c697f3654f621d577a3e3afd1c", sha256: "6f85a640a97cf2bf5b8e764087b1e83da0fdb51d7c9fab7d0fece9385611df83", mb: 808, ram: 4),
        gguf("qwen3-4b", "Qwen 3 · 4B Instruct", loc("Самый подробный анализ. Для iPad и Mac"), repo: "unsloth/Qwen3-4B-Instruct-2507-GGUF", file: "Qwen3-4B-Instruct-2507-Q4_K_M.gguf",
             at: "a06e946bb6b655725eafa393f4a9745d460374c9", sha256: "3605803b982cb64aead44f6c1b2ae36e3acdb41d8e46c8a94c6533bc4c67e597", mb: 2497, ram: 8),
        .init(id: appleIntelligenceID, name: "Apple Intelligence", subtitle: loc("Закрытая системная модель Apple. Нужно устройство с Apple Intelligence; русский пока не поддерживается"),
              kind: .language, runtime: .appleFoundation, approxSizeMB: 0, languages: "EN · DE · FR · ES · …", minRAMGB: 8),
    ]

    static let image: [ModelDescriptor] = [
        .init(id: defaultImageID, name: "DreamShaper 8 · LCM", subtitle: loc("Рисует широкую картинку к записи за несколько секунд"), kind: .image, runtime: .diffusion,
              repo: "LocalMuseAI/coreml-dreamshaper-8-lcm-6bit-v2", path: "", revision: "145761e40713fa2cb0348a90fc721109f2a98083",
              approxSizeMB: 996, languages: "Neural Engine", minRAMGB: 4, isRecommended: true),
    ]

    /// No longer used, listed only where it is still installed, to be deleted.
    static let retiredImage = ModelDescriptor(id: "sd-turbo-384", name: "SD-Turbo · 384", subtitle: loc("Больше не используется, можно удалить. Powered by Stability AI"),
                                              kind: .image, runtime: .diffusion, repo: "jivenchy/sd-turbo-coreml-384-6bit", path: "",
                                              revision: "91c6ed233d30375f8af089c9c846df0565fa7b28", approxSizeMB: 1072, languages: "Neural Engine", minRAMGB: 4)

    private static func whisper(_ id: String, _ name: String, _ sub: String, folder: String, tok: String, at: String, mb: Int, ram: Int, rec: Bool = false) -> ModelDescriptor {
        .init(id: id, name: name, subtitle: sub, kind: .speech, runtime: .whisperKit, repo: "argmaxinc/whisperkit-coreml",
              path: folder, revision: "0f63a7800b00dd0226abd051b906c246e1907482", tokenizerRepo: tok, tokenizerRevision: at, approxSizeMB: mb, languages: loc("99 языков · RU · EN"), minRAMGB: ram, isRecommended: rec)
    }

    private static func tiny(_ id: String, _ name: String, _ sub: String, pack: String, mb: Int, languages: String, rec: Bool = false) -> ModelDescriptor {
        .init(id: id, name: name, subtitle: sub, kind: .speech, runtime: .tinyASR, repo: "TelegramMessenger/TinyASR", path: pack,
              revision: "0b8ad96c026b90e3d47e20fa2b3d7b0c87a68239", approxSizeMB: mb, languages: languages, minRAMGB: 0, isRecommended: rec)
    }

    private static func gguf(_ id: String, _ name: String, _ sub: String, repo: String, file: String, at: String, sha256: String, mb: Int, ram: Int, rec: Bool = false) -> ModelDescriptor {
        .init(id: id, name: name, subtitle: sub, kind: .language, runtime: .llamaCpp, repo: repo, path: file, revision: at, sha256: sha256,
              approxSizeMB: mb, languages: loc("RU · EN · мульти"), minRAMGB: ram, isRecommended: rec)
    }
}

enum SpeechLanguage: String, CaseIterable, Identifiable {
    case auto, ru, en, uk, de, fr, es, it, pt, tr, zh, ja

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: loc("Автоопределение")
        case .ru: "Русский"
        case .en: "English"
        case .uk: loc("Українська")
        case .de: "Deutsch"
        case .fr: "Français"
        case .es: "Español"
        case .it: "Italiano"
        case .pt: "Português"
        case .tr: "Türkçe"
        case .zh: "中文"
        case .ja: "日本語"
        }
    }

    var short: String { self == .auto ? "AUTO" : rawValue.uppercased() }

    var flag: String {
        switch self {
        case .auto: "✨"
        case .ru: "🇷🇺"
        case .en: "🇬🇧"
        case .uk: "🇺🇦"
        case .de: "🇩🇪"
        case .fr: "🇫🇷"
        case .es: "🇪🇸"
        case .it: "🇮🇹"
        case .pt: "🇵🇹"
        case .tr: "🇹🇷"
        case .zh: "🇨🇳"
        case .ja: "🇯🇵"
        }
    }

    static func display(_ code: String) -> String {
        SpeechLanguage(rawValue: code)?.short ?? code.uppercased()
    }
}
