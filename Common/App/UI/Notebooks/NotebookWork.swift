import SwiftUI

/// What is ahead in a notebook: reminders, promises and tasks from its recordings, and the to-dos in its notes.
struct NotebookTasks: View {
    var notebook: Notebook
    var recordings: [Recording]

    struct Todo: Identifiable {
        var id: String { "\(note.id)-\(line)" }
        var note: Note, line: Int, text: String
    }

    /// What is not ticked off in its open notes.
    static func todos(_ notebook: Notebook) -> [Todo] {
        NotesStore.shared.plain.filter { n in notebook.notes?.contains { $0.note == n.id } == true }.flatMap { n in
            NoteBlock.parse(n.text?.body ?? "").compactMap { b in
                if case .task(let line, _, false, let s) = b, !s.isEmpty { Todo(note: n, line: line, text: s) } else { nil }
            }
        }
    }

    var body: some View {
        let inside = Set(recordings.map(\.id)), reminders = ReminderStore.shared.upcoming().filter { inside.contains($0.recording) }
        let todos = Self.todos(notebook)
        if reminders.isEmpty, todos.isEmpty, OpenItemsSection.count(recordings) == 0 { Text("Задач пока нет").foregroundStyle(.secondary) }
        if !reminders.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Напоминания"), symbol: "")
                ForEach(reminders) { r in
                    ReminderRow(reminder: r)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
        }
        OpenItemsSection(recordings: recordings, titled: true)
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

/// The recordings of a notebook, as they stand in the feed.
struct NotebookRecordings: View {
    var notebook: UUID
    var recordings: [Recording]
    var zoom: Namespace.ID
    var open: (UUID) -> Void
    @State private var swiped: UUID?
    @State private var deleting: Recording?

    var body: some View {
        EdgeRows { row in
            ForEach(recordings) { RecordingLine(recording: $0, row: row, zoom: zoom, swiped: $swiped, deleting: $deleting, notebook: notebook, open: open) }
        }
        .deletesRecording($deleting)
    }
}

/// The notes of a notebook. Of locked ones only how many there are, until the vault is open.
struct NotebookNotes: View {
    var notebook: Notebook
    var door: VaultDoor
    var open: (UUID) -> Void
    @State private var swiped: UUID?
    @State private var deleting: Note?

    var body: some View {
        let store = NotesStore.shared, pages = Set(notebook.notes?.map(\.note) ?? [])
        let shown = (store.isOpen ? store.locked : []).filter { pages.contains($0.id) } + store.plain.filter { pages.contains($0.id) }
        let closed = store.isOpen ? 0 : store.locked.count { pages.contains($0.id) }
        if shown.isEmpty, closed == 0 { Text("Заметок пока нет").foregroundStyle(.secondary) }
        if !shown.isEmpty {
            EdgeRows { row in
                ForEach(shown) { NoteLine(note: $0, row: row, swiped: $swiped, deleting: $deleting, notebook: notebook.id, open: open) }
            }
            .deletesNote($deleting)
        }
        if closed > 0 {
            HStack {
                Label("Закрытых: \(closed)", systemImage: "lock").foregroundStyle(.secondary)
                Spacer()
                Button("Открыть") { door.open() }.buttonStyle(.bordered).disabled(door.isBusy)
            }
        }
    }
}

/// Rows as in the feed: on a phone they reach the edges of the screen, past the margins of the page.
struct EdgeRows<Rows: View>: View {
    @ViewBuilder var rows: (RowShape) -> Rows
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    private var margin: CGFloat { width == .compact ? 28 : 0 }
    #else
    private let margin: CGFloat = 0
    #endif

    var body: some View {
        LazyVStack(spacing: 0) { rows(RowShape(margin: margin)) }.padding(.horizontal, -margin)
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
