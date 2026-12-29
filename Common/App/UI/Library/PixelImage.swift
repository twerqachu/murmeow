import Foundation
import Observation

/// Something the user has just done, as a picture of squares.
enum PixelShape: String, CaseIterable {
    case microphone, voice, inbox, star, unstar, trash, note, heart, sad, check, pencil, tag, spark, smile
    /// For a touch on the strip itself.
    case cat, paw, mouse, yarn, meow, whale, bird, fish, boat, rocket, cup, house

    static let surprises: [PixelShape] = [.cat, .paw, .mouse, .yarn, .meow, .whale, .bird, .fish, .boat, .rocket, .cup, .house]

    /// One or two pictures that take turns: `#` is bright, `+` is half as bright.
    var pictures: [[String]] {
        switch self {
        case .microphone: [["..##..", "#.##.#", "#.##.#", ".#..#.", "..##.."], ["..++..", "#.##.#", "#.##.#", ".#..#.", "..##.."]]
        case .voice: [["....#......", "..#.#...#..", "#.#.#.#.#.#", "..#.#...#..", "....#......"], ["........#..", "..#.....#..", "#.#.#.#.#.#", "..#.....#..", "........#.."]]
        case .inbox: [["...#...", "...#...", "#.###.#", "#..#..#", "#######"], [".......", "...#...", "#..#..#", "#.###.#", "#######"]]
        case .star: [["....#....", "#########", "..#####..", "..##.##..", ".#.....#."], ["....#....", "+#######+", "..#####..", "..##.##..", ".+.....+."]]
        case .unstar: [["....+....", "+++...+++", "..+...+..", "..+.+.+..", ".+.....+."]]
        case .trash: [["..###..", "#######", ".#.#.#.", ".#.#.#.", ".#####."]]
        case .note: [["..#####", "..#...#", "..#...#", "###.###", "###.###"], ["..#####", "..#...#", "+.#...#", "###.###", "##+.##+"]]
        case .heart: [[".##.##.", "#######", ".#####.", "..###..", "...#..."], [".+#.#+.", "+#####+", ".+###+.", "..+#+..", "...+..."]]
        case .sad: [[".#...#.", ".#...#.", ".......", ".#####.", "#.....#"]]
        case .check: [["......#", ".....##", "#...##.", "##.##..", ".###..."]]
        case .pencil: [["....##.", "...####", "..###..", ".###...", "##....."], ["....##.", "...####", "..###..", ".###...", "##.++++"]]
        case .tag: [["..#######", ".#......#", "#..#....#", ".#......#", "..#######"]]
        case .spark: [["...#.....", "...#...#.", ".#####...", "...#...#.", "...#....."], ["......#..", "...+..#..", "..+#+####", "...+..#..", "......#.."]]
        case .smile: [[".#...#.", ".#...#.", ".......", "#.....#", ".#####."], [".#.....", ".#..##.", ".......", "#.....#", ".#####."]]
        case .cat: [["#.#.....#", "###.....#", "#########", ".#######.", ".#.#.#.#."], ["#.#......", "###....##", "########.", ".#######.", ".#.#.#.#."]]
        case .paw: [[".#.#.#.", ".#.#.#.", ".......", ".#####.", "..###.."], ["...#...", ".#.#.#.", ".#...#.", ".#####.", "..###.."]]
        case .mouse: [["..##......", ".#####....", "#.######..", "########.#", ".#....#.##"], ["..##......", ".#####...#", "#.######.#", "#########.", "..#..#...."]]
        case .yarn: [[".###......", "#+#+#.....", "##+##.....", "#+#+#.....", ".###.#####"], [".###......", "##+##.....", "#+#+#.....", "##+##.....", ".###.###.#"]]
        case .meow: [["#...#.......", "#####..#...#", "#.#.#.#.#.#.", "#####...#...", ".###........"], ["#...#.......", "#####.....#.", "#.#.#..#.#.#", "##.##...#...", ".###........"]]
        case .whale: [["..+.+......", "...+....#.#", ".#####...#.", "#.########.", "##########."], ["...........", "........#.#", ".#####...#.", "#.########.", "##########."]]
        case .bird: [["##.....##", ".##...##.", "..##.##..", "...###...", "....#...."], [".........", "....#....", ".#######.", "##.###.##", "#.......#"]]
        case .fish: [["..###...#", ".#####.##", "#.#######", ".#####.##", "..###...#"], ["..###....", ".#####.#.", "#.#######", ".#####.#.", "..###...."]]
        case .boat: [["....#....", "....##...", "....###..", "#########", ".#######."]]
        case .rocket: [["..##.....", "+.#####..", "+#######.", "+.#####..", "..##....."], ["..##.....", "..#####..", "++######.", "..#####..", "..##....."]]
        case .cup: [["..+.+...", "######..", "######.#", "#######.", ".####..."], [".+.+....", "######..", "######.#", "#######.", ".####..."]]
        case .house: [["...#...", "..###..", ".#####.", ".#.###.", ".#.###."], ["...#...", "..###..", ".#####.", ".#.#+#.", ".#.###."]]
        }
    }
}

