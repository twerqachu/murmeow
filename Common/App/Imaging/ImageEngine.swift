import CoreGraphics
import CoreML
import Foundation

/// Draws a picture from an English prompt with a distilled Stable Diffusion converted by Apple's
/// `ml-stable-diffusion` (TextEncoder, Unet, VAEDecoder). Such models need only a few steps. The Unet takes two
/// prompts at once: what to draw and what to keep away from. The parts are loaded one after another, so memory never holds more than one of them.
actor ImageEngine {
    enum Failure: LocalizedError {
        case broken
        var errorDescription: String? { loc("Модель рисования повреждена. Удалите её в «Настройках» → «Модели» и скачайте снова.") }
    }

    private let folder: URL
    private let units: MLComputeUnits

    init(folder: URL, units: MLComputeUnits = .cpuAndNeuralEngine) {
        self.folder = folder
        self.units = units
    }

    /// What the picture is drawn on. `film` is a wide full scene; `paper` leaves the sheet white around what is drawn.
    enum Sheet { case film, paper, square }

    /// The picture as it looks halfway: how much light a square gets there, from 0 to 1: ink shines on
    /// paper, light in a film.
    struct Sketch: Sendable, Equatable {
        var columns: Int
        var lit: [Float]
        /// How much of the way is done.
        var done: Double
    }

    func draw(_ prompt: String, avoiding: String, seed: UInt64, steps: Int = 8, on sheet: Sheet = .film, sketch: @escaping @Sendable (Sketch) -> Void = { _ in }, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> CGImage {
        let (words, against) = try await read(prompt, avoiding)
        try Task.checkCancellation()
        progress(0.2)
        let latent = try await denoise(words, against: against, seed: seed, steps: steps, sheet: sheet, sketch: sketch) { progress(0.2 + 0.6 * $0) }
        try Task.checkCancellation()
        progress(0.85)
        return try await develop(latent, isSquare: sheet == .square)
    }

    private func part(_ name: String) async throws -> MLModel {
        let config = MLModelConfiguration()
        config.computeUnits = units
        return try await MLModel.load(contentsOf: folder.appending(path: "\(name).mlmodelc"), configuration: config)
    }

    private func run(_ model: MLModel, _ inputs: [String: MLShapedArray<Float>], _ output: String) async throws -> MLShapedArray<Float> {
        let features = try MLDictionaryFeatureProvider(dictionary: inputs.mapValues { MLMultiArray($0) })
        guard let out = try await model.prediction(from: features).featureValue(for: output)?.multiArrayValue else { throw Failure.broken }
        return MLShapedArray<Float>(converting: out)
    }

    /// The prompts as numbers, laid out the way the Unet takes them: [1, features, 1, 77].
    private func read(_ prompt: String, _ avoiding: String) async throws -> (MLShapedArray<Float>, MLShapedArray<Float>) {
        let model = try await part("TextEncoder")
        return (try await numbers(prompt, model), try await numbers(avoiding, model))
    }

    private func numbers(_ prompt: String, _ model: MLModel) async throws -> MLShapedArray<Float> {
        guard let width = model.modelDescription.outputDescriptionsByName["last_hidden_state"]?.multiArrayConstraint?.shape.last?.intValue else { throw Failure.broken }
        // Only SD 2.x encoders are 1024 wide.
        let ids = try ClipTokenizer(folder: folder).encode(prompt, padding: width == 1024 ? 0 : 49407)
        let out = try await run(model, ["input_ids": MLShapedArray(scalars: ids.map(Float.init), shape: [1, ids.count])], "last_hidden_state").scalars
        var turned = [Float](repeating: 0, count: out.count)
        for word in 0..<ids.count { for f in 0..<width { turned[f * ids.count + word] = out[word * width + f] } }
        return MLShapedArray(scalars: turned, shape: [1, width, 1, ids.count])
    }

    /// The model only knows squares. Told at every step that the top and the bottom are black, as in a film on an old
    /// television, it composes the whole scene for the wide band between them. A square picture is one thing on white paper instead.
    private func denoise(_ words: MLShapedArray<Float>, against: MLShapedArray<Float>, seed: UInt64, steps: Int, sheet: Sheet, sketch: (Sketch) -> Void, progress: (Double) -> Void) async throws -> MLShapedArray<Float> {
        let model = try await part("Unet")
        guard let pair = model.modelDescription.inputDescriptionsByName["sample"]?.multiArrayConstraint?.shape.map(\.intValue), pair.count == 4, pair[0] == 2 else { throw Failure.broken }
        let channels = pair[1], height = pair[2], width = pair[3], plane = height * width, count = channels * plane
        // One row less than cut off later, so that the edge of the black does not show.
        let bar = sheet == .square ? 0 : height / 4 - 1, onPaper = sheet != .film
        let both = MLShapedArray(scalars: words.scalars + against.scalars, shape: [2] + words.shape.dropFirst())
        var noise = Noise(seed: seed)
        // From plain noise it makes a picture as dark as it is light; a trace of white makes it leave the sheet empty.
        var x = (0..<count).map { noise.next() + (onPaper ? 0.07 * Self.white[$0 / plane] : 0) }
        for step in 0..<steps {
            try Task.checkCancellation()
            let t = 999 - step * 1000 / steps
            let eps = try await run(model, ["sample": MLShapedArray(scalars: x + x, shape: pair), "timestep": MLShapedArray(scalars: [Float(t), Float(t)], shape: [2]),
                                            "encoder_hidden_states": both], "noise_pred").scalars
            guard eps.count == 2 * count, eps.allSatisfy(\.isFinite) else { throw Failure.broken }
            let (signal, dirt) = Self.mix(t)
            // The whole picture at once, then noise again for the next, finer look.
            let next: (Float, Float) = step + 1 < steps ? Self.mix(999 - (step + 1) * 1000 / steps) : (1, 0)
            var light = [Float](repeating: 0, count: plane)
            for c in 0..<channels {
                let here = c * plane..<(c + 1) * plane
                let wanted = here.map { (x[$0] - dirt * eps[$0]) / signal }
                let pushed = here.map { i -> Float in
                    let unwanted = (x[i] - dirt * eps[count + i]) / signal
                    return unwanted + Self.guidance * (wanted[i - here.lowerBound] - unwanted)
                }
                // Guidance also burns the colours out. Their spread is put back.
                let (m0, s0) = Self.spread(wanted), (m1, s1) = Self.spread(pushed)
                for k in 0..<plane {
                    var clean = (pushed[k] - m1) * (s0 / max(s1, 1e-5)) + (m0 + m1) / 2
                    if step + 1 < steps {
                        let row = k / width
                        if row < bar || row >= height - bar { clean = onPaper ? Self.white[c] : Self.black[c] }
                        // The places are given out in the first looks. The nearer the edge, the more it is told of paper there.
                        if sheet == .square, step < 4 {
                            let dx = abs(Double(k % width) / Double(width - 1) * 2 - 1), dy = abs(Double(row) / Double(height - 1) * 2 - 1)
                            let paper = Float(max(0, min(1, (pow(pow(dx, 4) + pow(dy, 4), 0.25) - 0.5) / 0.45)))
                            clean += paper * (Self.white[c] - clean)
                        }
                        clean = next.0 * clean + next.1 * noise.next()
                    }
                    x[here.lowerBound + k] = clean
                }
                for k in 0..<plane { light[k] += Self.brightness[c] * ((pushed[k] - m1) * (s0 / max(s1, 1e-5)) + (m0 + m1) / 2) }
            }
            let rows = sheet == .square ? 0..<height : height / 4..<height * 3 / 4
            sketch(Sketch(columns: width, lit: rows.flatMap { r in (0..<width).map { max(0, min(1, 0.5 - (onPaper ? 1 : -1) * light[r * width + $0] / 2)) } }, done: Double(step + 1) / Double(steps)))
            progress(Double(step + 1) / Double(steps))
        }
        return MLShapedArray(scalars: x.map { $0 / 0.18215 }, shape: [1, channels, height, width])
    }

    private static let guidance: Float = 1.8
    /// Black as the Unet sees it.
    private static let black: [Float] = [-1.62, -1.78, 0.14, 1.04]
    private static let white = black.map(-)
    /// How much each channel adds to the lightness, from -1 to 1: a rough look without the slow decoder.
    private static let brightness: [Float] = [0.234, 0.250, 0.085, -0.254]

    private static func spread(_ v: [Float]) -> (mean: Float, deviation: Float) {
        let mean = v.reduce(0, +) / Float(v.count)
        return (mean, (v.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(v.count)).squareRoot())
    }

    /// The band between the bars, twice as wide as high, without its outermost pixels, which may be dark too.
    private func develop(_ latent: MLShapedArray<Float>, isSquare: Bool) async throws -> CGImage {
        let out = try await run(part("VAEDecoder"), ["z": latent], "image")
        let height = out.shape[2], width = out.shape[3], plane = width * height, v = out.scalars
        guard v.count == plane * 3, v.allSatisfy(\.isFinite) else { throw Failure.broken }
        var bytes = [UInt8](repeating: 255, count: plane * 4)
        for i in 0..<plane { for c in 0..<3 { bytes[i * 4 + c] = UInt8(max(0, min(255, (v[c * plane + i] + 1) * 127.5))) } }
        let part = isSquare ? CGRect(x: 8, y: 8, width: width - 16, height: height - 16) : CGRect(x: 8, y: height / 4 + 4, width: width - 16, height: height / 2 - 8)
        guard let image = CGImage.from(bytes, width: width, height: height)?.cropping(to: part) else { throw Failure.broken }
        return image
    }

    /// Shares of picture and noise at a moment of the training schedule.
    private static func mix(_ t: Int) -> (Float, Float) {
        let from = 0.00085.squareRoot(), to = 0.012.squareRoot()
        let kept = (0...t).reduce(1.0) { k, i in
            let b = from + (to - from) * Double(i) / 999
            return k * (1 - b * b)
        }
        return (Float(kept.squareRoot()), Float((1 - kept).squareRoot()))
    }
}

/// Normal noise that is the same for the same seed.
private struct Noise {
    private var chance: SplitMix
    init(seed: UInt64) { chance = SplitMix(state: seed) }

    mutating func next() -> Float { Float((-2 * log(max(chance.uniform(), 1e-12))).squareRoot() * cos(2 * .pi * chance.uniform())) }
}

struct SplitMix {
    var state: UInt64

    mutating func uniform() -> Double {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return Double((z ^ (z >> 31)) >> 11) / Double(1 << 53)
    }
}

extension CGImage {
    /// RGBA, the fourth byte unused.
    static func from(_ bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let data = CGDataProvider(data: Data(bytes) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue), provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }

    var rgba: [UInt8] {
        var out = [UInt8](repeating: 255, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return out }
        out.withUnsafeMutableBytes { p in
            CGContext(data: p.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return out
    }
}
