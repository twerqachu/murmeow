import SwiftUI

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
