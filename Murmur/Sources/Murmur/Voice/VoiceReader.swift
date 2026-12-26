import AVFoundation
import CoreML

/// Who sounds in a recording: one entry for each voice, the one that talks most first.
struct VoicePrint: Codable, Equatable {
    struct Voice: Codable, Equatable {
        /// 256 numbers describing how the voice sounds, of length one. The words cannot be told from them.
        var vector: [Float]
        /// Clean speech this was made from.
        var seconds: Double
    }

    var voices: [Voice]

    var total: Double { voices.reduce(0) { $0 + $1.seconds } }
    /// How much of the talking the first voice does.
    var share: Double { total > 0 ? voices[0].seconds / total : 0 }

    static func likeness(_ a: [Float], _ b: [Float]) -> Float { zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } }

    static func unit(_ v: [Float]) -> [Float] {
        let n = v.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return n > 0 ? v.map { $0 / n } : v
    }
}

/// Listens to a few half minutes of a recording with pyannote's two small models (in the app, nothing to download):
/// the first tells who talks when, the second turns each stretch into numbers that are close for the same person.
actor VoiceReader {
    static let shared: VoiceReader? = {
        func model(_ name: String) -> URL? { Bundle.main.url(forResource: name, withExtension: "mlmodelc") }
        guard let a = model("SpeakerSegmenter"), let b = model("SpeakerEmbedderPreprocessor"), let c = model("SpeakerEmbedder") else { return nil }
        return VoiceReader(segmenter: a, features: b, embedder: c)
    }()

    private static let rate = 16_000.0, chunk = 480_000, slots = 64
    private let urls: [URL]
    private var models: [MLModel] = []

    init(segmenter: URL, features: URL, embedder: URL) { urls = [segmenter, features, embedder] }

    func unload() { models = [] }

    /// Nil when there is too little speech to tell.
    func read(_ audio: URL, parts: Int = 6) async throws -> VoicePrint? {
        if models.isEmpty {
            // The graphics processor is not allowed in the background, and these are small.
            let c = MLModelConfiguration()
            c.computeUnits = .cpuAndNeuralEngine
            let plain = MLModelConfiguration()
            plain.computeUnits = .cpuOnly
            models = [try await MLModel.load(contentsOf: urls[0], configuration: plain), try await MLModel.load(contentsOf: urls[1], configuration: plain), try await MLModel.load(contentsOf: urls[2], configuration: c)]
        }
        let file = try AVAudioFile(forReading: audio)
        let length = Double(file.length) / file.fileFormat.sampleRate
        let count = max(1, min(parts, Int((length / 30).rounded(.up))))
        var pieces: [VoicePrint.Voice] = []
        for i in 0..<count {
            try Task.checkCancellation()
            // Spread over the recording: a conversation may start with one person talking.
            let start = count == 1 ? 0 : (length - 30) * Double(i) / Double(count - 1)
            pieces += try await voices(in: try Self.samples(file, from: max(0, start)))
        }
        return Self.gather(pieces)
    }

    private func voices(in heard: [Float]) async throws -> [VoicePrint.Voice] {
        guard heard.count > Int(Self.rate) else { return [] }
        // Six seconds followed by silence all sounded like one person, whoever spoke: said over and over they do not.
        let samples = (0..<Self.chunk).map { heard[$0 % heard.count] }, once = Double(heard.count) / Double(Self.chunk)
        let wave = try MLMultiArray(shape: [NSNumber(value: Self.chunk)], dataType: .float16)
        let line = try MLMultiArray(shape: [1, NSNumber(value: Self.chunk)], dataType: .float16)
        for a in [wave, line] {
            a.withUnsafeMutableBufferPointer(ofType: Float16.self) { p, _ in for i in 0..<Self.chunk { p[i] = Float16(samples[i]) } }
        }
        let seen = try await models[0].prediction(from: MLDictionaryFeatureProvider(dictionary: ["waveform": wave]))
        guard let ids = seen.featureValue(for: "speaker_ids")?.shapedArrayValue(of: Float16.self)?.scalars,
              let overlap = seen.featureValue(for: "overlapped_speaker_activity")?.shapedArrayValue(of: Float16.self)?.scalars else { return [] }
        // 21 windows of ten seconds, one second apart; every fifth one covers everything twice.
        let frames = 589, all = 1767, second = Double(frames) / 10
        var masks = [Float16](repeating: 0, count: Self.slots * all), seconds: [Double] = []
        for w in Swift.stride(from: 0, through: 20, by: 5) {
            let at = Int((Double(w) * second).rounded())
            for s in 0..<3 {
                let on = (0..<frames).filter { ids[(w * frames + $0) * 3 + s] > 0.5 && overlap[w * frames + $0] < 0.5 && at + $0 < all }
                guard Double(on.count) / second >= 1.5 else { continue }
                for f in on { masks[seconds.count * all + at + f] = 1 }
                seconds.append(Double(on.count) / second)
            }
        }
        guard !seconds.isEmpty else { return [] }
        let mask = try MLMultiArray(shape: [1, NSNumber(value: Self.slots), NSNumber(value: all)], dataType: .float16)
        mask.withUnsafeMutableBytes { p, strides in
            let row = strides[1], q = p.bindMemory(to: Float16.self)
            for s in 0..<Self.slots { for f in 0..<all { q[s * row + f] = masks[s * all + f] } }
        }
        let mel = try await models[1].prediction(from: MLDictionaryFeatureProvider(dictionary: ["waveforms": line]))
        guard let m = mel.featureValue(for: "preprocessor_output_1") else { return [] }
        let out = try await models[2].prediction(from: MLDictionaryFeatureProvider(dictionary: ["preprocessor_output_1": m, "speaker_masks": mask]))
        guard let v = out.featureValue(for: "speaker_embeddings")?.shapedArrayValue(of: Float16.self)?.scalars else { return [] }
        return seconds.indices.compactMap { i in
            let x = v[(i * 256)..<(i * 256 + 256)].map { Float($0) }
            return x.allSatisfy(\.isFinite) ? .init(vector: VoicePrint.unit(x), seconds: seconds[i] * once) : nil
        }
    }

    /// Stretches that sound alike are one person.
    static func gather(_ pieces: [VoicePrint.Voice]) -> VoicePrint? {
        var groups: [(sum: [Float], seconds: Double)] = pieces.sorted { $0.seconds > $1.seconds }.map { p in (p.vector.map { $0 * Float(p.seconds) }, p.seconds) }
        while groups.count > 1 {
            var best = (Float(0.5), 0, 0)
            for i in groups.indices { for j in groups.indices where j > i {
                let l = VoicePrint.likeness(VoicePrint.unit(groups[i].sum), VoicePrint.unit(groups[j].sum))
                if l > best.0 { best = (l, i, j) }
            } }
            guard best.2 > 0 else { break }
            let gone = groups.remove(at: best.2)
            groups[best.1] = (zip(groups[best.1].sum, gone.sum).map(+), groups[best.1].seconds + gone.seconds)
        }
        // The windows overlap, so everything was counted about twice.
        let voices = groups.map { VoicePrint.Voice(vector: VoicePrint.unit($0.sum), seconds: $0.seconds / 1.67) }.sorted { $0.seconds > $1.seconds }
        return (voices.first?.seconds ?? 0) >= 2 ? VoicePrint(voices: voices) : nil
    }

    /// Up to 30 s of sound, one channel, 16 kHz.
    static func samples(_ file: AVAudioFile, from start: Double) throws -> [Float] {
        let from = file.processingFormat, to = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
        file.framePosition = AVAudioFramePosition(start * from.sampleRate)
        let want = AVAudioFrameCount(min(30 * from.sampleRate, Double(file.length - file.framePosition)))
        guard want > 0, let input = AVAudioPCMBuffer(pcmFormat: from, frameCapacity: want), let output = AVAudioPCMBuffer(pcmFormat: to, frameCapacity: AVAudioFrameCount(chunk)),
              let converter = AVAudioConverter(from: from, to: to) else { return [] }
        try file.read(into: input, frameCount: want)
        var given = false
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            status.pointee = given ? .endOfStream : .haveData
            defer { given = true }
            return given ? nil : input
        }
        if let failure { throw failure }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}
