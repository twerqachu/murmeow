import CoreGraphics
import Foundation

/// The picture of a recording in the squares of the notebook covers, only finer: a scene has more to show than a
/// single thing. Ink is lit, paper stays empty.
enum SquareArt {
    static let across = 96, down = 48
    /// How bright the marks 0 to 3 are.
    static let levels: [Double] = [0, 0.3, 0.6, 1]

    /// Lines of the marks 0 to 3.
    static func make(from image: CGImage) -> [String]? {
        let width = image.width, height = image.height
        guard width >= across, height >= down else { return nil }
        let bytes = image.rgba
        var grey = [Double](repeating: 0, count: width * height)
        for i in grey.indices {
            let red = Double(bytes[i * 4]), green = Double(bytes[i * 4 + 1]), blue = Double(bytes[i * 4 + 2])
            grey[i] = (red * 54 + green * 183 + blue * 19) / 256
        }
        let sorted = grey.sorted(), paper = sorted[sorted.count * 88 / 100], black = sorted[sorted.count / 100]
        let span = max(40, paper - black)
        // Between the average and the darker part of a square, so that thin lines are not lost.
        var cells = [Double](repeating: 0, count: across * down)
        for y in 0..<down {
            for x in 0..<across {
                var inside: [Double] = []
                for r in (y * height / down)..<((y + 1) * height / down) {
                    for c in (x * width / across)..<((x + 1) * width / across) { inside.append(max(0, min(1, (paper - grey[r * width + c]) / span))) }
                }
                let mean = inside.reduce(0, +) / Double(inside.count)
                inside.sort()
                cells[y * across + x] = 0.6 * mean + 0.4 * inside[inside.count * 85 / 100]
            }
        }
        // Set against its surroundings, which keeps the lines inside dark shapes.
        var marks = [Int](repeating: 0, count: cells.count)
        for y in 0..<down {
            for x in 0..<across {
                var sum = 0.0, count = 0.0
                for r in max(0, y - 2)...min(down - 1, y + 2) { for c in max(0, x - 2)...min(across - 1, x + 2) { sum += cells[r * across + c]; count += 1 } }
                let own: Double = max(0, min(1, 2 * cells[y * across + x] - sum / count))
                marks[y * across + x] = max(0, min(3, Int(own * 3.92 + 0.12)))
            }
        }
        return (0..<down).map { y in marks[y * across..<(y + 1) * across].map(String.init).joined() }
    }

    static func lit(_ lines: [String]) -> [Double] {
        lines.flatMap { line in line.utf8.map { c in levels[max(0, min(3, Int(c) - 48))] } }
    }

    /// To be shared: light squares on black, the way they look at night.
    static func image(of lines: [String], cell: Int = 16) -> CGImage? {
        guard let columns = lines.first?.count, columns > 0 else { return nil }
        let width = columns * cell, height = lines.count * cell
        guard let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        c.setFillColor(gray: 0.11, alpha: 1)
        c.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for (i, level) in lit(lines).enumerated() {
            c.setFillColor(gray: 0.15 + 0.75 * level, alpha: 1)
            let inset = 0.1 * Double(cell), left = Double(i % columns * cell), bottom = Double(height - (i / columns + 1) * cell)
            c.fill(CGRect(x: left + inset, y: bottom + inset, width: Double(cell) - 2 * inset, height: Double(cell) - 2 * inset))
        }
        return c.makeImage()
    }
}
