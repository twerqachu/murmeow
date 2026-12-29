import SwiftData
import SwiftUI

@main
struct MurmurApp: App {
    @State private var app = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    #if DEBUG
    // Needs no window, so it also works while the screen is locked.
    init() { Task { await EnglishBench.runIfAsked(); await MemoryBench.runIfAsked(); await PictureBench.runIfAsked() } }
    #endif

    var body: some Scene {
        WindowGroup {
            Group {
                if FileStore.isTesting {
                    Color.clear
                } else if let error = app.libraryError {
                    RescueView(error: error) { app = AppModel() }
                } else {
                    RootView()
                }
            }
                #if os(iOS)
                .keepsScreenAwakeWhileWorking()
                #endif
                .environment(app)
                .environment(app.models)
                .environment(app.processing)
                .environment(app.player)
                .environment(app.recorder)
                .modelContainer(app.container)
                .onOpenURL { url in
                    print("[Murmur] open URL:", url.path)
                    guard url.isFileURL else { app.open(url); return }
                    Task { await app.importFiles([url]) }
                }
                // Once more after the library has been rescued.
                .task(id: ObjectIdentifier(app)) {
                    guard app.libraryError == nil, !FileStore.isTesting else { return }
                    #if DEBUG
                    await SpeechBench.runIfAsked()
                    await EntityBench.runIfAsked()
                    await PictureBench.timeIfAsked(app)
                    await TasteBench.runIfAsked(app)
                    #if os(macOS)
                    await ViewBench.runIfAsked(app)
                    await ReminderBench.runIfAsked(app)
                    await NotebookBench.runIfAsked(app)
                    await BranchBench.runIfAsked(app)
                    #endif
                    #endif
                    app.adoptSound()
                    await app.recoverDrafts()
                    app.models.resumeInterrupted()
                    app.processing.resumeAfterLaunch()
                    app.offerWelcome()
                    Task.detached(priority: .background) { do { try Backups.make(in: FileStore.root) } catch { print("[Murmur] no backup:", error) } }
                    app.syncFolder()
                    app.findMissingPromises()
                    if !EntityLearner.shared.hasRead { await app.rereadEntities() }
                    await app.drainShareInbox()
                    await app.listenToAll()
                    app.thinkOver()
                    app.findPlaces()
                    app.processing.drawMissingPictures()
                    #if DEBUG
                    // Testing hook: `Murmur -MurmurImport /path/to/file.ogg`
                    if let path = UserDefaults.standard.string(forKey: "MurmurImport") {
                        // Several files separated by "|" are imported one by one, 3 s apart,
                        // to exercise navigation while a recording is already open.
                        for (i, p) in path.split(separator: "|").enumerated() {
                            if i > 0 { try? await Task.sleep(for: .seconds(3)) }
                            await app.importFiles([URL(fileURLWithPath: String(p))])
                        }
                    }
                    // `-MurmurScript "tab:models,tab:library,delete"`: UI steps 2 s apart.
                    if let script = UserDefaults.standard.string(forKey: "MurmurScript") {
                        for step in script.split(separator: ",") {
                            try? await Task.sleep(for: .seconds(2))
                            print("[Murmur] step", step)
                            if step.hasPrefix("tab:") { app.debugTab = String(step.dropFirst(4)) }
                            if step.hasPrefix("show:"), let shape = PixelShape(rawValue: String(step.dropFirst(5))) { PixelStage.shared.show(shape) }
                            if step == "open", let id = app.lastImportedID { app.selectedRecordingID = id }
                            if step == "page", let id = app.lastImportedID { app.openRecording(id) }
                            if step == "play", let rec = app.lastImportedID.flatMap(app.recording) { app.player.toggle(rec.audioURL) }
                            if step == "close" { app.openedRecording = nil }
                            if step == "wait" { repeat { try? await Task.sleep(for: .seconds(1)) } while app.processing.isBusy }
                            #if os(macOS)
                            await ViewBench.step(String(step), app)
                            #endif
                            if step == "delete", let id = app.lastImportedID,
                               let rec = try? app.context.fetch(FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id })).first {
                                app.delete(rec)
                            }
                        }
                        print("[Murmur] script done")
                    }
                    #endif
                }
                .onChange(of: scenePhase) { _, phase in
                    guard app.libraryError == nil, !FileStore.isTesting else { return }
                    // Covers what no list of recordings sees: reminders, switched-off blocks.
                    app.refreshWidgets()
                    // What was changed by hand goes into the folder before the app sleeps.
                    if phase != .inactive { app.syncFolder() }
                    if phase == .active {
                        app.models.resumeInterrupted()
                        app.reminders.sync()
                        Task { await app.drainShareInbox(); app.thinkOver(); app.findPlaces(); app.processing.drawMissingPictures() }
                    }
                }
                #if os(macOS)
                .frame(minWidth: 860, minHeight: 600)
                #endif
        }
        #if os(macOS)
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
        #endif
    }
}

