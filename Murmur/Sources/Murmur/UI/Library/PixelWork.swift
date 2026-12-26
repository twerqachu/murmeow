import Foundation

/// What the app is doing right now, as the strip shows it.
enum WorkKind: String, CaseIterable {
    case importing, download, offline, sync, load, listen, read, summary, entities, moments, tasks, views, draw, done
}

/// Drawings for `PixelField` while something is going on: a 5×5 pictogram on the left and,
/// next to it, the work itself. Where progress is known, its position is the progress.
struct PixelWork {
    var kind: WorkKind
    /// 0…1, nil when unknown.
    var progress: Double?
    /// Waveform of the recording being transcribed.
    var wave: [Float] = []

    private static let rows = PixelScene.rows
    private static let trackStart = 8

    func frame(columns: Int, time: Double) -> [Double] {
        var out = [Double](repeating: 0, count: columns * Self.rows)
        func put(_ col: Int, _ row: Int, _ v: Double) {
            guard col >= 0, col < columns, row >= 0, row < Self.rows else { return }
            out[row * columns + col] = max(out[row * columns + col], min(1, max(0, v)))
        }
        for (r, line) in Self.icon(kind).enumerated() {
            for (c, ch) in line.enumerated() where ch == "#" { put(c + 1, r, 0.9 + 0.1 * sin(time * 3)) }
        }
        let n = columns - Self.trackStart - 1
        guard n > 4 else { return out }
        track(n, time) { put($0 + Self.trackStart, $1, $2) }
        return out
    }

    private func track(_ n: Int, _ time: Double, _ put: (Int, Int, Double) -> Void) {
        let last = Self.rows - 1
        switch kind {
        case .download, .sync, .importing, .offline:
            // Squares arrive from outside and pile up; the pile is the progress.
            let filled = (progress ?? 0) * Double(n), full = Int(filled)
            for x in 0..<n {
                for y in 0...last {
                    if x < full {
                        let shine = kind == .offline ? 0 : 0.25 * max(0, 1 - abs((time * 14).truncatingRemainder(dividingBy: Double(n) + 20) - Double(x)) / 4)
                        put(x, y, (kind == .offline ? 0.3 : 0.6) + shine)
                    } else if x == full, Double(last - y) < (filled - Double(full)) * Double(Self.rows) {
                        put(x, y, 0.8)
                    }
                }
            }
            if kind == .offline {
                for x in stride(from: full + 1, to: n, by: 3) { put(x, 2, 0.15 + 0.35 * (0.5 + 0.5 * sin(time * 2.5))) }
            } else {
                for x in full..<n {
                    let seed = PixelScene.noise(x, 7, 3)
                    guard seed < 0.45 else { continue }
                    let y = (time * (4 + 4 * seed) + seed * 60).truncatingRemainder(dividingBy: Double(Self.rows) + 5)
                    // Sync goes both ways: every other drop rises.
                    let row = kind == .sync && x % 2 == 0 ? last - Int(y) : Int(y)
                    put(x, row, 0.75)
                    put(x, kind == .sync && x % 2 == 0 ? row + 1 : row - 1, 0.3)
                }
            }

        case .load:
            // Nothing to count yet: a beam goes back and forth.
            let p = 0.5 - 0.5 * cos(time * 1.8)
            for x in 0..<n {
                let d = abs(Double(x) - p * Double(n - 1))
                for y in 0...last { put(x, y, 0.06 + 0.8 * exp(-d * d / 9)) }
            }

        case .listen:
            // Voice on the right turns into lines of text behind the head.
            let head = Int((progress ?? 0) * Double(n - 1))
            let words = Self.words(n, seed: 1), second = Self.words(n, seed: 2)
            let top = Double(max(wave.max() ?? 0, 0.001))
            for x in 0..<n {
                if x < head {
                    if words[x] >= 0 { put(x, 1, 0.7) }
                    if second[x] >= 0 { put(x, 3, 0.7) }
                } else if x == head {
                    for y in 0...last { put(x, y, 0.75 + 0.25 * sin(time * 8)) }
                } else {
                    let v = wave.isEmpty ? 0.3 + 0.7 * PixelScene.noise(x, 1, 9) : Double(wave[min(wave.count - 1, x * wave.count / n)]) / top
                    let h = max(0.3, v * 2.5 * (0.8 + 0.2 * sin(time * 6 + Double(x))))
                    for y in 0...last where abs(Double(y) - 2) <= h { put(x, y, 0.38) }
                }
            }

        case .read:
            // Text with a light moving along it.
            let words = Self.words(n, seed: 1), second = Self.words(n, seed: 2)
            let beam = (time * 18).truncatingRemainder(dividingBy: Double(n) + 16) - 8
            for x in 0..<n {
                let light = exp(-pow(Double(x) - beam, 2) / 18)
                if words[x] >= 0 { put(x, 1, 0.2 + 0.8 * light) }
                if second[x] >= 0 { put(x, 3, 0.2 + 0.8 * light) }
            }

        case .summary:
            // Two lines being typed.
            let words = Self.words(n, seed: 4), second = Self.words(n, seed: 5)
            let total = Double(n) * 1.6
            let typed = Int((time * 16).truncatingRemainder(dividingBy: total + 14))
            for x in 0..<n {
                if x < typed, words[x] >= 0 { put(x, 1, 0.75) }
                if x < typed - n, second[x] >= 0 { put(x, 3, 0.75) }
            }
            let cursor = typed < n ? (typed, 1) : (min(typed - n, Int(total) - n), 3)
            put(cursor.0, cursor.1, 1)
            put(cursor.0, cursor.1 - 1, 0.6)

        case .entities:
            // The beam reads a line; names it recognises get a frame.
            let words = Self.words(n, seed: 6)
            let beam = Int((time * 13).truncatingRemainder(dividingBy: Double(n) + 18))
            for x in 0..<n where words[x] >= 0 {
                let name = words[x] % 3 == 1
                let found = name && beam > x
                put(x, 2, found ? 1 : 0.25)
                if found {
                    put(x, 0, 0.55); put(x, 4, 0.55)
                    // Sides of the frame stand in the gaps around the word.
                    if x == 0 || words[x - 1] < 0 { for y in 0...last { put(x - 1, y, 0.55) } }
                    if x == n - 1 || words[x + 1] < 0 { for y in 0...last { put(x + 1, y, 0.55) } }
                }
            }
            if beam < n { for y in 0...last { put(beam, y, 0.5) } }

        case .moments:
            // Flags rising along the timeline.
            let beam = (time * 13).truncatingRemainder(dividingBy: Double(n) + 18)
            for x in 0..<n {
                put(x, last, 0.3)
                guard x % 8 == 3 else { continue }
                let up = Int(min(4, max(0, (beam - Double(x)) * 0.8)))
                for y in 0..<up { put(x, last - y - 1, 0.8) }
                if up == 4 { put(x + 1, 0, 1); put(x + 2, 0, 1); put(x + 1, 1, 1); put(x + 2, 1, 1) }
            }

        case .tasks, .views:
            // Ticks, or speech bubbles, appearing one after another.
            let glyph = kind == .tasks ? Self.tick : Self.bubble
            let step = glyph[0].count + 3, count = max(1, n / step)
            let shown = (time * 2.2).truncatingRemainder(dividingBy: Double(count) + 2)
            for i in 0..<count {
                let v = max(0.12, min(0.85, (shown - Double(i)) * 2))
                for (r, line) in glyph.enumerated() {
                    for (c, ch) in line.enumerated() where ch == "#" { put(i * step + c, r, v) }
                }
            }

        case .draw:
            // A brush goes along and leaves a mosaic behind.
            let brush = progress.map { $0 * Double(n) } ?? (time * 10).truncatingRemainder(dividingBy: Double(n) + 12)
            for x in 0..<n where Double(x) <= brush {
                for y in 0...last { put(x, y, Double(x) > brush - 1 ? 1 : 0.1 + 0.75 * PixelScene.noise(x / 2, y / 2, 31)) }
            }

        case .done:
            let wave = time * 60
            for x in 0..<n { for y in 0...last { put(x, y, max(0.08, 0.9 * exp(-max(0, wave - Double(x)) / 14)) * (Double(x) <= wave ? 1 : 0)) } }
        }
    }

