import SwiftUI
import UIKit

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

        /// The system's switch is dragged itself, and the other way round.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            g.name != HorizontalPan.page || !sequence(first: touch.view, next: { $0?.superview }).contains { $0 is UISegmentedControl }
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
