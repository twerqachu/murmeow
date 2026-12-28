import SwiftUI

/// Thumbs up / down for one analysis item. Every tap is written to the local feedback log.
struct RatingButtons: View {
    var recording: Recording
    var kind: ItemKind
    var text: String
    var compact = false

    var body: some View {
        let rating = recording.state(kind, text).rating
        HStack(spacing: compact ? 2 : 4) {
            button(+1, rating: rating, symbol: "hand.thumbsup", help: loc("Полезно"))
            button(-1, rating: rating, symbol: "hand.thumbsdown", help: loc("Бесполезно"))
        }
    }

    private func button(_ value: Int, rating: Int?, symbol: String, help: String) -> some View {
        let on = rating == value
        return Button {
            withAnimation(Theme.motion) {
                recording.updateState(kind, text) { $0.rating = on ? nil : value }
            }
            if !on { FeedbackLog.log(kind, text, value > 0 ? .useful : .notUseful, recording: recording) }
        } label: {
            Image(systemName: symbol).symbolVariant(on ? .fill : .none).imageScale(.small)
                .foregroundStyle(on ? .primary : .secondary)
                .frame(width: compact ? 22 : 26, height: compact ? 22 : 26)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
        .sensoryFeedback(.selection, trigger: on)
    }
}

/// One task or follow-up: tap to answer, swipe right if it is useful, left if it isn't.
struct TaskRow: View {
    @Environment(AppModel.self) private var app
    var recording: Recording
    var kind: ItemKind
    var text: String
    /// With a box to tick.
    var ticks = false

