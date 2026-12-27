import SwiftUI

/// What stands under a row of tabs: a swipe sideways goes to the neighbouring tab. Rows inside that slide themselves
/// keep their own swipe. On the Mac a drag selects text, so there the tabs are only clicked.
struct TabSwipe<Item: Identifiable & Equatable, Content: View>: View {
    var items: [Item]
    @Binding var selection: Item
    /// Something is being typed here that a careless swipe would throw away.
    var isLocked = false
    @ViewBuilder var content: Content
    @State private var offset: CGFloat = 0
    @State private var width: CGFloat = 0
    /// The hand has been told that the page will turn, or that there is none.
    @State private var told = false
    private let threshold: CGFloat = 70

    private var index: Int { items.firstIndex(of: selection) ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) { content }
            .id(selection.id)
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
            // Short pages can be swiped below their text too.
            .frame(maxWidth: .infinity, minHeight: 320, alignment: .top)
            .contentShape(.rect)
            .offset(x: offset)
            .opacity(1 - min(0.6, abs(offset) / max(width, 1)))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            #if os(iOS)
            .gesture(HorizontalPan(givesWay: true, isEnabled: !isLocked, onChange: move, onFling: end) { end(0) })
            #endif
    }

    private func neighbour(_ x: CGFloat) -> Item? {
        let i = index + (x < 0 ? 1 : -1)
        return x != 0 && items.indices.contains(i) ? items[i] : nil
    }

    private func move(_ x: CGFloat) {
        // With no tab on this side the page only gives a little.
        let next = neighbour(x)
        offset = next == nil ? x * 0.15 : x
        if x != 0, offset == x, abs(x) < 20 { Hand.shared.prepare() }
        let far = abs(x) > threshold
        if far, !told { Hand.shared.play(next == nil ? .wall : .notch) }
        if far != told { told = far }
    }

    /// `ahead`: how much further the finger would have flown.
    private func end(_ ahead: CGFloat) {
        told = false
        let far = offset + ahead
        guard abs(far) > threshold, far * offset > 0, let next = neighbour(offset) else {
            withAnimation(Theme.motion) { offset = 0 }
            return
        }
        let side: CGFloat = offset < 0 ? 1 : -1
        withAnimation(Theme.motion) { selection = next }
        // The new page comes from the side the old one was pulled from; in a moment, or only the end would be drawn.
        offset = side * width * 0.5
        Task { @MainActor in withAnimation(Theme.motion) { offset = 0 } }
    }
}
