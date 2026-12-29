import Foundation

/// What the app is doing right now, as the strip shows it.
enum WorkKind: String, CaseIterable {
    case importing, download, offline, sync, load, listen, read, summary, entities, moments, tasks, views, draw, done
}

/// What the library is being synced with: each has a pictogram of its own, twelve squares wide.
enum SyncMark: String, CaseIterable {
    case folder, server, drive, base

    /// `#` is bright, `o` less so, `+` is half as bright.
    var picture: [String] {
        switch self {
        case .folder: ["#####.......", "######......", "############", "#..........#", "#..........#", "#..........#", "#..........#", "#..........#", "############"]
        case .server: ["############", "#..........#", "#.##...+++.#", "############", "............", "############", "#..........#", "#.##...+++.#", "############"]
        // Three bars around a hole, each of its own brightness.
        case .drive: ["....++##....", "....++##....", "...+++###...", "...++..##...", "..+++..###..", "..++....##..", ".+++....###.", ".++oooooo##.", "+++oooooo###", "++oooooooo##"]
        case .base: ["..########..", ".##......##.", ".#........#.", ".##......##.", ".#.######.#.", ".#........#.", ".##......##.", ".#.######.#.", ".##......##.", "..########.."]
        }
    }
}

/// Drawings for `PixelField` while something is going on: a pictogram on the left and,
/// next to it, the work itself. Where progress is known, its position is the progress.
struct PixelWork {
    var kind: WorkKind
    var place: SyncMark?
    /// 0…1, nil when unknown.
    var progress: Double?
    /// Waveform of the recording being transcribed.
    var wave: [Float] = []

    private static let rows = PixelScene.rows
    /// The rows between which the work is done, and the column where it begins.
    private static let top = 3, bottom = 12, trackStart = 15

    @MainActor func frame(columns: Int, time: Double) -> [Double] {
        var out = [Double](repeating: 0, count: columns * Self.rows)
        func put(_ col: Int, _ row: Int, _ v: Double) {
            guard col >= 0, col < columns, row >= 0, row < Self.rows else { return }
            out[row * columns + col] = max(out[row * columns + col], min(1, max(0, v)))
        }
        for (r, line) in (place?.picture ?? Self.icon(kind)).enumerated() {
            // A light runs over it from the left.
            for (c, ch) in line.enumerated() where ch != "." {
                let level = ch == "#" ? 1 : ch == "o" ? 0.75 : 0.5
                put(c + (place == nil ? 2 : 1), r + Self.top, level * (0.8 + 0.2 * sin(time * 3 - Double(c + r) * 0.35)))
            }
        }
        let n = columns - Self.trackStart - 2
        guard n > 8 else { return out }
        track(n, time) { put($0 + Self.trackStart, $1, $2) }
        return out
    }

