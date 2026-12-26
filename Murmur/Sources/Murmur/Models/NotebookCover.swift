import CoreGraphics
import Foundation

/// The square picture of a notebook, in the squares of the strip above the library.
struct NotebookCover: Codable, Hashable {
    static let side = 32

    /// What the model has drawn, in English; nil as long as it has not, and for what is drawn by hand.
    var subject: String?
    /// Everything drawn before, so that "another one" is another one.
    var before: [String]?
    var seed: Int
    /// Lines of `#`, `+` and `.`. Without them a little creature grown from `seed` stands in.
    var drawn: [String]?
    /// By the user, so it no longer follows the recordings.
    var isChosen = false
    /// The name and the number of recordings it was drawn for.
    var name: String?
    var count: Int?

    init(subject: String? = nil, seed: Int, drawn: [String]? = nil, isChosen: Bool = false) {
        self.subject = subject
        self.seed = seed
        self.drawn = drawn
        self.isChosen = isChosen
    }

    private enum Key: String, CodingKey { case subject, before, seed, drawn, isChosen, name, count, motif }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        subject = try c.decodeIfPresent(String.self, forKey: .subject)
        before = try c.decodeIfPresent([String].self, forKey: .before)
        seed = try c.decodeIfPresent(Int.self, forKey: .seed) ?? 0
        drawn = try c.decodeIfPresent([String].self, forKey: .drawn)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        count = try c.decodeIfPresent(Int.self, forKey: .count)
        // For a short while covers were taken from a set. Those are drawn anew.
        isChosen = try c.decodeIfPresent(Bool.self, forKey: .isChosen) ?? false && (drawn != nil || !c.contains(.motif))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: Key.self)
        try c.encodeIfPresent(subject, forKey: .subject)
        try c.encodeIfPresent(before, forKey: .before)
        try c.encode(seed, forKey: .seed)
        try c.encodeIfPresent(drawn, forKey: .drawn)
        try c.encode(isChosen, forKey: .isChosen)
        try c.encodeIfPresent(name, forKey: .name)
        try c.encodeIfPresent(count, forKey: .count)
    }

    /// Under another name, or with twice as much inside, it is time for a new one; not with every recording.
    static func isDue(_ n: Notebook) -> Bool {
        guard n.name.contains(where: \.isLetter) else { return false }
        guard let c = n.cover else { return true }
        // Those drawn in larger squares by an earlier version are drawn again.
        return !c.isChosen && (c.drawn?.count != side || c.name != n.name || n.entries.count >= max(3, 2 * (c.count ?? 0)))
    }

    /// The same for the same notebook on every launch, unlike `hashValue`.
    static func seed(_ id: UUID) -> Int {
        Int(id.uuidString.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 } % 1_000_000)
    }

    /// All lines, the picture in the middle.
    var lines: [[Character]] {
        var out = [[Character]](repeating: .init(repeating: ".", count: Self.side), count: Self.side)
        let art = drawn ?? Self.pattern(seed)
        let top = (Self.side - art.count) / 2, left = (Self.side - (art.first?.count ?? 0)) / 2
        for (y, line) in art.enumerated() {
            for (x, c) in line.enumerated() where (0..<Self.side).contains(top + y) && (0..<Self.side).contains(left + x) { out[top + y][left + x] = c }
        }
        return out
    }

    /// A little creature: the right half mirrors the left one, denser towards the middle.
    static func pattern(_ seed: Int) -> [String] {
        (0..<18).map { y in
            let half = (0..<9).map { x -> Character in
                let edge = 0.20 + 0.08 * Double(x) - 0.03 * abs(Double(y) - 8.5)
                let n = PixelScene.noise(x, y, 900 + seed)
                return n < edge ? "#" : n < edge + 0.14 ? "+" : "."
            }
            return String(half + half.reversed())
        }
    }

    /// All squares, row by row, with a star in the sky for every recording. `age` is since the picture has changed.
    func frame(stars: [UUID] = [], time: Double = 0, age: Double = 9) -> [Double] {
        let n = Self.side, lines = lines
        var out = [Double](repeating: 0, count: n * n)
        func isFree(_ x: Int, _ y: Int) -> Bool {
            (max(0, y - 1)...min(n - 1, y + 1)).allSatisfy { b in (max(0, x - 1)...min(n - 1, x + 1)).allSatisfy { a in lines[b][a] == "." } }
        }
        if drawn == nil || subject != nil {
            for y in 0..<n { for x in 0..<n where isFree(x, y) { out[y * n + x] = 0.5 * PixelScene.star(x + seed % 997, y, time) } }
            for star in stars.prefix(24) {
                let own = Self.seed(star)
                // The first free place on its own way through the sky; a full sky takes no more.
                guard let at = (0..<12).lazy.map({ t in (Int(PixelScene.noise(own, t, 5) * Double(n)), Int(PixelScene.noise(own, t, 6) * Double(n))) })
                    .first(where: { isFree($0.0, $0.1) && out[$0.1 * n + $0.0] < 0.3 }) else { continue }
                let glint = 0.5 + 0.5 * sin(time * (0.5 + PixelScene.noise(own, 1, 7)) + 6.3 * PixelScene.noise(own, 2, 7))
                out[at.1 * n + at.0] = 0.34 + 0.3 * glint
            }
        }
        for y in 0..<n {
            for x in 0..<n where lines[y][x] != "." {
                let delay = PixelScene.noise(x, y, 50 + seed)
                let there = max(0, min(1, (age - 0.6 * delay) / 0.3))
                // The dimmer squares breathe.
                let level = lines[y][x] == "#" ? 1 : 0.42 + 0.14 * sin(time * 1.3 + 6.3 * delay)
                out[y * n + x] = max(out[y * n + x], level * there)
            }
        }
        return out
    }

    /// A drawing or a photo in squares of three shades. Whatever fills the edges is the empty background, and what stands
    /// before it fills the cover. nil when nothing does, or when there is no background.
    static func squares(of image: CGImage) -> [String]? { laidOut(image)?.lines }

    /// The same with a mark from 0 to 1 for how well it reads: a thing cut off by the edge of the sheet, a full block,
    /// a few thin lines, rags or one flat shade say little in so few squares.
    static func laidOut(_ image: CGImage) -> (lines: [String], mark: Double)? {
        let n = side, m = 192
        guard let ctx = CGContext(data: nil, width: m, height: m, bitsPerComponent: 8, bytesPerRow: m, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return nil }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: m, height: m))
        ctx.interpolationQuality = .high
        // The middle square.
        let w = Double(image.width), h = Double(image.height), k = Double(m) / min(w, h)
        ctx.draw(image, in: CGRect(x: (Double(m) - w * k) / 2, y: (Double(m) - h * k) / 2, width: w * k, height: h * k))
        guard let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let grey = (0..<m * m).map { Double(data[$0]) }
        let edge = grey.indices.filter { $0 / m < 3 || $0 / m >= m - 3 || $0 % m < 3 || $0 % m >= m - 3 }.map { grey[$0] }.sorted()
        let ground = edge[edge.count / 2], far = grey.map { abs($0 - ground) }, most = far.sorted()[m * m * 99 / 100]
        guard most > 25 else { return nil }
        let on = figure(grey, far, m)
        var x0 = m, x1 = -1, y0 = m, y1 = -1
        for i in on.indices where on[i] { x0 = min(x0, i % m); x1 = max(x1, i % m); y0 = min(y0, i / m); y1 = max(y1, i / m) }
        guard x1 > x0, y1 > y0 else { return nil }
        // One empty square is left all around.
        let size = Double(max(x1 - x0, y1 - y0) + 1), cell = size / Double(n - 2)
        let left = Double(x0 + x1 + 1 - Int(size)) / 2 - cell, top = Double(y0 + y1 + 1 - Int(size)) / 2 - cell
        guard cell >= 1 else { return nil }
        // How dark each square is; nil where there is nothing.
        var ink = [Double?](repeating: nil, count: n * n)
        for row in 0..<n {
            for column in 0..<n {
                var all = 0, covered = 0, sum = 0.0
                for y in Int(top + Double(row) * cell)..<Int(top + Double(row + 1) * cell) {
                    for x in Int(left + Double(column) * cell)..<Int(left + Double(column + 1) * cell) {
                        all += 1
                        if (0..<m).contains(x), (0..<m).contains(y), on[y * m + x] { covered += 1; sum += far[y * m + x] }
                    }
                }
                if all > 0, Double(covered) / Double(all) > 0.42 { ink[row * n + column] = sum / Double(covered) }
            }
        }
        // Set against its surroundings, so that a line on something pale and a gleam on something dark both stay.
        let sharp = ink.indices.map { i -> Double? in
            guard let own = ink[i] else { return nil }
            var near: [Double] = []
            for y in max(0, i / n - 2)...min(n - 1, i / n + 2) { for x in max(0, i % n - 2)...min(n - 1, i % n + 2) { if let v = ink[y * n + x] { near.append(v) } } }
            return max(0, min(255, own + 1.2 * (own - near.reduce(0, +) / Double(near.count))))
        }
        let dark = divide(sharp.compactMap(\.self))
        let out = (0..<n).map { row in String((0..<n).map { column -> Character in sharp[row * n + column].map { $0 > dark ? "#" : "+" } ?? "." }) }
        let lit = out.joined().count { $0 != "." }
        guard lit > n * n / 14, lit < n * n * 3 / 4 else { return nil }
        let cut = Double(on.indices.count { on[$0] && ($0 / m < 2 || $0 / m >= m - 2 || $0 % m < 2 || $0 % m >= m - 2) }) / Double(m)
        let at = out.map(Array.init), clear: [Character] = Array(repeating: ".", count: n)
        var outline = 0, speckle = 0
        for y in 0...n {
            for x in 0...n {
                let here = y < n && x < n ? at[y][x] : ".", left = y < n && x > 0 ? at[y][x - 1] : ".", up = (y > 0 && x < n ? at[y - 1] : clear)[min(x, n - 1)]
                for other in [left, up] where other != here { if other == "." || here == "." { outline += 1 } else { speckle += 1 } }
            }
        }
        // A square is 1, a cat or a guitar about 1.6, rags are 2 and more.
        let ragged = Double(outline) / (4 * Double(lit).squareRoot()), noise = Double(speckle) / Double(lit), area = Double(lit) / Double(n * n)
        let bright = Double(out.joined().count { $0 == "#" }) / Double(lit)
        let mark = 1 - min(0.5, 4 * cut) - min(0.5, max(0, ragged - 1.7)) - min(0.3, 2 * max(0, 1.25 - ragged)) - min(0.3, max(0, noise - 0.6))
            - min(0.3, 1.2 * max(0, 0.35 - bright)) - min(0.4, 4 * max(0, 0.18 - area))
        return (out, max(0, mark))
    }

    /// Where the dark of a thing parts from its pale (Otsu's method), so that both shades are always used.
    private static func divide(_ v: [Double]) -> Double {
        var count = [Double](repeating: 0, count: 256)
        for x in v { count[Int(max(0, min(255, x)))] += 1 }
        let total = Double(v.count), all = count.indices.reduce(0) { $0 + Double($1) * count[$1] }
        var below = 0.0, sum = 0.0, best = (gap: -1.0, at: 128.0)
        for i in count.indices {
            below += count[i]
            sum += Double(i) * count[i]
            guard below > 0, below < total else { continue }
            let d = sum / below - (all - sum) / (total - below), gap = below * (total - below) * d * d
            if gap > best.gap { best = (gap, Double(i)) }
        }
        return best.at
    }

    /// What stands before the background. The background is poured in from the edges and runs over soft shadows, but not
    /// over an outline: so the pale inside of a thing belongs to it. Specks, birds and signatures are left out.
    private static func figure(_ grey: [Double], _ far: [Double], _ m: Int) -> [Bool] {
        let open = grey.indices.map { i -> Bool in
            let x = i % m, y = i / m
            // The faint edge of a drawn sheet of paper is no outline.
            if far[i] < 12 { return true }
            guard far[i] < 90 else { return false }
            let near = [grey[i], grey[y * m + max(0, x - 1)], grey[y * m + min(m - 1, x + 1)], grey[max(0, y - 1) * m + x], grey[min(m - 1, y + 1) * m + x]]
            return near.max()! - near.min()! < 9
        }
        /// Everything that can be reached from these.
        func spread(_ from: [Int], over allowed: [Bool], _ seen: inout [Bool]) -> [Int] {
            var found = from.filter { allowed[$0] && !seen[$0] }, next = 0
            for i in found { seen[i] = true }
            while next < found.count {
                let i = found[next], x = i % m
                next += 1
                for j in [x > 0 ? i - 1 : -1, x < m - 1 ? i + 1 : -1, i - m, i + m] where j >= 0 && j < m * m && allowed[j] && !seen[j] { seen[j] = true; found.append(j) }
            }
            return found
        }
        var outside = [Bool](repeating: false, count: m * m)
        _ = spread(grey.indices.filter { $0 / m == 0 || $0 / m == m - 1 || $0 % m == 0 || $0 % m == m - 1 }, over: open, &outside)
        let inside = outside.map { !$0 }
        var seen = outside, parts: [[Int]] = []
        for i in inside.indices where !seen[i] { parts.append(spread([i], over: inside, &seen)) }
        let largest = parts.map(\.count).max() ?? 0
        var on = [Bool](repeating: false, count: m * m)
        for p in parts where p.count * 12 >= largest { for i in p { on[i] = true } }
        return on
    }
}
