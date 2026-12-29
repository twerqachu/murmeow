import SwiftData
import SwiftUI

struct ChapterRef: Hashable { var notebook: UUID; var recording: UUID }

/// One notebook. A plain one lists its recordings; a book about a life reads as chapters and asks about them.
struct NotebookView: View {
    var ref: NotebookRef
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @State private var showSettings = false
    @State private var confirmDelete = false
    @State private var choosing = false
    @State private var written: NoteRef?
    @State private var door = VaultDoor()

    var body: some View {
        if let n = NotebookStore.shared[ref.id] {
            let inside = Set(n.entries.map(\.recording)), mine = recordings.filter { inside.contains($0.id) }
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    HStack(alignment: .center, spacing: 20) {
                        Button { showSettings = true } label: { NotebookFace(notebook: n).frame(width: 104) }
                            .buttonStyle(.plain).help("Настройки блокнота").accessibilityHint("Открывает настройки блокнота")
                        VStack(alignment: .leading, spacing: 8) {
                            Text(n.countLabel).eyebrow()
                            Text(n.name).pageTitle()
                        }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 10) { add(n) }
                        VStack(alignment: .leading, spacing: 10) { add(n) }
                    }
                    if !mine.isEmpty || !(n.notes ?? []).isEmpty { AskInvitation(query: "", notebook: n.id) }
                    if n.isLife { book(n, mine) } else { NotebookTasks(notebook: n, recordings: mine) }
                    NotebookNotes(notebook: n, door: door)
                    if !n.isLife { list(n, mine) }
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
                    Button { choosing = true } label: { Label("Выбрать заметки…", systemImage: "note.text") }
                    if !n.entries.isEmpty || !(n.notes ?? []).isEmpty { ShareLink(item: NotebookExporter.file(n, mine)) { Label("Поделиться", systemImage: "square.and.arrow.up") } }
                    Button { showSettings = true } label: { Label("Настройки блокнота", systemImage: "slider.horizontal.3") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Удалить блокнот", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis") }
                .accessibilityLabel("Ещё")
            }
            .sheet(isPresented: $showSettings) { NotebookSettings(ref: ref) }
            .sheet(isPresented: $choosing) { NotebookNotePicker(ref: ref) }
            .navigationDestination(item: $written) { NoteView(ref: $0) }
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

    @ViewBuilder private func add(_ n: Notebook) -> some View {
        Button { app.tell(into: n.id) } label: { Label(n.isLife ? "Рассказать воспоминание" : "Записать сюда", systemImage: "mic") }.buttonStyle(.ink).hotkey(.r) { app.tell(into: n.id) }
        Button { write(into: n) } label: { Label("Новая заметка", systemImage: "square.and.pencil") }
            .buttonStyle(.bordered)
            .hotkey(.n) { write(into: n) }
    }

    private func write(into n: Notebook) {
        let id = NotesStore.shared.create()
        NotebookStore.shared.put(note: id, into: n.id)
        written = NoteRef(id: id, editing: true)
    }

    // MARK: Plain

    @ViewBuilder private func list(_ n: Notebook, _ mine: [Recording]) -> some View {
        if mine.isEmpty { Text("Запишите что-нибудь сюда или выберите этот блокнот на странице записи.").foregroundStyle(.secondary) }
        VStack(alignment: .leading, spacing: 0) {
            if !mine.isEmpty { SectionTitle(title: loc("Записи"), symbol: "") }
            ForEach(mine) { r in
                NavigationLink { RecordingPage(id: r.id) } label: { RecordingCard(recording: r) }
                    .buttonStyle(RowButtonStyle())
                    .contextMenu { Button("Убрать из блокнота") { withAnimation(Theme.motion) { NotebookStore.shared.take(r.id, from: n.id) } } }
                Rectangle().fill(Theme.line).frame(height: 1)
            }
        }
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
        VStack(alignment: .leading, spacing: 0) {
            ForEach(chapters) { e in
                if let c = e.chapter, let r = byID[e.recording] {
                    NavigationLink { ChapterView(ref: ChapterRef(notebook: n.id, recording: r.id)) } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            if !c.time.isEmpty { Text(c.time).eyebrow() }
                            Text(r.title).font(.title3.weight(.semibold)).multilineTextAlignment(.leading)
                            Text(c.text.replacingOccurrences(of: "\n\n", with: " ")).font(.reading).foregroundStyle(.secondary).lineSpacing(3).lineLimit(4).multilineTextAlignment(.leading)
                            if !c.openQuestions.isEmpty {
                                Text(loc("Можно дополнить: \(c.openQuestions.count) вопросов")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 18)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(RowButtonStyle())
                    .contextMenu { Button("Убрать из книги", role: .destructive) { withAnimation(Theme.motion) { NotebookStore.shared.take(r.id, from: n.id) } } }
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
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
    static func markdown(_ n: Notebook, _ recordings: [Recording]) -> String {
        // What is locked does not leave this way.
        let pages = Set(n.notes?.map(\.note) ?? []), notes = NotesStore.shared.plain.filter { pages.contains($0.id) }.map { "# \(NotesStore.shared.title($0.id))\n\n" + ($0.text?.body ?? "") }
        guard n.isLife else { return "# \(n.name)\n\n" + (recordings.map { MarkdownExporter.markdown(for: $0) } + notes).joined(separator: "\n\n---\n\n") }
        let byID = Dictionary(recordings.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return "# \(n.name)\n\n" + (n.chapters.compactMap { e -> String? in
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
