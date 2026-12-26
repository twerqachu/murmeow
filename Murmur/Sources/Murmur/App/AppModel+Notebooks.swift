import SwiftUI

extension NotebookAdvisor.Page {
    @MainActor
    init(_ r: Recording) {
        let a = r.analysis
        self.init(id: r.id, title: r.title, text: r.transcript?.plainText ?? "", tags: a?.tags ?? [],
                  names: a?.entities.filter { $0.kind != .date }.map(\.name) ?? [])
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
        if NotebookStore.shared.holding(rec.id).contains(where: { $0.isLife && NotebookStore.shared.chapter(rec.id, in: $0.id) == nil }) { processing.enqueue(rec, .chapter) }
        reminders.look(in: rec)
    }

    func put(_ rec: Recording, into id: UUID) {
        guard let n = NotebookStore.shared[id] else { return }
        withAnimation(Theme.motion) { NotebookStore.shared.put(rec.id, into: id) }
        PixelStage.shared.show(.inbox)
        toast = loc("Положил в «\(n.name)»")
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

    /// Where to put a recording that lies nowhere yet.
    func advice(for rec: Recording, among all: [Recording]) -> NotebookAdvisor.Advice? {
        let store = NotebookStore.shared
        guard rec.replyTo == nil, rec.transcript != nil, !store.isPlaced(rec.id) else { return nil }
        let inside = Set(store.notebooks.flatMap(\.entries).map(\.recording))
        let pages = Dictionary(all.filter { inside.contains($0.id) }.map { ($0.id, NotebookAdvisor.Page($0)) }, uniquingKeysWith: { a, _ in a })
        return NotebookAdvisor.advise(.init(rec), notebooks: store.notebooks, pages: pages, guess: store.guesses[rec.id])
    }

    func follow(_ a: NotebookAdvisor.Advice, for rec: Recording) {
        switch a {
        case .existing(let id, _): put(rec, into: id)
        case .new(let name, let life): put(rec, into: NotebookStore.shared.create(name, isLife: life).id)
        }
    }
}
