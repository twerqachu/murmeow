import SwiftUI
import UniformTypeIdentifiers

enum AppTab: Hashable { case library, notebooks, settings, about, add }

extension View {
    /// Everything around the tabs that is the same on every device: sheets, the look, the messages at the bottom.
    func rootPage() -> some View { modifier(RootPage()) }
}

private struct RootPage: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(ProcessingCenter.self) private var processing

    func body(content: Content) -> some View {
        @Bindable var app = app
        @Bindable var reminders = app.reminders
        content
        .fontDesign(StyleStore.shared.style.font.design)
        .background(Theme.paper.ignoresSafeArea())
        // Theme values are plain statics: rebuild the tree when the style changes.
        .id(StyleStore.shared.style.renderKey)
        // A new recording or import shows up at the top of the library; we switch there
        // instead of pushing it programmatically (bound navigation paths crash on macOS 26).
        .onChange(of: app.selectedRecordingID) { _, id in
            guard id != nil else { return }
            if app.tab != .library { app.tab = .library }
            if app.feed == .notes || app.feed == .locked { app.feed = .all }
            app.selectedRecordingID = nil
        }
        #if DEBUG
        .onChange(of: app.debugTab) { _, t in show(t) }
        .task { show(UserDefaults.standard.string(forKey: "MurmurStartTab")) }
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
                    .onTapGesture { dismiss() }
                    .task(id: toast) {
                        try? await Task.sleep(for: .seconds(3.5))
                        dismiss()
                    }
            }
        }
        .animation(Theme.motion, value: app.toast)
    }

    #if DEBUG
    private func show(_ name: String?) {
        switch name {
        #if os(macOS)
        case "models", "settings": app.tab = .settings
        #endif
        case "notes": app.tab = .library; app.feed = .notes
        case "locked": app.tab = .library; app.feed = .locked
        case "search", "about": app.tab = .about
        case "notebooks": app.tab = .notebooks
        case "library": app.tab = .library; app.feed = .all
        case "recordings": app.tab = .library; app.feed = .recordings
        default: break
        }
    }
    #endif

    private func dismiss() {
        app.toast = nil
        processing.banner = nil
    }
}
