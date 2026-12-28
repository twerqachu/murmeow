import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One note: read as a page, or edited as Markdown.
struct NoteView: View {
    var ref: NoteRef
    @State private var editing: Bool
    /// The title before it was edited, so that links can follow.
    @State private var oldTitle = ""
    @State private var editor = NoteEditor()
    @State private var next: NoteRef?
    @State private var missing: String?
    @State private var confirmDelete = false
    @State private var confirmReveal = false
    @State private var moving = false
    @State private var folder = ""
    @State private var door = VaultDoor()
    @State private var sharing = false
    @FocusState private var naming: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    init(ref: NoteRef) {
        self.ref = ref
        _editing = State(initialValue: ref.editing)
    }

    var body: some View {
        let store = NotesStore.shared
        Group {
            if let n = store[ref.id] {
                if let t = store.text(n.id) {
                    if editing { edit(n, t) } else { read(n, t) }
                } else { closed }
            } else {
                CatNotice("Заметка удалена").toolbarRole(.editor)
            }
        }
        .background { AuroraBackground() }
        .navigationDestination(item: $next) { NoteView(ref: $0) }
        .opensVault(door)
        .sheet(isPresented: $sharing) { ShareNoteSheet(note: ref.id) }
        .alert("Такой заметки нет", isPresented: Binding(get: { missing != nil }, set: { if !$0 { missing = nil } }), presenting: missing) { name in
            Button("Создать") { create(name) }
            Button("Отмена", role: .cancel) {}
        } message: { name in
            if store.isOpen || store.locked.isEmpty { Text("Создать «\(name)»?") } else { Text("Создать «\(name)»? Возможно, она среди закрытых.") }
        }
        .onAppear {
            guard editing else { return }
            store.startEditing(ref.id)
            if oldTitle.isEmpty { oldTitle = store.text(ref.id)?.title ?? "" }
        }
        .onDisappear { finish(); store.flush() }
    }

    // MARK: Locked

