import SwiftUI

/// Monochrome design: ink on paper, a cat that keeps company, restrained motion. Pictures are made of squares (the cat,
/// the sound, the covers); buttons, switches and tabs are the system's own. Colour never carries meaning — position, weight and shape do.
@MainActor
enum Theme {
    /// Accent ink: the user's accent colour if they set one, otherwise plain primary.
    static var ink: Color { StyleStore.shared.accent ?? .primary }
    #if os(iOS)
    static var paper: Color { StyleStore.shared.background ?? Color(uiColor: .systemBackground) }
    #else
    static var paper: Color { StyleStore.shared.background ?? Color(nsColor: pagePaper) }
    /// White and true black, as on the iPhone: the system's own dark window is grey.
    private static let pagePaper = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .black : .white }
    #endif
    /// Hairline stroke colour.
    static let line = Color.primary.opacity(0.13)
    /// Width of the outline of cards and buttons.
    static let stroke: CGFloat = 1
    static let card = RoundedRectangle(cornerRadius: 14, style: .continuous)
    static let outline = Color.primary.opacity(0.2)
    static let faint = Color.primary.opacity(0.06)

    /// One motion curve for the whole app: quick, no bounce.
    static let motion = Animation.snappy(duration: 0.28, extraBounce: 0)
    static let slow = Animation.smooth(duration: 0.5)

    // Legacy accent names — all map to ink so older call sites stay monochrome.
    static var violet: Color { ink }
    static var pink: Color { ink }
    static var teal: Color { ink }
    static var indigo: Color { ink }
    static var record: Color { ink }
    static var amber: Color { ink }
    static var brandGradient: LinearGradient { LinearGradient(colors: [ink, ink], startPoint: .leading, endPoint: .trailing) }
    static func sentimentColor(_ score: Double) -> Color { ink }
    static func importanceColor(_ v: Int) -> Color { ink }

    /// Russian label derived from the numeric score, so it never depends on model wording.
    static func sentimentLabel(_ score: Double) -> String {
        switch score {
        case ..<(-0.5): loc("Негативная")
        case ..<(-0.15): loc("Скорее негативная")
        case ..<0.15: loc("Нейтральная")
        case ..<0.5: loc("Скорее позитивная")
        default: loc("Позитивная")
        }
    }
}

// MARK: - Background

/// Plain paper. Kept under the old name so every screen switches at once.
struct AuroraBackground: View {
    var tint: Color? = nil
    var energy: Double = 0
    var intense = false

    var body: some View {
        Theme.paper.ignoresSafeArea()
    }
}

// MARK: - Rows

/// The shape of a row in a list. On a page with margins it is a card like everything else there; on a phone the rows of
/// the feed reach the edges of the screen, and there is nothing to round.
struct RowShape {
    /// How far the page's margin is crossed; 0 on a page with margins.
    var margin: CGFloat = 0
    /// From the text to the edge of the row, as in the tiles.
    var inset: CGFloat { margin > 0 ? margin : 14 }
    var shape: AnyShape { margin > 0 ? AnyShape(Rectangle()) : AnyShape(Theme.card) }

    /// The line under a row: a rounded one keeps away from it.
    var line: some View {
        Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, margin > 0 ? 0 : 4)
    }
}

// MARK: - Building blocks

extension View {
    /// Standard block: content inside a hairline rectangle. No fill, no tint.
    func glassCard(cornerRadius: CGFloat = 14, tint: Color? = nil, interactive: Bool = false, padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke)
            }
            .contentShape(.rect(cornerRadius: min(cornerRadius, 14)))
    }

    /// Small uppercase label used for section headers and metadata.
    func eyebrow() -> some View {
        self
            .font(.system(.caption2, design: .monospaced, weight: .semibold))
            .tracking(0.6)
            .textCase(.uppercase)
            .foregroundStyle(.secondary)
    }
}

