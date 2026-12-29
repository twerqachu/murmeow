import SwiftUI

/// What stands under a row of tabs: a swipe sideways goes to the neighbouring tab. Rows inside that slide themselves
/// keep their own swipe. On the Mac a drag selects text, so there the tabs are only clicked.
struct TabSwipe<Item: Identifiable & Equatable, Content: View>: View {
    var items: [Item]
    @Binding var selection: Item
    /// Something is being typed here that a careless swipe would throw away.
    var isLocked = false
    /// Shared with something above the tabs that turns them too, see `turnsTabs`.
    var turn: TabTurn?
    @ViewBuilder var content: Content
    @State private var own = TabTurn()

    var body: some View {
        let turn = turn ?? own
        VStack(alignment: .leading, spacing: 20) { content }
            .id(selection.id)
            .transition(.asymmetric(insertion: .opacity, removal: .identity))
            // Short pages can be swiped below their text too.
            .frame(maxWidth: .infinity, minHeight: 320, alignment: .top)
            .contentShape(.rect)
            .offset(x: turn.offset)
            .opacity(1 - min(0.6, abs(turn.offset) / max(turn.width, 1)))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { turn.width = $0 }
            .turnsTabs(turn, items: items, selection: $selection, isLocked: isLocked)
    }
}

extension View {
    /// A swipe sideways here turns the page under the tabs.
    @ViewBuilder func turnsTabs<Item: Equatable>(_ turn: TabTurn, items: [Item], selection: Binding<Item>, isLocked: Bool = false) -> some View {
        #if os(iOS)
        gesture(HorizontalPan(givesWay: true, isEnabled: !isLocked, onChange: { turn.move($0, items, selection.wrappedValue) }, onFling: { turn.end($0, items, selection) }) { turn.end(0, items, selection) })
        #else
        self
        #endif
    }
}

/// How far the page under the tabs is pulled aside.
@MainActor @Observable final class TabTurn {
    fileprivate var offset: CGFloat = 0
    fileprivate var width: CGFloat = 0
    /// The hand has been told that the page will turn, or that there is none.
    @ObservationIgnored private var told = false
    private let threshold: CGFloat = 70

    static func neighbour<Item: Equatable>(_ x: CGFloat, _ items: [Item], _ selection: Item) -> Item? {
        let i = (items.firstIndex(of: selection) ?? 0) + (x < 0 ? 1 : -1)
        return x != 0 && items.indices.contains(i) ? items[i] : nil
    }

    fileprivate func move<Item: Equatable>(_ x: CGFloat, _ items: [Item], _ selection: Item) {
        // With no tab on this side the page only gives a little.
        let next = Self.neighbour(x, items, selection)
        offset = next == nil ? x * 0.15 : x
        if x != 0, offset == x, abs(x) < 20 { Hand.shared.prepare() }
        let far = abs(x) > threshold
        if far, !told { Hand.shared.play(next == nil ? .wall : .notch) }
        told = far
    }

    /// `ahead`: how much further the finger would have flown.
    fileprivate func end<Item: Equatable>(_ ahead: CGFloat, _ items: [Item], _ selection: Binding<Item>) {
        told = false
        let far = offset + ahead
        guard abs(far) > threshold, far * offset > 0, let next = Self.neighbour(offset, items, selection.wrappedValue) else {
            withAnimation(Theme.motion) { offset = 0 }
            return
        }
        let side: CGFloat = offset < 0 ? 1 : -1
        withAnimation(Theme.motion) { selection.wrappedValue = next }
        // The new page comes from the side the old one was pulled from; in a moment, or only the end would be drawn.
        offset = side * width * 0.5
        Task { @MainActor in withAnimation(Theme.motion) { offset = 0 } }
    }
}
