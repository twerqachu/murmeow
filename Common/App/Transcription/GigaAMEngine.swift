import Accelerate
import AVFoundation
import CoreML
import Foundation

/// GigaAM v4, Sber's recogniser for Russian, as three CoreML models: the encoder listens to half a minute at once,
/// then the decoder and the joint network write it down token by token, with capitals and punctuation.
final class GigaAMEngine: TranscriptionEngine {
    let displayName: String
    private let modelFolder: URL
    private let modelID: String
    private var network: Network?

    init(modelFolder: URL, modelID: String, displayName: String) {
        self.modelFolder = modelFolder
        self.modelID = modelID
        self.displayName = displayName
    }

    func transcribe(audioURL: URL, language: SpeechLanguage, progress: @escaping @Sendable (Double) -> Void) async throws -> Transcript {
        progress(0.02)
        let network = try await loaded()
        progress(0.05)

        let file = try AVAudioFile(forReading: audioURL)
        let length = Double(file.length) / file.fileFormat.sampleRate
        var words: [TranscriptWord] = [], start = 0.0
        while start < length {
            try Task.checkCancellation()
            let heard = try VoiceReader.samples(file, from: start)
            let isLast = start + Double(heard.count) / GigaAMSound.rate >= length - 0.1
            let end = isLast ? heard.count : GigaAMSound.pause(in: heard)
            guard end > 0 else { break }
            words += try network.words(in: Array(heard[..<end])).map { .init(text: $0.text, start: $0.start + start, end: $0.end + start) }
            if isLast { break }
            start += Double(end) / GigaAMSound.rate
            progress(0.05 + 0.93 * min(1, start / length))
        }
        guard words.contains(where: { $0.text.contains(where: \.isLetter) }) else { throw TranscriptionError.empty }
        progress(1)
        return Transcript(engineName: displayName, modelID: modelID, language: SpeechLanguage.ru.rawValue,
                          segments: AppleSpeechEngine.regroup(Self.phrases(words)))
    }

    func unload() async { network = nil }

    /// Cuts after the end of a sentence and where the speaker fell silent.
    static func phrases(_ words: [TranscriptWord]) -> [TranscriptSegment] {
        var out: [TranscriptSegment] = []
        for w in words {
            if var last = out.last, let mark = last.text.last, !".?!".contains(mark), w.start - last.end < 1.5 {
                last.text += " " + w.text
                last.end = w.end
                last.words?.append(w)
                out[out.count - 1] = last
            } else {
                out.append(.init(start: w.start, end: w.end, text: w.text, words: [w]))
            }
        }
        return out
    }

    private func loaded() async throws -> Network {
        if let network { return network }
        // The Neural Engine rounds this encoder so roughly that it drops whole phrases (6.8% of words wrong instead of 2.7%),
        // and the graphics processor is not allowed in the background. The processor alone is still far faster than speech.
        let c = MLModelConfiguration()
        c.computeUnits = .cpuOnly
        var models: [MLModel] = []
        for name in ["GigaAMv4Encoder", "GigaAMv4DecoderStep", "GigaAMv4JointStep"] {
            models.append(try await MLModel.load(contentsOf: try await compiled(name), configuration: c))
        }
        let tokens = try JSONDecoder().decode([String].self, from: Data(contentsOf: modelFolder.appending(path: "tokens.json")))
        let n = Network(encoder: models[0], decoder: models[1], joint: models[2], tokens: tokens)
        network = n
        return n
    }

    /// The model is downloaded as a source package. It is compiled once, and the package is deleted so as not to take the space twice.
    private func compiled(_ name: String) async throws -> URL {
        let files = FileManager.default
        let ready = modelFolder.appending(path: name + ".mlmodelc"), package = modelFolder.appending(path: name + ".mlpackage")
        if !files.fileExists(atPath: ready.path) {
            let fresh = try await MLModel.compileModel(at: package)
            defer { try? files.removeItem(at: fresh) }
            // Moved in one step: a half-copied model never gets the final name.
            let near = modelFolder.appending(path: name + ".new")
            try? files.removeItem(at: near)
            try files.moveItem(at: fresh, to: near)
            try files.moveItem(at: near, to: ready)
        }
        try? files.removeItem(at: package)
        return ready
    }
}