extension PixelShape {
    /// The same picture with four squares for each, and its corners rounded off (Scale2x).
    static func fine(_ p: [String]) -> [String] {
        let g = p.map(Array.init), h = g.count, w = g[0].count
        func at(_ r: Int, _ c: Int) -> Character { g.indices.contains(r) && (0..<w).contains(c) ? g[r][c] : "." }
        return (0..<h * 2).map { y in
            String((0..<w * 2).map { x in
                let r = y / 2, c = x / 2, me = at(r, c)
                let up = at(r - 1, c), down = at(r + 1, c), left = at(r, c - 1), right = at(r, c + 1)
                guard up != down, left != right else { return me }
                return y % 2 == 0 ? (x % 2 == 0 ? (left == up ? left : me) : (up == right ? right : me))
                                  : (x % 2 == 0 ? (left == down ? left : me) : (down == right ? right : me))
            })
        }
    }

    private static let finePaw = ["....##..##....", "....##..##....", ".##.##..##.##.", ".##........##.", ".....####.....", "...########...", "..##########..", "..##########..", "..####..####..", "...##....##..."]
    @MainActor private static var drawn: [PixelShape: [[[Character]]]] = [:]
    /// Drawn once: a picture is asked for thirty times a second.
    @MainActor var fine: [[[Character]]] {
        if let d = Self.drawn[self] { return d }
        let d = self == .paw ? [Self.finePaw.map(Array.init)] : pictures.map { Self.fine($0).map(Array.init) }
        Self.drawn[self] = d
        return d
    }
}

/// Stars leave their places, gather into a picture, stay for a moment and scatter again.
struct PixelImage {
    var shape: PixelShape
    /// Column of the middle of the picture; nil is the middle of the strip.
    var centre: Double?
    /// Different every time, so that the stars never take the same way twice.
    var seed = 0

    private static let gather = 0.8, stay = 1.7, scatter = 0.8
    static let duration = gather + stay + scatter

    /// How much of the sky is still seen behind the picture.
    static func sky(_ age: Double) -> Double {
        1 - 0.8 * smooth(age / gather) * (1 - smooth((age - gather - stay) / scatter))
    }

    @MainActor func frame(columns: Int, age: Double) -> [Double] {
        let rows = PixelScene.rows
        var out = [Double](repeating: 0, count: columns * rows)
        guard age >= 0, age < Self.duration else { return out }
        let pictures = shape.fine
        let settled = age > Self.gather && age < Self.gather + Self.stay
        let picture = pictures[settled ? Int((age - Self.gather) / 0.42) % pictures.count : 0]
        let width = picture[0].count, top = (rows - picture.count) / 2
        let middle = centre ?? Double(columns) / 2
        let left = max(0, min(columns - width, Int((middle - Double(width) / 2).rounded())))

        for (row, line) in picture.enumerated() {
            for (col, mark) in line.enumerated() where mark != "." {
                let level = mark == "+" ? 0.45 : 1.0
                let n = PixelScene.noise(col, row, 50 + seed)
                // Every square starts a little earlier or later than its neighbour.
                let there = Self.smooth((age - 0.3 * n) / (Self.gather - 0.3))
                let back = Self.smooth((age - Self.gather - Self.stay - 0.3 * n) / (Self.scatter - 0.3))
                let toX = Double(left + col), toY = Double(top + row)
                func home(_ z: Int) -> (x: Double, y: Double) {
                    (Double(columns - 1) * PixelScene.noise(col, row, z + seed), Double(rows - 1) * PixelScene.noise(col, row, z + 1 + seed))
                }
                let from = home(60), to = home(70)
                // Not straight: every square swings a little to its side on the way.
                let swing = (n - 0.5) * 9 * sin(.pi * (back > 0 ? back : there))
                let x = back > 0 ? toX + (to.x - toX) * back : from.x + (toX - from.x) * there
                let y = (back > 0 ? toY + (to.y - toY) * back : from.y + (toY - from.y) * there) + swing
                let light = level * (back > 0 ? pow(1 - back, 1.5) : 0.15 + 0.85 * there) * min(1, age / 0.15)
                // On its way a square lies between two columns and lights both.
                let x0 = Int(x.rounded(.down)), f = x - Double(x0), y0 = Int(y.rounded())
                for (cx, part) in [(x0, 1 - f), (x0 + 1, f)] where part > 0.01 && cx >= 0 && cx < columns && y0 >= 0 && y0 < rows {
                    out[y0 * columns + cx] = max(out[y0 * columns + cx], light * part)
                }
            }
        }
        return out
    }

    private static func smooth(_ x: Double) -> Double {
        let t = max(0, min(1, x))
        return t * t * (3 - 2 * t)
    }
}

/// Where the rest of the app tells the strip what the user has done. The strip shows it as soon as it is in sight.
@MainActor @Observable
final class PixelStage {
    static let shared = PixelStage()
    private(set) var latest: (shape: PixelShape, at: Date, number: Int)?
    var number: Int { latest?.number ?? 0 }
    @ObservationIgnored private var count = 0
    @ObservationIgnored private var taken = 0

    func show(_ shape: PixelShape) {
        count += 1
        latest = (shape, .now, count)
    }

    /// The last action that has not been shown yet, unless it is long past.
    func take() -> PixelShape? {
        guard let latest, latest.number > taken else { return nil }
        taken = latest.number
        return -latest.at.timeIntervalSinceNow < 60 ? latest.shape : nil
    }
}
