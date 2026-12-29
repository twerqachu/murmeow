import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The picture of a recording. The image itself lies next to the audio.
struct Picture: Codable, Hashable {
    var scene: String
    var style: PictureStyle
    var seed: UInt64
    var modelName: String
    var createdAt = Date()
    /// `SquareArt` lines, for that style only: they are drawn alive, the file is there to be shared.
    var squares: [String]?
}

enum PictureStyle: String, Codable, CaseIterable, Identifiable {
    case squares, pixel, cartoon, ink

    var id: String { rawValue }

    /// The one chosen last.
    static var preferred: PictureStyle { UserDefaults.standard.string(forKey: Prefs.pictureStyle).flatMap(PictureStyle.init) ?? .squares }

    var title: String {
        switch self {
        case .squares: loc("Квадратики")
        case .pixel: loc("Цветные пиксели")
        case .cartoon: loc("Шарж")
        case .ink: loc("Тушь")
        }
    }

    var symbol: String {
        switch self {
        case .squares: "square.grid.3x3.fill"
        case .pixel: "gamecontroller"
        case .cartoon: "face.smiling"
        case .ink: "pencil.and.scribble"
        }
    }

    /// The style goes first: the model listens most to the beginning.
    func prompt(_ scene: String) -> String {
        switch self {
        // Without the place: what stands around the people is lost in the squares and only hides them.
        case .squares: "black ink drawing on white paper, \(scene.range(of: ", ", options: .backwards).map { String(scene[..<$0.lowerBound]) } ?? scene), thick simple lines, bold black shapes, wide shot, full body"
        case .pixel: "pixel art, \(scene), cozy 16-bit game scene, wide shot, full body, bright colors"
        case .cartoon: "funny cartoon caricature, \(scene), big heads, bold outlines, flat bright colors, wide shot, full body"
        case .ink: "black ink drawing on white paper, \(scene), thick simple lines, doodle, wide shot, full body"
        }
    }

    var avoided: String {
        switch self {
        case .pixel, .cartoon: "photo, realistic, blurry, dark, frame, border, nude, text, watermark"
        case .squares: "color, photo, realistic, grey, frame, border, circle, vignette, nude, text, watermark"
        case .ink: "color, photo, realistic, grey, frame, border, nude, text, watermark"
        }
    }

    var sheet: ImageEngine.Sheet { self == .squares ? .paper : .film }

    func finish(_ image: CGImage) -> CGImage {
        switch self {
        case .squares: SquareArt.make(from: image).flatMap { SquareArt.image(of: $0) } ?? image
        case .pixel: PixelArt.make(from: image) ?? image
        case .cartoon: image
        case .ink: Ink.make(from: image) ?? image
        }
    }
}

/// Asked for ink, the model still likes to tint the paper. Here it becomes white and the lines black.
enum Ink {
    static func make(from image: CGImage) -> CGImage? {
        var bytes = image.rgba
        var grey = [Int](repeating: 0, count: bytes.count / 4), count = [Int](repeating: 0, count: 256)
        for i in grey.indices {
            grey[i] = (Int(bytes[i * 4]) * 54 + Int(bytes[i * 4 + 1]) * 183 + Int(bytes[i * 4 + 2]) * 19) / 256
            count[grey[i]] += 1
        }
        /// The shade that this share of the picture is darker than.
        func shade(_ share: Double) -> Int {
            var seen = 0
            return count.firstIndex { seen += $0; return Double(seen) >= share * Double(grey.count) } ?? 255
        }
        let black = shade(0.02), white = max(black + 32, shade(0.75))
        for i in grey.indices {
            let v = UInt8(max(0, min(255, (grey[i] - black) * 255 / (white - black))))
            for c in 0..<3 { bytes[i * 4 + c] = v }
        }
        return .from(bytes, width: image.width, height: image.height)
    }
}

/// The model only imitates pixels, blurred and of different sizes. This makes real ones, in few colours,
/// with the chequered shading of old games where one colour turns into another.
enum PixelArt {
    private typealias Colour = SIMD3<Float>