    private var closed: some View {
        VStack(spacing: 18) {
            PixelCat(whole: true, asleep: true).frame(width: 88)
            Text(NotesStore.shared.isOpen ? "Эту заметку не удалось расшифровать" : "Заметка закрыта").font(.headline)
            if !NotesStore.shared.isOpen { Button("Открыть") { door.open() }.buttonStyle(.ink).disabled(door.isBusy) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .inlineTitle()
    }

    // MARK: Reading

    private func read(_ n: Note, _ t: NoteText) -> some View {
        let store = NotesStore.shared, back = store.backlinks(n.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    if n.isLocked { Label("Закрытая", systemImage: "lock").eyebrow() } else if !n.folder.isEmpty { Text(n.folder).eyebrow() }
                    Text(store.title(n.id)).pageTitle()
                }
                if t.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Написать") { startEditing() }.buttonStyle(.bordered)
                } else {
                    NotePage(note: n, body: t.body, edit: startEditing) { follow($0) }
                }
                if !back.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionTitle(title: loc("Ссылаются сюда"), symbol: "")
                        ForEach(back) { b in
                            Button { next = NoteRef(id: b.id) } label: { NoteRow(note: b) }.buttonStyle(RowButtonStyle())
                            Rectangle().fill(Theme.line).frame(height: 1)
                        }
                    }
                    .padding(.top, 12)
                }
                let words = t.body.split(whereSeparator: \.isWhitespace).count { $0.contains { $0.isLetter || $0.isNumber } }
                Text("Слов: \(words) · изменено \(n.modified.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: UILanguage.locale)))").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 28)
            .padding(.top, 12)
            .padding(.bottom, 60)
            .pageColumn()
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .pageBar(store.title(n.id)) {
            Button("Править", systemImage: "pencil") { startEditing() }
            menu(n, t)
        }
        .confirmationDialog("Удалить заметку навсегда?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { dismiss(); store.delete(n.id) }
        }
        .confirmationDialog("Снять защиту?", isPresented: $confirmReveal, titleVisibility: .visible) {
            Button("Снять защиту") { do { try store.reveal(n.id) } catch { door.error = error.localizedDescription } }
        } message: {
            Text("Заметка будет храниться без шифрования, появится в поиске и уйдёт на другие устройства открытой.")
        }
        .alert("Папка", isPresented: $moving) {
            TextField("Работа/Планы", text: $folder)
            Button("Переместить") { store.move(n.id, to: folder) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Вложенные папки пишите через косую черту.")
        }
    }

    private func menu(_ n: Note, _ t: NoteText) -> some View {
        let store = NotesStore.shared
        return Menu {
            Button(n.pinned ? "Открепить" : "Закрепить", systemImage: n.pinned ? "pin.slash" : "pin") { store.pin(n.id) }
            let books = NotebookStore.shared.notebooks
            if !books.isEmpty {
                Menu("Блокнот", systemImage: "book.closed") {
                    ForEach(books) { b in
                        Toggle(b.name, isOn: Binding(get: { NotebookStore.shared[b.id]?.notes?.contains { $0.note == n.id } == true },
                                                     set: { if $0 { NotebookStore.shared.put(note: n.id, into: b.id) } else { NotebookStore.shared.take(note: n.id, from: b.id) } }))
                    }
                }
            }
            if n.isLocked {
                Button("Снять защиту…", systemImage: "lock.open") { confirmReveal = true }
            } else {
                Menu("Папка", systemImage: "folder") {
                    if !n.folder.isEmpty { Button("Без папки") { store.move(n.id, to: "") } }
                    ForEach(store.allFolders.filter { $0 != n.folder }, id: \.self) { f in Button(f) { store.move(n.id, to: f) } }
                    Button("Новая папка…", systemImage: "folder.badge.plus") { folder = ""; moving = true }
                }
                Button("Закрыть на замок", systemImage: "lock") {
                    door.open { do { try store.hide(n.id) } catch { door.error = error.localizedDescription } }
                }
                ShareLink(item: "# \(store.title(n.id))\n\n\(t.body)") { Label("Поделиться", systemImage: "square.and.arrow.up") }
            }
            Button("Открыть по ссылке…", systemImage: "link") { sharing = true }
            Divider()
            Button("Удалить", systemImage: "trash", role: .destructive) { confirmDelete = true }
        } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("Ещё")
    }

    private func follow(_ target: String) {
        if let id = NotesStore.shared.resolve(target) { if id != ref.id { next = NoteRef(id: id) } } else { missing = target }
    }

    private func open(_ link: MarkdownSyntax.Link) {
        switch link {
        case .note(let s): follow(NoteMarks.links("[[\(s)]]").first?.target ?? s)
        // Nothing but pages and letters: the text may have come from elsewhere.
        case .address(let s): if let u = URL(string: s), ["http", "https", "mailto"].contains(u.scheme?.lowercased()) { openURL(u) }
        }
    }

    /// Next to this one, unless the link names a folder.
    private func create(_ target: String) {
        let parts = target.split(separator: "/").map(String.init)
        let path = parts.count > 1 ? NotesStore.path(parts.dropLast().joined(separator: "/")) : NotesStore.shared[ref.id]?.folder ?? ""
        next = NoteRef(id: NotesStore.shared.create(NoteText(title: NoteMarks.name(target)), folder: path), editing: true)
    }

    // MARK: Editing

    private func startEditing() {
        oldTitle = NotesStore.shared.text(ref.id)?.title ?? ""
        NotesStore.shared.startEditing(ref.id)
        withAnimation(Theme.motion) { editing = true }
    }

    private func finish() {
        guard editing else { return }
        NotesStore.shared.renamed(ref.id, from: oldTitle)
        oldTitle = NotesStore.shared.text(ref.id)?.title ?? ""
        NotesStore.shared.endEditing(ref.id)
    }

    private func edit(_ n: Note, _ t: NoteText) -> some View {
        let store = NotesStore.shared
        return VStack(alignment: .leading, spacing: 0) {
            TextField("Название", text: Binding(get: { store.text(n.id)?.title ?? "" }, set: { s in store.write(n.id) { $0.title = s } }))
                .textFieldStyle(.plain)
                .font(.system(size: 26, weight: .semibold))
                .focused($naming)
                .submitLabel(.next)
                .onSubmit { editor.focus() }
                .autocorrectionDisabled(n.isLocked)
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            MarkdownEditor(text: t.body, editor: editor, secret: n.isLocked, current: { store.text(n.id)?.body }) { s in store.write(n.id) { $0.body = s } }
        }
        .focusedSceneValue(\.noteEditor, editor)
        .safeAreaInset(edge: .bottom, spacing: 0) { NoteKeys(editor: editor, note: n.id).background(Theme.paper) }
        .inlineTitle()
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Готово") { finish(); store.flush(); withAnimation(Theme.motion) { editing = false } }
            }
        }
        #if os(iOS)
        // The tabs would take the room the keyboard leaves.
        .toolbar(.hidden, for: .tabBar)
        #endif
        .onAppear { editor.opens = open }
        .task { if t.title.isEmpty { naming = true } else { editor.focus() } }
    }
}

/// Over the keyboard: the marks of Markdown, or what "[[" and "/" ask for.
private struct NoteKeys: View {
    var editor: NoteEditor
    var note: UUID
    @State private var picking = false
    @State private var importing = false
    @State private var photo: PhotosPickerItem?
    @State private var trouble: String?

    private struct Block: Identifiable {
        var name: String, symbol: String, act: (NoteEdit) -> NoteEdit
        var id: String { symbol }
    }

