import SwiftUI
import UniformTypeIdentifiers

struct NoteRef: Hashable, Identifiable { var id: UUID; var editing = false }

/// What the feed and the folders open. Not by `NavigationLink(value:)`: on the Mac it does nothing there, see `RecordingPage`.
enum FeedPage: Hashable, Identifiable {
    case recording(UUID), note(NoteRef), folder(String), locked
    var id: Self { self }
}

/// The kinds of a new note.
enum NewNote: Hashable { case plain, daily, locked(NoteTemplate), imported }

/// What a list of notes has out: the page it opened, the import, the door of the vault.
@MainActor @Observable
final class NoteDesk {
    var opened: FeedPage?
    var importing = false
    let door = VaultDoor()

    func write(in folder: String = "") { opened = .note(NoteRef(id: NotesStore.shared.create(folder: folder), editing: true)) }

    func make(_ kind: NewNote) {
        switch kind {
        case .plain: write()
        case .daily: let id = NotesStore.shared.daily(); opened = .note(NoteRef(id: id, editing: NotesStore.shared.text(id)?.body.isEmpty ?? true))
        case .locked(let t): writeLocked(t)
        case .imported: importing = true
        }
    }

    func writeLocked(_ t: NoteTemplate) {
        door.open { [self] in
            do { opened = .note(NoteRef(id: try NotesStore.shared.createLocked(t.text), editing: true)) } catch { door.error = error.localizedDescription }
        }
    }
}

extension View {
    /// `zoom`: where the rows of the recordings grow into their pages.
    func opensPages(_ desk: NoteDesk, zoom: Namespace.ID? = nil) -> some View { modifier(DeskPages(desk: desk, zoom: zoom)) }
}

private struct DeskPages: ViewModifier {
    @Bindable var desk: NoteDesk
    var zoom: Namespace.ID?
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content
            .navigationDestination(item: $desk.opened) { page in
                switch page {
                case .recording(let id):
                    #if os(iOS)
                    if let zoom { RecordingPage(id: id).navigationTransition(.zoom(sourceID: id, in: zoom)) } else { RecordingPage(id: id) }
                    #else
                    RecordingPage(id: id)
                    #endif
                // Its own page each time: the plus can start a note while another one is open.
                case .note(let ref): NoteView(ref: ref).id(ref)
                case .folder(let path): NoteShelf(path: path)
                case .locked: LockedNotes()
                }
            }
            .opensVault(desk.door)
            .fileImporter(isPresented: $desk.importing, allowedContentTypes: [.folder, .plainText, UTType(filenameExtension: "md") ?? .plainText], allowsMultipleSelection: true) { r in
                if case .success(let urls) = r { let n = NotesStore.shared.bring(urls); app.toast = n == 0 ? loc("Новых заметок не нашлось") : loc("Добавлено заметок: \(n)") }
            }
    }
}

/// All but the plain one.
struct NewNoteKinds: View {
    var make: (NewNote) -> Void

    var body: some View {
        Button("Заметка дня", systemImage: "calendar") { make(.daily) }
        Section("Закрытая") {
            ForEach(NoteTemplate.allCases, id: \.self) { t in Button(t.title, systemImage: t.symbol) { make(.locked(t)) } }
        }
        Button("Импорт Markdown…", systemImage: "square.and.arrow.down") { make(.imported) }
    }
}

/// Everything a new note can be. In a folder, only a plain one.
struct NewNoteMenu: View {
    var desk: NoteDesk
    var folder = ""

    var body: some View {
        Menu {
            Button("Заметка", systemImage: "square.and.pencil") { desk.write(in: folder) }
            if folder.isEmpty { NewNoteKinds { desk.make($0) } }
        } label: { Image(systemName: "square.and.pencil") }
            #if os(iOS)
            .menuStyle(.button)
            #endif
            .menuIndicator(.hidden)
            .help("Новая заметка")
            .hotkey(.n) { desk.write(in: folder) }
            .accessibilityLabel("Новая заметка")
    }
}

/// The notes of one folder.
private struct NoteShelf: View {
    var path: String
    @State private var desk = NoteDesk()

