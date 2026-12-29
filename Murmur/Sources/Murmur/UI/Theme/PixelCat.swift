import SwiftUI

/// The cat, alive. The head blinks, moves an ear and meows; the whole cat also swings its tail, and breathes while it sleeps.
struct PixelCat: View {
    var whole = false
    var asleep = false
    /// 0…1, how loud the voice is; the cat says it along.
    var voice: Double?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    private static let frame = 0.2

    var body: some View {
        let first = rows(0)
        let columns = first[0].count
        GeometryReader { g in
            let side = min(g.size.width / CGFloat(columns), g.size.height / CGFloat(first.count))
            SquareField(every: Self.frame, paused: reduceMotion, columns: columns, pitch: side, side: side, steps: 1, smooth: false) { now in
                let rows = rows(reduceMotion ? 0 : Int(now.timeIntervalSince(start) / Self.frame))
                return .init(levels: rows.flatMap { $0.map { $0 == "#" ? 1 : 0 } }, grid: 0)
            }
        }
        .accessibilityHidden(true)
        .aspectRatio(CGFloat(first[0].count) / CGFloat(first.count), contentMode: .fit)
    }

    private func rows(_ tick: Int) -> [String] {
        if asleep { return whole ? CatPose.asleep(breath: tick / 6 % 2 == 1, dream: tick / 6 % 4) : CatPose(shut: true).head }
        // Eight seconds that repeat.
        let t = tick % 40
        var pose = CatPose(shut: [9, 24, 26].contains(t), ear: [15, 17].contains(t), meow: (31...34).contains(t),
                           tail: [0, 1, 0, 2][tick / 3 % 4])
        if let voice {
            pose.meow = voice > 0.25
            pose.ear = false
        }
        return whole ? pose.sitting : pose.head
    }
}

/// Nothing to show here: the cat sleeps and a line says why.
struct CatNotice: View {
    var title: LocalizedStringKey
    var description: Text?

    init(_ title: LocalizedStringKey, description: Text? = nil) {
        self.title = title
        self.description = description
    }

    var body: some View {
        ContentUnavailableView {
            VStack(spacing: 18) {
                PixelCat(whole: true, asleep: true).frame(width: 88)
                Text(title)
            }
        } description: {
            description
        }
    }
}

/// Digits made of squares, for the clock of the recorder.
struct PixelDigits: View {
    var text: String
    var cell: CGFloat = 7

    var body: some View {
        let gap = cell > 5 ? 1.0 : 0.5
        let glyphs = text.map { Self.glyphs[$0] ?? Self.glyphs["0"]! }
        let columns = glyphs.reduce(0) { $0 + $1[0].count } + glyphs.count - 1
        Canvas { ctx, _ in
            var p = Path(), x = 0
            for g in glyphs {
                for (r, line) in g.enumerated() {
                    for (c, mark) in line.enumerated() where mark == "#" {
                        p.addRect(CGRect(x: CGFloat(x + c) * cell, y: CGFloat(r) * cell, width: cell - gap, height: cell - gap))
                    }
                }
                x += g[0].count + 1
            }
            ctx.fill(p, with: .color(Theme.ink))
        }
        .frame(width: CGFloat(columns) * cell, height: 5 * cell)
        .accessibilityElement()
        .accessibilityLabel(text)
    }

    private static let glyphs: [Character: [String]] = [
        "0": ["###", "#.#", "#.#", "#.#", "###"], "1": [".#.", "##.", ".#.", ".#.", "###"],
        "2": ["###", "..#", "###", "#..", "###"], "3": ["###", "..#", "###", "..#", "###"],
        "4": ["#.#", "#.#", "###", "..#", "..#"], "5": ["###", "#..", "###", "..#", "###"],
        "6": ["###", "#..", "###", "#.#", "###"], "7": ["###", "..#", "..#", "..#", "..#"],
        "8": ["###", "#.#", "###", "#.#", "###"], "9": ["###", "#.#", "###", "..#", "###"],
        ":": [".", "#", ".", "#", "."], ".": [".", ".", ".", ".", "#"], ",": [".", ".", ".", ".", "#"],
    ]
}
