#if DEBUG
import SwiftData
import SwiftUI

/// `Murmur -MurmurBranch <folder> -autoAnalyze NO`: a recording with answers of every kind, the lines between them, what the main list
/// keeps and what the search finds. No model is needed. Only in a copy with a home of its own.
@MainActor
enum BranchBench {
    static func runIfAsked(_ app: AppModel) async {
        guard let dir = UserDefaults.standard.string(forKey: "MurmurBranch"), ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { return }
        var failed = 0
        func check(_ name: String, _ ok: Bool) { if !ok { failed += 1 }; print("[Murmur]", ok ? "ok  " : "FAIL", name) }

        func add(_ title: String, _ text: String, days: Double) -> Recording {
            let r = Recording(title: title, createdAt: .now.addingTimeInterval(-days * 86_400), duration: 0, source: .typed, requestedLanguage: "ru")
            r.transcript = Transcript(engineName: "", modelID: "", language: "ru", segments: [.init(start: 0, end: 0, text: text)])
            r.hasCustomTitle = true
            app.context.insert(r)
            return r
        }
        func answer(_ to: Recording, _ kind: ItemKind, _ question: String, _ text: String, days: Double) -> Recording {
            let r = add("Ответ: " + question, text, days: days)
            r.hasCustomTitle = false
            r.replyTo = ReplyTarget(recordingID: to.id, kind: kind, text: question, sourceTitle: to.title)
            return r
        }
        let cat = add("Кот и ветеринар", "Договорились с Леной, что в субботу везём кота к ветеринару, у него что-то с ухом.", days: 6)
        let other = add("Рецепт шарлотки", "Четыре яблока, три яйца, стакан сахара, стакан муки.", days: 5)
        let first = answer(cat, .question, "Что в итоге случилось с котом?", "Съездили, оказался отит, капаем капли.", days: 4)
        let task = answer(cat, .action, "Купить капли для ушей", "Купил в аптеке у дома, ещё взял ватные диски.", days: 3)
        let deep = answer(task, .followUp, "Спросить, сколько дней капать", "Врач сказал, семь дней.", days: 2)
        let again = answer(cat, .action, "Купить капли для ушей", "Пришлось купить второй флакон.", days: 1)
        FollowUpStore.shared.change(cat.id) {
            $0.questions = [.init(gap: .outcome, text: "Что в итоге случилось с котом?", answer: first.id, fact: "У кота оказался отит, ему капают капли."),
                            .init(gap: .feeling, text: "Как вы себя чувствуете теперь, когда всё выяснилось?")]
        }
        // A question waits until it can be asked in the language of the interface; there is no model here to translate it.
        if !UILanguage.isRussian { QuestionTranslations.shared.keep("How do you feel now that everything is clear?", for: "Как вы себя чувствуете теперь, когда всё выяснилось?") }
        try? app.context.save()

        let all = (try? app.context.fetch(FetchDescriptor<Recording>())) ?? []
        check("only recordings in the main list", Set(all.mainLine.map(\.id)) == [cat.id, other.id])
        let found = all.compactMap { r in r.replyTo.map { Branch.Reply(id: r.id, to: $0, date: r.createdAt) } }
        let b = Branch(from: cat.id, replies: found, open: app.openQuestion(about:))
        let kinds = b.rows.map { r -> String in
            switch r.kind {
            case .start: "start"
            case .question: "?\(r.lane)"
            case .add: "add"
            case .open: "open\(r.lane)"
            case .answer: "!\(r.lane)"
            }
        }
        print("[Murmur]", kinds.joined(separator: " "))
        check("in order, the answer to an answer further in", kinds == ["start", "?1", "!1", "?1", "!1", "?2", "!2", "!1", "open1"])
        // A line that leaves a row at the bottom arrives at the top of the next one, and the other way round.
        func ends(_ r: Branch.Row) -> (top: Set<Int>, bottom: Set<Int>) {
            (r.passing.union(r.lane > 0 ? [r.lane - 1] : []).union(r.up ? [r.lane] : []), r.passing.union(r.parentDown ? [r.lane - 1] : []).union(r.down ? [r.lane] : []))
        }
        check("no line is torn", zip(b.rows, b.rows.dropFirst()).allSatisfy { ends($0).bottom == ends($1).top } && b.rows.last.map { ends($0).bottom.isEmpty } == true)
        check("nothing to draw where nothing was asked", Branch(from: other.id, replies: found, open: app.openQuestion(about:)).rows.count == 1)

        func shoot(_ name: String, _ v: some View, _ width: Double = 393, _ height: Double = 1300) async {
            let w = ViewBench.window(app, v.frame(width: width, height: height)); try? await Task.sleep(for: .seconds(1.5)); ViewBench.save(w, "\(dir)/\(name).png"); w.close()
        }
        app.rebuildBoard(all)
        await shoot("feed", LibraryView())
        await shoot("page", NavigationStack { RecordingDetailView(recording: cat) })
        await shoot("answer", NavigationStack { RecordingDetailView(recording: task) })
        await shoot("search", SearchView(query: .constant("")))
        await shoot("query", SearchView(query: .constant("капли")))
        await shoot("question", SearchView(query: .constant("выяснилось")))

        // Answered on the page: joins the branch, and the main list stays as it was.
        if let q = app.openQuestion(about: cat.id) {
            app.saveReply("Спокойно.", to: .init(recordingID: cat.id, kind: q.kind, text: q.text, sourceTitle: cat.title))
            let now = (try? app.context.fetch(FetchDescriptor<Recording>())) ?? []
            check("the new answer is not in the main list", now.count == all.count + 1 && now.mainLine.count == 2)
        } else { check("a question is open", false) }
        // Without its recording an answer is on its own again, never lost.
        app.delete(task)
        let left = (try? app.context.fetch(FetchDescriptor<Recording>())) ?? []
        check("an answer without its recording comes back to the list", left.mainLine.contains { $0.id == deep.id } && !left.mainLine.contains { $0.id == again.id })
        print("[Murmur] finished, failed:", failed); fflush(stdout)
        _exit(failed == 0 ? 0 : 1)
    }
}
#endif
