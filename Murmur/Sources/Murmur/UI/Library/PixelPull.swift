import SwiftUI

/// Pull to refresh, drawn by the strip itself: the pull reveals more squares above it, which light up
/// from the middle; letting go sends rings through them until the refresh is over.
/// Pure maths, like `PixelScene`.
struct PixelPull {
    /// 0…1 and a little more: 1 is far enough to refresh.
    var amount: Double
    /// Seconds since letting go, nil while only pulling.
    var refreshing: Double?
    /// 1 → 0 after the refresh, so that the rings fade instead of stopping.
    var fade = 1.0

    /// Laid over `base`, the five usual rows; the result has `extra` more rows on top.
    func frame(over base: [Double], columns: Int, extra: Int, time: Double) -> [Double] {
        let rows = PixelScene.rows + extra
        let centre = Double(columns - 1) / 2, p = max(0, min(1, amount))
        var out = [Double](repeating: 0, count: columns * rows)
        for row in 0..<rows {
            for col in 0..<columns {
                let under = row >= extra ? base[(row - extra) * columns + col] : 0
                let side = abs(Double(col) - centre) / centre
                let up = Double(rows - 1 - row)
                var v = 0.0
                if refreshing == nil || refreshing! < 0.5 {
                    // A hill of light: from the middle to the sides, from the bottom to the top.
                    let hill = (p * 1.9 - side) * Double(rows)
                    let lit = max(0, min(1, hill - up + 0.4))
                    // Restless until the pull is far enough, then steady and bright.
                    let restless = 0.35 + 0.4 * p + 0.25 * sin(time * 9 + PixelScene.noise(col, rows - 1 - row, 31) * 6.3)
                    v = lit * (p >= 1 ? 0.92 + 0.08 * sin(time * 14) : max(0.15, restless * 0.85))
                }
                if let age = refreshing {
                    v *= max(0, 1 - age / 0.5)
                    let d = hypot(Double(col) - centre, (up - 2) * 1.3)
                    // A new ring every 0.6 s.
                    for k in 0...max(0, Int(age / 0.6)) {
                        let front = (age - Double(k) * 0.6) * 24
                        guard front < centre + 8 else { continue }
                        v = max(v, 0.95 * exp(-pow(d - front, 2) / 3.5))
                    }
                    v *= fade
                }
                // The usual picture steps back while the pull is on.
                let rest = refreshing == nil ? 1 - 0.75 * p : 1 - 0.75 * fade
                out[row * columns + col] = min(1, max(v, under * rest))
            }
        }
        return out
    }
}

/// How far the list is pulled. Its own object, so that only the strip redraws while a finger moves.
@MainActor @Observable
final class PullState {
    #if os(macOS)
    /// A Mac list gives way far less: a long two-finger pull moves it by about 45 points.
    static let distance: CGFloat = 28
    #else
    static let distance: CGFloat = 84
    #endif

    private(set) var distance: CGFloat = 0
    private(set) var armed = false
    private(set) var began: Date?
    private(set) var ended: Date?
    /// Counts refreshes, for the haptic.
    private(set) var count = 0
    @ObservationIgnored private var held = false
    @ObservationIgnored private var lastArmed: Date?

    var isRefreshing: Bool { began != nil && ended == nil }

    func moved(to d: CGFloat, refresh: @escaping () async -> Void) {
        let d = max(0, d.rounded())
        if d != distance { distance = d }
        // Only a finger can arm it, not a list flying into its top edge.
        let now = held && !isRefreshing && d >= Self.distance
        if now != armed { armed = now }
        #if os(macOS)
        // A Mac reports the end of the gesture only after the list has sprung back, so letting go
        // is told by the spring: it is much quicker than fingers moving back.
        if now { lastArmed = .now }
        if held, d < Self.distance * 0.6, let at = lastArmed {
            lastArmed = nil
            if -at.timeIntervalSinceNow < 0.25 { start(refresh) }
        }
        #endif
    }

    func phase(_ phase: ScrollPhase, refresh: @escaping () async -> Void) {
        let was = held
        held = phase == .tracking || phase == .interacting
        if was, !held, armed { start(refresh) }
        armed = held && armed
    }

    func start(_ refresh: @escaping () async -> Void) {
        guard !isRefreshing else { return }
        began = .now
        ended = nil
        count += 1
        Task {
            // Long enough to be seen even when there is nothing to fetch.
            async let least: Void? = try? Task.sleep(for: .seconds(1.5))
            await refresh()
            _ = await least
            ended = .now
            #if DEBUG
            print("[Murmur] refreshed", began.map { Date.now.timeIntervalSince($0) } ?? 0)
            #endif
        }
    }
}

extension View {
    /// Refreshes when the scroll view is pulled down and let go; `PixelField` shows the pull.
    func pixelRefresh(_ pull: PullState, action: @escaping () async -> Void) -> some View {
        onScrollGeometryChange(for: CGFloat.self) { -($0.contentOffset.y + $0.contentInsets.top) } action: { _, d in pull.moved(to: d, refresh: action) }
            .onScrollPhaseChange { _, phase in pull.phase(phase, refresh: action) }
            .sensoryFeedback(.impact(weight: .medium), trigger: pull.armed) { _, armed in armed }
            .sensoryFeedback(.success, trigger: pull.ended) { _, ended in ended != nil }
            .accessibilityAction(named: "Обновить") { pull.start(action) }
    }
}

#if DEBUG && os(macOS)
/// Testing hook: `-MurmurPull 3` pulls the list as two fingers would, 3 s after launch, and holds it for 3 s.
@MainActor enum PullRehearsal {
    static func run() async {
        guard let hold = UserDefaults.standard.string(forKey: "MurmurPull").flatMap(Double.init) else { return }
        try? await Task.sleep(for: .seconds(3))
        // The list appears twice while the app starts; the first time is cut short.
        guard !Task.isCancelled, let window = NSApp.windows.first(where: \.isVisible), let screen = NSScreen.screens.first else { return }
        func send(_ phase: Int64, _ dy: Int32) {
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: dy, wheel2: 0, wheel3: 0) else { return }
            e.location = CGPoint(x: window.frame.midX + 80, y: screen.frame.maxY - window.frame.midY)
            e.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
            e.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
            e.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.windowNumber))
            e.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.windowNumber))
            if let event = NSEvent(cgEvent: e) { window.sendEvent(event) }
        }
        send(1, 4)
        for _ in 0..<40 { try? await Task.sleep(for: .milliseconds(16)); send(2, 22) }
        print("[Murmur] pull held")
        try? await Task.sleep(for: .seconds(hold))
        send(4, 0)
        print("[Murmur] pull released")
    }
}
#endif
