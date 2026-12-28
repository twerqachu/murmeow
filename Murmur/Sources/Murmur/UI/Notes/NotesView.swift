import SwiftUI
import UniformTypeIdentifiers

struct NoteRef: Hashable, Identifiable { var id: UUID; var editing = false }
struct NoteFolderRef: Hashable { var path: String }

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
        }
    }
}

/// All the notes, or those of one folder.
private struct NoteShelf: View {
    var path: String
    @State private var query = ""
    @State private var tag: String?
    @State private var opened: NoteRef?
    @State private var swiped: UUID?
    @State private var deleting: Note?
    @State private var importing = false
    @State private var door = VaultDoor()
    @Environment(AppModel.self) private var app

    private var isRoot: Bool { path.isEmpty }
    private var narrowed: Bool { tag != nil || !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var body: some View {
        let store = NotesStore.shared
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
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
                if isRoot {
                    NavigationLink { NeonView() } label: {
                        HStack(spacing: 12) {
                            Image(systemName: FolderSync.neon.error == nil ? "cylinder.split.1x2" : "exclamationmark.triangle").frame(width: 22)
                            Text("База Neon")
                            Spacer()
                            Text(NeonView.status).foregroundStyle(.secondary).lineLimit(1)
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                        .font(.subheadline)
                        .contentShape(.rect)
                    }
                    .buttonStyle(RowButtonStyle())
                }
                if store.failed { Text("Не удалось сохранить заметки").font(.subheadline.weight(.medium)) }
                if isRoot, !store.notes.isEmpty { search }
                if narrowed { rows(store.find(query, tag: tag), empty: true) } else { content(store) }
            }
            .padding(.horizontal, 28)
            .padding(.top, isRoot ? 20 : 12)
            .padding(.bottom, 60)
            .pageColumn()
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.immediately)
        .onScrollPhaseChange { _, phase in if phase == .interacting { swiped = nil } }
        .background { AuroraBackground() }
        .modifier(FolderBar(path: path) { add })
        .navigationDestination(item: $opened) { NoteView(ref: $0) }
        .opensVault(door)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .plainText, UTType(filenameExtension: "md") ?? .plainText], allowsMultipleSelection: true) { r in
            if case .success(let urls) = r { let n = store.bring(urls); app.toast = n == 0 ? loc("Новых заметок не нашлось") : loc("Добавлено заметок: \(n)") }
        }
        .confirmationDialog("Удалить заметку навсегда?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { n in
            Button("Удалить", role: .destructive) { withAnimation(Theme.motion) { store.delete(n.id) } }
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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Искать в заметках", text: $query).textFieldStyle(.plain).autocorrectionDisabled()
                if !query.isEmpty { Button("Очистить", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary) }
            }
            .padding(12)
            .overlay { Theme.card.strokeBorder(Theme.outline, lineWidth: Theme.stroke) }
            let tags = NotesStore.shared.tags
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
            }
        }
    }

    @ViewBuilder private func content(_ store: NotesStore) -> some View {
        if isRoot { vault(store) }
        let folders = store.folders(in: path)
        if !folders.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Папки"), symbol: "").padding(.bottom, 4)
                ForEach(folders, id: \.path) { f in
                    NavigationLink(value: NoteFolderRef(path: f.path)) {
                        HStack(spacing: 12) {
                            Image(systemName: "folder").frame(width: 22)
                            Text(NoteMarks.name(f.path))
                            Spacer()
                            Text("\(f.count)").monospacedDigit().foregroundStyle(.secondary)
                        }
                        .padding(.vertical, 13)
                    }
                    .buttonStyle(RowButtonStyle())
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
        }
        let mine = store.plain.filter { $0.folder == path }
        if !mine.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if isRoot { SectionTitle(title: loc("Заметки"), symbol: "").padding(.bottom, 4) }
                rows(mine)
            }
        } else if store.plain.isEmpty, isRoot {
            VStack(alignment: .leading, spacing: 14) {
                Text("Обычные заметки в Markdown: папки, метки #так, ссылки [[на другие заметки]] и списки дел.").foregroundStyle(.secondary)
                Button("Написать") { opened = NoteRef(id: store.create(), editing: true) }.buttonStyle(.ink)
            }
        }
    }

    @ViewBuilder private func vault(_ store: NotesStore) -> some View {
        let locked = store.locked
        if store.vault == nil {
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "lock").font(.title2.weight(.light))
                VStack(alignment: .leading, spacing: 6) {
                    Text("Карты, пароли, документы").font(.title3.weight(.semibold))
                    Text("Закрытые заметки зашифрованы. Открыть их можно только по Face ID, Touch ID или паролю устройства.").foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Button("Включить") { door.open() }.buttonStyle(.ink).disabled(door.isBusy)
            }
            .glassCard()
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Image(systemName: store.isOpen ? "lock.open" : "lock").frame(width: 22).contentTransition(.symbolEffect(.replace))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Закрытые").font(.headline)
                        Text(locked.isEmpty ? loc("Пусто") : loc("Заметок: \(locked.count)")).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(store.isOpen ? "Закрыть" : "Открыть") {
                        if store.isOpen { withAnimation(Theme.motion) { store.lock() } } else { door.open() }
                    }
                    .buttonStyle(.bordered)
                    .disabled(door.isBusy)
                }
                if !store.isOpen, !store.waiting.isEmpty {
                    Text("Закрытые заметки меняли на двух устройствах. Откройте их, чтобы зашифровать вторую версию.").font(.subheadline.weight(.medium)).padding(.top, 14)
                }
                if store.isOpen {
                    if store.vault?.codeSaved == false {
                        NavigationLink { VaultSettings() } label: { Text("Код восстановления ещё не сохранён →").font(.subheadline.weight(.medium)).padding(.top, 14) }.buttonStyle(.plain)
                    }
                    if !store.foreign.isEmpty {
                        Button("Заметок с другого устройства: \(store.foreign.count). Ввести код →") { door.askForOther() }.font(.subheadline.weight(.medium)).padding(.top, 14).buttonStyle(.plain)
                    }
                    if !locked.isEmpty { rows(locked).padding(.top, 10) }
                }
            }
            .glassCard()
        }
    }

    @ViewBuilder private func rows(_ notes: [Note], empty: Bool = false) -> some View {
        if notes.isEmpty, empty { Text("Ничего не нашлось").foregroundStyle(.secondary) }
        LazyVStack(spacing: 0) {
            ForEach(notes) { n in
                SwipeActions(id: n.id, open: $swiped,
                             leading: [SwipeAction(title: n.pinned ? loc("Открепить") : loc("Закрепить"), symbol: n.pinned ? "pin.slash" : "pin") { withAnimation(Theme.motion) { NotesStore.shared.pin(n.id) } }],
                             trailing: [SwipeAction(title: loc("Удалить"), symbol: "trash") { deleting = n }]) {
                    NavigationLink(value: NoteRef(id: n.id)) { NoteRow(note: n) }.buttonStyle(TapRowStyle())
                }
                Rectangle().fill(Theme.line).frame(height: 1)
            }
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

struct NoteRow: View {
    var note: Note

    var body: some View {
        let store = NotesStore.shared, body = store.text(note.id)?.body ?? ""
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                if note.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(.secondary).accessibilityLabel("Закреплена") }
                Text(store.title(note.id)).font(.headline).lineLimit(1)
                Spacer(minLength: 8)
                Text(RelativeAge.short(note.modified)).font(.caption).foregroundStyle(.secondary)
            }
            // Of a locked one the title is enough: somebody may be looking over the shoulder.
            let line = note.isLocked ? "" : NoteMarks.snippet(body)
            if !line.isEmpty { Text(line).font(.subheadline).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading) }
        }
        .padding(.vertical, 13)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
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
