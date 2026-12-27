#if os(iOS)
import SwiftUI
import UIKit

/// iOS 26 goes back on a swipe anywhere on the page. A page with a waveform and rows that slide puts this in its
/// background, so that only the edge goes back.
struct SwipeBack: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Keeper { Keeper() }
    func updateUIViewController(_ controller: Keeper, context: Context) {}

    final class Keeper: UIViewController, UIGestureRecognizerDelegate {
        private weak var navigation: UINavigationController?
        private var saved: [(gesture: UIGestureRecognizer, delegate: UIGestureRecognizerDelegate?)] = []

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard saved.isEmpty, let navigation = navigationController else { return }
            self.navigation = navigation
            for gesture in [navigation.interactivePopGestureRecognizer, navigation.interactiveContentPopGestureRecognizer].compactMap({ $0 }) {
                saved.append((gesture, gesture.delegate))
                gesture.delegate = self
            }
        }

        /// The other pages get the system's own rules back.
        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            for (gesture, delegate) in saved where gesture.delegate === self { gesture.delegate = delegate }
            saved = []
        }

        /// Not on the first page, and not while a page is still arriving: either would freeze the stack.
        func gestureRecognizerShouldBegin(_ gesture: UIGestureRecognizer) -> Bool {
            guard let navigation, navigation.viewControllers.count > 1, navigation.transitionCoordinator == nil else { return false }
            // The wide gesture must leave the waveform and other horizontal drags alone: only the edge goes back.
            return gesture === navigation.interactivePopGestureRecognizer
        }
    }
}
#endif