    var body: some View {
        let state = recording.state(kind, text)
        SwipeToRate(rating: state.rating, rate: rate) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if ticks {
                    TickBox(done: state.done) {
                        recording.updateState(kind, text) { $0.done = !state.done; $0.replyID = nil }
                        FeedbackLog.log(kind, text, state.done ? .undone : .done, recording: recording)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(text)
                        .font(.reading)
                        .foregroundStyle(state.done || state.rating == -1 ? .secondary : .primary)
                        .lineSpacing(2)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    if !state.done, let q = recording.analysis?.quote(for: text) {
                        Text("«\(PromiseFinder.tidy(q.quote))»").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                    }
                    if state.done { Text(answer(state)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer(minLength: 0)
                if let rating = state.rating {
                    Image(systemName: rating > 0 ? "hand.thumbsup" : "hand.thumbsdown").symbolVariant(.fill).imageScale(.small)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(rating > 0 ? "Полезно" : "Бесполезно")
                }
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(.rect)
            // A tap, not a Button: a button would also fire when a swipe ends on it.
            .onTapGesture(perform: reply)
            .accessibilityElement(children: ticks ? .contain : .combine)
            .accessibilityAddTraits(ticks ? [] : .isButton)
            .accessibilityAction(.default, reply)
            .accessibilityHint("Открывает ответ")
        }
        .contextMenu {
            Button { rate(1) } label: { Label("Полезно", systemImage: "hand.thumbsup") }
            Button { rate(-1) } label: { Label("Бесполезно", systemImage: "hand.thumbsdown") }
        }
        .accessibilityAction(named: "Полезно") { rate(1) }
        .accessibilityAction(named: "Бесполезно") { rate(-1) }
    }

    private func reply() {
        app.replying = ReplyTarget(recordingID: recording.id, kind: kind, text: text, sourceTitle: recording.title)
    }

    /// Rating the same way twice takes the rating back.
    private func rate(_ value: Int) {
        let same = recording.state(kind, text).rating == value
        withAnimation(Theme.motion) { recording.updateState(kind, text) { $0.rating = same ? nil : value } }
        if !same { FeedbackLog.log(kind, text, value > 0 ? .useful : .notUseful, recording: recording) }
        UserDefaults.standard.set(true, forKey: Prefs.knowsSwipes)
    }

    private func answer(_ state: ItemState) -> String {
        guard let id = state.replyID, let reply = app.recording(id) else { return loc("Сделано") }
        let said = reply.transcript?.plainText ?? ""
        return "→ " + (said.isEmpty ? loc("голосовой ответ") : said)
    }
}

struct TickBox: View {
    var done: Bool
    var toggle: () -> Void

    var body: some View {
        Button { withAnimation(Theme.motion) { toggle() } } label: {
            Image(systemName: done ? "checkmark.square" : "square").frame(minWidth: 28, minHeight: 28).contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(done ? "Вернуть в список" : "Выполнено")
    }
}

/// Slides its content sideways to rate it; the verdict shows in the gap that opens.
struct SwipeToRate<Content: View>: View {
    var rating: Int?
    var yes = (title: loc("Полезно"), symbol: "hand.thumbsup")
    var no = (title: loc("Бесполезно"), symbol: "hand.thumbsdown")
    var rate: (Int) -> Void
    @ViewBuilder var content: Content
    @State private var offset: CGFloat = 0
    /// The finger is still on it.
    @State private var held = false
    private let threshold: CGFloat = 84

    private var armed: Bool { abs(offset) >= threshold }

    var body: some View {
        content
            .background(Theme.paper)
            .offset(x: offset)
            .background {
                HStack {
                    verdict(yes.title, yes.symbol, on: offset > 0)
                    Spacer()
                    verdict(no.title, no.symbol, on: offset < 0)
                }
            }
            .clipped()
            .onChange(of: armed) { _, now in if now { Hand.shared.play(offset > 0 ? .yes : .no) } else if held { Hand.shared.play(.released) } }
            #if os(iOS)
            .gesture(HorizontalPan(onChange: move, onEnd: end))
            #else
            .simultaneousGesture(DragGesture(minimumDistance: 14)
                .onChanged { move($0.translation.width) }
                .onEnded { _ in end() })
            #endif
    }

    private func verdict(_ title: String, _ symbol: String, on: Bool) -> some View {
        VStack(spacing: 3) {
            Image(systemName: symbol).symbolVariant(armed ? .fill : .none)
            Text(title).font(.caption2)
        }
        .foregroundStyle(armed ? .primary : .secondary)
        .opacity(on ? min(1.0, Double(abs(offset)) / 50.0) : 0.0)
        .accessibilityHidden(true)
    }

    private func move(_ x: CGFloat) {
        if !held { held = true; Hand.shared.prepare() }
        // Past the threshold the row resists: there is nothing further to reach.
        let over = max(0, abs(x) - threshold)
        let now = (x < 0 ? -1 : 1) * (min(abs(x), threshold) + over * 0.25)
        Hand.shared.drag(from: offset, to: now)
        offset = now
    }

    private func end() {
        let value = armed ? (offset > 0 ? 1 : -1) : 0
        held = false
        withAnimation(Theme.motion) { offset = 0 }
        if value != 0 { rate(value) }
    }
}

#if os(iOS)
/// A pan that only starts sideways, so the list under it still scrolls.
struct HorizontalPan: UIGestureRecognizerRepresentable {
    /// Of the page around the rows: a row that slides itself comes first.
    var givesWay = false
    var isEnabled = true
    var onChange: (CGFloat) -> Void
    /// Instead of `onEnd`, with the distance the finger would still have gone.
    var onFling: ((CGFloat) -> Void)?
    var onEnd: () -> Void

    private static let page = "page"

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.5
        }

        /// iOS 26 goes back on a swipe anywhere on the screen; on a row the swipe rates instead.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            // Two of these would otherwise wait for each other.
            if other.name == HorizontalPan.page { return g.name != HorizontalPan.page }
            if g.name == HorizontalPan.page, other.delegate is Coordinator { return false }
            return other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer) && !(other.view is UIScrollView)
        }
    }

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        if givesWay { pan.name = Self.page }
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        if pan.isEnabled != isEnabled { pan.isEnabled = isEnabled }
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        switch pan.state {
        case .began, .changed: onChange(pan.translation(in: pan.view).x)
        case .ended: if let onFling { onFling(pan.velocity(in: pan.view).x * 0.15) } else { onEnd() }
        case .cancelled, .failed: onChange(0)
        default: break
        }
    }
}
#endif

/// Hairline chip with an × to remove it.
struct RemovableChip: View {
    var text: String
    var help: String? = nil
    var onEdit: (() -> Void)?
    var onRemove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 5) {
            if let onEdit {
                Button(action: onEdit) { Text(text).lineLimit(1).contentShape(.rect) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Исправить")
            } else {
                Text(text).lineLimit(1)
            }
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .frame(width: 14, height: 14)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .foregroundStyle(hovering ? .primary : .tertiary)
            .help("Удалить")
            .accessibilityLabel("Удалить \(text)")
        }
        .font(.caption)
        .foregroundStyle(.primary)
        .padding(.leading, 10)
        .padding(.trailing, 5)
        .padding(.vertical, 4)
        .overlay(Capsule(style: .circular).strokeBorder(hovering ? Theme.ink.opacity(0.35) : Theme.outline, lineWidth: Theme.stroke))
        .onHover { hovering = $0 }
        .help(help ?? "")
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }
}
