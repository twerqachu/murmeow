import SwiftUI

extension NotebookAdvisor.Page {
    @MainActor
    init(_ r: Recording) {
        let a = r.analysis
        self.init(id: r.id, title: r.title, text: r.transcript?.plainText ?? "", tags: a?.tags ?? [],
                  names: a?.entities.filter { $0.kind != .date }.map(\.name) ?? [],
                  gist: a.map { ([$0.tldr] + $0.summary).filter { !$0.isEmpty }.joined(separator: " ") } ?? "")
    }
}

extension AppModel {
    /// Something else is on the screen, or the microphone is on.
    var isBusyWithSheet: Bool {
        showRecorder || showImporter || showQuiz || showFollowUps || showProfile || correcting != nil || askingSpeaker != nil || replying != nil || voiceReply != nil || reminders.opened != nil || openedRecording != nil
    }

    /// Everything asked for has been done with a recording: time for questions and chapters.
    func settled(_ rec: Recording) {
        if let q = rec.replyTo, q.kind == .memory {
            if let source = recording(q.recordingID) { processing.enqueue(source, .chapter) }
            return
        }
        if let q = rec.replyTo, q.kind == .question { learn(from: rec, about: q.recordingID) }
        if let q = rec.replyTo, q.kind == .context {
            // Read again once for every addition, not when the addition itself has been analysed.
            if let source = recording(q.recordingID), source.transcript != nil, let t = rec.transcript, source.analysis.map({ $0.createdAt < t.createdAt }) ?? true { processing.enqueue(source, .analyze) }
            learn(from: rec, about: q.recordingID)
        }
        if NotebookStore.shared.holding(rec.id).contains(where: { $0.isLife && NotebookStore.shared.chapter(rec.id, in: $0.id) == nil }) { processing.enqueue(rec, .chapter) }
        reminders.look(in: rec)
    }

    /// What a notebook can be asked about: its recordings and its open notes, with those of the notebooks in it. Locked ones never.
    func askable(in n: Notebook) -> [LibraryAsker.Doc] {
        let all = [n] + NotebookStore.shared.below(n.id)
        let inside = Set(all.flatMap(\.entries).map(\.recording)), pages = Set(all.flatMap { $0.notes ?? [] }.map(\.note))
        return askable().filter { inside.contains($0.id) } + Self.askable(notes: pages)
    }

    static func askable(notes pages: Set<UUID>) -> [LibraryAsker.Doc] {
        NotesStore.shared.plain.filter { pages.contains($0.id) }.map { note in
            LibraryAsker.Doc(id: note.id, title: NotesStore.shared.title(note.id), date: note.modified, tldr: NoteMarks.snippet(note.text?.body ?? ""),
                             lines: (note.text?.body ?? "").components(separatedBy: "\n").filter { $0.contains(where: \.isLetter) }.map { .init(start: nil, text: $0) })
        }
    }

    func ask(_ question: String, in n: Notebook) async throws -> LibraryAsker.Answer {
        // "О чём этот блокнот?" is a question about everything in it.
        let question = question.replacing(/(?:эт\p{L}+ )?блокнот\p{L}*/.ignoresCase(), with: "эти записи").replacing(/(?:this |the )?notebook/.ignoresCase(), with: "the recordings")
        let docs = askable(in: n)
        return try await processing.prompt { try await LibraryAsker.ask(question, in: docs, engine: $0) }
    }

    func put(_ rec: Recording, into id: UUID) {
        guard let n = NotebookStore.shared[id] else { return }
        withAnimation(Theme.motion) { NotebookStore.shared.put(rec.id, into: id) }
        PixelStage.shared.show(.inbox)
        toast = loc("Положил в «\(NotebookStore.shared.label(id))»")
        // Otherwise it is written as soon as there is a text.
        if n.isLife, rec.transcript != nil, NotebookStore.shared.chapter(rec.id, in: id) == nil { processing.enqueue(rec, .chapter) }
    }

    /// Has covers drawn for the notebooks that need one. The drawing model is large: nobody downloads it unasked.
    func dressNotebooks() {
        guard canDrawCovers else { return }
        for n in NotebookStore.shared.notebooks where NotebookCover.isDue(n) && processing.pictureErrors[n.id] == nil { processing.drawCover(n.id, .content) }
    }

    var canDrawCovers: Bool { models.descriptor(ModelCatalog.defaultImageID).map(models.isReady) ?? false }

    func tell(into id: UUID) {
        NotebookStore.shared.recordingInto = id
        showRecorder = true
    }

    /// The answer belongs to its question in every book the memory is in.
    func keepAnswer(_ rec: Recording, to target: ReplyTarget) {
        for n in NotebookStore.shared.holding(target.recordingID) where n.isLife {
            NotebookStore.shared.changeChapter(target.recordingID, in: n.id) { c in
                if let i = c.questions.firstIndex(where: { $0.text == target.text }) { c.questions[i].answer = rec.id }
            }
        }
        PixelStage.shared.show(.heart)
        toast = loc("Добавлю в главу")
    }

    /// Recordings looked at in one go; the rest have their turn when the app is opened again.
    static let placesAtOnce = 8

    /// Has the model read the recordings that lie nowhere: the ones from before, and all of them when there are other notebooks.
    func findPlaces() {
        let store = NotebookStore.shared
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled, processing.canThink else { return }
        let shelves = NotebookAdvisor.shelves(store.labelled)
        let loose = recordingsNewestFirst.filter { r in
            r.replyToData == nil && (r.transcript?.wordCount ?? 0) >= 3 && !store.isPlaced(r.id) && store.guesses[r.id]?.shelves != shelves && processing.stage(for: r.id) == nil
        }
        for r in loose.prefix(Self.placesAtOnce) { processing.findPlace(for: r) }
    }

    /// Where to put a recording that lies nowhere yet, the best place first.
    func offers(for rec: Recording, among all: [Recording]) -> [NotebookAdvisor.Advice] {
        let store = NotebookStore.shared
        guard rec.replyTo == nil, rec.transcriptData != nil, !store.isPlaced(rec.id) else { return [] }
        let inside = Set(store.notebooks.flatMap(\.entries).map(\.recording))
        let pages = Dictionary(all.filter { inside.contains($0.id) }.map { ($0.id, NotebookAdvisor.Page($0)) }, uniquingKeysWith: { a, _ in a })
        return NotebookAdvisor.offers(.init(rec), notebooks: store.labelled, pages: pages, guess: store.guesses[rec.id])
    }

    /// Looks through what lies nowhere yet before the shelf is opened.
    func prepareOffers(_ all: [Recording]) {
        let store = NotebookStore.shared
        let texts = all.filter { $0.replyTo == nil && $0.transcriptData != nil && !store.isPlaced($0.id) }.prefix(30).compactMap(\.transcriptData)
        Task.detached(priority: .utility) {
            for t in texts { if let text = Decoded.read(t, as: Transcript.self)?.plainText { _ = NotebookAdvisor.isMemory(text) } }
        }
    }

    func advice(for rec: Recording, among all: [Recording]) -> NotebookAdvisor.Advice? { offers(for: rec, among: all).first }

    func follow(_ a: NotebookAdvisor.Advice, for rec: Recording) {
        switch a {
        case .existing(let id, _): put(rec, into: id)
        case .new(let name, let life): put(rec, into: NotebookStore.shared.create(name, isLife: life).id)
        }
    }
}
