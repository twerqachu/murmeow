import SwiftData
import SwiftUI

struct ChapterRef: Hashable { var notebook: UUID; var recording: UUID }

/// What lies in a notebook, one kind at a time.
private enum NotebookTab: String, Identifiable {
    case recordings, notes, tasks
    var id: Self { self }

    func title(isLife: Bool) -> String {
        switch self {
        case .recordings: isLife ? loc("Главы") : loc("Записи")
        case .notes: loc("Заметки")
        case .tasks: loc("Задачи")
        }
    }
}

/// One notebook. A plain one lists its recordings; a book about a life reads as chapters and asks about them.
struct NotebookView: View {
    var ref: NotebookRef
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @State private var showSettings = false
    @State private var confirmDelete = false
    @State private var choosing = false
    @State private var asking = false
    @State private var naming = false
    /// Of a notebook in this one.
    @State private var innerSettings: NotebookRef?
    /// nil until one is chosen: the recordings, or the notes where there is nothing else.
    @State private var chosen: NotebookTab?
    @State private var opened: Page?
    @Namespace private var zoom
    @State private var door = VaultDoor()

    private enum Page: Hashable { case recording(UUID), note(NoteRef), chapter(ChapterRef), notebook(NotebookRef) }

    var body: some View {
        if let n = NotebookStore.shared[ref.id] {
            let store = NotebookStore.shared, inner = store.children(of: n.id), whole = store.whole(n)
            let inside = Set(n.entries.map(\.recording)), mine = recordings.filter { inside.contains($0.id) }
            // Numbers, tasks and answers take in the notebooks in this one; the lists show what lies here itself.
            let within = Set(whole.entries.map(\.recording)), all = inner.isEmpty ? mine : recordings.filter { within.contains($0.id) }
            let tabs: [NotebookTab] = n.isLife ? [.recordings, .notes] : [.recordings, .notes, .tasks]
            let tab = Binding(get: { chosen ?? (mine.isEmpty && n.pageCount > 0 ? .notes : .recordings) }, set: { chosen = $0 })
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    HStack(alignment: .center, spacing: 20) {
                        Button { showSettings = true } label: { NotebookFace(notebook: n).frame(width: 104) }
                            .buttonStyle(.plain).help("Настройки блокнота").accessibilityHint("Открывает настройки блокнота")
                        VStack(alignment: .leading, spacing: 10) {
                            if let up = store.parent(of: n.id) { Text(store.label(up.id)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head) }
                            Text(n.name).pageTitle()
                            NotebookFacts(notebook: whole, recordings: all)
                        }
                    }
                    HStack(spacing: 10) { actions(n, isEmpty: all.isEmpty && whole.pageCount == 0) }
                    if !inner.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 140, maximum: 240), spacing: 14, alignment: .top)], spacing: 14) {
                            NotebookCards(notebooks: inner, settings: $innerSettings) { opened = .notebook(NotebookRef(id: $0)) }
                        }
                    }
                    Picker("Раздел", selection: tab.animation(Theme.motion)) {
                        ForEach(tabs) { Text($0.title(isLife: n.isLife)).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().controlSize(.large)
                    .sensoryFeedback(.selection, trigger: tab.wrappedValue)
                    .hotkeys(tabs) { t in withAnimation(Theme.motion) { chosen = t } }
                    #if os(macOS)
                    .frame(maxWidth: 320).frame(maxWidth: .infinity)
                    #endif
                    TabSwipe(items: tabs, selection: tab) {
                        switch tab.wrappedValue {
                        case .recordings:
                            if n.isLife { book(n, mine) } else if mine.isEmpty {
                                Text("Запишите что-нибудь сюда или выберите этот блокнот на странице записи.").foregroundStyle(.secondary)
                            } else {
                                NotebookRecordings(notebook: n.id, recordings: mine, zoom: zoom) { opened = .recording($0) }
                            }
                        case .notes: NotebookNotes(notebook: n, door: door) { opened = .note(NoteRef(id: $0)) }
                        case .tasks: NotebookTasks(notebook: whole, recordings: all)
                        }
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
            #if DEBUG
            .modifier(DebugPush(step: "chapter", value: n.chapters.first.map { ChapterRef(notebook: n.id, recording: $0.recording) }) { ChapterView(ref: $0) })
            #endif
            .pageBar(n.name) {
                Menu {
                    Button { naming = true } label: { Label("Новый блокнот здесь…", systemImage: "plus") }
                    Button { choosing = true } label: { Label("Выбрать заметки…", systemImage: "note.text") }
                    MoveNotebookMenu(notebook: n.id)
                    if !whole.entries.isEmpty || !(whole.notes ?? []).isEmpty { ShareLink(item: NotebookExporter.file(n, recordings)) { Label("Поделиться", systemImage: "square.and.arrow.up") } }
                    Button { showSettings = true } label: { Label("Настройки блокнота", systemImage: "slider.horizontal.3") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Удалить блокнот", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("Ещё")
            }
            .sheet(isPresented: $showSettings) { NotebookSettings(ref: ref) }
            .sheet(item: $innerSettings) { NotebookSettings(ref: $0) }
            .namesNotebook(isPresented: $naming) { name, life in NotebookStore.shared.create(name, isLife: life, in: n.id) }
            .sheet(isPresented: $choosing) { NotebookNotePicker(ref: ref) }
            .sheet(isPresented: $asking) { AskView(question: "", notebook: n.id) }
            .navigationDestination(item: $opened) { page in
                switch page {
                case .recording(let id):
                    #if os(iOS)
                    RecordingPage(id: id).navigationTransition(.zoom(sourceID: id, in: zoom))
                    #else
                    RecordingPage(id: id)
                    #endif
                case .note(let ref): NoteView(ref: ref).id(ref)
                case .chapter(let ref): ChapterView(ref: ref)
                case .notebook(let ref): NotebookView(ref: ref).id(ref)
                }
            }
            .opensVault(door)
            .confirmationDialog("Удалить «\(n.name)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Удалить", role: .destructive) { dismiss(); NotebookStore.shared.delete(n.id) }
            } message: {
                Text(n.deletionNote)
            }
        } else {
            CatNotice("Блокнот удалён")
        }
    }

    /// Icons alone: the names are there for VoiceOver and under the pointer. The frame takes off what the system leaves around a circle.
    @ViewBuilder private func actions(_ n: Notebook, isEmpty: Bool) -> some View {
        let tell = n.isLife ? loc("Рассказать воспоминание") : loc("Записать сюда")
        Button { app.tell(into: n.id) } label: { Image(systemName: "mic") }
            .buttonStyle(RingButtonStyle(size: 44, filled: true)).frame(width: 44, height: 44).help(tell).accessibilityLabel(tell)
            .hotkey(.r) { app.tell(into: n.id) }
        Button { write(into: n) } label: { Image(systemName: "square.and.pencil") }
            .buttonStyle(RingButtonStyle(size: 44)).frame(width: 44, height: 44).help("Новая заметка").accessibilityLabel("Новая заметка")
            .hotkey(.n) { write(into: n) }
        Button { naming = true } label: { Image(systemName: "rectangle.stack.badge.plus") }
            .buttonStyle(RingButtonStyle(size: 44)).frame(width: 44, height: 44).help("Новый блокнот здесь").accessibilityLabel("Новый блокнот здесь")
        if !isEmpty {
            Button { asking = true } label: { PixelCat().frame(width: 22) }
                .buttonStyle(RingButtonStyle(size: 44)).frame(width: 44, height: 44).help("Спросить этот блокнот").accessibilityLabel("Спросить этот блокнот")
        }
    }

    private func write(into n: Notebook) {
        opened = .note(NoteRef(id: NotesStore.shared.create(in: n.id), editing: true))
    }

    // MARK: A life

    @ViewBuilder private func book(_ n: Notebook, _ mine: [Recording]) -> some View {
        let chapters = n.chapters, byID = Dictionary(mine.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let waiting = mine.filter { r in !chapters.contains { $0.recording == r.id } }
        // One at a time: a list of questions looks like a form.
        if let e = chapters.sorted(by: { $0.added > $1.added }).first(where: { !($0.chapter?.openQuestions.isEmpty ?? true) }), let q = e.chapter?.openQuestions.first, let r = byID[e.recording] {
            VStack(alignment: .leading, spacing: 12) {
                Text("К главе «\(r.title)»").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                QuestionBlock(question: q, recording: r, notebook: n.id)
            }
            .glassCard()
        } else if chapters.isEmpty {
            OpeningQuestion()
        }
        ForEach(waiting) { ChapterWaiting(recording: $0) }
        EdgeRows { row in
            ForEach(chapters) { e in
                if let c = e.chapter, let r = byID[e.recording] {
                    Button { opened = .chapter(ChapterRef(notebook: n.id, recording: r.id)) } label: { ChapterRow(recording: r, chapter: c, row: row) }
                        .buttonStyle(TapRowStyle(row: row))
                        .contextMenu { Button("Убрать из книги", role: .destructive) { withAnimation(Theme.motion) { NotebookStore.shared.take(r.id, from: n.id) } } }
                    row.line
                }
            }
        }
    }
}

/// What a notebook holds, in numbers and names.
private struct NotebookFacts: View {
    var notebook: Notebook
    var recordings: [Recording]

    var body: some View {
        let sound = recordings.reduce(0) { $0 + ($1.hasAudio ? $1.duration : 0) }, pages = notebook.pageCount
        let tasks = notebook.isLife ? 0 : OpenItemsSection.count(recordings) + NotebookTasks.todos(notebook).count
        let questions = notebook.entries.reduce(0) { $0 + ($1.chapter?.openQuestions.count ?? 0) }
        let inner = NotebookStore.shared.below(notebook.id).count
        VStack(alignment: .leading, spacing: 6) {
            if notebook.entries.isEmpty, pages == 0, inner == 0 {
                Text(notebook.countLabel)
            } else {
                FlowLayout(spacing: 12) {
                    if !notebook.entries.isEmpty { fact(notebook.isLife ? "book" : "waveform", "\(notebook.entries.count)", notebook.isLife ? loc("\(notebook.entries.count) глав") : loc("\(notebook.entries.count) записей")) }
                    if sound > 0 { fact("clock", TimeFormat.human(sound), loc("Длительность \(TimeFormat.human(sound))")) }
                    if pages > 0 { fact("note.text", "\(pages)", loc("\(pages) заметок")) }
                    if tasks > 0 { fact("checklist", "\(tasks)", loc("\(tasks) открытых дел")) }
                    if inner > 0 { fact("books.vertical", "\(inner)", loc("\(inner) блокнотов")) }
                    if questions > 0 { fact("questionmark.circle", "\(questions)", loc("\(questions) вопросов")) }
                }
                if !names.isEmpty { fact("person", names.prefix(3).joined(separator: ", ") + (names.count > 3 ? " +\(names.count - 3)" : ""), names.joined(separator: ", ")).lineLimit(1) }
                if let span { fact("calendar", span, span) }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }

    /// Who is spoken of, the most often first.
    private var names: [String] {
        var seen: [String: (name: String, count: Int, at: Int)] = [:]
        for p in recordings.flatMap({ $0.analysis?.people ?? [] }) {
            let key = CorrectionBook.key(p.name)
            if !key.isEmpty { seen[key] = (seen[key]?.name ?? p.name, (seen[key]?.count ?? 0) + 1, seen[key]?.at ?? seen.count) }
        }
        return seen.values.sorted { ($1.count, $0.at) < ($0.count, $1.at) }.map(\.name)
    }

    /// From the first day to the last one.
    private var span: String? {
        let pages = Set(notebook.notes?.map(\.note) ?? [])
        let days = recordings.map(\.createdAt) + NotesStore.shared.notes.filter { pages.contains($0.id) }.map(\.modified)
        guard let first = days.min(), let last = days.max() else { return nil }
        let style = Date.FormatStyle.dateTime.day().month(.abbreviated).locale(UILanguage.locale)
        return Calendar.current.isDate(first, inSameDayAs: last) ? first.formatted(style) : first.formatted(style) + " – " + last.formatted(style)
    }

    private func fact(_ symbol: String, _ text: String, _ spoken: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).imageScale(.small)
            Text(text).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }
}

/// A chapter in the look of the feed; its text is on its page.
private struct ChapterRow: View {
    var recording: Recording
    var chapter: Chapter
    var row: RowShape

    var body: some View {
        FeedRow(title: recording.title, row: row) {
            KindIcon(symbol: "book", name: loc("Глава"))
            HStack(spacing: 12) {
                if !chapter.time.isEmpty { Text(chapter.time).lineLimit(1) }
                if recording.hasAudio { Text(TimeFormat.short(recording.duration)).monospacedDigit() }
                if !chapter.openQuestions.isEmpty {
                    HStack(spacing: 4) {
                        Image(systemName: "questionmark.circle").imageScale(.small)
                        Text("\(chapter.openQuestions.count)").monospacedDigit()
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(loc("\(chapter.openQuestions.count) вопросов"))
                }
            }
            .font(.footnote).foregroundStyle(.secondary)
        } more: {
        } backdrop: {
            RecordingBackdrop(recording: recording)
        }
    }
}

/// A memory that is not written down yet.
private struct ChapterWaiting: View {
    var recording: Recording
    @Environment(ProcessingCenter.self) private var processing

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            NavigationLink { RecordingPage(id: recording.id) } label: { Text(recording.title).font(.headline).multilineTextAlignment(.leading) }.buttonStyle(.plain)
            if let stage = processing.stage(for: recording.id) {
                ShimmerText(text: stage.label).font(.subheadline)
            } else {
                Text(processing.errors[recording.id] ?? loc("Глава ещё не написана")).font(.subheadline).foregroundStyle(.secondary)
                Button("Написать главу") {
                    if recording.transcript == nil { processing.enqueue(recording, .transcribe(modelID: nil, language: nil)) } else { processing.enqueue(recording, .chapter) }
                }
                .buttonStyle(.bordered)
            }
        }
        .glassCard(padding: 16)
    }
}

private struct OpeningQuestion: View {
    @State private var i = Int.random(in: 0..<ChapterWriter.openings.count)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("С чего начать").font(.caption).foregroundStyle(.secondary)
            Text(ChapterWriter.openings[i]).font(.title3.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            Button("Другой вопрос") { withAnimation(Theme.motion) { i = (i + 1) % ChapterWriter.openings.count } }.buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary)
        }
        .glassCard()
    }
}

