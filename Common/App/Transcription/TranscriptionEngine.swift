import Foundation

/// Any on-device speech-to-text backend.
protocol TranscriptionEngine: AnyObject {
    var displayName: String { get }
    func transcribe(audioURL: URL, language: SpeechLanguage, progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript
    func unload() async
}

enum TranscriptionError: LocalizedError {
    case modelNotInstalled(String)
    case languageUnsupported(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .modelNotInstalled(let name): loc("Модель «\(name)» не загружена. Откройте «Настройки» → «Модели».")
        case .languageUnsupported(let lang): loc("Язык \(lang) не поддерживается этой моделью.")
        case .empty: loc("Речь не распознана.")
        }
    }
}

@MainActor
enum TranscriptionEngineFactory {
    static func make(for model: ModelDescriptor, manager: ModelManager) throws -> TranscriptionEngine {
        switch model.runtime {
        case .appleSpeech:
            return AppleSpeechEngine()
        case .whisperKit:
            guard let url = manager.localURL(for: model.id) else { throw TranscriptionError.modelNotInstalled(model.name) }
            return WhisperKitEngine(modelFolder: url, modelID: model.id, displayName: model.name)
        case .tinyASR:
            guard let url = manager.localURL(for: model.id), let common = manager.localURL(for: ModelCatalog.tinyID) else { throw TranscriptionError.modelNotInstalled(model.name) }
            return TinyASREngine(packFolder: url, commonFolder: common, displayName: "TinyASR")
        case .gigaAM:
            guard let url = manager.localURL(for: model.id) else { throw TranscriptionError.modelNotInstalled(model.name) }
            return GigaAMEngine(modelFolder: url, modelID: model.id, displayName: model.name)
        default:
            throw TranscriptionError.modelNotInstalled(model.name)
        }
    }
}
