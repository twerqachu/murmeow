import SwiftData
import SwiftUI

/// What the chosen words of a note are to lead to: a person or another name, a notebook, a recording, a note.
/// On the Mac a small list by the words themselves: type, arrows choose, Return takes, Escape closes. On iPhone half a sheet.
struct AnchorPicker: View {
    var editor: NoteEditor
    var note: UUID
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var chosen = 0
    @FocusState private var isTyping: Bool

    private struct Item: Identifiable {
        var id: String
        var title: String
        /// What it is, or for a recording when it was.
        var kind: String
        var symbol: String
        /// The Markdown for the words it is put on.
        var mark: (String) -> String
        var also: Set<String> = []

        func fits(_ test: (String) -> Bool) -> Bool { test(title) || also.contains(where: test) }
    }

    #if os(macOS)
    private static let row: CGFloat = 28, most = 9

    var body: some View {
        let items = items
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Человек, блокнот, запись…", text: $query)
                    .textFieldStyle(.plain)
                    .focused($isTyping)
                    .onSubmit { if items.indices.contains(chosen) { choose(items[chosen]) } }
                    .onKeyPress(.downArrow) { chosen = max(0, min(chosen + 1, items.count - 1)); return .handled }
                    .onKeyPress(.upArrow) { chosen = max(chosen - 1, 0); return .handled }
            }
            .padding(.horizontal, 13)
            .frame(height: 38)
            Divider()
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            Button { choose(item) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: item.symbol).frame(width: 18).foregroundStyle(.secondary)
                                    Text(verbatim: item.title).lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(verbatim: item.kind).font(.caption).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                                }
                                .padding(.horizontal, 8)
                                .frame(height: Self.row)
                                .background(i == chosen ? Color.primary.opacity(0.12) : .clear, in: .rect(cornerRadius: 6, style: .continuous))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .onContinuousHover { if case .active = $0, chosen != i { chosen = i } }
                            .id(i)
                        }
                    }
                    .padding(5)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: chosen) { _, i in reader.scrollTo(i) }
                .onChange(of: query) { chosen = 0; reader.scrollTo(0) }
            }
            .frame(height: CGFloat(min(max(items.count, 2), Self.most)) * Self.row + 10)
            .overlay { nothing(items) }
            if editor.now?.linkHere != nil {
                Divider()
                Button("Убрать ссылку", systemImage: "link.badge.minus") { put { $0.unlinked() } }
                    .buttonStyle(.borderless)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 13)
                    .frame(height: 36)
            }
        }
        .frame(width: 320)
        .onAppear { isTyping = true }
        .onDisappear { editor.focus() }
    }
    #else
    var body: some View {
        let items = items
        NavigationStack {
            List {
                ForEach(items) { item in
                    Button { choose(item) } label: {
                        HStack(spacing: 12) {
                            Image(systemName: item.symbol).frame(width: 24).foregroundStyle(.secondary)
                            Text(verbatim: item.title).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(verbatim: item.kind).font(.footnote).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(Color.clear)
                }
                if query.isEmpty, editor.now?.linkHere != nil {
                    Button("Убрать ссылку", systemImage: "link.badge.minus", role: .destructive) { put { $0.unlinked() } }
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .overlay { nothing(items) }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Человек, блокнот, запись…")
            .onSubmit(of: .search) { if let i = items.first { choose(i) } }
            .navigationTitle("С чем связать")
            .inlineTitle()
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
    #endif

    @ViewBuilder private func nothing(_ items: [Item]) -> some View {
        if items.isEmpty { Text("Ничего не нашлось").foregroundStyle(.secondary).fixedSize() }
    }

    private func choose(_ i: Item) { put { $0.linked(title: i.title, i.mark) } }

    private func put(_ change: @escaping (NoteEdit) -> NoteEdit) {
        editor.run(change)
        dismiss()
        Task { editor.focus() }
    }

    /// Nothing typed: what is called like the chosen words, then a few of each kind. Typed: names that begin so go first.
    private var items: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces), store = NotesStore.shared, secret = store[note]?.isLocked ?? false
        func link(_ a: NoteAnchor) -> (String) -> String { { "[\($0)](\(a.address))" } }

        let things = app.board.things.filter { $0.kind != .date && EntityMarks.shared[$0.id] != .hidden }
        func names(_ fits: (RecordingAnalysis.EntityKind) -> Bool) -> [Item] {
            things.filter { fits($0.kind) }.map { t in Item(id: "name \(t.id)", title: t.name, kind: t.kind.one.lowercased(), symbol: t.kind.symbol, mark: link(.name(t.kind, t.name)), also: t.also) }
        }
        let books = NotebookStore.shared.notebooks.map { Item(id: "book \($0.id)", title: $0.name, kind: loc("Блокнот").lowercased(), symbol: "book.closed", mark: link(.notebook($0.id))) }
        let said = recordings.map { Item(id: "recording \($0.id)", title: $0.shownTitle, kind: RelativeAge.short($0.createdAt), symbol: "waveform", mark: link(.recording($0.id))) }
        // A plain note must not get the name of a locked one into its text by a slip.
        let notes = store.notes.filter { n in n.id != note && (secret || !n.isLocked) && store.text(n.id)?.title.isEmpty == false }.sorted { $0.modified > $1.modified }
            .map { n in let t = store.title(n.id); return Item(id: "note \(n.id)", title: t, kind: loc("Заметка").lowercased(), symbol: "note.text") { $0 == t ? "[[\(t)]]" : "[[\(t)|\($0.replacing("|", with: " "))]]" } }
        let kinds = [names { $0 == .person }, books, said, notes, names { $0 != .person }], all = kinds.flatMap(\.self)

        guard q.isEmpty else {
            let found = all.filter { $0.fits { $0.localizedCaseInsensitiveContains(q) } }
            func begins(_ i: Item) -> Bool { i.fits { $0.range(of: q, options: [.caseInsensitive, .diacriticInsensitive, .anchored]) != nil } }
            return Array((found.filter(begins) + found.filter { !begins($0) }).prefix(40))
        }
        let words = editor.now?.linkable.shown ?? ""
        let near = words.isEmpty ? [] : all.filter { $0.fits { NoteAnchor.resembles(words, $0) } }.prefix(5)
        var seen = Set<String>()
        return (near + kinds.flatMap { $0.prefix(4) }).filter { seen.insert($0.id).inserted }
    }
}

/// Where such a link leads.
struct AnchorPage: View {
    var anchor: NoteAnchor
    @Environment(AppModel.self) private var app

    var body: some View {
        switch anchor {
        case .recording(let id): RecordingPage(id: id)
        case .notebook(let id): NotebookView(ref: NotebookRef(id: id))
        case .name(let kind, let name):
            // It may have been renamed or sorted anew since.
            let t = app.board[name] ?? app.board.things.first { $0.also.contains(name) }
            EntityPage(ref: EntityRef(kind: t?.kind ?? kind, name: t?.name ?? name))
        }
    }
}
