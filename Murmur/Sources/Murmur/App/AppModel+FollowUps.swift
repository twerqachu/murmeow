import Foundation

extension AppModel {
    /// More than this at once looks like homework.
    static let questionsAtOnce = 5

    var asksAboutPast: Bool { UserDefaults.standard.bool(forKey: Prefs.followUps) }

    /// The one to answer on the page of a recording.
    func openQuestion(about id: UUID) -> OpenQuestion? {
        guard asksAboutPast else { return nil }
        let words = QuestionTranslations.shared
        if let q = FollowUpStore.shared[id]?.open, words[q.text] != nil { return OpenQuestion(id: q.id, recording: id, text: q.text, kind: .question) }
        return NotebookStore.shared.holding(id).lazy.filter(\.isLife).compactMap { NotebookStore.shared.chapter(id, in: $0.id)?.openQuestions.first }
            .first { words[$0.text] != nil }.map { OpenQuestion(id: $0.id, recording: id, text: $0.text, kind: .memory) }
    }

    /// What the search offers to answer: about recordings first, then from the book about a life.
    var openQuestions: [OpenQuestion] {
        guard asksAboutPast else { return [] }
        let own = FollowUpStore.shared.open.map { OpenQuestion(id: $0.question.id, recording: $0.recording, text: $0.question.text, kind: .question) }
        let life = NotebookStore.shared.notebooks.filter(\.isLife).flatMap(\.entries).sorted { $0.added > $1.added }
            .compactMap { e in e.chapter?.openQuestions.first.map { OpenQuestion(id: $0.id, recording: e.recording, text: $0.text, kind: .memory) } }
        // Not before it can be asked in the language of the interface.
        var seen = Set<UUID>(), quiet = Set(TasteStore.shared.quietNotebooks.flatMap(\.entries).map(\.recording))
        quiet.subtract(life.map(\.recording))
        return Array((own + life).filter { !quiet.contains($0.recording) && QuestionTranslations.shared[$0.text] != nil && seen.insert($0.recording).inserted }.prefix(Self.questionsAtOnce))
    }

    /// Looks through earlier recordings when the app is opened. What is whole is never looked at again.
    func thinkOver(_ now: Date = .now) {
        guard asksAboutPast, !ProcessInfo.processInfo.isLowPowerModeEnabled, processing.canThink else { return }
        let store = FollowUpStore.shared
        for f in store.all.values where f.hasUnread { if let r = recording(f.recording), f.questions.allSatisfy({ $0.answer == nil || recording($0.answer!)?.transcript != nil }) { processing.think(about: r) } }
        let words = QuestionTranslations.shared
        let foreign = store.all.values.filter { $0.questions.contains { !$0.skipped && words[$0.text] == nil } }.map(\.recording)
            + NotebookStore.shared.notebooks.filter(\.isLife).flatMap(\.entries).filter { $0.chapter?.questions.contains { !$0.skipped && words[$0.text] == nil } == true }.map(\.recording)
        for id in Set(foreign) { if let r = recording(id) { processing.think(about: r) } }
        // Skipped again and again: silence for a while, then one at a time.
        let taste = TasteStore.shared, quiet = Set(taste.quietNotebooks.flatMap(\.entries).map(\.recording))
        if let until = taste.silentUntil, now < until { return }
        var room = (taste.asksLess ? 1 : Self.questionsAtOnce) - store.open.filter { !quiet.contains($0.recording) }.count - processing.thinking.count
        guard room > 0 else { return }
        for r in recordingsNewestFirst where room > 0 {
            guard isAskable(r, now), !quiet.contains(r.id), store[r.id]?.isDue(now: now) ?? true, !processing.thinking.contains(r.id) else { continue }
            processing.think(about: r)
            room -= 1
        }
    }

    /// The user's own note from earlier, not an answer and not a chapter, which has questions of its own.
    private func isAskable(_ r: Recording, _ now: Date) -> Bool {
        guard now.timeIntervalSince(r.createdAt) > 3600, r.speaker == .me, processing.stage(for: r.id) == nil, r.replyToData == nil,
              !NotebookStore.shared.holding(r.id).contains(where: \.isLife), let t = r.transcript else { return false }
        return FollowUpWriter.canAsk(t.plainText)
    }

    func skip(_ q: OpenQuestion) {
        guard q.kind == .memory else { FollowUpStore.shared.skip(q.id, of: q.recording); return }
        for n in NotebookStore.shared.holding(q.recording) where n.isLife {
            NotebookStore.shared.changeChapter(q.recording, in: n.id) { c in if let i = c.questions.firstIndex(where: { $0.id == q.id }) { c.questions[i].skipped = true } }
        }
    }

    /// An answer has become text: the recording it belongs to learns from it, then the answer itself is read for names and dates.
    func learn(from rec: Recording, about id: UUID) {
        if let source = recording(id), FollowUpStore.shared[id]?.hasUnread == true { processing.think(about: source) }
        if rec.analysis == nil, processing.errors[rec.id] == nil, UserDefaults.standard.bool(forKey: Prefs.autoAnalyze), (rec.transcript?.wordCount ?? 0) >= 12 { processing.enqueue(rec, .analyze) }
    }
}
