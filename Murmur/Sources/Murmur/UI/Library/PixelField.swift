import SwiftUI

/// Living strip of small squares above the library, sixteen rows high and as wide as the screen.
/// Idle, it is the starry sky of `PixelScene` with a cat walking by; while the app works, `PixelWork` shows what is being done;
/// what the user does gathers the stars into a `PixelImage`. A touch makes a surprise picture, a pull of the list stretches it (`PixelPull`).
struct PixelField: View {
    var recordings: [Recording]
    var activity: Activity?
    var pull: PullState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var phase
    private let scene = PixelScene()
    @State private var start = Date.now
    @State private var ripples: [(at: Date, point: CGPoint)] = []
    @State private var visible = true
    @State private var width: CGFloat = 390
    /// The picture being shown and the one it is replacing.
    @State private var work: PixelWork?
    @State private var previous: PixelWork?
    @State private var changed = Date.distantPast

    /// The picture of the last action, over everything else.
    @State private var image: PixelImage?
    @State private var imageStart = Date.distantPast
    @State private var surprise = Int.random(in: 0..<PixelShape.surprises.count)

    private let gap: CGFloat = 1.25
    /// A quiet sky does not need many frames.
    private var interval: Double {
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return 1 / 8 }
        return image != nil ? 1 / 30 : work == nil && ripples.isEmpty && pull.distance == 0 && !pull.isRefreshing ? 1 / 14 : 1 / 30
    }

    /// Squares are stretched slightly so that whole ones fill the width exactly.
    private var columns: Int { max(12, Int((width + gap) / 6)) }
    private var pitch: CGFloat { (width + gap) / CGFloat(columns) }
    private var height: CGFloat { pitch * CGFloat(PixelScene.rows) - gap }

    var body: some View {
        TimelineView(.animation(minimumInterval: interval, paused: reduceMotion || !visible || phase == .background)) { context in
            let extra = extra, distance = pull.distance, began = pull.began, ended = pull.ended
            Canvas { ctx, _ in draw(&ctx, at: context.date, extra: extra, distance: distance, began: began, ended: ended) }
                .frame(height: height + CGFloat(extra) * pitch)
        }
        // The pulled out rows grow upwards, into the space the pull opens.
        .frame(height: height, alignment: .bottom)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .contentShape(.rect)
        .onTapGesture { point in
            ripple(at: point)
            surprise = (surprise + 1) % PixelShape.surprises.count
            show(PixelShape.surprises[surprise], at: point.x / pitch)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: ripples.last?.at)
        .onScrollVisibilityChange(threshold: 0.05) { visible = $0 }
        .onDisappear { visible = false }
        .onAppear { visible = true }
        .onChange(of: recordings.first?.id) { old, new in
            // A new recording announces itself.
            if old != new, new != nil { ripple(at: CGPoint(x: width * 0.3, y: height / 2)) }
        }
        .onChange(of: PixelStage.shared.number, initial: true) { showAction() }
        .onChange(of: visible) { showAction() }
        .task(id: imageStart) {
            guard image != nil else { return }
            try? await Task.sleep(for: .seconds(PixelImage.duration))
            if !Task.isCancelled { image = nil }
        }
        .task(id: ripples.last?.at) {
            guard !ripples.isEmpty else { return }
            try? await Task.sleep(for: .seconds(1.7))
            if !Task.isCancelled { ripples = [] }
        }
        .onChange(of: activity, initial: true) { old, new in show(new, after: old) }
        .task(id: work?.kind) {
            guard work?.kind == .done else { return }
            try? await Task.sleep(for: .seconds(1.8))
            if !Task.isCancelled { replace(with: nil) }
        }
        .onChange(of: pull.ended) { _, ended in
            // Whatever the refresh has brought shows itself; otherwise a tick.
            if ended != nil, activity == nil, !reduceMotion { replace(with: PixelWork(kind: .done)) }
        }
        .accessibilityHidden(true)
    }

    private var extra: Int { max(0, min(32, Int(pull.distance / pitch))) }

    private func showAction() {
        guard visible, let shape = PixelStage.shared.take() else { return }
        show(shape)
    }

    private func show(_ shape: PixelShape, at column: Double? = nil) {
        image = PixelImage(shape: shape, centre: column, seed: Int.random(in: 0..<1000) * 100)
        imageStart = .now
    }

    private func show(_ a: Activity?, after old: Activity?) {
        guard let a else {
            // Finished work ends with a tick before the sky comes back.
            if let old, old.kind != .offline { replace(with: PixelWork(kind: .done)) } else { replace(with: nil) }
            return
        }
        var next = PixelWork(kind: a.kind, progress: a.progress)
        if a.kind == .listen {
            next.wave = work?.kind == .listen && old?.recordingID == a.recordingID ? work!.wave
                : recordings.first { $0.id == a.recordingID }?.waveform ?? []
        }
        if work?.kind == next.kind { work = next } else { replace(with: next) }
    }

    private func replace(with next: PixelWork?) {
        previous = work
        work = next
        changed = .now
    }

    private func draw(_ ctx: inout GraphicsContext, at date: Date, extra: Int, distance: CGFloat, began: Date?, ended: Date?) {
        let columns = columns, pitch = pitch
        let rings = ripples.map {
            PixelScene.Ripple(age: date.timeIntervalSince($0.at), column: $0.point.x / pitch - 0.5, row: $0.point.y / pitch - 0.5)
        }.filter { $0.age >= 0 && $0.age < 1.6 }
        let time = date.timeIntervalSince(start), age = date.timeIntervalSince(changed)
        func picture(_ w: PixelWork?) -> [Double] {
            guard let w else {
                let sky = scene.frame(columns: columns, time: time, ripples: rings)
                guard !reduceMotion, let cat = scene.cat(columns: columns, time: time) else { return sky }
                return zip(sky, cat).map(max)
            }
            let base = w.frame(columns: columns, time: w.kind == .done ? max(0, age) : time)
            return rings.isEmpty ? base : zip(base, scene.rings(rings, columns: columns)).map(max)
        }
        var levels = picture(work)
        if age < 0.7, !reduceMotion {
            // Every square goes over in its own time, from the left to the right.
            let before = picture(previous)
            for i in levels.indices {
                let own = 0.25 * PixelScene.noise(i % columns, i / columns, 77) + 0.15 * Double(i % columns) / Double(columns)
                let t = max(0, min(1, (age - own) / 0.3)), k = t * t * (3 - 2 * t)
                levels[i] = before[i] * (1 - k) + levels[i] * k
            }
        }
        // The empty squares almost vanish while the sky is quiet.
        var grid = work == nil ? 0.035 : 0.05
        if let image {
            // Without motion the picture just stands there.
            let age = reduceMotion ? 1 : date.timeIntervalSince(imageStart), sky = PixelImage.sky(age)
            levels = zip(levels, image.frame(columns: columns, age: age)).map { max($0 * sky, $1) }
        }
        let fade = ended.map { max(0, 1 - date.timeIntervalSince($0) / 0.5) } ?? 1
        let refreshing = began.flatMap { fade > 0 && !reduceMotion ? max(0, date.timeIntervalSince($0)) : nil }
        if distance > 0 || refreshing != nil {
            grid = 0.05
            levels = PixelPull(amount: Double(distance / PullState.distance), refreshing: refreshing, fade: fade)
                .frame(over: levels, columns: columns, extra: extra, time: reduceMotion ? 0 : time)
        }
        let side = pitch - gap
        // One fill per brightness step instead of one per square: several times cheaper.
        let steps = 40, ink = Theme.ink
        var paths = [Path](repeating: Path(), count: steps + 1)
        for (i, level) in levels.enumerated() {
            paths[Int((level * Double(steps)).rounded())]
                .addRect(CGRect(x: CGFloat(i % columns) * pitch, y: CGFloat(i / columns) * pitch, width: side, height: side))
        }
        for (step, path) in paths.enumerated() where !path.isEmpty {
            ctx.fill(path, with: .color(ink.opacity(grid + (1 - grid) * Double(step) / Double(steps))))
        }
    }

    private func ripple(at point: CGPoint) {
        guard !reduceMotion else { return }
        ripples = ripples.filter { $0.at.timeIntervalSinceNow > -2 }.suffix(4) + [(Date.now, point)]
    }
}
