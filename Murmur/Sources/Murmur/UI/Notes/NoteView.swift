import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// One note. On the Mac it is written right on its page; on the iPhone, and where it is locked, it is read first and edited on demand.
struct NoteView: View {
    var ref: NoteRef
    @State private var editing: Bool
    /// The title before it was edited, so that links can follow.
    @State private var oldTitle = ""
    @State private var editor = NoteEditor()
    @State private var next: NoteRef?
    @State private var anchor: NoteAnchor?
    @AppStorage(NoteFocus.key) private var focus = NoteFocus.paragraph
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
                    #if os(macOS)
                    if !n.isLocked || editing { write(n, t) } else { read(n, t) }
                    #else
                    if editing { edit(n, t) } else { read(n, t) }
                    #endif
                } else { closed }
            } else {
                CatNotice("Заметка удалена").toolbarRole(.editor)
            }
        }
        .background { AuroraBackground() }
        .navigationDestination(item: $next) { NoteView(ref: $0) }
        .navigationDestination(item: $anchor) { AnchorPage(anchor: $0) }
        .opensVault(door)
        .sheet(isPresented: $sharing) { ShareNoteSheet(note: ref.id) }
        .alert("Такой заметки нет", isPresented: Binding(get: { missing != nil }, set: { if !$0 { missing = nil } }), presenting: missing) { name in
            Button("Создать") { create(name) }
            Button("Отмена", role: .cancel) {}
        } message: { name in
            if store.isOpen || store.locked.isEmpty { Text("Создать «\(name)»?") } else { Text("Создать «\(name)»? Возможно, она среди закрытых.") }
        }
        .confirmationDialog("Удалить заметку навсегда?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { dismiss(); store.delete(ref.id) }
        }
        .confirmationDialog("Снять защиту?", isPresented: $confirmReveal, titleVisibility: .visible) {
            Button("Снять защиту") { do { try store.reveal(ref.id) } catch { door.error = error.localizedDescription } }
        } message: {
            Text("Заметка будет храниться без шифрования, появится в поиске и уйдёт на другие устройства открытой.")
        }
        .alert("Папка", isPresented: $moving) {
            TextField("Работа/Планы", text: $folder)
            Button("Переместить") { store.move(ref.id, to: folder) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Вложенные папки пишите через косую черту.")
        }
        .onAppear(perform: begin)
        // A note that was locked or opened is written in another way.
        .onChange(of: store[ref.id]?.isLocked) { begin() }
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
        let store = NotesStore.shared
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 8) {
                    if n.isLocked { Label("Закрытая", systemImage: "lock").eyebrow() }
                    Text(store.title(n.id)).pageTitle()
                }
                if t.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Button("Написать") { startEditing() }.buttonStyle(.bordered)
                } else {
                    NotePage(note: n, body: t.body, edit: startEditing) { follow($0) }
                }
                backlinks(n)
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
    }

    private var focusMenu: some View {
        Menu("Фокус", systemImage: focus == .off ? "circle.dotted" : "scope") { FocusPicker() }
            .help("Остальной текст бледнеет, пока вы пишете")
    }

    private func menu(_ n: Note, _ t: NoteText) -> some View {
        let store = NotesStore.shared
        return Menu {
            #if os(macOS)
            let parts = NoteBlock.headings(t.body)
            if parts.count > 1, !n.isLocked {
                Menu("Оглавление", systemImage: "list.bullet.indent") {
                    ForEach(parts, id: \.at) { h in Button(String(repeating: "    ", count: h.level - 1) + h.title) { editor.go(to: h.at) } }
                }
                Divider()
            }
            #endif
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
                    door.open { finish(); do { try store.hide(n.id) } catch { door.error = error.localizedDescription } }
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
        if let a = NoteAnchor(target) { anchor = a; return }
        if let id = NotesStore.shared.resolve(target) { if id != ref.id { next = NoteRef(id: id) } } else { missing = target }
    }

    private func open(_ link: MarkdownSyntax.Link) {
        switch link {
        case .note(let s): follow(NoteMarks.links("[[\(s)]]").first?.target ?? s)
        // Nothing but pages and letters: the text may have come from elsewhere.
        case .address(let s): if NoteAnchor(s) != nil { follow(s) } else if let u = URL(string: s), ["http", "https", "mailto"].contains(u.scheme?.lowercased()) { openURL(u) }
        }
    }

    /// Next to this one, unless the link names a folder.
    private func create(_ target: String) {
        let parts = target.split(separator: "/").map(String.init)
        let path = parts.count > 1 ? NotesStore.path(parts.dropLast().joined(separator: "/")) : NotesStore.shared[ref.id]?.folder ?? ""
        next = NoteRef(id: NotesStore.shared.create(NoteText(title: NoteMarks.name(target)), folder: path), editing: true)
    }

    // MARK: Editing

    /// Whether the note can be typed in as it is shown.
    private var isWritten: Bool {
        #if os(macOS)
        editing || NotesStore.shared[ref.id]?.isLocked == false
        #else
        editing
        #endif
    }

    private func begin() {
        guard isWritten else { return }
        NotesStore.shared.startEditing(ref.id)
        if oldTitle.isEmpty { oldTitle = NotesStore.shared.text(ref.id)?.title ?? "" }
    }

    @ViewBuilder private func backlinks(_ n: Note) -> some View {
        let back = NotesStore.shared.backlinks(n.id)
        if !back.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Ссылаются сюда"), symbol: "")
                ForEach(back) { b in
                    Button { next = NoteRef(id: b.id) } label: { NoteRow(note: b) }.buttonStyle(RowButtonStyle())
                    if b.id != back.last?.id { Rectangle().fill(Theme.line).frame(height: 1) }
                }
            }
            .padding(.top, 12)
        }
    }

    private func startEditing() {
        oldTitle = NotesStore.shared.text(ref.id)?.title ?? ""
        NotesStore.shared.startEditing(ref.id)
        withAnimation(Theme.motion) { editing = true }
    }

    private func finish() {
        guard NotesStore.shared.editing.contains(ref.id) else { return }
        NotesStore.shared.renamed(ref.id, from: oldTitle)
        oldTitle = NotesStore.shared.text(ref.id)?.title ?? ""
        NotesStore.shared.endEditing(ref.id)
    }

    private func text(_ n: Note, _ t: NoteText) -> MarkdownEditor {
        let store = NotesStore.shared
        return MarkdownEditor(text: t.body, editor: editor, secret: n.isLocked, source: { store.source($0, in: n.id) }, current: { store.text(n.id)?.body }) { s in store.write(n.id) { $0.body = s } }
    }

    private func title(_ n: Note) -> some View {
        let store = NotesStore.shared
        return TextField("Название", text: Binding(get: { store.text(n.id)?.title ?? "" }, set: { s in store.write(n.id) { $0.title = s } }))
            .textFieldStyle(.plain)
            .focused($naming)
            .submitLabel(.next)
            .onSubmit { editor.focus() }
            .autocorrectionDisabled(n.isLocked)
    }

    #if os(macOS)
    /// The page itself: the title, the text and nothing else.
    private func write(_ n: Note, _ t: NoteText) -> some View {
        let store = NotesStore.shared
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                title(n)
                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                    .onKeyPress(.downArrow) { editor.focus(); return .handled }
                text(n, t)
                    .frame(height: editor.height)
                    .overlay(alignment: .topLeading) { NoteChoices(editor: editor) }
                    .overlay(alignment: .topLeading) { LinkOffer(editor: editor) }
                    .popover(isPresented: $editor.anchoring, attachmentAnchor: .rect(.rect(editor.spot)), arrowEdge: .bottom) { AnchorPicker(editor: editor, note: n.id) }
                    .overlay(alignment: .topLeading) {
                        if t.body.isEmpty { Text("Пишите. «/» — вставить, «[[» — сослаться").font(.system(size: 16, design: .monospaced)).foregroundStyle(.tertiary).padding(.top, 4).padding(.leading, MarkdownStyle.gutter).allowsHitTesting(false) }
                    }
                    // The marks of headings hang left of the column.
                    .padding(.leading, -MarkdownStyle.gutter)
                    .zIndex(1)
                // The empty rest of the page belongs to the text.
                Color.clear.frame(height: focus == .off ? 160 : 420).contentShape(.rect).onTapGesture { editor.go(to: .max) }
                backlinks(n)
            }
            .padding(.horizontal, MarkdownStyle.gutter)
            .padding(.top, 28)
            .padding(.bottom, 60)
            .frame(maxWidth: 704, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .focusedSceneValue(\.noteEditor, editor)
        .modifier(TakesPictures(editor: editor, note: n.id))
        .pageBar("") {
            if n.isLocked { Button("Готово") { finish(); store.flush(); withAnimation(Theme.motion) { editing = false } } }
            if !n.isLocked { focusMenu }
            menu(n, t)
        }
        .onChange(of: focus) { editor.repaint?() }
        .onAppear { editor.opens = open }
        .onChange(of: store.arrivals) { editor.refreshPictures() }
        .task { if t.title.isEmpty { naming = true } else if n.isLocked || t.body.isEmpty { editor.focus() } }
    }
    #else
    private func edit(_ n: Note, _ t: NoteText) -> some View {
        let store = NotesStore.shared
        return VStack(alignment: .leading, spacing: 0) {
            title(n)
                .font(.system(size: 22, weight: .bold, design: .monospaced))
                .padding(.horizontal, 28)
                .padding(.vertical, 12)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            text(n, t)
        }
        .focusedSceneValue(\.noteEditor, editor)
        .safeAreaInset(edge: .bottom, spacing: 0) { NoteKeys(editor: editor).background(Theme.paper) }
        .modifier(TakesPictures(editor: editor, note: n.id))
        .inlineTitle()
        .toolbar {
            if !n.isLocked { ToolbarItem(placement: .topBarTrailing) { focusMenu } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Готово") { finish(); store.flush(); withAnimation(Theme.motion) { editing = false } }
            }
        }
        // The tabs would take the room the keyboard leaves.
        .toolbar(.hidden, for: .tabBar)
        .onChange(of: focus) { editor.repaint?() }
        .onAppear { editor.opens = open }
        .task { if t.title.isEmpty { naming = true } else { editor.focus() } }
    }
    #endif
}