/// The one primary action on a screen: the system's prominent button. The Mac's is left as it is; on the iPhone it takes
/// the app's ink, and the label the colour of paper, or it would be white on white in dark mode.
struct InkButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        #if os(iOS)
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.foregroundStyle(enabled ? AnyShapeStyle(Theme.paper) : AnyShapeStyle(.secondary))
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.ink)
        #else
        Button(configuration).buttonStyle(.borderedProminent)
        #endif
    }
}

/// The system's round button with an icon.
struct RingButtonStyle: PrimitiveButtonStyle {
    var size: CGFloat = 36
    var filled = false

    /// What the system adds around the label by itself.
    #if os(iOS)
    private let margin: CGFloat = 14
    #else
    private let margin: CGFloat = 8
    #endif

    func makeBody(configuration: Configuration) -> some View {
        let button = Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.frame(width: size - margin, height: size - margin)
        }
        if filled { button.buttonStyle(.ink).buttonBorderShape(.circle) } else { button.buttonStyle(.bordered).buttonBorderShape(.circle) }
    }
}

extension PrimitiveButtonStyle where Self == InkButtonStyle {
    static var ink: InkButtonStyle { .init() }
}

#if os(iOS)
/// The system's switch without its green: black in the light, grey in the dark, where the white knob would be lost on white.
struct SystemSwitch: ToggleStyle {
    private static let track = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 0.56, alpha: 1) : .black })

    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(StyleStore.shared.accent ?? Self.track)
    }
}
#endif

struct Chip: View {
    var text: String
    var symbol: String? = nil
    var tint: Color? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).font(.caption2) }
            Text(text).lineLimit(1)
        }
        .font(.system(.caption, design: .monospaced))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .overlay(Capsule(style: .circular).strokeBorder(Theme.outline, lineWidth: Theme.stroke))
    }
}

struct SectionTitle: View {
    var title: String
    var symbol: String
    var tint: Color = Theme.ink

    var body: some View {
        HStack(spacing: 8) {
            // The line takes what is left, not half.
            Text(title).eyebrow().layoutPriority(1)
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}

// MARK: - Progress ring

struct ProgressRing: View {
    var progress: Double

    var body: some View {
        Canvas { ctx, size in
            // Squares along the sides without the corners, clockwise from the middle of the top.
            let whole = min(size.width, size.height), n = whole < 20 ? 5 : 9, side = whole / CGFloat(n)
            let top = (1..<n - 1).map { ($0, 0) }, right = (1..<n - 1).map { (n - 1, $0) }
            let ring = top + right + top.reversed().map { ($0.0, n - 1) } + right.reversed().map { (0, $0.1) }
            let cells = Array(ring[(n / 2 - 1)...] + ring[..<(n / 2 - 1)])
            let full = Int((max(0.02, min(1, progress)) * Double(cells.count)).rounded(.up))
            for (i, c) in cells.enumerated() {
                let rect = CGRect(x: CGFloat(c.0) * side, y: CGFloat(c.1) * side, width: side, height: side).insetBy(dx: side * 0.08, dy: side * 0.08)
                ctx.fill(Path(rect), with: .color(i < full ? Theme.ink : Theme.ink.opacity(0.15)))
            }
        }
    }
}

/// Quiet pulsing text for "working" states.
struct ShimmerText: View {
    var text: String
    @State private var dim = false

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .opacity(dim ? 0.45 : 1)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { dim = true }
            }
    }
}

struct ToastView: View {
    var text: String
    var body: some View {
        HStack(spacing: 10) {
            PixelCat().frame(width: 21)
            Text(text).font(.subheadline.weight(.medium))
        }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Theme.paper, in: Capsule())
            .overlay(Capsule(style: .circular).strokeBorder(Theme.outline, lineWidth: Theme.stroke))
            .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

extension Color {
    #if os(iOS)
    static let groupedBackground = Color(uiColor: .systemGroupedBackground)
    #else
    static let groupedBackground = Color(nsColor: .windowBackgroundColor)
    #endif
}