    var body: some View {
        let mine = NotesStore.shared.plain.filter { $0.folder == path }
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(NoteMarks.name(path)).pageTitle()
                NoteTiles(path: path, desk: desk)
                if !mine.isEmpty { NoteRows(notes: mine) { desk.opened = .note(NoteRef(id: $0)) } }
            }
            .padding(.horizontal, 28)
            .padding(.top, 12)
            .padding(.bottom, 60)
            .pageColumn()
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background { AuroraBackground() }
        .pageBar(NoteMarks.name(path)) { NewNoteMenu(desk: desk, folder: path) }
        .opensPages(desk)
    }
}

/// The folders and, at the top level, the locked notes.
struct NoteTiles: View {
    var path = ""
    var desk: NoteDesk

    var body: some View {
        let store = NotesStore.shared, folders = store.folders(in: path)
        if path.isEmpty || !folders.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                ForEach(folders, id: \.path) { f in
                    Button { desk.opened = .folder(f.path) } label: { tile("folder", Text(NoteMarks.name(f.path))) }.buttonStyle(.plain)
                }
                if path.isEmpty {
                    Button { desk.opened = .locked } label: { tile(store.isOpen ? "lock.open" : "lock", Text("Закрытые"), alert: !store.waiting.isEmpty) }.buttonStyle(.plain)
                }
            }
        }
    }

    private func tile(_ symbol: String, _ name: Text, alert: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Image(systemName: symbol).font(.title3.weight(.light)).contentTransition(.symbolEffect(.replace))
                Spacer()
                if alert { Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary) }
            }
            name.font(.subheadline.weight(.medium)).lineLimit(1)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.faint, in: Theme.card)
        .contentShape(Theme.card)
    }
}

/// Says when the notes could not be saved or synced. A sync that works has nothing to say here.
struct NoteTroubles: View {
    var body: some View {
        if NotesStore.shared.failed { Text("Не удалось сохранить заметки").font(.subheadline.weight(.medium)) }
        if FolderSync.neon.base != nil, FolderSync.neon.error != nil {
            NavigationLink { NeonView() } label: { Label("Заметки не синхронизируются", systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.secondary) }.buttonStyle(.plain)
        }
    }
}

struct NoNotes: View {
    var desk: NoteDesk

    var body: some View {
        VStack(spacing: 16) {
            PixelCat(whole: true, asleep: true).frame(width: 88)
            Button("Написать") { desk.write() }.buttonStyle(.ink)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 50)
    }
}

/// Behind the lock: cards, passwords, documents.
private struct LockedNotes: View {
    @State private var door = VaultDoor()
    @State private var opened: NoteRef?

    var body: some View {
        let store = NotesStore.shared
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Закрытые").pageTitle()
                if store.vault == nil {
                    Text("Карты, пароли и документы. Они зашифрованы, и открыть их можно только по Face ID, Touch ID или паролю устройства.").foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Включить") { door.open() }.buttonStyle(.ink).disabled(door.isBusy)
                } else if !store.isOpen {
                    VStack(spacing: 18) {
                        PixelCat(whole: true, asleep: true).frame(width: 88)
                        Button("Открыть") { door.open() }.buttonStyle(.ink).disabled(door.isBusy)
                        if !store.waiting.isEmpty { Text("Закрытые заметки меняли на двух устройствах. Откройте их, чтобы зашифровать вторую версию.").font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center) }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 60)
                } else {
                    if store.vault?.codeSaved == false {
                        NavigationLink { VaultSettings() } label: { Label("Сохраните код восстановления", systemImage: "key").font(.subheadline.weight(.medium)) }.buttonStyle(.plain)
                    }
                    if !store.foreign.isEmpty {
                        Button("Заметок с другого устройства: \(store.foreign.count). Ввести код →") { door.askForOther() }.font(.subheadline.weight(.medium)).buttonStyle(.plain)
                    }
                    if store.locked.isEmpty { Text("Пусто").foregroundStyle(.secondary) } else { NoteRows(notes: store.locked) { opened = NoteRef(id: $0) } }
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 12)
            .padding(.bottom, 60)
            .pageColumn()
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background { AuroraBackground() }
        .pageBar(loc("Закрытые")) {
            if store.isOpen { Button("Закрыть на замок", systemImage: "lock") { withAnimation(Theme.motion) { store.lock() } } }
            Menu("Новая заметка", systemImage: "plus") {
                ForEach(NoteTemplate.allCases, id: \.self) { t in
                    Button(t.title, systemImage: t.symbol) {
                        door.open { do { opened = NoteRef(id: try store.createLocked(t.text), editing: true) } catch { door.error = error.localizedDescription } }
                    }
                }
            }
        }
        .navigationDestination(item: $opened) { NoteView(ref: $0) }
        .opensVault(door)
    }
}

