import SwiftUI

/// Draws again and again while it is on the screen. On the Mac it stands apart from the page around it: there every
/// frame of a small animation makes SwiftUI go through the whole window, all the rows and buttons included.
/// Takes the size it is given, and no clicks.
struct Ticker<Content: View>: View {
    var every: Double
    var paused = false
    @ViewBuilder var content: (Date) -> Content
    @State private var isShown = false

    init(every: Double, paused: Bool = false, @ViewBuilder content: @escaping (Date) -> Content) {
        (self.every, self.paused, self.content) = (every, paused, content)
    }

    var body: some View {
        let frames = TimelineView(.animation(minimumInterval: every, paused: paused || !isShown)) { content($0.date) }
        Group {
            #if os(macOS)
            Island(content: frames)
            #else
            frames
            #endif
        }
        // A tab that is not in front may be kept alive.
        .onAppear { isShown = true }
        .onDisappear { isShown = false }
    }
}

#if os(macOS)
private struct Island<Content: View>: NSViewRepresentable {
    var content: Content

    final class Host: NSHostingView<Content> {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Host {
        let v = Host(rootView: content)
        v.sizingOptions = []
        v.safeAreaRegions = []
        return v
    }

    func updateNSView(_ v: Host, context: Context) { v.rootView = content }
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: Host, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
}
#endif

/// One shade of ink and everything filled with it.
struct InkLayer: Equatable {
    var path: Path
    var shade: Double
}

/// Ink that moves. On the Mac it is painted straight into its layer, past SwiftUI: a frame costs what is drawn in it and
/// no layout, and a frame like the one before costs nothing. Takes the size it is given, and no clicks.
struct LivingInk: View {
    var every: Double
    var paused = false
    /// Off where squares touch, or thin seams show between them.
    var smooth = true
    var layers: (Date) -> [InkLayer]

    var body: some View {
        #if os(macOS)
        Painter(ink: self).allowsHitTesting(false)
        #else
        Ticker(every: every, paused: paused) { now in
            Canvas { ctx, _ in for l in layers(now) { ctx.fill(l.path, with: .color(Theme.ink.opacity(l.shade)), style: FillStyle(antialiased: smooth)) } }
        }
        #endif
    }

    #if os(macOS)
    private struct Painter: NSViewRepresentable {
        var ink: LivingInk
        func makeNSView(context: Context) -> Surface { Surface(ink) }
        func updateNSView(_ v: Surface, context: Context) { v.ink = ink }
        func sizeThatFits(_ proposal: ProposedViewSize, nsView: Surface, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
        static func dismantleNSView(_ v: Surface, coordinator: ()) { v.stop() }
    }

    private final class Surface: NSView {
        var ink: LivingInk {
            didSet {
                painted = nil
                needsDisplay = true
                if ink.every != oldValue.every || ink.paused != oldValue.paused { run() }
            }
        }
        private var timer: Timer?
        private var painted: [InkLayer]?

        init(_ ink: LivingInk) {
            self.ink = ink
            super.init(frame: .zero)
            wantsLayer = true
            layerContentsRedrawPolicy = .onSetNeedsDisplay
        }
        required init?(coder: NSCoder) { nil }

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); run() }
        override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsDisplay = true }
        override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); needsDisplay = true }

        func stop() { timer?.invalidate(); timer = nil }

        private func run() {
            stop()
            guard window != nil, !ink.paused else { return }
            let t = Timer(timeInterval: ink.every, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.step() } }
            t.tolerance = ink.every / 5
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }

        private func step() {
            // Behind other windows, minimised, scrolled away or in a tab that is not in front there is nobody to see it.
            guard window?.occlusionState.contains(.visible) == true, !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty else { return }
            let next = ink.layers(.now)
            if next != painted { painted = next; needsDisplay = true }
        }

        override func draw(_ dirty: NSRect) {
            guard let c = NSGraphicsContext.current?.cgContext else { return }
            let colour = NSColor(Theme.ink).usingColorSpace(.sRGB) ?? .labelColor
            c.setShouldAntialias(ink.smooth)
            for l in painted ?? ink.layers(.now) {
                c.setFillColor(colour.withAlphaComponent(colour.alphaComponent * l.shade).cgColor)
                c.addPath(l.path.cgPath)
                c.fillPath()
            }
        }
    }
    #endif
}

/// A field of squares that lives.
struct SquareField: View {
    struct Frame {
        var levels: [Double]
        /// How dark an empty square is.
        var grid: Double
    }

    var every: Double
    var paused: Bool
    var columns: Int
    var pitch: CGFloat
    var side: CGFloat
    /// How many shades there are: one fill for each instead of one for each square is several times cheaper.
    var steps = 40
    var smooth = true
    var frame: (Date) -> Frame

    var body: some View { LivingInk(every: every, paused: paused, smooth: smooth) { layers(frame($0)) } }

    private func layers(_ f: Frame) -> [InkLayer] {
        var paths = [Path](repeating: Path(), count: steps + 1)
        for (i, level) in f.levels.enumerated() {
            paths[Int((max(0, min(1, level)) * Double(steps)).rounded())]
                .addRect(CGRect(x: CGFloat(i % columns) * pitch, y: CGFloat(i / columns) * pitch, width: side, height: side))
        }
        return paths.enumerated().map { InkLayer(path: $1, shade: f.grid + (1 - f.grid) * Double($0) / Double(steps)) }.filter { !$0.path.isEmpty && $0.shade > 0 }
    }
}
