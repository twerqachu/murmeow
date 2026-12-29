import SwiftUI

/// What is ahead in a notebook: reminders, promises and tasks from its recordings, and the to-dos in its notes.
struct NotebookTasks: View {
    var notebook: Notebook
    var recordings: [Recording]

    private struct Todo: Identifiable {
        var id: String { "\(note.id)-\(line)" }
        var note: Note, line: Int, text: String
    }

    var body: some View {
        let inside = Set(recordings.map(\.id)), reminders = ReminderStore.shared.upcoming().filter { inside.contains($0.recording) }
        let todos = NotesStore.shared.plain.filter { n in notebook.notes?.contains { $0.note == n.id } == true }.flatMap { n in
            NoteBlock.parse(n.text?.body ?? "").compactMap { b in
                if case .task(let line, _, false, let s) = b, !s.isEmpty { Todo(note: n, line: line, text: s) } else { nil }
            }
        }
        if !reminders.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Напоминания"), symbol: "")
                ForEach(reminders) { r in
                    ReminderRow(reminder: r)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
        }
        OpenItemsSection(recordings: recordings, ticks: true)
        if !todos.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Дела из заметок"), symbol: "")
                ForEach(todos) { t in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        TickBox(done: false) { NotesStore.shared.write(t.note.id) { $0.body = NoteBlock.toggleTask($0.body, line: t.line) } }
                        NavigationLink { NoteView(ref: NoteRef(id: t.note.id)) } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(NoteMarks.plain(t.text)).font(.reading)
                                Text(NotesStore.shared.title(t.note.id)).font(.caption).foregroundStyle(.secondary)
                            }
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, 12)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
        }
    }
}

/// The notes of a notebook. Of locked ones only how many there are, until the vault is open.
struct NotebookNotes: View {
    var notebook: Notebook
    var door: VaultDoor

    var body: some View {
        let store = NotesStore.shared, pages = Set(notebook.notes?.map(\.note) ?? [])
        let shown = (store.isOpen ? store.locked : []).filter { pages.contains($0.id) } + store.plain.filter { pages.contains($0.id) }
        let closed = store.isOpen ? 0 : store.locked.count { pages.contains($0.id) }
        if !shown.isEmpty || closed > 0 {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Заметки"), symbol: "")
                ForEach(shown) { n in
                    NavigationLink { NoteView(ref: NoteRef(id: n.id)) } label: {
                        HStack(spacing: 10) {
                            if n.isLocked { Image(systemName: "lock").font(.caption).foregroundStyle(.secondary).accessibilityLabel("Закрытая") }
                            NoteRow(note: n)
                        }
                    }
                    .buttonStyle(RowButtonStyle())
                    .contextMenu { Button("Убрать из блокнота") { withAnimation(Theme.motion) { NotebookStore.shared.take(note: n.id, from: notebook.id) } } }
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
                if closed > 0 {
                    HStack {
                        Label("Закрытых: \(closed)", systemImage: "lock").foregroundStyle(.secondary)
                        Spacer()
                        Button("Открыть") { door.open() }.buttonStyle(.bordered).disabled(door.isBusy)
                    }
                    .padding(.vertical, 12)
                }
            }
        }
    }
}

/// Which notes lie in a notebook.
struct NotebookNotePicker: View {
    var ref: NotebookRef
    @State private var query = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let store = NotesStore.shared, all = store.find(query, locked: store.isOpen)
        NavigationStack {
            Form {
                if all.isEmpty { Text(query.isEmpty ? "Заметок пока нет" : "Ничего не нашлось").foregroundStyle(.secondary) }
                ForEach(all) { n in
                    Toggle(isOn: Binding(
                        get: { NotebookStore.shared[ref.id]?.notes?.contains { $0.note == n.id } == true },
                        set: { if $0 { NotebookStore.shared.put(note: n.id, into: ref.id) } else { NotebookStore.shared.take(note: n.id, from: ref.id) } }
                    )) {
                        if n.isLocked { Label(store.title(n.id), systemImage: "lock") } else { Text(store.title(n.id)) }
                    }
                }
            }
            .formStyle(.grouped)
            .searchable(text: $query)
            .navigationTitle("Заметки блокнота")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        #if os(macOS)
        .frame(width: 460, height: 520)
        #endif
        .coversSecrets()
    }
}
