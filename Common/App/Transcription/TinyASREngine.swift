import AVFoundation
import Foundation
#if arch(arm64)
import TinyASR
#endif

/// TinyASR, Telegram's recogniser: one small file for a few languages, runs on the processor alone, so also in the background.
/// It must be told the language; `language(of:)` finds it out with the small model that comes along.
final class TinyASREngine: TranscriptionEngine {
    let displayName: String
    /// The languages (`<pack>.tzf`), and the files every pack needs.
    private let packFolder, commonFolder: URL
    private var models: Models?

    init(packFolder: URL, commonFolder: URL, displayName: String) {
        self.packFolder = packFolder
        self.commonFolder = commonFolder
        self.displayName = displayName
    }

    func unload() async { models = nil }

    /// Cuts after the end of a sentence and where the speaker fell silent. `join`: written without a space before it, as in Chinese.
    static func phrases(_ words: [Word]) -> [TranscriptSegment] {
        // Between words the app puts spaces, so timings of single characters would tear such writing apart.
        let spaced = !words.contains { $0.join == true }
        var out: [TranscriptSegment] = []
        for w in words {
            let timed = TranscriptWord(text: w.text, start: w.start, end: w.end)
            if var last = out.last, let mark = last.text.last, !".?!。？！".contains(mark), w.start - last.end < 1.5 {
                last.text += (w.join == true ? "" : " ") + w.text
                last.end = w.end
                if spaced { last.words?.append(timed) }
                out[out.count - 1] = last
            } else {
                out.append(.init(start: w.start, end: w.end, text: w.text, words: spaced ? [timed] : nil))
            }
        }
        return out
    }

    struct Word: Decodable {
        var text: String
        var start, end: Double
        var join: Bool?
    }

    enum Heard: Equatable {
        case ours(SpeechLanguage)
        /// Surely a language TinyASR does not know.
        case foreign
        case nobody
    }

    /// Noise makes it guess wildly, so a language that is not on the device yet, or is not known at all, has to be certain.
    static func choose(any: (code: String, chance: Float)?, ours: (code: String, chance: Float)?, ready: (code: String, chance: Float)?) -> Heard {
        guard let any, let ours else { return .nobody }
        if SpeechLanguage(rawValue: any.code) == nil, any.chance > 0.95, ours.chance < 0.05 { return .foreign }
        if ours.chance < 0.8, let ready, let l = SpeechLanguage(rawValue: ready.code) { return .ours(l) }
        return SpeechLanguage(rawValue: ours.code).map(Heard.ours) ?? .nobody
    }

