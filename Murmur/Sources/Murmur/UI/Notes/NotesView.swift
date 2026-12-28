import SwiftUI
import UniformTypeIdentifiers

struct NoteRef: Hashable, Identifiable { var id: UUID; var editing = false }
struct NoteFolderRef: Hashable { var path: String }
struct LockedNotesRef: Hashable {}

struct NotesView: View {
    var body: some View {
        NavigationStack {
            NoteShelf(path: "")
                .navigationTitle("Заметки")
                #if os(iOS)
                .toolbar(.hidden, for: .navigationBar)
                #endif
                .navigationDestination(for: NoteRef.self) { NoteView(ref: $0) }
                .navigationDestination(for: NoteFolderRef.self) { NoteShelf(path: $0.path) }
                .navigationDestination(for: LockedNotesRef.self) { _ in LockedNotes() }
        }
    }
}

/// All the notes, or those of one folder.
private struct NoteShelf: View {
    var path: String
    @State private var query = ""
    @State private var tag: String?
    @State private var opened: NoteRef?
    @State private var importing = false
    @FocusState private var searching: Bool
    @State private var door = VaultDoor()
    @Environment(AppModel.self) private var app

    private var isRoot: Bool { path.isEmpty }
    private var narrowed: Bool { tag != nil || !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let store = NotesStore.shared
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack {
                    if isRoot { Text("Заметки").font(.system(size: 30, weight: .semibold)).tracking(-0.4) } else { Text(NoteMarks.name(path)).pageTitle() }
                    Spacer()
                    if isRoot {
                        #if os(iOS)
                        add.buttonStyle(.bordered).buttonBorderShape(.circle)
                        #else
                        add.menuIndicator(.hidden).fixedSize()
                        #endif
                        #if os(iOS)
                        ProfileButton().buttonStyle(RingButtonStyle(size: 36))
                        #endif
                    }
                }
                if store.failed { Text("Не удалось сохранить заметки").font(.subheadline.weight(.medium)) }
                // A sync that works has nothing to say here; its page is in the settings.
                if isRoot, FolderSync.neon.base != nil, FolderSync.neon.error != nil {
                    NavigationLink { NeonView() } label: { Label("Заметки не синхронизируются", systemImage: "exclamationmark.triangle").font(.subheadline).foregroundStyle(.secondary) }.buttonStyle(.plain)
                }
                if isRoot, !store.notes.isEmpty { search }
                if narrowed { NoteRows(notes: store.find(query, tag: tag), empty: true) } else { content(store) }
            }
            .padding(.horizontal, 28)
            .padding(.top, isRoot ? 20 : 12)
            .padding(.bottom, 60)
            .pageColumn()
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.immediately)
        .background { AuroraBackground() }
        .modifier(FolderBar(path: path) { add })
        .navigationDestination(item: $opened) { NoteView(ref: $0) }
        .opensVault(door)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .plainText, UTType(filenameExtension: "md") ?? .plainText], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { let n = store.bring(urls); app.toast = n == 0 ? loc("Новых заметок не нашлось") : loc("Добавлено заметок: \(n)") }
        }
    }

    private var add: some View {
        Menu {
            Button("Заметка", systemImage: "square.and.pencil") { opened = NoteRef(id: NotesStore.shared.create(folder: path), editing: true) }
            if isRoot {
                Button("Заметка дня", systemImage: "calendar") { let id = NotesStore.shared.daily(); opened = NoteRef(id: id, editing: NotesStore.shared.text(id)?.body.isEmpty ?? true) }
                Section("Закрытая") {
                    ForEach(NoteTemplate.allCases, id: \.self) { t in Button(t.title, systemImage: t.symbol) { addLocked(t) } }
                }
                Button("Импорт Markdown…", systemImage: "square.and.arrow.down") { importing = true }
            }
        } label: { if isRoot { Image(systemName: "plus").frame(width: 22, height: 22) } else { Image(systemName: "plus") } }
            .menuStyle(.button)
            .accessibilityLabel("Новая заметка")
    }

    private func addLocked(_ t: NoteTemplate) {
        door.open {
            do { opened = NoteRef(id: try NotesStore.shared.createLocked(t.text), editing: true) } catch { door.error = error.localizedDescription }
        }
    }

    private var search: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Поиск", text: $query).textFieldStyle(.plain).autocorrectionDisabled().focused($searching)
                if !query.isEmpty { Button("Очистить", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Theme.faint, in: .rect(cornerRadius: 11, style: .continuous))
            // Tags are for looking for something, and stay away otherwise.
            let tags = searching || narrowed ? NotesStore.shared.tags : []
            if !tags.isEmpty {
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(tags, id: \.tag) { t in
                            Button("#\(t.tag)") { withAnimation(Theme.motion) { tag = tag == t.tag ? nil : t.tag } }
                                .buttonStyle(FacetButtonStyle(on: tag == t.tag))
                                .accessibilityAddTraits(tag == t.tag ? .isSelected : [])
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .scrollClipDisabled()
                .transition(.opacity)
            }
        }
        .animation(Theme.motion, value: searching)
    }

    @ViewBuilder private func content(_ store: NotesStore) -> some View {
        let folders = store.folders(in: path)
        if isRoot || !folders.isEmpty {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 10)], spacing: 10) {
                ForEach(folders, id: \.path) { f in
                    NavigationLink(value: NoteFolderRef(path: f.path)) { tile("folder", Text(NoteMarks.name(f.path))) }.buttonStyle(.plain)
                }
                if isRoot {
                    NavigationLink(value: LockedNotesRef()) { tile(store.isOpen ? "lock.open" : "lock", Text("Закрытые"), alert: !store.waiting.isEmpty) }.buttonStyle(.plain)
                }
            }
        }
        let mine = store.plain.filter { $0.folder == path }
        if !mine.isEmpty { NoteRows(notes: mine) } else if store.plain.isEmpty, isRoot {
            VStack(spacing: 16) {
                PixelCat(whole: true, asleep: true).frame(width: 88)
                Button("Написать") { opened = NoteRef(id: store.create(), editing: true) }.buttonStyle(.ink)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 50)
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
                    if store.locked.isEmpty { Text("Пусто").foregroundStyle(.secondary) } else { NoteRows(notes: store.locked) }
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
    var empty = false
    @State private var swiped: UUID?
    @State private var deleting: Note?

    var body: some View {
        let store = NotesStore.shared
        LazyVStack(spacing: 0) {
            if notes.isEmpty, empty { Text("Ничего не нашлось").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading) }
            ForEach(notes) { n in
                SwipeActions(id: n.id, open: $swiped,
                             leading: [SwipeAction(title: n.pinned ? loc("Открепить") : loc("Закрепить"), symbol: n.pinned ? "pin.slash" : "pin") { withAnimation(Theme.motion) { store.pin(n.id) } }],
                             trailing: [SwipeAction(title: loc("Удалить"), symbol: "trash") { deleting = n }]) {
                    NavigationLink(value: NoteRef(id: n.id)) { NoteRow(note: n) }.buttonStyle(TapRowStyle())
                }
                .contextMenu {
                    Button(n.pinned ? "Открепить" : "Закрепить", systemImage: n.pinned ? "pin.slash" : "pin") { store.pin(n.id) }
                    Button("Удалить", systemImage: "trash", role: .destructive) { deleting = n }
                }
                if n.id != notes.last?.id { Rectangle().fill(Theme.line).frame(height: 1) }
            }
        }
        .confirmationDialog("Удалить заметку навсегда?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { n in
            Button("Удалить", role: .destructive) { withAnimation(Theme.motion) { store.delete(n.id) } }
        }
    }
}