/// What stays dark while a note is written.
struct FocusPicker: View {
    @AppStorage(NoteFocus.key) private var focus = NoteFocus.paragraph

    var body: some View {
        Picker("Фокус", selection: $focus) {
            Text("Весь текст").tag(NoteFocus.off)
            Text("Предложение").tag(NoteFocus.sentence)
            Text("Абзац").tag(NoteFocus.paragraph)
        }
        .pickerStyle(.inline)
    }
}

/// What "/" and "[[" have to offer.
@MainActor
private enum NoteOffers {
    struct Block {
        var name: String, symbol: String
        /// What it may be asked for by, in either language.
        var keys: String
        var act: (NoteEdit) -> NoteEdit
    }

    static var blocks: [Block] {
        [Block(name: loc("Дело"), symbol: "checklist", keys: "todo task дело задача") { $0.marked("- [ ] ") },
         Block(name: loc("Список"), symbol: "list.bullet", keys: "list bullet список") { $0.marked("- ") },
         Block(name: loc("Нумерованный"), symbol: "list.number", keys: "number ordered нумерованный номер") { $0.marked("1. ") },
         Block(name: loc("Заголовок 1"), symbol: "1.square", keys: "h1 heading title заголовок") { $0.heading(1) },
         Block(name: loc("Заголовок 2"), symbol: "2.square", keys: "h2 heading заголовок") { $0.heading(2) },
         Block(name: loc("Заголовок 3"), symbol: "3.square", keys: "h3 heading заголовок") { $0.heading(3) },
         Block(name: loc("Цитата"), symbol: "text.quote", keys: "quote цитата") { $0.marked("> ") },
         Block(name: loc("Выноска"), symbol: "exclamationmark.bubble", keys: "callout note выноска") { $0.inserted("> [!NOTE] ") },
         Block(name: loc("Таблица"), symbol: "tablecells", keys: "table таблица") { $0.inserted("|  |  |\n|---|---|\n|  |  |\n", back: 24) },
         Block(name: loc("Код"), symbol: "curlybraces", keys: "code код") { $0.inserted("```\n\n```\n", back: 5) },
         Block(name: loc("Дата"), symbol: "calendar", keys: "date today дата сегодня") { $0.inserted(Date.now.formatted(.iso8601.year().month().day())) },
         Block(name: loc("Черта"), symbol: "minus", keys: "line divider rule черта линия") { $0.inserted("---\n") }]
    }