    private var blocks: [Block] {
        [Block(name: loc("Дело"), symbol: "checklist") { $0.marked("- [ ] ") },
         Block(name: loc("Список"), symbol: "list.bullet") { $0.marked("- ") },
         Block(name: loc("Нумерованный"), symbol: "list.number") { $0.marked("1. ") },
         Block(name: loc("Заголовок"), symbol: "number") { $0.marked("## ") },
         Block(name: loc("Цитата"), symbol: "text.quote") { $0.marked("> ") },
         Block(name: loc("Выноска"), symbol: "exclamationmark.bubble") { $0.inserted("> [!NOTE] ") },
         Block(name: loc("Таблица"), symbol: "tablecells") { $0.inserted("|  |  |\n|---|---|\n|  |  |\n", back: 24) },
         Block(name: loc("Код"), symbol: "curlybraces") { $0.inserted("```\n\n```\n", back: 5) },
         Block(name: loc("Дата"), symbol: "calendar") { $0.inserted(Date.now.formatted(.iso8601.year().month().day())) },
         Block(name: loc("Черта"), symbol: "minus") { $0.inserted("---\n") }]
    }

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    switch editor.ask {
                    case .link(let q, _): links(q)
                    case .command(let q, _):
                        ForEach(blocks.filter { q.isEmpty || $0.name.lowercased().hasPrefix(q.lowercased()) }) { b in
                            Button(b.name, systemImage: b.symbol) { editor.run { $0.answered(b.act) } }
                        }
                    case nil: marks
                    }
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
        }
        .photosPicker(isPresented: $picking, selection: $photo, matching: .images)
        .onChange(of: photo) { _, p in
            guard let p else { return }
            photo = nil
            Task { await add(try? p.loadTransferable(type: Data.self)) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.image]) { r in
            guard case .success(let u) = r else { return }
            let open = u.startAccessingSecurityScopedResource()
            let d = try? Data(contentsOf: u)
            if open { u.stopAccessingSecurityScopedResource() }
            Task { await add(d) }
        }
        .alert(trouble ?? "", isPresented: Binding(get: { trouble != nil }, set: { if !$0 { trouble = nil } })) { Button("Понятно") {} }
        .onAppear { editor.takesPicture = { d in Task { await add(d) } } }
    }

    private func add(_ d: Data?) async {
        guard let small = await Self.small(d) else { trouble = loc("Не удалось прочитать картинку"); return }
        do {
            let id = try NotesStore.shared.add(picture: small, to: note)
            editor.run { $0.inserted(($0.startsLine ? "" : "\n") + NoteMarks.mark(id) + "\n") }
        } catch { trouble = error.localizedDescription }
    }

    @concurrent private static func small(_ d: Data?) async -> Data? { d.flatMap { NoteImage.jpeg($0) } }

    @ViewBuilder private var marks: some View {
        Group {
            ForEach(blocks.prefix(2)) { b in Button(b.name, systemImage: b.symbol) { editor.run(b.act) } }
            Button("Ссылка на заметку", systemImage: "link") { editor.run { $0.inserted("[[") } }
            Menu("Картинка", systemImage: "photo") {
                Button("Из Фото…", systemImage: "photo.on.rectangle") { picking = true }
                Button("Из файлов…", systemImage: "folder") { importing = true }
            }
            Button("Жирный", systemImage: "bold") { editor.run { $0.wrapped("**") } }
            Button("Курсив", systemImage: "italic") { editor.run { $0.wrapped("*") } }
            Button("Выделить", systemImage: "highlighter") { editor.run { $0.wrapped("==") } }
            ForEach(blocks.dropFirst(2)) { b in Button(b.name, systemImage: b.symbol) { editor.run(b.act) } }
            #if os(iOS)
            Button("Убрать клавиатуру", systemImage: "keyboard.chevron.compact.down") { editor.hide() }
            #endif
        }
        .labelStyle(EvenIcon())
    }

    /// Icons differ in height, and the buttons with them.
    private struct EvenIcon: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label { configuration.title } icon: { configuration.icon.frame(width: 24, height: 20) }.labelStyle(.iconOnly)
        }
    }

    @ViewBuilder private func links(_ typed: String) -> some View {
        let q = typed.trimmingCharacters(in: .whitespaces)
        let store = NotesStore.shared
        // A plain note must not get the name of a locked one into its text by a slip.
        let secret = store[note]?.isLocked ?? false
        let found = store.notes.filter { n in n.id != note && (secret || !n.isLocked) && store.text(n.id).map { !$0.title.isEmpty && (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q)) } ?? false }
            .sorted { $0.modified > $1.modified }.prefix(8)
        ForEach(found) { n in Button(store.title(n.id)) { put(store.title(n.id)) } }
        if !q.isEmpty, !found.contains(where: { store.title($0.id).lowercased() == q.lowercased() }) { Button("Новая: «\(q)»", systemImage: "plus") { put(q) } }
    }

    private func put(_ title: String) { editor.run { $0.answered { $0.inserted("[[\(title)]]") } } }
}
