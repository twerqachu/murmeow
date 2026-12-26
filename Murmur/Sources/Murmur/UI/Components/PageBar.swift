import SwiftUI

/// The bar over every page that is opened from another one: hairline rings instead of the system's glass, and the title
/// only once the big one has gone under the bar. The page marks its column with `pageColumn` and the big title with `pageTitle`.
/// The Mac keeps the system's back button and title, with the same rings for the actions.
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
            .navigationBarBackButtonHidden()
            .background { SwipeBack() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: { Image(systemName: isRoot ? "xmark" : "chevron.left") }
                        .accessibilityLabel(isRoot ? "Закрыть" : "Назад")
                        .modifier(BarButtons())
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.system(size: 15, weight: .semibold, design: StyleStore.shared.style.font.design))
                        .tracking(-0.2)
                        .lineLimit(1)
                        .opacity(titleInBar ? 1 : 0)
                        .accessibilityHidden(!titleInBar)
                }
                .sharedBackgroundVisibility(.hidden)
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 8) { actions }.modifier(BarButtons())
                }
                .sharedBackgroundVisibility(.hidden)
            }
        #else
        content
            .navigationTitle(title)
            .toolbar {
                ToolbarItem(placement: .primaryAction) { HStack(spacing: 8) { actions }.modifier(BarButtons()) }
                    .sharedBackgroundVisibility(.hidden)
            }
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        #endif
    }
}

/// The buttons of a bar: pixel rings, smaller under a mouse than under a finger.
struct BarButtons: ViewModifier {
    #if os(iOS)
    private let size: CGFloat = 38
    #else
    private let size: CGFloat = 30
    #endif

    func body(content: Content) -> some View {
        content
            .menuStyle(.button)
            .font(.system(size: size * 0.37, weight: .medium))
            .labelStyle(.iconOnly)
            .buttonStyle(RingButtonStyle(size: size, solid: true))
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