private struct Network {
    /// Also the token before the first one.
    private static let blank = 1024
    /// Sound frames the encoder takes, and the length of one step of what it returns.
    private static let frames = 2999, step = 0.04

    let encoder, decoder, joint: MLModel
    let tokens: [String]

    func words(in samples: [Float]) throws -> [TranscriptWord] {
        let (mel, count) = GigaAMSound.features(samples, frames: Self.frames)
        guard count > 0 else { return [] }
        let seen = try encoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "features": MLMultiArray(MLShapedArray(scalars: mel, shape: [1, GigaAMSound.bands, Self.frames])),
            "length": MLMultiArray(MLShapedArray(scalars: [Int32(count)], shape: [1])),
        ]))
        guard let e = seen.featureValue(for: "encoded")?.multiArrayValue, let n = seen.featureValue(for: "encoded_len")?.multiArrayValue else { return [] }
        guard e.dataType == .float16, e.shape.count == 3 else { throw CocoaError(.featureUnsupported) }
        let width = e.shape[1].intValue, steps = min(e.shape[2].intValue, n[0].intValue)
        // Reading only the steps with sound, straight from the model's memory: converting all of it took as long as the encoder.
        let values = e.withUnsafeBytes { p in
            let q = p.bindMemory(to: Float16.self), row = e.strides[1].intValue, column = e.strides[2].intValue
            return (0..<steps).map { t in (0..<width).map { Float(q[$0 * row + t * column]) } }
        }

        var words: [TranscriptWord] = []
        let quiet = MLMultiArray(MLShapedArray<Float>(repeating: 0, shape: [1, 1, 320]))
        var state = try advance(Self.blank, quiet, quiet)
        for t in 0..<steps {
            try autoreleasepool {
                let now = MLMultiArray(MLShapedArray(scalars: values[t], shape: [1, width]))
                // Several tokens may fall on one step; the limit is against getting stuck.
                for _ in 0..<10 {
                    let out = try joint.prediction(from: MLDictionaryFeatureProvider(dictionary: ["enc_t": now, "dec_t": state.output]))
                    guard let logits = out.featureValue(for: "logits")?.multiArrayValue else { return }
                    let token = Self.best(logits)
                    if token == Self.blank { return }
                    Self.add(tokens[token], at: Double(t) * Self.step, to: &words)
                    state = try advance(token, state.h, state.c)
                }
            }
        }
        return words.filter { !$0.text.isEmpty }
    }

    private func advance(_ token: Int, _ h: MLMultiArray, _ c: MLMultiArray) throws -> (output: MLMultiArray, h: MLMultiArray, c: MLMultiArray) {
        let out = try decoder.prediction(from: MLDictionaryFeatureProvider(dictionary: [
            "token": MLMultiArray(MLShapedArray(scalars: [Int32(token)], shape: [1, 1])), "h_in": h, "c_in": c,
        ]))
        guard let o = out.featureValue(for: "dec_out")?.multiArrayValue, let h = out.featureValue(for: "h_out")?.multiArrayValue,
              let c = out.featureValue(for: "c_out")?.multiArrayValue else { throw TranscriptionError.empty }
        return (o, h, c)
    }

    private static func best(_ logits: MLMultiArray) -> Int {
        let v = MLShapedArray<Float>(converting: logits).scalars
        return v.indices.max { v[$0] < v[$1] } ?? blank
    }

    /// "▁" opens a new word; punctuation comes as a token of its own and stays with the word before it.
    private static func add(_ token: String, at time: Double, to words: inout [TranscriptWord]) {
        guard token != "<unk>" else { return }
        if token.hasPrefix("▁") || words.isEmpty {
            // A token comes when the model is sure of it, about 0.2 s after the word began.
            words.append(.init(text: token.replacingOccurrences(of: "▁", with: ""), start: max(words.last?.end ?? 0, time - 0.2), end: time + step))
        } else {
            words[words.count - 1].text += token
            if token.contains(where: { $0.isLetter || $0.isNumber }) { words[words.count - 1].end = time + step }
        }
    }
}