    @MainActor private func track(_ n: Int, _ time: Double, _ put: (Int, Int, Double) -> Void) {
        let top = Self.top, last = Self.bottom, middle = 7.5
        /// Three lines of text, two squares thick.
        func lines(_ light: (Int, Int) -> Double) {
            for (l, row) in [3, 7, 11].enumerated() {
                let words = Self.words(n, seed: l + 1)
                for x in 0..<n where words[x] >= 0 { let v = light(x, l); if v > 0 { put(x, row, v); put(x, row + 1, v) } }
            }
        }
        switch kind {
        case .download, .sync, .importing, .offline:
            // Squares arrive from outside and pile up; the pile is the progress.
            let filled = (progress ?? 0) * Double(n), full = Int(filled)
            for x in 0..<min(n, full + 1) {
                let part = x < full ? 1 : filled - Double(full)
                for y in top...last where Double(last - y) < part * 10 {
                    let shine = kind == .offline ? 0 : 0.35 * max(0, 1 - abs((time * 30).truncatingRemainder(dividingBy: Double(n) + 40) - Double(x) - Double(y) * 0.5) / 7)
                    put(x, y, (kind == .offline ? 0.25 : 0.42) + 0.22 * PixelScene.noise(x, y, 14) + shine)
                }
            }
            if kind == .offline {
                for x in stride(from: full + 2, to: n, by: 4) { let v = 0.12 + 0.4 * (0.5 + 0.5 * sin(time * 2.5 - Double(x) * 0.12)); put(x, 7, v); put(x, 8, v) }
            } else {
                for x in full..<n {
                    let seed = PixelScene.noise(x, 7, 3)
                    guard seed < 0.36 else { continue }
                    let at = (time * (8 + 12 * seed) + seed * 160).truncatingRemainder(dividingBy: Double(Self.rows) + 12), y = Int(at)
                    // Sync goes both ways: every other drop rises.
                    let up = kind == .sync && x % 2 == 0
                    for k in 0..<4 { put(x, up ? Self.rows - 1 - y + k : y - k, 0.8 * pow(0.5, Double(k))) }
                }
            }

        case .load:
            // Nothing to count yet: two waves go through each other.
            for x in 0..<n {
                let a = Double(x) * 0.17, side = sin(.pi * Double(x) / Double(n - 1))
                for (turn, bright) in [(time * 4, 0.95), (-time * 3 + 2, 0.4)] {
                    let y = middle + 4.2 * side * sin(a - turn)
                    for row in top...last { put(x, row, bright * max(0, 1 - abs(Double(row) - y) / 1.5)) }
                }
            }

        case .listen:
            // Voice on the right turns into lines of text behind the head.
            let head = Int((progress ?? 0) * Double(n - 1)), top = Double(max(wave.max() ?? 0, 0.001))
            lines { x, _ in x < head ? 0.35 + 0.5 * exp(-Double(head - x) / 14) : 0 }
            for x in head..<n {
                if x == head { for y in 1..<Self.rows - 1 { put(x, y, 0.8 + 0.2 * sin(time * 8)) }; continue }
                guard (x - head) % 2 == 0 else { continue }
                let v = wave.isEmpty ? 0.3 + 0.7 * PixelScene.noise(x, 1, 9) : Double(wave[min(wave.count - 1, x * wave.count / n)]) / top
                let h = max(0.6, v * 6.5 * (0.75 + 0.25 * sin(time * 7 + Double(x) * 0.7))), near = exp(-Double(x - head) / 10)
                for y in 0..<Self.rows { put(x, y, (0.34 + 0.5 * near) * max(0, min(1, h - abs(Double(y) - middle) + 0.5))) }
            }

        case .read:
            // Text with a light moving along it.
            let beam = (time * 38).truncatingRemainder(dividingBy: Double(n) + 40) - 16
            lines { x, l in 0.2 + 0.75 * exp(-pow(Double(x) - beam + Double(l) * 5, 2) / 60) }

        case .summary:
            // Three lines being typed.
            let typed = (time * 34).truncatingRemainder(dividingBy: Double(n) * 2.5 + 30), row = min(2, Int(typed) / n)
            lines { x, l in
                let behind = typed - Double(l * n + x)
                return behind > 0 ? 0.5 + 0.45 * exp(-behind / 9) : 0
            }
            let x = min(n - 1, Int(typed) - row * n)
            for y in 0..<4 { put(x, 2 + row * 4 + y, time.truncatingRemainder(dividingBy: 0.6) < 0.4 ? 1 : 0.5) }

        case .entities:
            // The beam reads a line; names it recognises get a frame.
            let words = Self.words(n, seed: 6), beam = Int((time * 26).truncatingRemainder(dividingBy: Double(n) + 34))
            for x in 0..<n where words[x] >= 0 {
                let found = words[x] % 3 == 1 && beam > x, v = found ? 1 : 0.25
                put(x, 7, v); put(x, 8, v)
                guard found else { continue }
                put(x, 4, 0.55); put(x, 11, 0.55)
                // Sides of the frame stand in the gaps around the word.
                if x == 0 || words[x - 1] < 0 { for y in 5...10 { put(x - 1, y, 0.55) } }
                if x == n - 1 || words[x + 1] < 0 { for y in 5...10 { put(x + 1, y, 0.55) } }
            }
            for k in 0..<6 where beam - k < n { for y in top...last { put(beam - k, y, 0.6 * pow(0.55, Double(k))) } }

        case .moments:
            // Flags rising along the timeline.
            let beam = (time * 26).truncatingRemainder(dividingBy: Double(n) + 40)
            for x in 0..<n {
                put(x, last, x < Int(beam) ? 0.5 : 0.22)
                guard x % 13 == 5 else { continue }
                let up = Int(min(9, max(0, (beam - Double(x)) * 0.8)))
                for y in 0..<up { put(x, last - y - 1, 0.8) }
                guard up == 9 else { continue }
                // The cloth waves.
                for c in 1...6 { for r in 0..<4 { put(x + c, top + r + (sin(time * 6 - Double(c)) > 0.3 ? 1 : 0), 0.95) } }
            }

        case .tasks, .views:
            // Ticks, or speech bubbles, appearing one after another.
            let glyph = kind == .tasks ? Self.tick : Self.bubble
            let step = glyph[0].count + 5, count = max(1, n / step)
            let shown = (time * 2.2).truncatingRemainder(dividingBy: Double(count) + 2)
            for i in 0..<count {
                let v = max(0.12, min(0.85, (shown - Double(i)) * 2)), jump = shown > Double(i) ? Int(2 * max(0, 1 - (shown - Double(i)) * 2)) : 0
                for (r, line) in glyph.enumerated() {
                    for (c, ch) in line.enumerated() where ch == "#" { put(i * step + c, r + top - jump, v) }
                }
            }

        case .draw:
            // A brush goes along and leaves a mosaic behind.
            let brush = progress.map { $0 * Double(n) } ?? (time * 20).truncatingRemainder(dividingBy: Double(n) + 24)
            for x in 0..<n where Double(x) <= brush {
                let wet = exp(-(brush - Double(x)) / 5)
                for y in 1..<Self.rows - 1 {
                    let own = 0.1 + 0.7 * PixelScene.noise(x / 3, y / 3, 31) + 0.08 * sin(time * 2 + 6.3 * PixelScene.noise(x, y, 32))
                    put(x, y, max(own, wet))
                }
            }

        case .done:
            let front = time * 110
            for x in 0..<n where Double(x) <= front {
                for y in top...last { put(x, y, max(0.05, 0.9 * exp(-(front - Double(x)) / 22)) * (0.7 + 0.3 * PixelScene.noise(x, y, 15))) }
            }
        }
    }

    /// For every column the number of the word it belongs to, or -1 for a gap.
    private static func words(_ n: Int, seed: Int) -> [Int] {
        var out: [Int] = [], word = 0
        while out.count < n {
            let length = 3 + Int(PixelScene.noise(word, seed, 21) * 8)
            out += [Int](repeating: word, count: length) + [-1, -1]
            word += 1
        }
        return Array(out.prefix(n))
    }

    @MainActor private static let tick = PixelShape.fine(["....#", "...#.", "#.#..", ".#...", "....."])
    @MainActor private static let bubble = PixelShape.fine(["#######", "#.....#", "#.#.#.#", "#######", ".##...."])

    @MainActor private static var icons: [WorkKind: [String]] = [:]
    @MainActor private static func icon(_ kind: WorkKind) -> [String] {
        if let i = icons[kind] { return i }
        let i = PixelShape.fine(drawing(kind))
        icons[kind] = i
        return i
    }

    private static func drawing(_ kind: WorkKind) -> [String] {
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
