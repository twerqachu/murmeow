import AVFoundation
import CoreMedia
import Foundation
import Speech

/// Common shape of SpeechTranscriber.Result and DictationTranscriber.Result.
protocol TimedTextResult {
    var text: AttributedString { get }
    var range: CMTimeRange { get }
    var isFinal: Bool { get }
}
extension SpeechTranscriber.Result: TimedTextResult {}
extension DictationTranscriber.Result: TimedTextResult {}

/// iOS 26 / macOS 26 SpeechAnalyzer + SpeechTranscriber. Fully on-device; the system
/// downloads per-language assets once on first use.
final class AppleSpeechEngine: TranscriptionEngine {
    let displayName = "Apple Speech"

    func transcribe(audioURL: URL, language: SpeechLanguage, progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript {
        let locale: Locale
        if language == .auto {
            locale = try await detectLocale(audioURL)
        } else if let l = await Self.resolve(language.rawValue) {
            locale = l.locale
        } else {
            throw TranscriptionError.languageUnsupported(language.label)
        }
        progress(0.05)
        let segments = try await run(audioURL, locale: locale) { p in progress(0.05 + p * 0.95) }
        guard Self.letterCount(segments) >= 3 else { throw TranscriptionError.empty }
        progress(1)
        return Transcript(engineName: displayName, modelID: ModelCatalog.appleSpeechID,
                          language: locale.language.languageCode?.identifier ?? language.rawValue, segments: Self.regroup(segments))
    }

    func unload() async {}

    /// SpeechTranscriber (the new long-form model) covers EN/DE/FR/ES/IT/PT/JA/KO/ZH.
    /// Other languages — Russian, Ukrainian, Turkish… — fall back to the on-device
    /// DictationTranscriber model, which uses the same analyzer pipeline.
    private static func resolve(_ code: String) async -> (locale: Locale, modern: Bool)? {
        let wanted = Locale(identifier: code)
        let modern = await SpeechTranscriber.supportedLocales
        if let l = await SpeechTranscriber.supportedLocale(equivalentTo: wanted),
           modern.contains(where: { $0.identifier == l.identifier }) {
            return (l, true)
        }
        if let l = await DictationTranscriber.supportedLocale(equivalentTo: wanted) { return (l, false) }
        return nil
    }

    private func run(_ audioURL: URL, locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] {
        let file = try AVAudioFile(forReading: audioURL)
        let duration = Double(file.length) / file.fileFormat.sampleRate
        let modern = await SpeechTranscriber.supportedLocales.contains { $0.identifier == locale.identifier }

        let module: any SpeechModule
        let collector: Task<[TranscriptSegment], Error>
        if modern {
            let t = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            module = t
            collector = Task { try await Self.collect(t.results, duration: duration, progress: progress) }
        } else {
            let t = DictationTranscriber(locale: locale, contentHints: [], transcriptionOptions: [.punctuation],
                                         reportingOptions: [], attributeOptions: [.audioTimeRange])
            module = t
            collector = Task { try await Self.collect(t.results, duration: duration, progress: progress) }
        }
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            try await request.downloadAndInstall()
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        do {
            if let last = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: last)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            collector.cancel()
            throw error
        }
        return try await collector.value
    }

    private static func collect<S: AsyncSequence>(_ results: S, duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws -> [TranscriptSegment] where S.Element: TimedTextResult {
        var segments: [TranscriptSegment] = []
        for try await result in results where result.isFinal {
            let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
            // Unrecognized speech comes back as runs of punctuation.
            guard text.contains(where: \.isLetter) else { continue }
            var words: [TranscriptWord] = []
            for run in result.text.runs {
                guard let range = run.audioTimeRange else { continue }
                let w = String(result.text[run.range].characters).trimmingCharacters(in: .whitespaces)
                guard w.contains(where: \.isLetter) || w.contains(where: \.isNumber) else { continue }
                words.append(TranscriptWord(text: w, start: range.start.seconds, end: range.end.seconds))
            }
            let start = result.range.start.seconds
            let end = (result.range.start + result.range.duration).seconds
            segments.append(TranscriptSegment(start: start, end: end, text: text, words: words.isEmpty ? nil : words))
            if duration > 0 { progress(min(0.99, end / duration)) }
        }
        return segments
    }

    /// The analyzer has no language identification, so we probe the first ~25 s with each
    /// candidate language (Russian, English, the user's preferred ones) and keep the one that
    /// produced the most real words.
    private func detectLocale(_ url: URL) async throws -> Locale {
        var codes = Locale.preferredLanguages.prefix(3).map { String($0.prefix(2)) }
        codes += ["ru", "en"]
        var candidates: [Locale] = []
        for code in codes {
            if let l = await Self.resolve(code)?.locale, !candidates.contains(where: { $0.identifier == l.identifier }) {
                candidates.append(l)
            }
        }
        guard let first = candidates.first else { throw TranscriptionError.languageUnsupported("—") }
        if candidates.count == 1 { return first }

        let probe = try Self.clip(url, seconds: 25)
        defer { if probe != url { try? FileManager.default.removeItem(at: probe) } }
        var best = (first, -1)
        for locale in candidates {
            let segs = (try? await run(probe, locale: locale) { _ in }) ?? []
            let score = Self.letterCount(segs)
            if score > best.1 { best = (locale, score) }
        }
        return best.0
    }

    private static func letterCount(_ segments: [TranscriptSegment]) -> Int {
        segments.reduce(0) { $0 + $1.text.filter(\.isLetter).count }
    }

    /// Writes the first `seconds` of audio to a temp CAF (or returns the original if shorter).
    private static func clip(_ url: URL, seconds: Double) throws -> URL {
        let input = try AVAudioFile(forReading: url)
        let frames = AVAudioFramePosition(seconds * input.processingFormat.sampleRate)
        if input.length <= frames { return url }
        let out = FileStore.tempDir.appending(path: "probe-\(UUID().uuidString).caf")
        let output = try AVAudioFile(forWriting: out, settings: input.processingFormat.settings)
        let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        try input.read(into: buffer, frameCount: AVAudioFrameCount(frames))
        try output.write(from: buffer)
        return out
    }

    /// Apple returns short phrases; merge them into readable paragraphs (~20 s or sentence end).
    static func regroup(_ segments: [TranscriptSegment]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        for s in segments {
            let endsSentence = out.last.map { $0.text.hasSuffix(".") || $0.text.hasSuffix("?") || $0.text.hasSuffix("!") } ?? false
            if var last = out.last, s.start - last.start < 20, last.text.count < 280, !(endsSentence && last.text.count > 120), s.start - last.end < 2.5 {
                last.text += " " + s.text
                last.end = s.end
                last.words = (last.words ?? []) + (s.words ?? [])
                out[out.count - 1] = last
            } else {
                out.append(s)
            }
        }
        return out
    }
}