/// Sound as GigaAM was taught to hear it: 64 mel bands, a frame of 20 ms every 10 ms.
enum GigaAMSound {
    static let rate = 16_000.0, bands = 64
    private static let window = 320, hop = 160, bins = 161

    /// Bands × frames, the rest filled with zeros, and how many frames there are.
    static func features(_ x: [Float], frames: Int) -> ([Float], Int) {
        let n = min(frames, x.count < window ? 0 : 1 + (x.count - window) / hop)
        var out = [Float](repeating: 0, count: bands * frames)
        guard n > 0 else { return (out, 0) }
        var cut = [Float](repeating: 0, count: n * window)
        for f in 0..<n { for i in 0..<window { cut[f * window + i] = x[f * hop + i] } }
        var re = [Float](repeating: 0, count: n * bins), im = re, mel = [Float](repeating: 0, count: n * bands)
        vDSP_mmul(cut, 1, cosines, 1, &re, 1, vDSP_Length(n), vDSP_Length(bins), vDSP_Length(window))
        vDSP_mmul(cut, 1, sines, 1, &im, 1, vDSP_Length(n), vDSP_Length(bins), vDSP_Length(window))
        let power = vDSP.add(vDSP.square(re), vDSP.square(im))
        vDSP_mmul(power, 1, filters, 1, &mel, 1, vDSP_Length(n), vDSP_Length(bands), vDSP_Length(bins))
        for f in 0..<n { for b in 0..<bands { out[b * frames + f] = log(min(max(mel[f * bands + b], 1e-9), 1e9)) } }
        return (out, n)
    }

    /// Where to cut a full half minute so as not to split a word: the quietest third of a second in its second half.
    static func pause(in x: [Float]) -> Int {
        let block = 800, width = 6, total = x.count / block
        guard total > width * 2 else { return x.count }
        let loud = (0..<total).map { vDSP.meanSquare(x[($0 * block)..<(($0 + 1) * block)]) }
        let sums = (total / 2...(total - width)).map { i in (i, loud[i..<(i + width)].reduce(0, +)) }
        // Of equally quiet places the latest: longer pieces are understood better.
        let quietest = sums.reversed().min { $0.1 < $1.1 }!
        return (quietest.0 + width / 2) * block
    }

    private static let cosines = basis { cos($0) }
    private static let sines = basis { sin($0) }

    /// The Fourier transform with a Hann window, as a table of window × bins.
    private static func basis(_ wave: (Double) -> Double) -> [Float] {
        (0..<window * bins).map {
            let i = Double($0 / bins), k = Double($0 % bins), turn = 2 * Double.pi / Double(window)
            return Float((0.5 - 0.5 * cos(turn * i)) * wave(turn * (i * k).truncatingRemainder(dividingBy: Double(window))))
        }
    }

    /// Triangles, evenly spaced on the mel scale from 0 to 8 kHz, as a table of bins × bands.
    private static let filters: [Float] = {
        let top = 2595 * log10(1 + 8000.0 / 700)
        let edge = (0..<bands + 2).map { 700 * (pow(10, top * Double($0) / Double(bands + 1) / 2595) - 1) }
        return (0..<bins * bands).map {
            let f = Double($0 / bands) * 8000 / Double(bins - 1), b = $0 % bands
            return Float(max(0, min((f - edge[b]) / (edge[b + 1] - edge[b]), (edge[b + 2] - f) / (edge[b + 2] - edge[b + 1]))))
        }
    }()
}