    static func all(_ ask: NoteEdit.Ask, in note: UUID) -> [NoteChoice] {
        switch ask {
        case .command(let q, _):
            let q = q.lowercased()
            var out = blocks.filter { b in q.isEmpty || b.name.lowercased().hasPrefix(q) || b.keys.split(separator: " ").contains { $0.hasPrefix(q) } }
                .map { b in NoteChoice(title: b.name, symbol: b.symbol) { $0.run { $0.answered(b.act) } } }
            let more: [(String, String, String, @MainActor (NoteEditor) -> Void)] = [
                (loc("Картинка"), "photo", "image picture photo картинка фото", { $0.run { $0.answered { $0 } }; $0.importing = true }),
                (loc("Ссылка на заметку"), "link", "link ссылка", { $0.run { $0.answered { $0.inserted("[[") } } }),
                (loc("Человек, блокнот, запись"), "person.crop.circle", "person notebook recording человек люди блокнот запись", { $0.run { $0.answered { $0 } }; $0.askAnchor() }),
            ]
            out += more.filter { m in q.isEmpty || m.2.split(separator: " ").contains { $0.hasPrefix(q) } }.map { NoteChoice(title: $0.0, symbol: $0.1, act: $0.3) }
            return out
        case .link(let typed, _):
            let q = typed.trimmingCharacters(in: .whitespaces), store = NotesStore.shared
            // A plain note must not get the name of a locked one into its text by a slip.
            let secret = store[note]?.isLocked ?? false
            let found = store.notes.filter { n in n.id != note && (secret || !n.isLocked) && store.text(n.id).map { !$0.title.isEmpty && (q.isEmpty || $0.title.localizedCaseInsensitiveContains(q)) } ?? false }
                .sorted { $0.modified > $1.modified }.prefix(8)
            func put(_ title: String) -> @MainActor (NoteEditor) -> Void { { $0.run { $0.answered { $0.inserted("[[\(title)]]") } } } }
            var out = found.map { NoteChoice(title: store.title($0.id), symbol: "note.text", act: put(store.title($0.id))) }
            if !q.isEmpty, !out.contains(where: { $0.title.lowercased() == q.lowercased() }) { out.append(NoteChoice(title: loc("Новая: «\(q)»"), symbol: "plus", act: put(q))) }
            return out
        }
    }
}