    /// For every column the number of the word it belongs to, or -1 for a gap.
    private static func words(_ n: Int, seed: Int) -> [Int] {
        var out: [Int] = [], word = 0
        while out.count < n {
            let length = 2 + Int(PixelScene.noise(word, seed, 21) * 4)
            out += [Int](repeating: word, count: length) + [-1, -1]
            word += 1
        }
        return Array(out.prefix(n))
    }

    private static let tick = ["....#", "...#.", "#.#..", ".#...", "....."]
    private static let bubble = ["#######", "#.....#", "#.#.#.#", "#######", ".##...."]

    private static func icon(_ kind: WorkKind) -> [String] {
        switch kind {
        case .download, .importing: ["..#..", "..#..", "#.#.#", ".###.", "..#.."]
        case .offline: ["#...#", ".#.#.", "..#..", ".#.#.", "#...#"]
        case .sync: [".##..", "####.", "#####", ".....", "#.#.#"]
        case .load: ["#####", ".#.#.", "..#..", ".#.#.", "#####"]
        case .listen: ["..#..", "#.#.#", "#.#.#", "#.#.#", "..#.."]
        case .read: ["#####", "#...#", "#.#.#", "#...#", "#####"]
        case .summary: ["#####", ".....", "####.", ".....", "###.."]
        case .entities: [".###.", ".###.", "..#..", ".###.", "#####"]
        case .moments: ["###..", "#####", "###..", "#....", "#...."]
        case .tasks, .done: ["....#", "...##", "#.##.", "###..", ".#..."]
        case .draw: ["...##", "..##.", ".##..", "##...", "#...."]
        case .views: ["#####", "#####", "#####", ".#...", "#...."]
        }
    }
}
