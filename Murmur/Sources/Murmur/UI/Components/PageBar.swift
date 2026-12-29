import SwiftUI

/// The bar over every page that is opened from another one: the system's buttons, and the title
/// only once the big one has gone under the bar. The page marks its column with `pageColumn` and the big title with `pageTitle`.
/// The Mac keeps the system's back button; the title stands on the page, and only the window's menu says it again.
private struct PageBar<Actions: View>: ViewModifier {
    var title: String
    var isRoot: Bool
    @ViewBuilder var actions: Actions
    @Environment(\.dismiss) private var dismiss
    /// The big title has gone under the bar, which takes it over.
    @State private var titleInBar = false
    /// Where the big title ends, from the top of the page; long ones take several lines.
    @State private var titleEnd: CGFloat = 76

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .environment(\.pageTitleEnd, $titleEnd)
            .onScrollGeometryChange(for: Bool.self) { [titleEnd] in $0.contentOffset.y + $0.contentInsets.top > titleEnd } action: { _, gone in
                withAnimation(Theme.motion) { titleInBar = gone }
            }
            // Paper and a hairline behind the bar, so that the text does not run through the title.
            .overlay(alignment: .top) {
                Rectangle().fill(Theme.line).frame(height: 1)
                    .background(Theme.paper, ignoresSafeAreaEdges: .top)
                    .opacity(titleInBar ? 1 : 0)
                    .allowsHitTesting(false)
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .background { SwipeBack() }
            .toolbar {
                if isRoot {
                    ToolbarItem(placement: .topBarLeading) { Button("Закрыть", systemImage: "xmark") { dismiss() } }
                }
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold, design: StyleStore.shared.style.font.design))
                        .tracking(-0.2)
                        .lineLimit(1)
                        .opacity(titleInBar ? 1 : 0)
                        .accessibilityHidden(!titleInBar)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItemGroup(placement: .topBarTrailing) { actions }
            }
        #else
        content
            .navigationTitle(title)
            .toolbar {
                // Without a title nothing else pushes the buttons to the right.
                ToolbarSpacer(.flexible)
                ToolbarItemGroup(placement: .primaryAction) { actions }
            }
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            // The system's back button is just above.
            .hotkey(.back, at: .topLeading) { dismiss() }
        #endif
    }
}

private extension EnvironmentValues {
    @Entry var pageTitleEnd: Binding<CGFloat>?
}

private struct PageTitle: ViewModifier {
    @Environment(\.pageTitleEnd) private var end

    func body(content: Content) -> some View {
        content
            .font(.system(size: 30, weight: .semibold))
            .tracking(-0.4)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("page")).maxY } action: { end?.wrappedValue = $0 }
    }
}

extension View {
    /// `isRoot`: the first page of a sheet is closed, not left.
    func pageBar<Actions: View>(_ title: String, isRoot: Bool = false, @ViewBuilder actions: () -> Actions) -> some View {
        modifier(PageBar(title: title, isRoot: isRoot, actions: actions))
    }

    /// The big title of a page.
    func pageTitle() -> some View { modifier(PageTitle()) }

    /// The whole scrolling column, with its paddings: the title is measured from its top.
    func pageColumn() -> some View { coordinateSpace(.named("page")) }
}
