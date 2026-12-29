#if DEBUG
import Foundation
import SwiftData

/// `-MurmurTasteBench YES`: the rules of `Taste`, then what they do to the library of this copy. Only in a home of its own.
/// `-MurmurTasteAsk YES` also puts the questions to the real model. Nothing is stored.
@MainActor
enum TasteBench {
    static func runIfAsked(_ app: AppModel) async {
        guard UserDefaults.standard.bool(forKey: "MurmurTasteBench"), ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { return }
        var failed = 0
        func check(_ what: String, _ ok: Bool) { if !ok { failed += 1 }; print("[Taste]", ok ? "ok  " : "FAIL", what) }
        func event(_ text: String, _ s: FeedbackLog.Signal, quoted: Bool = false, _ kind: ItemKind = .action) -> FeedbackLog.Event {
            .init(ts: .now, recordingID: UUID(), kind: kind, text: text, signal: s, context: quoted ? Taste.quoted : nil)
        }
        let bad = (1...5).map { event("Обсудить вопрос номер \($0)", .notUseful) }
        check("four are not enough", Taste(Array(bad.prefix(4))).dislikes.isEmpty)
        check("one judged five times is one", Taste((1...5).map { _ in bad[0] }).dislikes.isEmpty)
        check("made-up tasks are turned down", Taste(bad).hides("Проверить здоровье", quoted: false))
        check("what was said stays", !Taste(bad).hides("Обсудить ремонт", quoted: true))
        check("liked ones keep them", !Taste(bad + [event("Купить хлеб", .useful), event("Забрать посылку", .done)]).hides("Проверить здоровье", quoted: false))
        let vague = Taste(["ремонт", "дачу", "поездку", "машину", "школу"].map { event("Обсудить \($0)", .notUseful, quoted: true) })
        check("vague ones go", vague.hides("Обсудить собаку", quoted: true))
        check("a day saves them", !vague.hides("Обсудить ремонт завтра", quoted: true))
        check("errands always stay", !vague.hides("Купить молоко", quoted: true) && !Taste((1...9).map { event("Купить вещь \($0)", .notUseful, quoted: true) }).hides("Купить молоко", quoted: true))
        check("a fresh start", Taste(bad, since: .now.addingTimeInterval(1)).dislikes.isEmpty)
        func asked(_ daysAgo: Double, skipped: Bool) -> FollowUp.Question { .init(gap: .plan, text: "?", asked: .now.addingTimeInterval(-daysAgo * 86400), skipped: skipped, answer: skipped ? nil : UUID()) }
        let skips = [3.0, 2, 1].map { asked($0, skipped: true) }
        check("two skips: goes on", Taste.silentUntil(Array(skips.prefix(2))) == nil)
        check("three: a day", abs((Taste.silentUntil(skips) ?? .distantPast).timeIntervalSinceNow) < 5)
        check("an answer ends it", Taste.silentUntil(skips + [asked(0.5, skipped: false)]) == nil)
        check("never longer than two weeks", Taste.silentUntil((1...20).map { asked(Double($0), skipped: true) })! < .now.addingTimeInterval(14 * 86400))
        check("a notebook without answers", Taste.isQuiet(skips) && !Taste.isQuiet(skips + [asked(9, skipped: false)]))
        check("vague questions", ["Что в итоге вы решили сделать с этим разговором?", "Что вы решили насчёт темы дачи и вашего разговора с друзьями?"].allSatisfy { !FollowUpWriter.isGood($0, .init(text: "Был разговор с друзьями о даче, решили сделать забор, темы разные.", recorded: .now)) })
        check("a good one passes", FollowUpWriter.isGood("Что вы решили насчёт забора на даче?", .init(text: "Был разговор с друзьями о даче, думаем про забор.", recorded: .now)))
        check("a woman is not a wife", !GraphQuestion.isRole("Женщина") && GraphQuestion.isRole("Жена") && GraphQuestion.isRole("Друг"))

        let store = TasteStore.shared, all = app.recordingsNewestFirst
        print("[Taste] learned:", store.lines, "silent until:", store.silentUntil as Any)
        for r in all { if let a = r.analysis {
            for (k, t) in a.actionItems.map({ (ItemKind.action, $0) }) + a.followUps.map({ (.followUp, $0) }) where r.state(k, t) == ItemState() {
                print("[Taste]", store.taste.hides(t, quoted: a.quote(for: t) != nil) ? "hidden" : "shown ", t)
            }
        } }
        print("[Taste] home questions:", app.openQuestions.map(\.text))
        let engine = UserDefaults.standard.bool(forKey: "MurmurTasteAsk") ? try? await app.processing.languageEngineForPrompt() : nil
        for r in all where r.speaker == .me {
            guard let t = r.transcript else { continue }
            let note = FollowUpWriter.Note(text: t.plainText, recorded: r.createdAt)
            print("[Taste] note:", r.title, "| words", t.wordCount, "| left:", FollowUpWriter.focused(note)?.text.prefix(500) ?? "nothing", "| background:", ProfileStore.shared.profile.background(for: t.plainText, mine: true).split(separator: "\n").dropFirst())
            if let engine { print("[Taste]   asks:", (try? await FollowUpWriter.next(note, engine: engine, now: r.createdAt.addingTimeInterval(9 * 86400)))?.text ?? "nothing") }
        }
        await engine?.unload()
        #if os(macOS)
        if let path = UserDefaults.standard.string(forKey: "MurmurTasteShot") { ViewBench.shoot(app, ProfileView(), path, 520, 560) }
        #endif
        print("[Taste] failed:", failed)
        fflush(stdout)
        exit(failed == 0 ? 0 : 1)
    }
}
#endif
