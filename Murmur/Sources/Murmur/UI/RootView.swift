import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum AppTab: Hashable { case library, notebooks, settings, search, add }

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing
    @State private var tab: AppTab = .library
    @State private var searchText = ""
    @State private var showAdd = false

    /// "Добавить" sits in the tab bar but is an action: picking it never changes the screen.
    private var selection: Binding<AppTab> {
        Binding(get: { tab }, set: { if $0 == .add { showAdd = true } else { tab = $0 } })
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
            Tab("Настройки", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack { SettingsView() }.withMiniPlayer()
            }
            #if os(iOS)
            // The search role is what gives a tab the separate round slot.
            Tab("Добавить", systemImage: "plus", value: AppTab.add, role: .search) {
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
            case "models": tab = .settings
            case "settings": tab = .settings
            case "search": tab = .search
            case "notebooks": tab = .notebooks
            case "library": tab = .library
            default: break
            }
        }
        .task {
            switch UserDefaults.standard.string(forKey: "MurmurStartTab") {
            case "models": tab = .settings
            case "settings": tab = .settings
            case "search": tab = .search
            case "notebooks": tab = .notebooks
            default: break
            }
        }
        #endif
        #if os(iOS)
        .tabBarMinimizeBehavior(.onScrollDown)
        .confirmationDialog("Добавить", isPresented: $showAdd) {
            Button("Записать голос") { app.showRecorder = true }
            Button("Импортировать аудио") { app.showImporter = true }
        }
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
        .fileImporter(isPresented: $app.showImporter, allowedContentTypes: [.audio, .movie, .mpeg4Audio], allowsMultipleSelection: true) { result in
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
        .tint(.primary)
        .toggleStyle(InkToggleStyle())
    }

    private func dismissToast() {
        app.toast = nil
        processing.banner = nil
    }
}
