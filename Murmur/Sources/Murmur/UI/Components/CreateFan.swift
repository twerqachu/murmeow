import SwiftUI

/// What the plus makes: a slide to the left is a recording, a slide up is a note.
enum Creation: Equatable {
    case voice, note

    /// `nil` while the finger has not gone far enough, or goes elsewhere.
    static func at(_ way: CGSize) -> Creation? {
        guard hypot(way.width, way.height) > 32 else { return nil }
        if way.width < 0, -way.width >= abs(way.height) { return .voice }
        return way.height < 0 && -way.height > abs(way.width) ? .note : nil
    }
}

#if os(iOS)
import UIKit

/// The two buttons that come out of the plus in the tab bar. A tap leaves them out to be pressed;
/// with a slide from the plus the one it points at is taken as soon as the finger is lifted.
struct CreateFan: View {
    @Environment(AppModel.self) private var app
    @State private var aim: Creation?
    /// The plus, on the screen.
    @State private var plus = CGRect.zero

    var body: some View {
        GeometryReader { g in
            let o = g.frame(in: .global).origin
            ZStack(alignment: .topLeading) {
                if app.creating {
                    Rectangle().fill(.background.opacity(0.75))
                        .contentShape(.rect)
                        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                            .onChanged { aim = plus.insetBy(dx: -12, dy: -12).contains($0.startLocation) ? Creation.at($0.translation) : nil }
                            .onEnded { _ in if let aim { make(aim) } else { close() } })
                        .accessibilityLabel("Закрыть")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { close() }
                        .transition(.opacity)
                    Group {
                        button(.voice) { Button("Голос", systemImage: "mic") { make(.voice) } }
                            .frame(width: max(0, plus.minX - o.x - 12), alignment: .trailing)
                            .frame(height: plus.height)
                            .offset(y: plus.minY - o.y)
                            .transition(.scale(scale: 0.4, anchor: UnitPoint(x: 1, y: plus.midY / max(1, g.size.height))).combined(with: .opacity))
                        button(.note) {
                            // Held, it offers the other kinds of notes.
                            Menu("Заметка", systemImage: "square.and.pencil") { NewNoteKinds { ask($0) } } primaryAction: { make(.note) }
                        }
                        .frame(width: max(0, plus.maxX - o.x), alignment: .trailing)
                        .frame(height: max(0, plus.minY - o.y - 14), alignment: .bottom)
                        .transition(.scale(scale: 0.4, anchor: .bottomTrailing).combined(with: .opacity))
                    }
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(app.creating)
        .animation(.snappy(duration: 0.22), value: app.creating)
        .animation(.snappy(duration: 0.15), value: aim)
        .sensoryFeedback(.selection, trigger: aim) { _, new in new != nil }
        .background { PlusReach { place($0) } }
    }

    @ViewBuilder private func button(_ c: Creation, @ViewBuilder _ content: () -> some View) -> some View {
        if aim == c { content().buttonStyle(.glassProminent).controlSize(.extraLarge).scaleEffect(1.08) } else { content().buttonStyle(.glass).controlSize(.extraLarge) }
    }

    private func place(_ e: PlusReach.Event) {
        switch e {
        case .found(let r): plus = r
        case .moved(let way):
            // A trembling finger is still a tap.
            if hypot(way.width, way.height) > 10 { app.creating = true }
            aim = Creation.at(way)
        case .held: app.creating = true
        case .lifted(let way): if let c = Creation.at(way) { make(c) } else { aim = nil; app.creating = true }
        case .cancelled: close()
        }
    }

    private func close() { aim = nil; app.creating = false }

    private func make(_ c: Creation) {
        close()
        switch c {
        case .voice: app.showRecorder = true
        case .note: ask(.plain)
        }
    }

    private func ask(_ kind: NewNote) {
        close()
        app.tab = .library
        app.wantsNote = kind
    }
}

/// Feels the finger on the system's own plus: SwiftUI gives a tab no gestures. It takes touches of that one button and of nothing else.
private struct PlusReach: UIViewRepresentable {
    enum Event { case found(CGRect), moved(CGSize), held, lifted(CGSize), cancelled }
    var tell: (Event) -> Void

    func makeUIView(context: Context) -> Finder {
        let v = Finder()
        v.isUserInteractionEnabled = false
        v.found = { [weak c = context.coordinator] in c?.attach($0) }
        return v
    }

    func updateUIView(_ v: Finder, context: Context) { context.coordinator.tell = tell; v.look() }
    func makeCoordinator() -> Coordinator { Coordinator(tell: tell) }
    static func dismantleUIView(_ v: Finder, coordinator: Coordinator) { coordinator.detach() }

    final class Finder: UIView {
        var found: ((UITabBar) -> Void)?
        private weak var bar: UITabBar?

        override func didMoveToWindow() { super.didMoveToWindow(); look() }

        /// The bar comes a moment after the view.
        func look(_ tries: Int = 20) {
            guard window != nil, bar?.window == nil else { return }
            func search(_ v: UIView) -> UITabBar? { v as? UITabBar ?? v.subviews.lazy.compactMap(search).first }
            if let b = window.flatMap(search) { bar = b; found?(b) } else if tries > 0 {
                Task { [weak self] in try? await Task.sleep(for: .milliseconds(150)); self?.look(tries - 1) }
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var tell: (Event) -> Void
        private var start = CGPoint.zero
        private var hold: Task<Void, Never>?
        private weak var press: UIGestureRecognizer?
        init(tell: @escaping (Event) -> Void) { self.tell = tell }

        func attach(_ bar: UITabBar) {
            detach()
            let p = UILongPressGestureRecognizer(target: self, action: #selector(pressed))
            p.minimumPressDuration = 0
            p.allowableMovement = .greatestFiniteMagnitude
            p.delegate = self
            bar.addGestureRecognizer(p)
            press = p
            if let r = plus(in: bar) { tell(.found(bar.convert(r, to: nil))) }
        }

        func detach() { hold?.cancel(); press.map { $0.view?.removeGestureRecognizer($0) } }

        /// The round button at the end of the bar, wherever the system has put it now.
        private func plus(in bar: UITabBar) -> CGRect? {
            var best: CGRect?
            func search(_ v: UIView) {
                for s in v.subviews where !s.isHidden && s.alpha > 0.01 {
                    let r = s.convert(s.bounds, to: bar), isRight = bar.effectiveUserInterfaceLayoutDirection == .leftToRight
                    if (40...84).contains(r.width), abs(r.width - r.height) < 10, isRight ? r.maxX > bar.bounds.width - 48 : r.minX < 48, r.width > best?.width ?? 0 { best = r }
                    search(s)
                }
            }
            search(bar)
            return best
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard let bar = g.view as? UITabBar, let r = plus(in: bar), r.insetBy(dx: -6, dy: -6).contains(touch.location(in: bar)) else { return false }
            tell(.found(bar.convert(r, to: nil)))
            return true
        }

        // The bar's own gestures would carry its glass along to the other tabs.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { true }

        @objc private func pressed(_ g: UIGestureRecognizer) {
            let p = g.location(in: nil), way = CGSize(width: p.x - start.x, height: p.y - start.y)
            switch g.state {
            case .began:
                start = p
                hold = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(220))
                    if !Task.isCancelled { self?.tell(.held) }
                }
            case .changed: tell(.moved(way))
            case .ended: hold?.cancel(); tell(.lifted(way))
            default: hold?.cancel(); tell(.cancelled)
            }
        }
    }
}
#endif