private struct NoteRows: View {
    var notes: [Note]
    var open: (UUID) -> Void
    @State private var swiped: UUID?
    @State private var deleting: Note?
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var width
    /// On a phone the rows reach the edges of the screen, as in the feed.
    private var margin: CGFloat { width == .compact ? 28 : 0 }
    #else
    private let margin: CGFloat = 0
    #endif

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(notes) { NoteLine(note: $0, inset: max(4, margin), swiped: $swiped, deleting: $deleting, open: open) }
        }
        .padding(.horizontal, -margin)
        .deletesNote($deleting)
    }
}

/// A note's row with everything that can be done to it, and the line under it.
struct NoteLine: View {
    var note: Note
    var inset: CGFloat
    /// The row whose buttons are out.
    @Binding var swiped: UUID?
    @Binding var deleting: Note?
    var open: (UUID) -> Void

    var body: some View {
        let store = NotesStore.shared, symbol = note.pinned ? "pin.slash" : "pin"
        SwipeActions(id: note.id, open: $swiped,
                     leading: [SwipeAction(title: note.pinned ? loc("Открепить") : loc("Закрепить"), symbol: symbol) { withAnimation(Theme.motion) { store.pin(note.id) } }],
                     trailing: [SwipeAction(title: loc("Удалить"), symbol: "trash") { deleting = note }]) {
            Button { open(note.id) } label: { NoteRow(note: note, inset: inset) }.buttonStyle(TapRowStyle())
        }
        .contextMenu {
            Button(note.pinned ? "Открепить" : "Закрепить", systemImage: symbol) { store.pin(note.id) }
            Button("Удалить", systemImage: "trash", role: .destructive) { deleting = note }
        }
        Rectangle().fill(Theme.line).frame(height: 1)
    }
}

extension View {
    func deletesNote(_ note: Binding<Note?>) -> some View {
        confirmationDialog("Удалить заметку навсегда?", isPresented: Binding(get: { note.wrappedValue != nil }, set: { if !$0 { note.wrappedValue = nil } }), titleVisibility: .visible, presenting: note.wrappedValue) { n in
            Button("Удалить", role: .destructive) { withAnimation(Theme.motion) { NotesStore.shared.delete(n.id) } }
        }
    }
}

/// A note in a list, with the look of a recording.
struct NoteRow: View {
    var note: Note
    var inset: CGFloat = 4

    var body: some View {
        FeedRow(title: title, inset: inset) {
            KindIcon(symbol: "note.text", name: loc("Заметка"))
            RecordingMeta(date: note.modified)
            if note.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Закреплена") }
        } more: {
        } backdrop: {
            NoteBackdrop(note: note)
        }
    }

    /// Without a title, how it begins. Of a locked one not even that: somebody may be looking over the shoulder.
    private var title: String {
        let store = NotesStore.shared
        if !note.isLocked, let t = store.text(note.id), t.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let line = NoteMarks.snippet(t.body)
            if !line.isEmpty { return line }
        }
        return store.title(note.id)
    }
}

/// Notes among the results of the search tab. Locked ones never.
struct FoundNotes: View {
    var query: String
    var open: (UUID) -> Void
    @State private var expanded = false

    static func all(_ query: String) -> [Note] {
        query.trimmingCharacters(in: .whitespaces).count > 1 ? NotesStore.shared.find(query, locked: false) : []
    }

    var body: some View {
        let found = Self.all(query)
        if !found.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Заметки"), symbol: "")
                ForEach(expanded ? found : Array(found.prefix(5))) { n in
                    Button { open(n.id) } label: { NoteRow(note: n) }.buttonStyle(RowButtonStyle())
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
                if found.count > 5 { MoreButton(expanded: $expanded, total: found.count).padding(.top, 12) }
            }
            .onChange(of: query) { expanded = false }
        }
    }
}
