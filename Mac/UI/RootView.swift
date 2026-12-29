import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var app
    private var tab: AppTab { get { app.tab } nonmutating set { app.tab = newValue } }
    @State private var searchText = ""

    var body: some View {
        @Bindable var app = app
        TabView(selection: $app.tab) {
            Tab("Лента", systemImage: "waveform", value: AppTab.library) {
                LibraryView().withMiniPlayer()
            }
            .badge(hint(.one))
            Tab("Блокноты", systemImage: "books.vertical", value: AppTab.notebooks) {
                NotebooksView().withMiniPlayer()
            }
            .badge(hint(.two))
            Tab("О вас", systemImage: "person", value: AppTab.about) {
                SearchView(query: $searchText).withMiniPlayer()
            }
            .badge(hint(.three))
            Tab("Настройки", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack { SettingsView() }.withMiniPlayer()
            }
            .badge(hint(.four))
        }
        .tabViewStyle(.sidebarAdaptable)
        .onAppear {
            Hotkeys.shared.everywhere = { press($0) }
            Hotkeys.shared.start()
        }
        .sheet(isPresented: $app.showRecorder) { RecorderView().frame(width: 520, height: 680) }
        .rootPage()
        // The controls keep the colour chosen in the Mac's settings.
        .tint(StyleStore.shared.accent)
    }

    /// The key of a tab, in the sidebar while Control is held. The digit alone: the sidebar is narrow.
    private func hint(_ key: Hotkey) -> Text? {
        Hotkeys.shared.isHeld ? Text(verbatim: String(key.label.suffix(1))) : nil
    }

    private func press(_ key: Hotkey) -> Bool {
        switch key {
        case .one: tab = .library
        case .two: tab = .notebooks
        case .three: tab = .about
        case .four: tab = .settings
        case .r: app.showRecorder = true
        case .i: app.showImporter = true
        case .n: tab = .library; app.wantsNote = .plain
        case .f: tab = .about; app.wantsSearch = true
        default: return false
        }
        return true
    }
}
