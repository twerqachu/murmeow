import SwiftData
import SwiftUI

struct NotebookRef: Hashable, Identifiable { var id: UUID }

/// The shelf: every notebook, and below them the recordings that lie nowhere yet with a place offered for each.
struct NotebooksView: View {
    @Environment(AppModel.self) private var app
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @State private var naming = false
    @State private var settings: NotebookRef?
    // Not `NavigationLink(value:)`: on the Mac it does nothing in this tab, see `RecordingPage`.
    @State private var opened: NotebookRef?
    @State private var reading: AppModel.Opened?
    @State private var shown = 4

    /// Whatever asks for a new cover, or for another look at what lies nowhere.
    private struct Shelf: Hashable { var due: [String]; var canDraw: Bool; var names: String }
    private var shelf: Shelf {
        Shelf(due: NotebookStore.shared.notebooks.filter(NotebookCover.isDue).map { "\($0.id) \($0.name) \($0.cover?.name ?? "")" }, canDraw: app.canDrawCovers, names: NotebookAdvisor.shelves(NotebookStore.shared.labelled))
    }

    var body: some View {
        let store = NotebookStore.shared
        let loose = recordings.filter { $0.replyTo == nil && $0.transcriptData != nil && !store.isPlaced($0.id) }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 34) {
                    Text("Блокноты").font(.pageTitle).tracking(-0.4)
                    if !store.notebooks.contains(where: \.isLife) { LifeInvitation() }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 240), spacing: 14, alignment: .top)], spacing: 14) {
                        NotebookCards(notebooks: store.children(of: nil), settings: $settings) { opened = NotebookRef(id: $0) }
                        Button { naming = true } label: { NewNotebookCard() }.buttonStyle(.plain).accessibilityLabel("Новый блокнот")
                    }
                    // On the whole shelf: its last card is not there while scrolled out of sight.
                    .hotkey(.plus) { naming = true }
                    if !store.notebooks.isEmpty, !app.canDrawCovers { CoverOffer() }
                    if !loose.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            SectionTitle(title: loc("Без блокнота · \(loose.count)"), symbol: "").padding(.bottom, 8)
                            ForEach(loose.prefix(shown)) { r in
                                VStack(alignment: .leading, spacing: 10) {
                                    Button { reading = .init(id: r.id) } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(r.title).font(.headline).lineLimit(2).multilineTextAlignment(.leading)
                                            Text(RelativeAge.short(r.createdAt)).font(.caption).foregroundStyle(.secondary)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(RowButtonStyle())
                                    if let topic = store.guesses[r.id]?.topic, !topic.isEmpty { Text(topic.capitalizedFirst).font(.subheadline).foregroundStyle(.secondary) }
                                    PlaceButtons(recording: r, offers: app.offers(for: r, among: recordings))
                                }
                                .padding(.vertical, 14)
                                Rectangle().fill(Theme.line).frame(height: 1)
                            }
                            if loose.count > shown {
                                Button("Показать ещё") { withAnimation(Theme.motion) { shown += 10 } }
                                    .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).padding(.top, 12)
                            }
                        }
                    }
                }
                .padding(.horizontal, 28)
                .padding(.top, 20)
                .padding(.bottom, 60)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background { AuroraBackground() }
            .navigationTitle("Блокноты")
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            #else
            // The page has its own big title.
            .toolbar(removing: .title)
            .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
            #endif
            .navigationDestination(item: $opened) { NotebookView(ref: $0) }
            .navigationDestination(item: $reading) { RecordingPage(id: $0.id) }
            .navigationDestination(for: PersonRef.self) { PersonView(ref: $0) }
            #if DEBUG
            .modifier(DebugPush(step: "notebook", value: store.notebooks.first(where: \.isLife).map { NotebookRef(id: $0.id) }) { NotebookView(ref: $0) })
            #endif
        }
        .namesNotebook(isPresented: $naming) { name, life in NotebookStore.shared.create(name, isLife: life) }
        .sheet(item: $settings) { NotebookSettings(ref: $0) }
        .task(id: shelf) {
            // A name is still being typed, perhaps.
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { app.dressNotebooks(); app.findPlaces() }
        }
    }
}

/// Notebooks side by side, on the shelf or in another notebook.
struct NotebookCards: View {
    var notebooks: [Notebook]
    @Binding var settings: NotebookRef?
    var open: (UUID) -> Void

