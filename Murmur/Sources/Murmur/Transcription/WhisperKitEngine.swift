import Accelerate
import AVFoundation
import Foundation
import WhisperKit

/// Whisper on CoreML / Neural Engine. Model + tokenizer live in one local folder,
/// so nothing is fetched from the network at transcription time.
final class WhisperKitEngine: TranscriptionEngine {
    let displayName: String
    private let modelFolder: URL
    private let modelID: String
    private var whisper: WhisperKit?

    init(modelFolder: URL, modelID: String, displayName: String) {
        self.modelFolder = modelFolder
        self.modelID = modelID
        self.displayName = displayName
    }

    private func loaded() async throws -> WhisperKit {
        if let whisper { return whisper }
        let config = WhisperKitConfig(modelFolder: modelFolder.path, tokenizerFolder: modelFolder, verbose: false,
                                      logLevel: .error, prewarm: false, load: true, download: false)
        let kit = try await WhisperKit(config)
        whisper = kit
        return kit
    }

    func transcribe(audioURL: URL, language: SpeechLanguage, progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript {
        progress(0.02)
        let kit = try await loaded()
        progress(0.05)

        // Small Whisper models left to detect the language on their own sometimes drift into
        // translating to English. Detect once up front, then always force the language token.
        var code = language == .auto ? nil : language.rawValue
        if code == nil {
            code = (try? await kit.detectLanguage(audioPath: audioURL.path))?.language
        }
        let options = DecodingOptions(
            task: .transcribe,
            language: code,
            temperature: 0,
            usePrefillPrompt: code != nil,
            detectLanguage: code == nil,
            skipSpecialTokens: true,
            wordTimestamps: true,
            chunkingStrategy: .vad
        )

        let poller = Task {
            while !Task.isCancelled {
                progress(0.05 + 0.93 * kit.progress.fractionCompleted)
                try? await Task.sleep(for: .milliseconds(300))
            }
        }
        defer { poller.cancel() }

        let results = try await kit.transcribe(audioPath: audioURL.path, decodeOptions: options)
        let segments = results.flatMap(\.segments).compactMap { seg -> TranscriptSegment? in
            let text = Self.clean(seg.text)
            guard !text.isEmpty, !Self.isMadeUp(text, quiet: { Self.isQuiet(audioURL, from: Double(seg.start), to: Double(seg.end)) }) else { return nil }
            let words = seg.words?.map { TranscriptWord(text: Self.clean($0.word), start: Double($0.start), end: Double($0.end), confidence: $0.probability) }
            return TranscriptSegment(start: Double(seg.start), end: Double(seg.end), text: text, words: words)
        }
        guard !segments.isEmpty else { throw TranscriptionError.empty }
        progress(1)
        let lang = results.first?.language ?? language.rawValue
        return Transcript(engineName: displayName, modelID: modelID, language: lang, segments: AppleSpeechEngine.regroup(segments))
    }

    /// The language of the recording's beginning, "ru" for Russian. Nil if it could not be told.
    func language(of audioURL: URL) async throws -> String? {
        try? await loaded().detectLanguage(audioPath: audioURL.path).language
    }

    func unload() async {
        await whisper?.unloadModels()
        whisper = nil
    }

    /// What Whisper writes over silence: it learnt from film subtitles. "Продолжение следует" can
    /// also be said aloud, so it goes only when nothing is heard there.
    static func isMadeUp(_ text: String, quiet: () -> Bool) -> Bool {
        let s = text.lowercased().filter { $0.isLetter || $0 == " " }.trimmingCharacters(in: .whitespaces)
        if ["субтитры сделал", "субтитры создавал", "субтитры подготов", "субтитры делал", "редактор субтитров", "корректор ", "subtitles by", "amaraorg"].contains(where: s.hasPrefix), s.count < 80 { return true }
        let doubtful: Set = ["продолжение следует", "спасибо за просмотр", "спасибо за внимание", "подписывайтесь на канал", "thanks for watching", "thank you for watching"]
        return doubtful.contains(s) && quiet()
    }

    /// Below −45 dB on average: a silent room, not even a whisper into the microphone.
    private static func isQuiet(_ url: URL, from: Double, to: Double) -> Bool {
        guard let f = try? AVAudioFile(forReading: url) else { return false }
        let rate = f.processingFormat.sampleRate
        let first = min(f.length, AVAudioFramePosition(max(0, from) * rate)), count = min(f.length - first, AVAudioFramePosition(max(1, to - from) * rate))
        guard count > 0, let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(count)) else { return false }
        f.framePosition = first
        guard (try? f.read(into: b, frameCount: AVAudioFrameCount(count))) != nil, let x = b.floatChannelData?[0] else { return false }
        var level: Float = 0
        vDSP_rmsqv(x, 1, &level, vDSP_Length(b.frameLength))
        return level < 0.0056
    }

    private static func clean(_ s: String) -> String {
        s.replacingOccurrences(of: "<\\|[^|]*\\|>|\\s*\\[BLANK_AUDIO\\]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