/// A folder's page has the bar of every other page; the tab has none.
private struct FolderBar<Actions: View>: ViewModifier {
    var path: String
    @ViewBuilder var actions: Actions

    func body(content: Content) -> some View {
        if path.isEmpty { content } else { content.pageBar(NoteMarks.name(path)) { actions } }
    }
}

/// The title, how it begins, and its first picture.
struct NoteRow: View {
    var note: Note

    var body: some View {
        let store = NotesStore.shared
        // Of a locked one the title is enough: somebody may be looking over the shoulder.
        let line = note.isLocked ? "" : NoteMarks.snippet(store.text(note.id)?.body ?? "")
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(store.title(note.id)).font(.headline).lineLimit(1)
                    if note.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Закреплена") }
                }
                HStack(spacing: 8) {
                    Text(RelativeAge.short(note.modified)).foregroundStyle(.tertiary).layoutPriority(1)
                    if !line.isEmpty { Text(verbatim: line).foregroundStyle(.secondary) }
                }
                .font(.subheadline).lineLimit(1)
            }
            Spacer(minLength: 0)
            if !note.isLocked, let p = note.pictures?.first { NoteThumb(source: store.source(p, in: note.id)) }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct NoteThumb: View {
    var source: NotesStore.Source
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Theme.faint
            if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
        }
        .frame(width: 44, height: 44)
        .clipShape(.rect(cornerRadius: 9, style: .continuous))
        .task(id: NotesStore.shared.arrivals) { image = await Self.load(source) }
    }

    @concurrent private static func load(_ s: NotesStore.Source) async -> CGImage? { s.load().flatMap { NoteImage.image($0, side: 132) } }
}

/// Notes among the results of the search tab. Locked ones never.
struct FoundNotes: View {
    var query: String

    static func all(_ query: String) -> [Note] {
        query.trimmingCharacters(in: .whitespaces).count > 1 ? Array(NotesStore.shared.find(query, locked: false).prefix(5)) : []
    }

    var body: some View {
        let found = Self.all(query)
        if !found.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Заметки"), symbol: "")
                ForEach(found) { n in
                    NavigationLink(value: NoteRef(id: n.id)) { NoteRow(note: n) }.buttonStyle(RowButtonStyle())
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
        }
    }
}