/// Pictures come from Photos, from the files, by pasting and by dropping.
private struct TakesPictures: ViewModifier {
    @Bindable var editor: NoteEditor
    var note: UUID
    @State private var photo: PhotosPickerItem?
    @State private var trouble: String?

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $editor.picking, selection: $photo, matching: .images)
            .onChange(of: photo) { _, p in
                guard let p else { return }
                photo = nil
                Task { await add(try? p.loadTransferable(type: Data.self)) }
            }
            .fileImporter(isPresented: $editor.importing, allowedContentTypes: [.image]) { r in
                guard case .success(let u) = r else { return }
                let open = u.startAccessingSecurityScopedResource()
                let d = try? Data(contentsOf: u)
                if open { u.stopAccessingSecurityScopedResource() }
                Task { await add(d) }
            }
            .alert(trouble ?? "", isPresented: Binding(get: { trouble != nil }, set: { if !$0 { trouble = nil } })) { Button("Понятно") {} }
            #if os(iOS)
            .sheet(isPresented: $editor.anchoring) { AnchorPicker(editor: editor, note: note) }
            #endif
            .onAppear {
                editor.takesPicture = { d in Task { await add(d) } }
                editor.offers = { NoteOffers.all($0, in: note) }
            }
    }

    private func add(_ d: Data?) async {
        guard let small = await Self.small(d) else { trouble = loc("Не удалось прочитать картинку"); return }
        do {
            let id = try NotesStore.shared.add(picture: small, to: note)
            editor.run { $0.inserted(($0.startsLine ? "" : "\n") + NoteMarks.mark(id) + "\n") }
        } catch { trouble = error.localizedDescription }
    }

    @concurrent private static func small(_ d: Data?) async -> Data? { d.flatMap { NoteImage.jpeg($0) } }
}

