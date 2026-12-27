import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum AppTab: Hashable { case library, notebooks, notes, settings, search, add }

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing
    @State private var tab: AppTab = .library
    @State private var searchText = ""

    /// "Записать" sits in the tab bar but is an action: picking it starts a recording and never changes the screen.
    private var selection: Binding<AppTab> {
        Binding(get: { tab }, set: { if $0 == .add { app.showRecorder = true } else { tab = $0 } })
    }

    var body: some View {
        @Bindable var app = app
        @Bindable var reminders = app.reminders
        TabView(selection: selection) {
            Tab("Записи", systemImage: "waveform", value: AppTab.library) {
                LibraryView().withMiniPlayer()
            }
            Tab("Блокноты", systemImage: "books.vertical", value: AppTab.notebooks) {
                NotebooksView().withMiniPlayer()
            }
            Tab("Поиск", systemImage: "magnifyingglass", value: AppTab.search) {
                SearchView(query: $searchText).withMiniPlayer()
            }
            #if os(iOS)
            // The settings are behind the person at the top of every tab, see `ProfileButton`.
            Tab("Заметки", systemImage: "note.text", value: AppTab.notes) {
                NotesView().withMiniPlayer()
            }
            #else
            Tab("Заметки", systemImage: "note.text", value: AppTab.notes) {
                NotesView().withMiniPlayer()
            }
            Tab("Настройки", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack { SettingsView() }.withMiniPlayer()
            }
            #endif
            #if os(iOS)
            // The search role is what gives a tab the separate round slot.
            Tab("Записать", systemImage: "plus", value: AppTab.add, role: .search) {
                Theme.paper.ignoresSafeArea()
            }
            #endif
        }
        .tabViewStyle(.sidebarAdaptable)
        .fontDesign(StyleStore.shared.style.font.design)
        .background(Theme.paper.ignoresSafeArea())
        // Theme values are plain statics: rebuild the tree when the style changes.
        .id(StyleStore.shared.style.renderKey)
        // A new recording or import shows up at the top of the library; we switch there
        // instead of pushing it programmatically (bound navigation paths crash on macOS 26).
        .onChange(of: app.selectedRecordingID) { _, id in
            guard id != nil else { return }
            if tab != .library { tab = .library }
            app.selectedRecordingID = nil
        }
        #if DEBUG
        .onChange(of: app.debugTab) { _, t in
            switch t {
            #if os(macOS)
            case "models": tab = .settings
            case "settings": tab = .settings
            #endif
            case "notes": tab = .notes
            case "search": tab = .search
            case "notebooks": tab = .notebooks
            case "library": tab = .library
            default: break
            }
        }
        .task {
            switch UserDefaults.standard.string(forKey: "MurmurStartTab") {
            #if os(macOS)
            case "models": tab = .settings
            case "settings": tab = .settings
            #endif
            case "notes": tab = .notes
            case "search": tab = .search
            case "notebooks": tab = .notebooks
            default: break
            }
        }
        #endif
        #if os(iOS)
        .tabBarMinimizeBehavior(.onScrollDown)
        .feelsWork()
        .fullScreenCover(isPresented: $app.showRecorder) {
            RecorderView()
        }
        #else
        .sheet(isPresented: $app.showRecorder) {
            RecorderView().frame(width: 520, height: 680)
        }
        #endif
        .sheet(item: $app.replying, onDismiss: { if app.voiceReply != nil { app.showRecorder = true } }) { ReplySheet(target: $0) }
        .sheet(item: $app.openedRecording) { OpenedRecordingSheet(id: $0.id) }
        .sheet(isPresented: $app.showFollowUps) { FollowUpSheet() }
        .sheet(isPresented: $app.showWelcome) { WelcomeView() }
        .sheet(isPresented: $app.showQuiz) { QuizView() }
        .sheet(isPresented: $app.showProfile) { ProfileView() }
        .sheet(item: $app.askingSpeaker) { SpeakerSheet(recording: $0) }
        .sheet(item: $reminders.opened) { ReminderSheet(reminder: $0) }
        .sheet(item: $reminders.asking) { ReminderAskSheet(recording: $0.id) }
        .sheet(item: $app.correcting) { CorrectionSheet(target: $0, others: app.names(like: $0)) }
        .onChange(of: app.showRecorder) { _, open in if !open { app.voiceReply = nil; NotebookStore.shared.recordingInto = nil } }
        .fileImporter(isPresented: $app.showImporter, allowedContentTypes: AudioImporter.types, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { Task { await app.importFiles(urls) } }
        }
        .background { GraphKeeper() }
        .overlay(alignment: .bottom) {
            if let toast = app.toast {
                ToastView(text: toast)
                    .padding(.bottom, 70)
                    .onTapGesture { dismissToast() }
                    .task(id: toast) {
                        try? await Task.sleep(for: .seconds(3.5))
                        dismissToast()
                    }
            }
        }
        .animation(Theme.motion, value: app.toast)
        #if os(iOS)
        .tint(.primary)
        .toggleStyle(SystemSwitch())
        .guardsNotes()
        #else
        // The Mac's controls keep the colour chosen in its settings.
        .tint(StyleStore.shared.accent)
        #endif
    }

    private func dismissToast() {
        app.toast = nil
        processing.banner = nil
    }
}
