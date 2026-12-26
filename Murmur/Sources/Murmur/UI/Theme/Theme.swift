import SwiftUI

/// Monochrome pixel design: ink on paper, lines and corners drawn in squares, a cat that keeps company,
/// restrained motion. Colour never carries meaning — position, weight and shape do.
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
    static let stroke: CGFloat = 2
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

// MARK: - Building blocks

extension View {
    /// Standard block: content inside a hairline rectangle. No fill, no tint.
    func glassCard(cornerRadius: CGFloat = 14, tint: Color? = nil, interactive: Bool = false, padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                PixelRect.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke)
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

/// Solid ink button: the one primary action on a screen.
struct InkButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Theme.paper)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(Theme.ink, in: PixelRect.pill)
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.35)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .contentShape(.capsule)
            .animation(Theme.motion, value: configuration.isPressed)
    }
}

/// Outlined secondary button.
struct LineButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 16)
            .padding(.vertical, 9)
            .background(configuration.isPressed ? Theme.faint : .clear, in: PixelRect.pill)
            .overlay(PixelRect.pill.strokeBorder(Theme.outline, lineWidth: Theme.stroke))
            .opacity(enabled ? 1 : 0.35)
            .contentShape(.capsule)
            .animation(Theme.motion, value: configuration.isPressed)
    }
}

/// Round icon button with a hairline ring; the whole circle is clickable.
struct RingButtonStyle: ButtonStyle {
    var size: CGFloat = 36
    var filled = false
    /// Over scrolling text: paper inside the ring.
    var solid = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(filled ? Theme.paper : Theme.ink)
            .frame(width: size, height: size)
            .background(filled ? Theme.ink : (configuration.isPressed ? Theme.faint : .clear), in: PixelRect.round)
            .background(solid ? Theme.paper : .clear, in: PixelRect.round)
            .overlay(PixelRect.round.strokeBorder(filled ? .clear : Theme.outline, lineWidth: Theme.stroke))
            .contentShape(.circle)
            .opacity(enabled ? 1 : 0.35)
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .animation(Theme.motion, value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == InkButtonStyle {
    static var ink: InkButtonStyle { .init() }
}

extension ButtonStyle where Self == LineButtonStyle {
    static var line: LineButtonStyle { .init() }
}

/// Switch in the app's ink. The system one keeps a white knob, which disappears on a
/// white track in dark mode; here the knob is always the opposite of the track.
struct InkToggleStyle: ToggleStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        let on = configuration.isOn
        LabeledContent {
            Button { configuration.isOn.toggle() } label: {
                PixelRect.pill
                    .fill(on ? Theme.ink : .clear)
                    .strokeBorder(on ? .clear : Color.primary.opacity(0.35), lineWidth: 1.5)
                    .frame(width: 50, height: 30)
                    .overlay(alignment: on ? .trailing : .leading) {
                        PixelRect.round
                            .fill(on ? Theme.paper : Color.primary.opacity(0.55))
                            .frame(width: on ? 22 : 16, height: on ? 22 : 16)
                            .padding(.horizontal, on ? 4 : 7)
                    }
                    .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .opacity(enabled ? 1 : 0.35)
            .animation(Theme.motion, value: on)
            .sensoryFeedback(.selection, trigger: on)
        } label: {
            configuration.label
        }
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
        }
    }
}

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
        .overlay(PixelRect.pill.strokeBorder(Theme.outline, lineWidth: Theme.stroke))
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
            .background(Theme.paper, in: PixelRect.pill)
            .overlay(PixelRect.pill.strokeBorder(Theme.outline, lineWidth: Theme.stroke))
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
