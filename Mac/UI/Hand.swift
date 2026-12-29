import Foundation

/// A Mac has nothing to be felt with: everything said to the hand is dropped here.
@MainActor
final class Hand {
    static let shared = Hand()
    static let step: CGFloat = 5

    func drag(from old: CGFloat, to new: CGFloat) {}
    func prepare() {}
    func play(_ feel: Feel, waits: Bool = false) {}
}
