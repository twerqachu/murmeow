import SwiftUI

/// A field of squares that never jumps: whenever `key` changes, every square goes over to its new light in its own time.
struct PixelBoard: View {
    var columns: Int
    var rows: Int
    var key: AnyHashable
    /// Something is being made here, so it moves all the time.
    var isBusy = false
    var isAlive = true
    var levels: (_ time: Double) -> [Double]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    @State private var start = Date.now
    @State private var isVisible = true
    @State private var changing = false
    @State private var memory = Memory()

    /// What was last on screen. Not observed: only the drawing itself reads and writes it.
    private final class Memory {
        var key: AnyHashable?
        var shown: [Double] = []
        private var before: [Double] = []
        private var since = -9.0

        func mix(_ new: [Double], _ key: AnyHashable, _ time: Double, _ columns: Int) -> [Double] {
            if self.key != key {
                before = shown
                since = self.key == nil ? -9 : time
                self.key = key
            }
            let age = time - since
            guard age < 0.75, before.count == new.count else { shown = new; return new }
            var out = new
            for i in out.indices {
                let delay: Double = 0.4 * PixelScene.noise(i % columns, i / columns, 77)
                let t: Double = max(0, min(1, (age - delay) / 0.3))
                let from: Double = before[i], step: Double = new[i] - from
                let eased: Double = t * t * (3 - 2 * t)
                // A square that comes to light flares up on the way.
                let flare: Double = step > 0 ? 0.5 * step * sin(Double.pi * t) : 0
                let light: Double = from + step * eased + flare
                out[i] = min(1, light)
            }
            shown = out
            return out
        }
    }

    /// Between two frames.
    private var interval: Double {
        let saving = ProcessInfo.processInfo.isLowPowerModeEnabled
        if changing || isBusy { return saving ? 0.08 : 0.033 }
        return saving ? 0.2 : 0.1
    }

    var body: some View {
        // Where time stands still nothing can go over: the new picture is simply there.
        let still = !isAlive || reduceMotion, paused = still || !isVisible || phase == .background
        TimelineView(.animation(minimumInterval: interval, paused: paused)) { context in
            Canvas { ctx, size in
                let time = context.date.timeIntervalSince(start)
                draw(still ? levels(0) : paused ? levels(time) : memory.mix(levels(time), key, time, columns), in: &ctx, size)
            }
        }
        .aspectRatio(CGFloat(columns) / CGFloat(rows), contentMode: .fit)
        .task(id: key) {
            changing = true
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { changing = false }
        }
        .onScrollVisibilityChange(threshold: 0.05) { isVisible = $0 }
    }

    private func draw(_ levels: [Double], in ctx: inout GraphicsContext, _ size: CGSize) {
        let pitch = min(size.width / (CGFloat(columns) - 0.2), size.height / (CGFloat(rows) - 0.2)), side = pitch * 0.8, steps = 20
        var paths = [Path](repeating: Path(), count: steps + 1)
        for (i, level) in levels.enumerated() {
            paths[Int((max(0, min(1, level)) * Double(steps)).rounded())].addRect(CGRect(x: CGFloat(i % columns) * pitch, y: CGFloat(i / columns) * pitch, width: side, height: side))
        }
        for (step, path) in paths.enumerated() where !path.isEmpty {
            ctx.fill(path, with: .color(Theme.ink.opacity(0.06 + 0.94 * Double(step) / Double(steps))))
        }
    }
}

/// What is seen until there is a picture: drops of light that flow into each other, looking for a shape. Then the
/// drawing itself, as it comes out of the noise.
enum PixelForge {
    /// `strength` is 1 while something is being made and less while it only waits to be asked.
    static func clay(_ columns: Int, _ rows: Int, _ time: Double, strength: Double = 1, seed: Int = 0) -> [Double] {
        let wide = Double(columns) / Double(rows), t = time * (0.35 + 0.65 * strength) + Double(seed % 97)
        // Every seed has places and sizes of its own: time alone would leave two of them looking the same.
        func own(_ k: Int, _ z: Int) -> Double { seed == 0 ? 0 : PixelScene.noise(k, seed % 9973, z) }
        let count = seed == 0 ? 5 : 3 + Int(own(9, 90) * 5)
        let drops = (0..<count).map { k -> (x: Double, y: Double, r: Double) in
            let a = Double(k)
            let across: Double = 0.5 + 0.33 * sin(t * (0.31 + 0.07 * a) + 1.9 * a + 2 * Double.pi * own(k, 91))
            let down: Double = 0.5 + 0.30 * sin(t * (0.43 - 0.05 * a) + 2.7 * a + 2 * Double.pi * own(k, 92))
            let radius: Double = 0.105 + 0.04 * sin(t * 0.6 + 1.3 * a) + (seed == 0 ? 0 : 0.07 * own(k, 93) - 0.03)
            return (wide * across, down, radius)
        }
        var out = [Double](repeating: 0, count: columns * rows)
        for y in 0..<rows {
            for x in 0..<columns {
                let u = (Double(x) + 0.5) / Double(rows), v = (Double(y) + 0.5) / Double(rows)
                var field = 0.0
                for d in drops {
                    let dx = u - d.x, dy = v - d.y
                    field += d.r * d.r / (dx * dx + dy * dy + 0.002)
                }
                let body = max(0, min(1, (field - 0.55) / 0.9)), rim = exp(-pow((field - 0.8) / 0.22, 2))
                // Every square glimmers at its own pace, more so at the edge, where it is not decided yet.
                let own = PixelScene.noise(x, y, 31 + seed), glimmer = 0.5 + 0.5 * sin(time * (1.4 + 2.6 * own) + 40 * own)
                let dust = own > 0.93 ? 0.22 * glimmer : 0
                let inner: Double = body * (0.30 + 0.30 * glimmer), outer: Double = rim * (0.12 + 0.50 * glimmer * glimmer)
                out[y * columns + x] = strength * max(dust, inner + outer)
            }
        }
        return out
    }

    static func levels(_ sketch: ImageEngine.Sketch, _ columns: Int, _ rows: Int, _ time: Double) -> [Double] {
        let across = sketch.columns, down = sketch.lit.count / max(1, across)
        guard across > 0, down > 0 else { return .init(repeating: 0, count: columns * rows) }
        // The less is decided, the more it trembles.
        let doubt = 0.30 * (1 - sketch.done) + 0.05
        return (0..<columns * rows).map { i in
            let x = i % columns, y = i / columns
            let left = x * across / columns, right = max(left + 1, (x + 1) * across / columns), top = y * down / rows, bottom = max(top + 1, (y + 1) * down / rows)
            var sum = 0.0
            for r in top..<bottom { for c in left..<right { sum += Double(sketch.lit[r * across + c]) } }
            let own = PixelScene.noise(x, y, 57)
            let mean = sum / Double((right - left) * (bottom - top)), tremble: Double = 1 + doubt * sin(time * (3 + 4 * own) + 50 * own)
            return max(0, mean * tremble)
        }
    }
}
