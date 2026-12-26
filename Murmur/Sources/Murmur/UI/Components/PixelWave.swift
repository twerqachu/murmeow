import SwiftUI

/// The voice in the same squares as the covers: the field is always there, sound lights it from the middle line up and
/// down, brightest inside and paler towards the tips.
private struct WaveField {
    var columns: Int
    var rows: Int
    private(set) var light: [Double]

    init(_ size: CGSize, pitch: CGFloat) {
        columns = max(1, Int(size.width / pitch))
        // The middle line needs as many squares above as below.
        rows = max(1, (Int(size.height / pitch) - 1) / 2 * 2 + 1)
        light = .init(repeating: 0, count: columns * rows)
    }

    /// `height` from 0 to 1, how far from the middle the column reaches; never less than the middle square.
    mutating func column(_ x: Int, height: Double, strength: Double, tip: Double) {
        let middle = rows / 2, reach = height * Double(middle)
        for y in 0..<rows {
            let away = Double(abs(y - middle)), cover = min(1, max(0, reach + 1 - away))
            guard cover > 0 else { continue }
            let fade = away / Double(max(1, middle))
            add(x, y, cover * (strength + (tip - strength) * fade))
        }
    }

    mutating func add(_ x: Int, _ y: Int, _ v: Double) {
        guard x >= 0, x < columns, y >= 0, y < rows else { return }
        light[y * columns + x] = max(light[y * columns + x], v)
    }

    @MainActor func draw(in ctx: inout GraphicsContext, _ size: CGSize) {
        let across = size.width / (CGFloat(columns) - 0.2), pitch = min(across, size.height / (CGFloat(rows) - 0.2))
        let side = pitch * 0.8, top = (size.height - pitch * CGFloat(rows) + pitch * 0.2) / 2, steps = 16
        var paths = [Path](repeating: Path(), count: steps + 1)
        for (i, v) in light.enumerated() {
            paths[Int((max(0, min(1, v)) * Double(steps)).rounded())].addRect(CGRect(x: CGFloat(i % columns) * across, y: top + CGFloat(i / columns) * pitch, width: side, height: side))
        }
        for (step, path) in paths.enumerated() where !path.isEmpty {
            ctx.fill(path, with: .color(Theme.ink.opacity(0.06 + 0.94 * Double(step) / Double(steps))))
        }
    }
}

/// A recording that can be played. What has been heard is lit; while it plays, light runs through it towards the
/// playhead, which throws sparks.
struct WaveformBars: View {
    var samples: [Float]
    /// 0…1 portion already played.
    var progress: Double = 1
    var isPlaying = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        let moves = isPlaying && !reduceMotion
        TimelineView(.animation(minimumInterval: ProcessInfo.processInfo.isLowPowerModeEnabled ? 0.1 : 0.04, paused: !moves)) { context in
            Canvas { ctx, size in
                guard !samples.isEmpty else { return }
                let field = Self.field(samples, progress, moves ? context.date.timeIntervalSince(start) : nil, size)
                field.draw(in: &ctx, size)
            }
        }
    }

    private static func field(_ samples: [Float], _ progress: Double, _ time: Double?, _ size: CGSize) -> WaveField {
        var f = WaveField(size, pitch: 3.4)
        let head = progress * Double(f.columns), count = samples.count
        for x in 0..<f.columns {
            // Neighbours share a column where there is little room, and one sample fills several where there is much.
            let from = x * count / f.columns, to = max(from + 1, (x + 1) * count / f.columns)
            var height = Double(samples[from..<min(count, to)].max() ?? 0)
            let heard = Double(x) + 0.5 <= head, away = head - Double(x) - 0.5
            var strength = heard ? 0.95 : 0.30
            if let time {
                let near = exp(-away * away / 7)
                height *= 1 + near * (0.25 + 0.35 * sin(time * 11 + Double(x)))
                if heard { strength -= 0.22 * (0.5 + 0.5 * sin(Double(x) * 0.42 - time * 5)) * (1 - near) }
            }
            f.column(x, height: min(1, height), strength: strength, tip: heard ? 0.45 : 0.14)
        }
        guard progress > 0, progress < 1 else { return f }
        let x = min(f.columns - 1, Int(head))
        for y in 0..<f.rows { f.add(x, y, 0.32) }
        f.add(x, f.rows / 2, 1)
        guard let time else { return f }
        // Sparks fly off behind the playhead and go out.
        for k in 0..<10 {
            let life = 0.7 + 0.6 * PixelScene.noise(k, 1, 5), turn = time / life + PixelScene.noise(k, 2, 5), age = turn - turn.rounded(.down)
            let round = Int(turn), side: Double = k % 2 == 0 ? 1 : -1
            let dx = -age * (3 + 9 * PixelScene.noise(k, round, 6)), dy = side * (1 + age * Double(f.rows / 2) * (0.4 + 0.7 * PixelScene.noise(k, round, 7)))
            f.add(Int(head + dx), f.rows / 2 + Int(dy.rounded()), 0.75 * (1 - age))
        }
        return f
    }
}

/// The voice as it is being recorded: it comes in on the right and fades to the left. In silence the middle line ripples.
struct LiveWaveform: View {
    var levels: [Float]
    var active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.05, paused: !active || reduceMotion)) { context in
            Canvas { ctx, size in
                let field = Self.field(levels, context.date.timeIntervalSince(start), size)
                field.draw(in: &ctx, size)
            }
        }
        .opacity(active ? 1 : 0.45)
        .animation(Theme.motion, value: active)
    }

    private static func field(_ levels: [Float], _ time: Double, _ size: CGSize) -> WaveField {
        var f = WaveField(size, pitch: 7)
        guard !levels.isEmpty else { return f }
        // Neighbouring levels share a column; always the same ones, so that nothing flickers.
        let share = max(1, (levels.count + f.columns - 1) / f.columns), filled = levels.count / share
        for i in 0..<f.columns {
            let back = f.columns - 1 - i, age = Double(back) / Double(f.columns)
            let end = levels.count - back * share
            let loud = back < filled && end > 0 ? Double(levels[max(0, end - share)..<end].max() ?? 0) : 0
            let calm = max(0, 1 - loud * 6), ripple = 0.10 * calm * (0.5 + 0.5 * sin(Double(i) * 0.38 + time * 3.2)) * (1 - age)
            let strength = (1 - 0.72 * age) * (1 - 0.35 * calm)
            f.column(i, height: min(1, loud + ripple), strength: strength, tip: strength * 0.42)
            // What was loud leaves dust above and below.
            guard loud > 0.35 else { continue }
            let reach = Int(loud * Double(f.rows / 2)) + 2
            for side in [-1, 1] {
                let own = PixelScene.noise(i + Int(time * 4), side, 9)
                if own > 0.55 { f.add(i, f.rows / 2 + side * (reach + Int(own * 3) - 1), 0.4 * own * (1 - age)) }
            }
        }
        return f
    }
}
