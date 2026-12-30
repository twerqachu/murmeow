import SwiftUI

@main
struct MurmurApp: App {
    @State private var app = AppModel()

    #if DEBUG
    init() { Benches.start() }
    #endif

    var body: some Scene {
        WindowGroup {
            // Opening the sidebar, macOS adds it to this least width. Where the window is narrower than both together, the
            // sidebar comes in halfway and jumps the rest of the way at the end: so this stays well below a usual window.
            content.frame(minWidth: 560, minHeight: 600)
        }
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Новая запись") { app.showRecorder = true }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Импорт аудио…") { app.showImporter = true }
                    .keyboardShortcut("i", modifiers: .command)
            }
            RecordingCommands()
            NoteCommands()
        }
    }

    private var content: some View {
        #if DEBUG
        AppContent(app: $app, benches: { app in
            await ViewBench.runIfAsked(app)
            await ReminderBench.runIfAsked(app)
            await NotebookBench.runIfAsked(app)
            await BranchBench.runIfAsked(app)
        }, other: { await ViewBench.step($0, $1) }) { RootView() }
        #else
        AppContent(app: $app) { RootView() }
        #endif
    }
}