    /// Reads the recording in one go from start to end, as 16 kHz mono, in pieces of up to 30 s.
    static func pieces(of url: URL, seconds limit: Double = .infinity, _ use: ([Float], Double) throws -> Void) throws {
        let file = try AVAudioFile(forReading: url), rate = 16_000.0
        let from = file.processingFormat, to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        guard file.length > 0, let converter = AVAudioConverter(from: from, to: to),
              let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: 65_536),
              let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(rate * min(30, limit))) else { return }
        let length = Double(file.length) / from.sampleRate
        var done = 0.0, failure: Error?
        while done < limit {
            try Task.checkCancellation()
            var problem: NSError?
            let status = converter.convert(to: output, error: &problem) { _, status in
                do {
                    if file.framePosition < file.length { try file.read(into: input) } else { input.frameLength = 0 }
                } catch { failure = error; input.frameLength = 0 }
                status.pointee = input.frameLength > 0 ? .haveData : .endOfStream
                return input.frameLength > 0 ? input : nil
            }
            if let failure = failure ?? problem { throw failure }
            let n = Int(output.frameLength)
            if n > 0 {
                done += Double(n) / rate
                try use(Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: n)), min(1, done / length))
            }
            if status != .haveData || n == 0 { break }
        }
    }

    #if arch(arm64)
    func transcribe(audioURL: URL, language: SpeechLanguage, progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript {
        progress(0.02)
        let models = try loaded()
        progress(0.05)
        var error = [CChar](repeating: 0, count: 256)
        guard let reader = tinyasr_file_new(models.pointer, language.rawValue, 0, &error, error.count) else { throw TranscriptionError.languageUnsupported(language.label) }
        defer { tinyasr_file_free(reader) }
        var words: [Word] = []
        func collect() throws {
            while let json = tinyasr_file_next(reader) {
                try Task.checkCancellation()
                words += try JSONDecoder().decode([Word].self, from: Data(bytes: json, count: strlen(json)))
            }
        }
        try Self.pieces(of: audioURL) { samples, part in
            tinyasr_file_push(reader, samples, samples.count)
            try collect()
            progress(0.05 + 0.93 * part)
        }
        tinyasr_file_finish(reader)
        try collect()
        guard words.contains(where: { $0.text.contains(where: \.isLetter) }) else { throw TranscriptionError.empty }
        progress(1)
        return Transcript(engineName: displayName, modelID: ModelCatalog.tinyID, language: language.rawValue, segments: AppleSpeechEngine.regroup(Self.phrases(words)))
    }

    /// What is spoken in the recording's first minute. `ready`: the languages already on the device.
    static func language(of audioURL: URL, commonFolder: URL, ready: [SpeechLanguage]) async throws -> Heard {
        let model = try Data(contentsOf: commonFolder.appending(path: "tinylid.bin")), vad = try Data(contentsOf: commonFolder.appending(path: "silero_vad.onnx"))
        guard let lid = model.withUnsafeBytes({ tinylid_load($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }) else { throw CocoaError(.fileReadCorruptFile) }
        defer { tinylid_free(lid) }
        guard vad.withUnsafeBytes({ tinylid_set_vad(lid, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }) == 0 else { throw CocoaError(.fileReadCorruptFile) }
        tinylid_set_threads(lid, fastCores)
        var sound: [Float] = []
        try pieces(of: audioURL, seconds: 60) { samples, _ in sound += samples }
        func detect(_ among: [SpeechLanguage]) -> (code: String, chance: Float)? {
            var code = [CChar](repeating: 0, count: 32), chance: Float = 0
            guard tinylid_detect(lid, sound, sound.count, among.map(\.rawValue).joined(separator: ","), &code, code.count, &chance) == 1 else { return nil }
            return (String(cString: code), chance)
        }
        return choose(any: detect([]), ours: detect(SpeechLanguage.allCases.filter { $0 != .auto }), ready: ready.isEmpty ? nil : detect(ready))
    }

    private func loaded() throws -> Models {
        if let models { return models }
        guard let pack = try FileManager.default.contentsOfDirectory(at: packFolder, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "tzf" })
        else { throw TranscriptionError.modelNotInstalled(displayName) }
        var error = [CChar](repeating: 0, count: 256)
        guard let p = tinyasr_load_file(pack.path, commonFolder.appending(path: "silero_vad.onnx").path, &error, error.count) else {
            print("[Murmur] TinyASR:", String(cString: error))
            throw TranscriptionError.modelNotInstalled(displayName)
        }
        tinyasr_set_threads(p, Self.fastCores)
        let m = Models(p)
        models = m
        return m
    }

    /// Steps wait for the slowest core, so the small ones only get in the way.
    private static let fastCores: UInt32 = {
        var n: Int32 = 0, size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.perflevel0.physicalcpu", &n, &size, nil, 0) == 0 && n > 0 ? UInt32(min(n, 4)) : 2
    }()

    private final class Models {
        let pointer: OpaquePointer
        init(_ p: OpaquePointer) { pointer = p }
        deinit { tinyasr_free(pointer) }
    }
    #else
    // The library is built for Apple silicon; `ModelCatalog` does not offer the model elsewhere.
    private final class Models {}
    func transcribe(audioURL: URL, language: SpeechLanguage, progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript { throw TranscriptionError.modelNotInstalled(displayName) }
    static func language(of audioURL: URL, commonFolder: URL, ready: [SpeechLanguage]) async throws -> Heard { .nobody }
    #endif
}