    static func make(from image: CGImage, across: Int = 160, colors: Int = 28, scale: Int = 8) -> CGImage? {
        let down = across * image.height / image.width
        guard down > 0, image.width >= across, image.height >= down else { return nil }
        var small = shrink(image, across, down)
        lighten(&small)
        let seen = small.map(perceived)
        let (centres, owner) = palette(of: seen, count: colors)
        var ink = [Colour](repeating: .zero, count: centres.count), sizes = [Float](repeating: 0, count: centres.count)
        for i in small.indices { ink[owner[i]] += small[i]; sizes[owner[i]] += 1 }
        for i in ink.indices where sizes[i] > 0 { ink[i] /= sizes[i] }

        let bayer: [Float] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]
        let width = across * scale, height = down * scale
        var out = [UInt8](repeating: 255, count: width * height * 4)
        for i in small.indices {
            let x = i % across, y = i / across
            var c = seen[i]
            c.x += (bayer[y % 4 * 4 + x % 4] / 16 - 0.47) * 0.03
            let colour = ink[nearest(c, in: centres)]
            let rgb = (0..<3).map { UInt8(max(0, min(255, colour[$0].rounded()))) }
            for dy in 0..<scale {
                for dx in 0..<scale {
                    let p = ((y * scale + dy) * width + x * scale + dx) * 4
                    out[p] = rgb[0]; out[p + 1] = rgb[1]; out[p + 2] = rgb[2]
                }
            }
        }
        return .from(out, width: width, height: height)
    }

    /// Halfway between the middle colour of a cell, which keeps edges sharp, and its average, which keeps small details.
    private static func shrink(_ image: CGImage, _ across: Int, _ down: Int) -> [Colour] {
        let bytes = image.rgba
        var small = [Colour](repeating: .zero, count: across * down)
        var cell = [UInt8]()
        for i in small.indices {
            let x = i % across, y = i / across
            let columns = x * image.width / across..<(x + 1) * image.width / across, rows = y * image.height / down..<(y + 1) * image.height / down
            for c in 0..<3 {
                cell.removeAll(keepingCapacity: true)
                for r in rows { for k in columns { cell.append(bytes[(r * image.width + k) * 4 + c]) } }
                cell.sort()
                let average = Float(cell.reduce(0) { $0 + Int($1) }) / Float(cell.count)
                small[i][c] = (Float(cell[cell.count / 2]) + average) / 2
            }
        }
        return small
    }

    /// The model likes dusk. Stretches light from black to white and lifts dark pictures a little.
    private static func lighten(_ all: inout [Colour]) {
        let weights = Colour(0.3, 0.59, 0.11)
        let light = all.map { ($0 * weights).sum() }, sorted = light.sorted()
        let low = min(sorted[sorted.count / 100], 60), high = max(sorted[sorted.count * 99 / 100], 150)
        let mean = max(0.05, min(0.95, (light.reduce(0, +) / Float(light.count) - low) / (high - low)))
        let gamma = max(0.75, min(1, log(0.42) / log(mean)))
        for i in all.indices {
            let new = pow(max(0, min(1, (light[i] - low) / (high - low))), gamma) * 245 + 6
            let gain = max(0.8, min(1.8, new / max(light[i], 8))) * 1.12
            all[i] = ((all[i] - light[i]) * gain + new).clamped(lowerBound: .zero, upperBound: Colour(repeating: 255))
        }
    }

    /// OKLab, where equal distances look equally different.
    private static func perceived(_ c: Colour) -> Colour {
        let r = pow(c.x / 255, 2.2), g = pow(c.y / 255, 2.2), b = pow(c.z / 255, 2.2)
        let l = cbrt(0.4122 * r + 0.5363 * g + 0.0514 * b), m = cbrt(0.2119 * r + 0.6807 * g + 0.1074 * b), s = cbrt(0.0883 * r + 0.2817 * g + 0.6300 * b)
        return Colour(0.2105 * l + 0.7936 * m - 0.0041 * s, 1.978 * l - 2.4286 * m + 0.4506 * s, 0.0259 * l + 0.7828 * m - 0.8087 * s)
    }

    /// K-means++ with fixed chance, so that the same picture always gets the same colours.
    private static func palette(of all: [Colour], count: Int) -> ([Colour], [Int]) {
        var chance = SplitMix(state: 7)
        var centres = [all.reduce(.zero, +) / Float(all.count)]
        var gaps = all.map { distance($0, centres[0]) }
        while centres.count < count {
            var left = gaps.reduce(0, +) * Float(chance.uniform()), pick = all.count - 1
            for i in gaps.indices { left -= gaps[i]; if left <= 0 { pick = i; break } }
            centres.append(all[pick])
            for i in gaps.indices { gaps[i] = min(gaps[i], distance(all[i], all[pick])) }
        }
        var owner = [Int](repeating: 0, count: all.count)
        for _ in 0..<10 {
            var sums = [Colour](repeating: .zero, count: count), sizes = [Float](repeating: 0, count: count)
            for i in all.indices { owner[i] = nearest(all[i], in: centres); sums[owner[i]] += all[i]; sizes[owner[i]] += 1 }
            for i in centres.indices where sizes[i] > 0 { centres[i] = sums[i] / sizes[i] }
        }
        return (centres, owner)
    }

    private static func nearest(_ c: Colour, in all: [Colour]) -> Int {
        var best = 0, gap = Float.infinity
        for i in all.indices { let d = distance(c, all[i]); if d < gap { gap = d; best = i } }
        return best
    }

    private static func distance(_ a: Colour, _ b: Colour) -> Float { let d = a - b; return (d * d).sum() }
}

extension CGImage {
    var png: Data? {
        let data = NSMutableData()
        guard let d = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(d, self, nil)
        return CGImageDestinationFinalize(d) ? data as Data : nil
    }
}