#if os(macOS)
/// Over the chosen words.
private struct LinkOffer: View {
    var editor: NoteEditor

    var body: some View {
        if let r = editor.selection, !editor.anchoring {
            Button("Связать", systemImage: "link") { editor.link() }
                .buttonStyle(.bordered)
                // Text runs under it.
                .background(Theme.paper, in: .rect(cornerRadius: 8, style: .continuous))
                .shadow(color: .black.opacity(0.15), radius: 5, y: 2)
                .fixedSize()
                .help("С человеком, блокнотом, записью или заметкой")
                .offset(x: max(0, min(r.minX, 520)), y: r.minY - 32)
                .transition(.opacity)
        }
    }
}

/// The list under the cursor: arrows choose, Return takes, Escape closes.
private struct NoteChoices: View {
    var editor: NoteEditor
    private static let row: CGFloat = 28, width: CGFloat = 250, most = 8

    var body: some View {
        if !editor.choices.isEmpty {
            let height = CGFloat(min(editor.choices.count, Self.most)) * Self.row + 10
            // Above the line where there is no room below.
            let below = editor.caret.maxY + height + 8 < editor.seen.maxY || editor.caret.minY - height < editor.seen.minY
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(editor.choices.enumerated()), id: \.element.id) { i, c in
                            Button { editor.choose(c) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: c.symbol).frame(width: 18).foregroundStyle(.secondary)
                                    Text(verbatim: c.title).lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .frame(height: Self.row)
                                .background(i == editor.chosen ? Color.primary.opacity(0.12) : .clear, in: .rect(cornerRadius: 6, style: .continuous))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .id(i)
                        }
                    }
                    .padding(5)
                }
                .scrollIndicators(.never)
                .onChange(of: editor.chosen) { _, i in reader.scrollTo(i) }
            }
            .frame(width: Self.width, height: height)
            .background(.regularMaterial, in: .rect(cornerRadius: 10, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.outline, lineWidth: 0.5) }
            .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
            .offset(x: max(0, min(editor.caret.minX - 14, 664 - Self.width)), y: below ? editor.caret.maxY + 4 : editor.caret.minY - height - 4)
        }
    }
}
#else
/// Over the keyboard: the marks of Markdown, or what "[[" and "/" ask for.
private struct NoteKeys: View {
    var editor: NoteEditor

    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    if editor.ask == nil { marks } else {
                        ForEach(editor.choices) { c in Button(c.title, systemImage: c.symbol) { editor.choose(c) } }
                    }
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
        }
    }

    @ViewBuilder private var marks: some View {
        let blocks = NoteOffers.blocks
        Group {
            ForEach(blocks.prefix(2), id: \.symbol) { b in Button(b.name, systemImage: b.symbol) { editor.run(b.act) } }
            Button("Связать", systemImage: "link") { editor.link() }
            Menu("Картинка", systemImage: "photo") {
                Button("Из Фото…", systemImage: "photo.on.rectangle") { editor.picking = true }
                Button("Из файлов…", systemImage: "folder") { editor.importing = true }
            }
            Button("Жирный", systemImage: "bold") { editor.run { $0.wrapped("**") } }
            Button("Курсив", systemImage: "italic") { editor.run { $0.wrapped("*") } }
            Button("Выделить", systemImage: "highlighter") { editor.run { $0.wrapped("==") } }
            ForEach(blocks.dropFirst(2), id: \.symbol) { b in Button(b.name, systemImage: b.symbol) { editor.run(b.act) } }
            Button("Убрать клавиатуру", systemImage: "keyboard.chevron.compact.down") { editor.hide() }
        }
        .labelStyle(EvenIcon())
    }

    /// Icons differ in height, and the buttons with them.
    private struct EvenIcon: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            Label { configuration.title } icon: { configuration.icon.frame(width: 24, height: 20) }.labelStyle(.iconOnly)
        }
    }
}
#endif