    var body: some View {
        ForEach(notebooks) { n in
            Button { open(n.id) } label: { NotebookCard(notebook: n) }
                .buttonStyle(.plain)
                .contextMenu {
                    MoveNotebookMenu(notebook: n.id)
                    Button { settings = NotebookRef(id: n.id) } label: { Label("Настройки блокнота", systemImage: "slider.horizontal.3") }
                }
        }
    }
}

/// Puts a notebook into another one, or back on the shelf.
struct MoveNotebookMenu: View {
    var notebook: UUID

    var body: some View {
        let store = NotebookStore.shared, isInside = store.parent(of: notebook) != nil, targets = store.labelled.filter { store.canMove(notebook, into: $0.id) }
        if isInside || !targets.isEmpty {
            Menu {
                if isInside {
                    Button("На полку", systemImage: "books.vertical") { move(nil) }
                    Divider()
                }
                ForEach(targets) { n in Button(n.name) { move(n.id) } }
            } label: { Label("Переместить в…", systemImage: "folder") }
        }
    }

    private func move(_ target: UUID?) { withAnimation(Theme.motion) { NotebookStore.shared.move(notebook, into: target) } }
}

extension Notebook {
    @MainActor var deletionNote: String {
        (isLife ? loc("Тексты глав удалятся. Записи и ответы останутся в «Записях».") : loc("Записи останутся в «Записях», заметки в «Заметках»."))
            + (NotebookStore.shared.children(of: id).isEmpty ? "" : " " + loc("Блокноты внутри поднимутся на уровень выше."))
    }

    /// The notes in it that still exist.
    @MainActor var pageCount: Int { Set(NotesStore.shared.notes.map(\.id)).intersection(notes?.map(\.note) ?? []).count }

    @MainActor var countLabel: String {
        let n = entries.count, pages = pageCount
        if !isLife, pages > 0 { return n == 0 ? loc("\(pages) заметок") : loc("\(n) записей") + " · " + loc("\(pages) заметок") }
        if n == 0 { return isLife ? loc("Пока ни одной главы") : loc("Пусто") }
        return isLife ? loc("\(n) глав") : loc("\(n) записей")
    }
}

/// Until the drawing model is there the notebooks wear patterns.
private struct CoverOffer: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let m = app.models.descriptor(ModelCatalog.defaultImageID) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Обложки по содержанию").font(.subheadline.weight(.medium))
                    Text(app.models.downloads[m.id].map { loc("Скачиваю модель · \(Int($0.fraction * 100))%") } ?? loc("Их рисует модель на устройстве")).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if app.models.downloads[m.id] == nil { Button("Скачать \(m.sizeLabel)") { app.models.download(m) }.buttonStyle(.bordered).fixedSize() }
            }
            .glassCard(padding: 14)
        }
    }
}

/// What the book about a life is, until there is one.
private struct LifeInvitation: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "book").font(.title2.weight(.light))
            VStack(alignment: .leading, spacing: 6) {
                Text("Книга о жизни").font(.title3.weight(.semibold))
                Text("Рассказывайте голосом о том, что пережили. Murmeow запишет это главами и поможет вспомнить детали и чувства.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button("Начать книгу") { withAnimation(Theme.motion) { _ = NotebookStore.shared.create(loc("Книга о жизни"), isLife: true) } }.buttonStyle(.ink)
        }
        .glassCard()
    }
}

/// The best place for a recording, another one, any other, or none at all.
struct PlaceButtons: View {
    var recording: Recording
    var offers: [NotebookAdvisor.Advice]
    @Environment(AppModel.self) private var app
    @State private var naming = false

