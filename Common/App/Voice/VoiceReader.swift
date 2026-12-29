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

    /// Whoever listens keeps what this returns: somebody else may be done and drop the models meanwhile.
    private func load() async throws -> [MLModel] {
        guard models.isEmpty else { return models }
        // The graphics processor is not allowed in the background, and these are small.
        let c = MLModelConfiguration()
        c.computeUnits = .cpuAndNeuralEngine
        let plain = MLModelConfiguration()
        plain.computeUnits = .cpuOnly
        let new = [try await MLModel.load(contentsOf: urls[0], configuration: plain), try await MLModel.load(contentsOf: urls[1], configuration: plain), try await MLModel.load(contentsOf: urls[2], configuration: c)]
        models = new
        return new
    }

    /// Nil when there is too little speech to tell.
    func read(_ audio: URL, parts: Int = 6) async throws -> VoicePrint? {
        let models = try await load()
        let file = try AVAudioFile(forReading: audio)
        let length = Double(file.length) / file.fileFormat.sampleRate
        let count = max(1, min(parts, Int((length / 30).rounded(.up))))
        var pieces: [VoicePrint.Voice] = []
        for i in 0..<count {
            try Task.checkCancellation()
            // Spread over the recording: a conversation may start with one person talking.
            let start = count == 1 ? 0 : (length - 30) * Double(i) / Double(count - 1)
            pieces += try await voices(in: try Self.samples(file, from: max(0, start)), models).map(\.voice)
        }
        return Self.gather(pieces)
    }

    /// Who talks when, over the whole recording.
    func turns(_ audio: URL, progress: @Sendable (Double) -> Void = { _ in }) async throws -> VoiceTurns? {
        let models = try await load()
        let file = try AVAudioFile(forReading: audio)
        let length = Double(file.length) / file.fileFormat.sampleRate
        var all: [Stretch] = []
        for start in Swift.stride(from: 0, to: length, by: 30) {
            try Task.checkCancellation()
            all += try await voices(in: try Self.samples(file, from: start), models).map { s in
                var s = s
                s.at = s.at.map { ($0.lowerBound + start)..<($0.upperBound + start) }
                return s
            }
            progress(min(1, (start + 30) / length))
        }
        return VoiceTurns(all, length: length)
    }

    /// One voice within a window, and when it is heard, in seconds.
    struct Stretch { var voice: VoicePrint.Voice; var at: [Range<Double>] }

    private func voices(in heard: [Float], _ models: [MLModel]) async throws -> [Stretch] {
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
        var masks = [Float16](repeating: 0, count: Self.slots * all), seconds: [Double] = [], times: [[Range<Double>]] = []
        for w in Swift.stride(from: 0, through: 20, by: 5) {
            let at = Int((Double(w) * second).rounded())
            for s in 0..<3 {
                let on = (0..<frames).filter { ids[(w * frames + $0) * 3 + s] > 0.5 && overlap[w * frames + $0] < 0.5 && at + $0 < all }
                guard Double(on.count) / second >= 1.5 else { continue }
                for f in on { masks[seconds.count * all + at + f] = 1 }
                seconds.append(Double(on.count) / second)
                times.append(Self.runs(on).map { (Double(at + $0.lowerBound) / second)..<(Double(at + $0.upperBound) / second) }
                    // Past its end the sound only repeats.
                    .filter { $0.lowerBound < Double(heard.count) / Self.rate })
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
            return x.allSatisfy(\.isFinite) ? Stretch(voice: .init(vector: VoicePrint.unit(x), seconds: seconds[i] * once), at: times[i]) : nil
        }
    }

    /// 3, 4, 5, 9 → 3..<6, 9..<10
    static func runs(_ frames: [Int]) -> [Range<Int>] {
        var out: [Range<Int>] = []
        for f in frames { if let l = out.last, l.upperBound == f { out[out.count - 1] = l.lowerBound..<(f + 1) } else { out.append(f..<(f + 1)) } }
        return out
    }

    /// Stretches that sound alike are one person.
    static func gather(_ pieces: [VoicePrint.Voice]) -> VoicePrint? {
        // The windows overlap, so everything was counted about twice.
        let voices = groups(pieces).map { VoicePrint.Voice(vector: $0.vector, seconds: $0.seconds / 1.67) }
        return (voices.first?.seconds ?? 0) >= 2 ? VoicePrint(voices: voices) : nil
    }

    /// The one that talks most first; `members` are places in `pieces`.
    static func groups(_ pieces: [VoicePrint.Voice]) -> [(vector: [Float], seconds: Double, members: [Int])] {
        var groups = pieces.enumerated().sorted { $0.element.seconds > $1.element.seconds }.map { i, p in (sum: p.vector.map { $0 * Float(p.seconds) }, unit: p.vector, seconds: p.seconds, members: [i]) }
        // Every pair is compared once and again only when one of the two has changed: an hour has hundreds of stretches.
        var like = groups.map { a in groups.map { VoicePrint.likeness(a.unit, $0.unit) } }
        while groups.count > 1 {
            var best = (Float(0.5), 0, 0)
            for i in groups.indices { for j in groups.indices where j > i && like[i][j] > best.0 { best = (like[i][j], i, j) } }
            guard best.2 > 0 else { break }
            let gone = groups.remove(at: best.2), i = best.1
            like.remove(at: best.2)
            for k in like.indices { like[k].remove(at: best.2) }
            groups[i].sum = zip(groups[i].sum, gone.sum).map(+)
            groups[i].unit = VoicePrint.unit(groups[i].sum)
            groups[i].seconds += gone.seconds
            groups[i].members += gone.members
            for k in groups.indices { let l = VoicePrint.likeness(groups[i].unit, groups[k].unit); like[i][k] = l; like[k][i] = l }
        }
        return groups.map { (vector: $0.unit, seconds: $0.seconds, members: $0.members) }.sorted { $0.seconds > $1.seconds }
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