#if os(macOS)
/// Menu bar commands for the recording that is open in the front window.
struct RecordingCommands: Commands {
    @FocusedValue(\.recordingActions) private var actions

    var body: some Commands {
        CommandMenu("Запись") {
            Button("Воспроизвести / пауза") { actions?.togglePlay() }
                .disabled(actions == nil)
            Divider()
            Button("Распознать заново…") { actions?.retranscribe() }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(actions == nil)
            Button("Пересоздать анализ") { actions?.reanalyze() }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(actions == nil)
            Button("Просмотр Markdown") { actions?.showMarkdown() }
                .disabled(actions == nil)
            Divider()
            Button("Удалить…") { actions?.delete() }
                .disabled(actions == nil)
        }
    }
}
#endif

#if os(macOS)
/// The marks of Markdown, for the note that is being written in the front window.
struct NoteCommands: Commands {
    @FocusedValue(\.noteEditor) private var editor
    @AppStorage(NoteFocus.key) private var focus = NoteFocus.paragraph

    var body: some Commands {
        CommandMenu("Формат") {
            Group {
                item("Жирный", "b") { $0.wrapped("**") }
                item("Курсив", "i", [.command, .control]) { $0.wrapped("*") }
                item("Выделить", "h", [.command, .shift]) { $0.wrapped("==") }
                item("Зачеркнуть", "x", [.command, .shift]) { $0.wrapped("~~") }
                item("Код", "e") { $0.wrapped("`") }
                Divider()
                item("Заголовок 1", "1", [.command, .option]) { $0.heading(1) }
                item("Заголовок 2", "2", [.command, .option]) { $0.heading(2) }
                item("Заголовок 3", "3", [.command, .option]) { $0.heading(3) }
                Divider()
                item("Дело", "l") { $0.marked("- [ ] ") }
                item("Список", "8", [.command, .shift]) { $0.marked("- ") }
                item("Нумерованный", "7", [.command, .shift]) { $0.marked("1. ") }
                item("Цитата", "9", [.command, .shift]) { $0.marked("> ") }
                Divider()
                Button("Связать…") { editor?.link() }.keyboardShortcut("k", modifiers: .command)
                Divider()
                Toggle("Фокус на абзаце", isOn: Binding(get: { focus != .off }, set: { focus = $0 ? .paragraph : .off })).keyboardShortcut("d", modifiers: .command)
            }
            .disabled(editor == nil)
        }
    }

    private func item(_ name: LocalizedStringKey, _ key: KeyEquivalent, _ keys: EventModifiers = .command, _ change: @escaping (NoteEdit) -> NoteEdit) -> some View {
        Button(name) { editor?.run(change) }.keyboardShortcut(key, modifiers: keys)
    }
}
#endif

/// Equal while the recording is the same: new closures on every update would otherwise update the page without end.
struct RecordingActions: Equatable {
    var id: UUID
    var togglePlay: () -> Void
    var retranscribe: () -> Void
    var reanalyze: () -> Void
    var showMarkdown: () -> Void
    var delete: () -> Void

    static func == (a: Self, b: Self) -> Bool { a.id == b.id }
}

extension FocusedValues {
    @Entry var recordingActions: RecordingActions?
    @Entry var noteEditor: NoteEditor?
}
