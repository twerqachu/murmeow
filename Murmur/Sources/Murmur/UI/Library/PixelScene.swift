import Foundation

/// The picture behind `PixelField` while nothing happens: a night sky, dark and still, where now and
/// then a star glints. Pure maths, no UI, so any moment can be rendered and checked.
struct PixelScene {
    static let rows = 5

    struct Ripple { var age: Double; var column: Double; var row: Double }

    /// All squares, row by row. `time` is seconds since the strip appeared.
    func frame(columns: Int, time: Double, ripples: [Ripple] = []) -> [Double] {
        (0..<columns * Self.rows).map {
            let col = $0 % columns, row = $0 / columns
            return min(1, max(Self.star(col, row, time), Self.ring(ripples, col, row)))
        }
    }

    /// Only the rings, to lay over another picture.
    func rings(_ ripples: [Ripple], columns: Int) -> [Double] {
        (0..<columns * Self.rows).map { Self.ring(ripples, $0 % columns, $0 / columns) }
    }

    /// One square in six is a star. It is barely there and glints briefly every 5–14 s, each at its own pace.
    static func star(_ col: Int, _ row: Int, _ time: Double) -> Double {
        guard noise(col, row, 1) < 0.17 else { return 0 }
        let size = noise(col, row, 2), period = 5 + 9 * noise(col, row, 3)
        let phase = (time / period + noise(col, row, 4)).truncatingRemainder(dividingBy: 1)
        let glint = exp(-pow((phase - 0.5) * period / 0.55, 2))
        return 0.03 + 0.06 * size + (0.10 + 0.28 * size * size) * glint
    }

    private static func ring(_ ripples: [Ripple], _ col: Int, _ row: Int) -> Double {
        ripples.reduce(0) { v, r in
            let d = hypot(Double(col) - r.column, Double(row) - r.row)
            return max(v, 0.6 * max(0, 1 - abs(d - r.age * 16) / 1.6) * max(0, 1 - r.age / 1.6))
        }
    }

    /// The cat that lives in the strip: it comes in from the right, lies down for a while and goes on.
    /// Brightness of its squares; nil while it is away.
    func cat(columns: Int, time: Double) -> [Double]? {
        let width = 9, speed = 5.0, rest = 16.0, away = 7.0
        let spot = Double(columns) * 0.3
        let coming = (Double(columns) - spot) / speed, going = (spot + Double(width)) / speed
        let t = time.truncatingRemainder(dividingBy: coming + rest + going + away)
        guard t < coming + rest + going else { return nil }
        let left: Int, picture: [String]
        if t < coming || t > coming + rest {
            left = Int((t < coming ? Double(columns) - t * speed : spot - (t - coming - rest) * speed).rounded())
            picture = Self.walk[Int(t * 4) % 2]
        } else {
            left = Int(spot.rounded())
            picture = Self.lie[(t - coming).truncatingRemainder(dividingBy: 3) < 2.4 ? 0 : 1]
        }
        var out = [Double](repeating: 0, count: columns * Self.rows)
        for (r, line) in picture.enumerated() {
            for (c, mark) in line.enumerated() where mark == "#" && (0..<columns).contains(left + c) { out[r * columns + left + c] = 0.85 }
        }
        return out
    }

    private static let walk = [["#.#.....#", "###.....#", "#########", ".#######.", ".#.#.#.#."], ["#.#.....#", "###.....#", "#########", ".#######.", "..#.#.#.."]]
    private static let lie = [["#.#......", "###......", "#######..", ".#######.", ".########"], ["#.#......", "###.....#", "#######.#", ".########", ".#######."]]

    static func noise(_ x: Int, _ y: Int, _ z: Int) -> Double {
        var h = UInt64(bitPattern: Int64(x &* 73_856_093 ^ y &* 19_349_663 ^ z &* 83_492_791))
        h = (h ^ (h >> 33)) &* 0xff51_afd7_ed55_8ccd
        h = (h ^ (h >> 33)) &* 0xc4ce_b9fe_1a85_ec53
        return Double((h ^ (h >> 33)) >> 11) / Double(1 << 53)
    }
}
