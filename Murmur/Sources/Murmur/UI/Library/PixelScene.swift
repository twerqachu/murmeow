import Foundation

/// The picture behind `PixelField` while nothing happens: a night sky that drifts by, where now and then a star glints
/// or falls, over the ground a cat walks on. Pure maths, no UI, so any moment can be rendered and checked.
struct PixelScene {
    static let rows = 16

    struct Ripple { var age: Double; var column: Double; var row: Double }

    /// All squares, row by row. `time` is seconds since the strip appeared.
    func frame(columns: Int, time: Double, ripples: [Ripple] = []) -> [Double] {
        let drift = time * 0.4, whole = Int(drift), part = drift - Double(whole), fall = Self.falling(columns, time)
        return (0..<columns * Self.rows).map {
            let col = $0 % columns, row = $0 / columns
            var v = 0.0
            if row < Self.rows - 2 {
                // Between two columns a star lights both: it glides and never jumps.
                v = Self.sky(col + whole, row, time) * (1 - part) + Self.sky(col + whole + 1, row, time) * part
            } else if row == Self.rows - 1 {
                v = 0.10 + 0.10 * Self.noise(col, 0, 12)
            } else if Self.noise(col, 1, 12) < 0.10 {
                v = 0.14
            }
            if (0..<Self.moon.count).contains(row - 2), (0..<5).contains(col - 5) { v = max(v, Self.moon[row - 2][col - 5]) }
            return min(1, max(v, fall.map { Self.trail($0, col, row) } ?? 0, Self.ring(ripples, col, row)))
        }
    }

    /// Only the rings, to lay over another picture.
    func rings(_ ripples: [Ripple], columns: Int) -> [Double] {
        (0..<columns * Self.rows).map { Self.ring(ripples, $0 % columns, $0 / columns) }
    }

    private static func sky(_ col: Int, _ row: Int, _ time: Double) -> Double { noise(col, row, 11) < 0.4 ? star(col, row, time) : 0 }

    private static let moon: [[Double]] = ["..##.", ".##..", ".##..", ".###.", "..###"].map { $0.map { $0 == "#" ? 0.42 : 0 } }

    /// Every twenty seconds or so a star falls. Where its head is, and how bright.
    private static func falling(_ columns: Int, _ time: Double) -> (x: Double, y: Double, light: Double)? {
        let turn = Int(time / 19), age = time - Double(turn) * 19 - 6 - 8 * noise(turn, 3, 13)
        guard age > 0, age < 0.9 else { return nil }
        let from = Double(columns) * (0.35 + 0.6 * noise(turn, 4, 13))
        return (from - age * 34, age * 13, sin(.pi * min(1, age / 0.9)))
    }

    private static func trail(_ f: (x: Double, y: Double, light: Double), _ col: Int, _ row: Int) -> Double {
        // Along the way it came from, and across it.
        let dx = Double(col) - f.x, dy = Double(row) - f.y, along = dx * 0.934 - dy * 0.357, across = abs(dx * 0.357 + dy * 0.934)
        guard along > -0.8, along < 11, across < 0.9 else { return 0 }
        return f.light * (1 - max(0, along) / 11) * (1 - across * 0.7)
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
            let d = hypot(Double(col) - r.column, Double(row) - r.row), front = r.age * 34
            // A second, fainter ring follows the first.
            let one = max(0, 1 - abs(d - front) / 2.4), two = 0.45 * max(0, 1 - abs(d - front + 8) / 2)
            return max(v, 0.65 * max(one, front > 8 ? two : 0) * max(0, 1 - r.age / 1.6))
        }
    }

    /// The cat that lives in the strip: it comes in from the right, sits down and looks around, sleeps a little and goes on.
    /// Brightness of its squares; nil while it is away.
    func cat(columns: Int, time: Double) -> [Double]? {
        let width = 20, speed = 9.0, sit = 9.0, sleep = 12.0, away = 6.0
        let spot = Double(columns) * 0.3
        let coming = (Double(columns) - spot) / speed, going = (spot + Double(width)) / speed, rest = sit + sleep + 2
        let t = time.truncatingRemainder(dividingBy: coming + rest + going + away)
        guard t < coming + rest + going else { return nil }
        let left: Int, picture: [String]
        if t < coming || t > coming + rest {
            left = Int((t < coming ? Double(columns) - t * speed : spot - (t - coming - rest) * speed).rounded())
            picture = Self.walk(Int(t * 8))
        } else {
            left = Int(spot.rounded())
            let s = t - coming, tick = Int(s * 5)
            picture = s > sit && s < sit + sleep
                ? CatPose.asleep(breath: Int(s / 1.3) % 2 == 1, dream: Int(s / 1.1) % 4)
                : CatPose(shut: [14, 15, 31].contains(tick), ear: [20, 22].contains(tick), meow: (35...39).contains(tick), tail: [0, 1, 0, 2][tick / 3 % 4]).sitting
        }
        var out = [Double](repeating: 0, count: columns * Self.rows)
        let top = Self.rows - 1 - picture.count
        for (r, line) in picture.enumerated() {
            for (c, mark) in line.enumerated() where mark == "#" && (0..<columns).contains(left + c) { out[(top + r) * columns + left + c] = 0.92 }
        }
        return out
    }

    /// Four steps; the back and the tail go along.
    private static func walk(_ step: Int) -> [String] {
        let n = step % 4
        let tail = [["..##", "...#", "...#"], [".##.", "..##", "...#"], ["##..", ".##.", "..##"], [".##.", "..##", "...#"]][n]
        let head = ["#.....#.........", "##...##.........", "#######........."]
        let body = ["#.###.#.........##..", "###.#############...", ".################...", "...#############....", "...#############...."]
        let legs = [["...##.##...##.##....", "..##...##.##...##..."], ["....###.....###.....", "....#.##....#.##...."],
                    ["....##......##......", "....##......##......"], ["....###.....###.....", "...##.#....##.#....."]][n]
        return zip(head, tail).map(+) + body + legs
    }

    static func noise(_ x: Int, _ y: Int, _ z: Int) -> Double {
        var h = UInt64(bitPattern: Int64(x &* 73_856_093 ^ y &* 19_349_663 ^ z &* 83_492_791))
        h = (h ^ (h >> 33)) &* 0xff51_afd7_ed55_8ccd
        h = (h ^ (h >> 33)) &* 0xc4ce_b9fe_1a85_ec53
        return Double((h ^ (h >> 33)) >> 11) / Double(1 << 53)
    }
}
