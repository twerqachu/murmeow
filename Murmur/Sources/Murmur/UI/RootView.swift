import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum AppTab: Hashable { case library, notebooks, settings, about, add }

struct RootView: View {
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing
    private var tab: AppTab { get { app.tab } nonmutating set { app.tab = newValue } }
    @State private var searchText = ""

    /// The plus sits in the tab bar but is an action: it brings out its two buttons, see `CreateFan`, and never changes the screen.
    private var selection: Binding<AppTab> {
        Binding(get: { tab }, set: { if $0 == .add { app.creating = true } else { tab = $0 } })
    }

    var body: some View {
        @Bindable var app = app
        @Bindable var reminders = app.reminders
        TabView(selection: selection) {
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
            #if os(macOS)
            // On the iPhone the settings are behind the person at the top of every tab, see `ProfileButton`.
            Tab("Настройки", systemImage: "gearshape", value: AppTab.settings) {
                NavigationStack { SettingsView() }.withMiniPlayer()
            }
            .badge(hint(.four))
            #endif
            #if os(iOS)
            // The search role is what gives a tab the separate round slot.
            Tab("Создать", systemImage: "plus", value: AppTab.add, role: .search) {
                Theme.paper.ignoresSafeArea()
            }
            #endif
        }
        .tabViewStyle(.sidebarAdaptable)
        #if os(macOS)
        .onAppear {
            Hotkeys.shared.everywhere = { press($0) }
            Hotkeys.shared.start()
        }
        #endif
        #if os(iOS)
        .modifier(Creates())
        #endif
        .fontDesign(StyleStore.shared.style.font.design)
        .background(Theme.paper.ignoresSafeArea())
        // Theme values are plain statics: rebuild the tree when the style changes.
        .id(StyleStore.shared.style.renderKey)
        // A new recording or import shows up at the top of the library; we switch there
        // instead of pushing it programmatically (bound navigation paths crash on macOS 26).
        .onChange(of: app.selectedRecordingID) { _, id in
            guard id != nil else { return }
            if tab != .library { tab = .library }
            if app.feed == .notes { app.feed = .all }
            app.selectedRecordingID = nil
        }
        #if DEBUG
        .onChange(of: app.debugTab) { _, t in
            switch t {
            #if os(macOS)
            case "models": tab = .settings
            case "settings": tab = .settings
            #endif
            case "notes": tab = .library; app.feed = .notes
            case "search", "about": tab = .about
            case "notebooks": tab = .notebooks
            case "library": tab = .library; app.feed = .all
            case "recordings": tab = .library; app.feed = .recordings
            default: break
            }
        }
        .task {
            switch UserDefaults.standard.string(forKey: "MurmurStartTab") {
            #if os(macOS)
            case "models": tab = .settings
            case "settings": tab = .settings
            #endif
            case "notes": tab = .library; app.feed = .notes
            case "search", "about": tab = .about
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
        .sheet(isPresented: $app.showProfile, onDismiss: { app.profileStep = nil }) { ProfileView(start: app.profileStep) }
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

    /// The key of a tab, in the sidebar while Control is held. The digit alone: the sidebar is narrow.
    private func hint(_ key: Hotkey) -> Text? {
        #if os(macOS)
        Hotkeys.shared.isHeld ? Text(verbatim: String(key.label.suffix(1))) : nil
        #else
        nil
        #endif
    }

    #if os(macOS)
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
    #endif

    private func dismissToast() {
        app.toast = nil
        processing.banner = nil
    }
}

#if os(iOS)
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
#endif
