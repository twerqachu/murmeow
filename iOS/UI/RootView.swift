import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    @State private var searchText = ""

    /// The plus sits in the tab bar but is an action: it brings out its two buttons, see `CreateFan`, and never changes the screen.
    private var selection: Binding<AppTab> {
        Binding(get: { app.tab }, set: { if $0 == .add { app.creating = true } else { app.tab = $0 } })
    }

    var body: some View {
        @Bindable var app = app
        TabView(selection: selection) {
            Tab("Лента", systemImage: "waveform", value: AppTab.library) {
                LibraryView().withMiniPlayer()
            }
            Tab("Блокноты", systemImage: "books.vertical", value: AppTab.notebooks) {
                NotebooksView().withMiniPlayer()
            }
            // The settings are in here too, see `AboutUser`.
            Tab("О вас", systemImage: "person", value: AppTab.about) {
                SearchView(query: $searchText).withMiniPlayer()
            }
            // The search role is what gives a tab the separate round slot.
            Tab("Создать", systemImage: "plus", value: AppTab.add, role: .search) {
                Theme.paper.ignoresSafeArea()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(Creates())
        .tabBarMinimizeBehavior(.onScrollDown)
        .feelsWork()
        .fullScreenCover(isPresented: $app.showRecorder) { RecorderView() }
        .rootPage()
        .tint(.primary)
        .toggleStyle(SystemSwitch())
        .guardsNotes()
    }
}

/// On a phone the buttons come out of the plus; on a wide screen the plus is at the top, and the system asks.
private struct Creates: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var width

    func body(content: Content) -> some View {
        @Bindable var app = app
        content
            .overlay { if width == .compact { CreateFan() } }
            .confirmationDialog("Создать", isPresented: Binding(get: { app.creating && width != .compact }, set: { if !$0 { app.creating = false } })) {
                Button("Голос") { app.showRecorder = true }
                Button("Заметка") { app.tab = .library; app.wantsNote = .plain }
            }
    }
}