    var body: some View {
        FlowLayout(spacing: 10) {
            ForEach(offers.map(title), id: \.self) { name in
                Button { if let a = offers.first(where: { title($0) == name }) { app.follow(a, for: recording) } } label: { Text(name).lineLimit(1) }
                    .buttonStyle(.bordered)
            }
            Menu {
                ForEach(NotebookStore.shared.labelled) { n in Button(n.name) { app.put(recording, into: n.id) } }
                Divider()
                Button("Новый блокнот…") { naming = true }
                Button("Оставить без блокнота") { withAnimation(Theme.motion) { NotebookStore.shared.leaveAlone(recording.id) } }
            } label: {
                Text(offers.isEmpty ? "Выбрать блокнот" : "Другой").padding(.vertical, 7)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize()
        }
        .namesNotebook(isPresented: $naming) { name, life in app.put(recording, into: NotebookStore.shared.create(name, isLife: life).id) }
    }

    private func title(_ a: NotebookAdvisor.Advice) -> String {
        switch a {
        case .existing(let id, _): loc("В «\(NotebookStore.shared.label(id))»")
        case .new(let name, _): loc("Новый: «\(name)»")
        }
    }
}

/// On a recording's page: the notebooks it lies in, or a place for it.
struct NotebookShelf: View {
    var recording: Recording
    var open: (NotebookRef) -> Void
    @Environment(AppModel.self) private var app
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]

    var body: some View {
        let store = NotebookStore.shared, mine = store.holding(recording.id).map { n in var n = n; n.name = store.label(n.id); return n }
        if !mine.isEmpty {
            FlowLayout(spacing: 8) {
                ForEach(mine) { n in
                    Button { open(NotebookRef(id: n.id)) } label: { Chip(text: n.name, symbol: n.isLife ? "book" : "text.book.closed") }
                        .buttonStyle(.plain)
                        .contextMenu { Button("Убрать из блокнота", role: .destructive) { withAnimation(Theme.motion) { store.take(recording.id, from: n.id) } } }
                }
                Menu {
                    ForEach(store.labelled.filter { n in !mine.contains { $0.id == n.id } }) { n in Button("В «\(n.name)»") { app.put(recording, into: n.id) } }
                    ForEach(mine) { n in Button("Убрать из «\(n.name)»", role: .destructive) { withAnimation(Theme.motion) { store.take(recording.id, from: n.id) } } }
                } label: { Chip(text: loc("Изменить")) }
                    .menuStyle(.button).buttonStyle(.plain).fixedSize()
            }
        } else if recording.replyTo == nil, recording.transcriptData != nil, !store.isPlaced(recording.id) {
            let offers = app.offers(for: recording, among: recordings)
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("В какой блокнот положить?").font(.headline)
                    if let why = reason(offers.first) { Text(why).font(.subheadline).foregroundStyle(.secondary) }
                }
                PlaceButtons(recording: recording, offers: offers)
            }
            .glassCard(padding: 16)
        }
    }

    private func reason(_ a: NotebookAdvisor.Advice?) -> String? {
        if let topic = NotebookStore.shared.guesses[recording.id]?.topic, !topic.isEmpty { return loc("Тема: \(topic)") }
        return switch a {
        case .existing(_, let why)?: why.isEmpty ? loc("Похоже по теме") : loc("Общее: \(why)")
        case .new(_, true)?: loc("Похоже на воспоминание")
        case .new?: loc("Подходящего пока нет")
        case nil: nil
        }
    }
}

// MARK: - Naming

private struct NotebookNaming: ViewModifier {
    @Binding var isPresented: Bool
    var done: (String, Bool) -> Void
    @State private var name = ""

    func body(content: Content) -> some View {
        content.alert("Новый блокнот", isPresented: $isPresented) {
            TextField("Название", text: $name)
            Button("Создать") { finish(false) }
            Button("Создать как книгу о жизни") { finish(true) }
            Button("Отмена", role: .cancel) { name = "" }
        } message: {
            Text("В книге о жизни каждая запись становится главой.")
        }
    }

    private func finish(_ life: Bool) {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        name = ""
        if !n.isEmpty || life { withAnimation(Theme.motion) { done(n.isEmpty ? loc("Книга о жизни") : n, life) } }
    }
}

extension View {
    func namesNotebook(isPresented: Binding<Bool>, done: @escaping (String, Bool) -> Void) -> some View { modifier(NotebookNaming(isPresented: isPresented, done: done)) }
}

#if DEBUG
/// Lets a check open a page without a finger on it.
struct DebugPush<Value: Hashable, Page: View>: ViewModifier {
    var step: String
    var value: Value?
    @ViewBuilder var page: (Value) -> Page
    @Environment(AppModel.self) private var app
    @State private var item: Value?

    func body(content: Content) -> some View {
        content
            .navigationDestination(item: $item) { page($0) }
            .onChange(of: app.debugTab) { _, t in if t == step { item = value } }
    }
}
#endif
