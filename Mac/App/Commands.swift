import SwiftUI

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
