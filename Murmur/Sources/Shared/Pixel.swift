import SwiftUI

/// A rectangle whose corners are cut in steps, as if the round corner were drawn with squares.
/// With a radius of half the side it is a pixel circle.
struct PixelRect: InsettableShape {
    var radius: CGFloat
    /// Side of one square of the steps.
    var cell: CGFloat
    var inset: CGFloat = 0

    /// Cards and panels.
    static let card = PixelRect(radius: 9, cell: 3)
    /// Buttons with a label, chips.
    static let pill = PixelRect(radius: 6, cell: 2)
    /// Buttons with an icon.
    static let round = PixelRect(radius: .infinity, cell: 3)

    func inset(by amount: CGFloat) -> PixelRect {
        var s = self
        s.inset += amount
        return s
    }

    func path(in full: CGRect) -> Path {
        let r = full.insetBy(dx: inset, dy: inset)
        guard r.width > 0, r.height > 0 else { return Path() }
        let half = min(full.width, full.height) / 2
        // A big circle gets bigger squares, or its steps would be lost.
        let cell = radius == .infinity ? max(cell, (half / 7).rounded()) : cell
        let count = Int((min(radius, half) / cell).rounded(.down))
        let round = CGFloat(count) * cell
        // How far each row of squares stands back from the side.
        let steps = (0..<count).map { i -> CGFloat in
            let up = round - (CGFloat(i) + 0.5) * cell
            return ((round - (round * round - up * up).squareRoot()) / cell).rounded() * cell
        }
        // The top left corner, from the left side up to the top.
        var corner: [CGPoint] = []
        for i in steps.indices.reversed() {
            corner.append(CGPoint(x: steps[i], y: CGFloat(i + 1) * cell))
            corner.append(CGPoint(x: steps[i], y: CGFloat(i) * cell))
        }
        if corner.isEmpty { corner = [.zero] }
        var p = Path()
        p.addLines(corner.map { CGPoint(x: r.minX + $0.x, y: r.minY + $0.y) }
            + corner.reversed().map { CGPoint(x: r.maxX - $0.x, y: r.minY + $0.y) }
            + corner.map { CGPoint(x: r.maxX - $0.x, y: r.maxY - $0.y) }
            + corner.reversed().map { CGPoint(x: r.minX + $0.x, y: r.maxY - $0.y) })
        p.closeSubpath()
        return p
    }
}

/// Squares from a drawing in text: `#` is ink, anything else is empty.
struct PixelDrawing: View {
    var rows: [String]
    var ink: Color = .primary

    var body: some View {
        let columns = rows.map(\.count).max() ?? 1
        Canvas { ctx, size in
            let side = min(size.width / CGFloat(columns), size.height / CGFloat(rows.count))
            let x0 = (size.width - side * CGFloat(columns)) / 2, y0 = (size.height - side * CGFloat(rows.count)) / 2
            var p = Path()
            for (r, line) in rows.enumerated() {
                for (c, mark) in line.enumerated() where mark == "#" {
                    p.addRect(CGRect(x: x0 + CGFloat(c) * side, y: y0 + CGFloat(r) * side, width: side, height: side))
                }
            }
            // One path without smoothing, or thin seams show between the squares.
            ctx.fill(p, with: .color(ink), style: FillStyle(antialiased: false))
        }
        .aspectRatio(CGFloat(columns) / CGFloat(rows.count), contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// One picture of the cat. The head alone is the one on the icon.
struct CatPose: Equatable {
    var shut = false
    /// The right ear is pressed down for a moment.
    var ear = false
    /// The mouth is open and the sound flies out.
    var meow = false
    /// 0…2, where the tip of the tail is.
    var tail = 0

    var head: [String] {
        [ear ? "#......" : "#.....#", "##...##", "#######", shut ? "#######" : "#.###.#",
         shut ? "#..#..#" : "###.###", meow ? ".##.##." : ".#####."]
    }

    /// The whole cat, sitting: 11 × 11 squares.
    var sitting: [String] {
        let sound = meow ? ["....", "....", "...#", ".#.#", "...#", "...."] : [String](repeating: "....", count: 6)
        let tip = [["..#.", "..#.", "..#."], ["...#", "...#", "..#."], [".#..", "..#.", "..#."]][tail]
        return zip(head, sound).map(+) + zip(["..###..", ".#####.", ".######"], tip).map(+) + [".########..", ".##.##....."]
    }

    /// Curled up; `breath` lifts the back, `dream` is how many of the sleepy squares are out.
    static func asleep(breath: Bool = false, dream: Int = 0) -> [String] {
        ["...........", dream > 1 ? ".........##" : "...........", "...........", dream > 0 ? "........#.." : "...........",
         "#.....#....", breath ? "##...##.##." : "##...##....", breath ? "###########" : "#######.##.",
         "###########", "#..#..#####", "###########", ".#########."]
    }
}