/// A question that helps to remember more; answered by voice or in writing, or left alone.
struct QuestionBlock: View {
    var question: Chapter.Question
    var recording: Recording
    var notebook: UUID
    @Environment(AppModel.self) private var app

    var body: some View {
        let target = ReplyTarget(recordingID: recording.id, kind: .memory, text: question.text, sourceTitle: recording.title)
        VStack(alignment: .leading, spacing: 14) {
            Text(QuestionTranslations.shared.shown(question.text)).font(.title3.weight(.medium)).fixedSize(horizontal: false, vertical: true)
            // Words are never broken: what does not fit goes to the next line.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { answers(target); Spacer(minLength: 0); skip }
                VStack(alignment: .leading, spacing: 14) { HStack(spacing: 10) { answers(target) }; skip }
                VStack(alignment: .leading, spacing: 14) { answers(target); skip }
            }
        }
    }

    @ViewBuilder private func answers(_ target: ReplyTarget) -> some View {
        Button { app.voiceReply = target; app.showRecorder = true } label: { Label("Ответить", systemImage: "mic") }.buttonStyle(.ink).fixedSize()
        Button("Написать") { app.replying = target }.buttonStyle(.bordered).fixedSize()
    }

    private var skip: some View {
        Button("Пропустить") {
            withAnimation(Theme.motion) {
                NotebookStore.shared.changeChapter(recording.id, in: notebook) { c in
                    if let i = c.questions.firstIndex(where: { $0.id == question.id }) { c.questions[i].skipped = true }
                }
            }
        }
        .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary).fixedSize()
    }
}

