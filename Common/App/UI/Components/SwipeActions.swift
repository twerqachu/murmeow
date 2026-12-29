import SwiftUI

struct SwipeAction: Identifiable {
    var title: String
    var symbol: String
    /// Said by VoiceOver, where there is room for more words.
    var spoken: String?
    /// Shares this recording instead of calling `act`.
    var shares: Recording?
    var act: () -> Void = {}
    var id: String { symbol }
}

/// A row that slides aside and leaves buttons in the gap. The first action of each side stands at the edge, and a long
/// swipe does it at once.
struct SwipeActions<Content: View>: View {
    var id: UUID
    /// The row that is open; only one is at a time.
    @Binding var open: UUID?
    var leading: [SwipeAction]
    var trailing: [SwipeAction]
    var shape = AnyShape(Rectangle())
    @ViewBuilder var content: Content
    @State private var offset: CGFloat = 0
    /// Where the row rests: 0, or the width of the buttons.
    @State private var rest: CGFloat = 0
    /// The side a drag began towards; it does not cross over to the other one.
    @State private var side: CGFloat = 0

    private let width: CGFloat = 80, further: CGFloat = 70

    private func actions(_ side: CGFloat) -> [SwipeAction] { side > 0 ? leading : trailing }
    private var room: CGFloat { CGFloat(actions(offset).count) * width }
    private var armed: Bool { room > 0 && abs(offset) >= room + further }
    /// How many buttons are out whole.
    private var shown: Int { min(actions(offset).count, Int(abs(offset) / width)) }
    /// Far enough for the buttons to stay.
    private var stays: Bool { room > 0 && abs(offset) > room / 2 }

    var body: some View {
        content
            .background(Theme.paper)
            .overlay {
                if rest != 0 { Color.clear.contentShape(.rect).onTapGesture(perform: close).accessibilityHidden(true) }
            }
            .offset(x: offset)
            .background {
                HStack(spacing: 0) {
                    if offset > 0 { buttons(leading) }
                    Spacer(minLength: 0)
                    if offset < 0 { buttons(trailing.reversed()) }
                }
            }
            .clipShape(shape)
            .onChange(of: armed) { _, now in
                guard side != 0 else { return }
                // Deleting is told from the rest before the finger lets go.
                Hand.shared.play(!now ? .released : actions(side).first?.symbol == "trash" ? .grave : .armed)
            }
            .onChange(of: shown) { old, now in if now > old, side != 0 { Hand.shared.play(.shown) } }
            .onChange(of: open) { _, now in if now != id, offset != 0 || rest != 0 { settle(0) } }
            #if os(iOS)
            .gesture(HorizontalPan(onChange: move, onEnd: end))
            #else
            .simultaneousGesture(DragGesture(minimumDistance: 14)
                .onChanged { move($0.translation.width) }
                .onEnded { _ in end() })
            #endif
            .accessibilityActions {
                ForEach((leading + trailing).filter { $0.shares == nil }) { a in Button(a.spoken ?? a.title, action: a.act) }
            }
    }

    private func buttons(_ list: [SwipeAction]) -> some View {
        let first = actions(offset).first?.id
        // Past the last button the one at the edge grows, and it takes the whole gap when a long swipe is about to do it.
        let extra = max(0, abs(offset) - room)
        return HStack(spacing: 0) {
            ForEach(list) { a in
                let edge = a.id == first
                button(a, lit: edge && armed)
                    .frame(width: armed ? (edge ? abs(offset) : 0) : width + (edge ? extra : 0))
                    .clipped()
                    .opacity(armed && !edge ? 0 : 1)
            }
        }
        .animation(Theme.motion, value: armed)
        .frame(maxHeight: .infinity)
        .opacity(min(1, Double(abs(offset)) / 50))
        .accessibilityHidden(rest == 0)
    }

    @ViewBuilder private func button(_ a: SwipeAction, lit: Bool) -> some View {
        let face = VStack(spacing: 5) {
            Image(systemName: a.symbol).font(.body).frame(height: 20)
            Text(a.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
        }
        .foregroundStyle(lit ? Theme.paper : Theme.ink)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(lit ? Theme.ink : Theme.faint)
        .contentShape(.rect)
        if let recording = a.shares {
            // The files are written when the link is made, so not while the finger is still moving.
            if rest != 0 { ShareFiles(recording: recording) { face } } else { face }
        } else {
            Button { close(); a.act() } label: { face }.buttonStyle(.plain).accessibilityLabel(a.spoken ?? a.title)
        }
    }

    private func move(_ x: CGFloat) {
        if side == 0 {
            guard x != 0 else { return }
            side = rest != 0 ? (rest > 0 ? 1 : -1) : (x > 0 ? 1 : -1)
            open = id
            Hand.shared.prepare()
        }
        let reach = max(0, (rest + x) * side)
        // With nothing on this side the row only gives a little.
        let now = side * (actions(side).isEmpty ? reach * 0.1 : reach)
        Hand.shared.drag(from: offset, to: now)
        offset = now
    }

    private func end() {
        let doing = armed ? actions(side).first : nil, isOpen = doing == nil && stays
        let target = isOpen ? side * room : 0
        settle(target)
        if !isOpen, open == id { open = nil }
        doing?.act()
    }

    private func close() {
        settle(0)
        if open == id { open = nil }
    }

    private func settle(_ x: CGFloat) {
        side = 0
        rest = x
        withAnimation(Theme.motion) { offset = x }
    }
}

/// A view of its own, so that the files are not written again with every step of the row.
private struct ShareFiles<Face: View>: View {
    var recording: Recording
    @ViewBuilder var face: Face
    @State private var files: [URL] = []

    var body: some View {
        ShareLink(items: files) { face }
            .buttonStyle(.plain)
            .disabled(files.isEmpty)
            .accessibilityLabel("Поделиться")
            .onAppear { files = MarkdownExporter.exportFiles(for: recording, audio: true, markdown: true, transcript: false) }
    }
}

/// For links in rows that slide: an ordinary button would also fire when a swipe ends on it, a tap does not.
struct TapRowStyle: PrimitiveButtonStyle {
    var row = RowShape()
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(.rect)
            .background(hovering ? Theme.faint.opacity(0.6) : .clear, in: row.shape)
            .onHover { hovering = $0 }
            .animation(Theme.motion, value: hovering)
            .onTapGesture { configuration.trigger() }
    }
}