/// The whole notebook as one Markdown file.
@MainActor
enum NotebookExporter {
    /// `recordings` may be all there are: those of the notebook and of the ones in it are taken from them.
    static func markdown(_ n: Notebook, _ recordings: [Recording]) -> String {
        ([n] + NotebookStore.shared.below(n.id)).map { part($0, $0.id == n.id ? n.name : NotebookStore.shared.label($0.id), recordings) }.joined(separator: "\n\n")
    }

    private static func part(_ n: Notebook, _ name: String, _ all: [Recording]) -> String {
        // What is locked does not leave this way.
        let pages = Set(n.notes?.map(\.note) ?? []), notes = NotesStore.shared.plain.filter { pages.contains($0.id) }.map { "# \(NotesStore.shared.title($0.id))\n\n" + ($0.text?.body ?? "") }
        let inside = Set(n.entries.map(\.recording)), recordings = all.filter { inside.contains($0.id) }
        guard n.isLife else { return "# \(name)\n\n" + (recordings.map { MarkdownExporter.markdown(for: $0) } + notes).joined(separator: "\n\n---\n\n") }
        let byID = Dictionary(recordings.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return "# \(name)\n\n" + (n.chapters.compactMap { e -> String? in
            guard let c = e.chapter, let r = byID[e.recording] else { return nil }
            return "## \(r.title)\n\n" + (c.time.isEmpty ? "" : "*\(c.time.capitalizedFirst)*\n\n") + c.text
        } + notes).joined(separator: "\n\n")
    }

    static func file(_ n: Notebook, _ recordings: [Recording]) -> URL {
        let url = FileStore.tempDir.appending(path: n.name.replacingOccurrences(of: "/", with: "-") + ".md")
        try? markdown(n, recordings).write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}
