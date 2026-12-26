#if DEBUG && os(macOS)
import SwiftUI

/// `-MurmurNotebooks <dir> -MurmurAsk YES`: which recordings are asked about, and what the answers lead to, with the real model.
@MainActor
enum FollowUpBench {
    /// The second is true when something is missing.
    static let notes: [(String, Bool)] = [
        ("Договорились с Леной, что в субботу везём кота к ветеринару, у него что-то с ухом, переживаю за него.", true),
        ("Сегодня подал заявку на грант для театральной студии, ответ обещали через две недели.", true),
        ("Решил уйти с работы в конце месяца, жене пока не сказал.", true),
        ("Опять поругался с братом из-за дачи, он хочет продавать, а я нет, не знаю, как быть.", true),
        ("Завтра мама ложится на операцию на колене, врач сказал, что всё должно пройти хорошо.", true),
        ("Идея: сделать во дворе общую мастерскую, где соседи могли бы чинить велосипеды и мебель.", true),
        ("Рецепт шарлотки: четыре яблока, три яйца, стакан сахара, стакан муки, печь сорок минут при ста восьмидесяти градусах.", false),
        ("Купить молоко, хлеб, сыр, яйца, корм для кота и батарейки для пульта.", false),
        ("Вчера ходили на концерт в парк, играл джаз, я был счастлив, потом дошли домой пешком и легли спать.", false),
        ("Код от домофона сорок пять ключ семнадцать, квартира на третьем этаже, вход со двора.", false),
        ("Мы наконец доделали ремонт в ванной: плитку положили, кран поставили, всё работает, все довольны.", false),
        ("Tomorrow I'm meeting the landlord about the new lease, he wants to raise the rent and I'm worried.", true),
        ("I decided to give away my piano, a student will pick it up on Sunday.", true),
        ("Shopping list: olive oil, rice, tomatoes, dish soap, light bulbs and a birthday card.", false),
        ("We finished painting the fence, it took two days, the kids helped and it looks great.", false),
        // Not looked at while the wording was being worked out.
        ("Отдал машину в сервис, стучит что-то спереди, мастер позвонит в четверг и назовёт цену.", true),
        ("Хочу начать учить испанский, но всё время откладываю.", true),
        ("Отказалась от поездки в Грузию с девочками, хотя билеты уже были куплены.", true),
        ("Послезавтра защита диплома, презентация готова, а речь ещё нет.", true),
        ("Сын впервые сам доехал до школы на автобусе.", true),
        ("Показания счётчиков: холодная вода сто двенадцать, горячая восемьдесят, свет четыре тысячи пятьсот.", false),
        ("В субботу ходили в баню, попарились, попили чай с мёдом и поехали домой.", false),
        ("Фильм про космос скучный, полтора часа ничего не происходит, больше такое смотреть не буду.", false),
        ("My sister is waiting for her visa, the embassy promised an answer next week.", true),
        ("The new cafe on the corner has good coffee and slow service, opens at eight, closes at six.", false),
        ("Во вторник везу документы в нотариальную контору, надеюсь, бабушкину квартиру наконец оформим.", true),
        ("Познакомились в поезде с Аркадием, он строит деревянные лодки, обменялись телефонами.", true),
        ("Рейс в семь сорок, терминал Б, место двенадцать А, багаж двадцать три килограмма.", false),
        ("Погуляли с собакой у реки, было тихо и тепло, видели цаплю, вернулись к ужину.", false),
        ("I argued with my daughter about her phone again and I don't know what to do.", true),
    ]

    static func run(_ app: AppModel, _ dir: String, _ check: (String, Bool) -> Void) async {
        guard let engine = try? await app.processing.languageEngineForPrompt() else { check("a model", false); return }
        let day = 86400.0
        var right = 0, clock = Date()
        for (text, asks) in notes {
            let q = try? await FollowUpWriter.next(.init(text: text, recorded: .now.addingTimeInterval(-9 * day)), engine: engine)
            if (q != nil) == asks { right += 1 }
            print("[Murmur] judged:", (q != nil) == asks ? "  " : "!!", text.prefix(60), "→", q.map { "\($0.gap.rawValue): \($0.text)" } ?? "whole")
        }
        print("[Murmur] right: \(right) of \(notes.count), seconds each:", String(format: "%.1f", Date().timeIntervalSince(clock) / Double(notes.count)))
        check("most are judged right", right * 5 >= notes.count * 4)

        for q in ["Почему вы решили уйти с работы в конце месяца?", "Что вы решили насчёт продажи дачи?", "Как прошла операция на колене?", "Что в итоге случилось с котом?", "Что вы почувствовали, когда лодка начала тонуть?", "Что изменилось для вас после того, как вы познакомились с Тамарой?", "Почему вы отказались от поездки в Грузию?"] {
            check("into English", await FollowUpWriter.translate(q, russian: false, engine: engine) != nil)
        }
        for q in ["How did the meeting with the landlord go?", "Why did you decide to give away your piano?", "What have you decided about the argument with your daughter?", "How did the visa situation for your sister end?"] {
            check("into Russian", await FollowUpWriter.translate(q, russian: true, engine: engine) != nil)
        }

        // The way through the app.
        let store = FollowUpStore.shared
        func wait() async { while app.processing.isBusy { try? await Task.sleep(for: .milliseconds(100)) } }
        func add(_ text: String, days: Double, speaker: Speaker? = .me) -> Recording {
            let r = Recording(title: String(text.prefix(24)), createdAt: .now.addingTimeInterval(-days * day), duration: 0, source: .typed, requestedLanguage: "ru")
            r.transcript = Transcript(engineName: "", modelID: "", language: "ru", segments: [.init(start: 0, end: 0, text: text)])
            r.speaker = speaker
            app.context.insert(r)
            return r
        }
        let cat = add(notes[0].0, days: 6), cake = add(notes[6].0, days: 5), work = add(notes[2].0, days: 4), fresh = add(notes[3].0, days: 0), other = add(notes[1].0, days: 3, speaker: .person("Марина"))
        clock = Date()
        app.thinkOver(); await wait()
        check("asked about what is missing", store[cat.id]?.open != nil && store[work.id]?.open != nil)
        check("the recipe is whole", store[cake.id]?.isWhole == true)
        check("not about a new one, not about someone else's", store[fresh.id] == nil && store[other.id] == nil)
        check("two on the home screen", app.openQuestions.count == 2)
        check("asked in the language of the interface", app.openQuestions.allSatisfy { FollowUpWriter.isCyrillic(QuestionTranslations.shared.shown($0.text)) == UILanguage.isRussian })
        print("[Murmur] shown:", app.openQuestions.map { QuestionTranslations.shared.shown($0.text) })
        let was = store.all; app.thinkOver(); await wait(); check("opened again: nothing new", store.all == was)
        let home = LibraryView().environment(app.processing)
        ViewBench.shoot(app, home, dir + "/home.png", 780, 900)
        ViewBench.shoot(app, FollowUpSheet(), dir + "/sheet.png", 500, 460)

        guard let q = app.openQuestions.first(where: { $0.recording == cat.id }) else { print("[Murmur] finished"); fflush(stdout); _exit(1) }
        app.saveReply("Съездили, оказался отит, капаем капли, Барсику уже лучше.", to: .init(recordingID: cat.id, kind: .question, text: q.text, sourceTitle: cat.title))
        await wait()
        let f = store[cat.id]!
        print("[Murmur] fact:", f.facts, "| then:", f.open?.text ?? "nothing more", "whole:", f.isWhole)
        check("the answer is kept", f.facts.count == 1 && f.facts[0].lowercased().contains("отит"))
        check("one more question or peace", (f.open != nil) != f.isWhole)
        let digest = RecordingDigest(id: cat.id, title: cat.title, createdAt: cat.createdAt, duration: 0, transcript: cat.transcript, analysis: nil, added: f.facts)
        check("found by the words of the answer", digest.matches(LibraryIndex.words("отит")))
        check("the answer stands with its recording", store.answers.count == 1)
        check("and goes into Markdown", MarkdownExporter.markdown(for: cat).contains("отит"))
        ViewBench.shoot(app, NavigationStack { RecordingDetailView(recording: cat) }, dir + "/detail.png", 780, 900)

        // Answered until it is quiet: always comes to an end.
        var rounds = 0
        while let q = store[cat.id]?.open, rounds < 9 {
            app.saveReply("Всё уже хорошо, волноваться больше не о чем.", to: .init(recordingID: cat.id, kind: .question, text: q.text, sourceTitle: cat.title)); await wait(); rounds += 1
            print("[Murmur] round", rounds, q.text, "→", store[cat.id]?.open?.text ?? "peace")
        }
        check("comes to rest", store[cat.id]?.isWhole == true && store[cat.id]!.answered.count <= FollowUp.most)

        // The answer has something to come as well.
        let step = add("Начальник снова отклонил мой проект, уже третий раз, не знаю, что делать.", days: 7)
        app.thinkOver(); await wait()
        if let q = store[step.id]?.open {
            print("[Murmur] first:", q.text)
            app.saveReply("Переделал смету, завтра показываю её директору.", to: .init(recordingID: step.id, kind: .question, text: q.text, sourceTitle: step.title)); await wait()
            print("[Murmur] then:", store[step.id]?.open?.text ?? "quiet", "whole:", store[step.id]!.isWhole)
            check("something is still to come: not closed for good", store[step.id]?.isWhole == false)
            let note = FollowUpWriter.Note(text: step.transcript!.plainText, recorded: step.createdAt, asked: store[step.id]!.questions.map { ($0.gap, $0.text, $0.fact) }, latest: (store[step.id]!.facts[0], .now.addingTimeInterval(-3 * day)))
            if let engine = try? await app.processing.languageEngineForPrompt() { let n = try? await FollowUpWriter.next(note, engine: engine); print("[Murmur] days later:", n?.text ?? "nothing"); check("days later it asks how it went", n?.gap == .outcome) }
        } else { check("a trouble is asked about", false) }

        if let r = store.answers.first.flatMap(app.recording) {
            r.title = "Ответ: " + (r.replyTo?.text ?? ""); print("[Murmur] title:", r.shownTitle)
            check("the title of an answer in the language of the interface", FollowUpWriter.isCyrillic(r.shownTitle) == UILanguage.isRussian)
        }

        // Ignored.
        if let q = app.openQuestions.first(where: { $0.recording == work.id }) { app.skip(q) }
        app.thinkOver(); await wait()
        check("ignored: quiet today", store[work.id]?.open == nil && store[work.id]?.isWhole == false)
        app.thinkOver(.now.addingTimeInterval(2 * day)); await wait()
        print("[Murmur] another day:", store[work.id]?.open?.text ?? "nothing")
        if let q = store[work.id]?.open { store.skip(q.id, of: work.id); check("ignored twice: never again", store[work.id]?.isWhole == true) }

        // Taken back.
        if let a = store[cat.id]?.questions[0].answer, let r = app.recording(a) { app.delete(r); check("answer deleted: the question is open, the fact gone", store[cat.id]?.questions[0].isOpen == true && store[cat.id]?.questions[0].fact == nil) }
        UserDefaults.standard.set(false, forKey: Prefs.followUps); check("switched off: nothing is asked", app.openQuestions.isEmpty); UserDefaults.standard.removeObject(forKey: Prefs.followUps)
        app.delete(cat); check("recording deleted: forgotten", store[cat.id] == nil)
        ViewBench.shoot(app, FollowUpSheet(), dir + "/end.png", 500, 460)
        print("[Murmur] finished"); fflush(stdout)
        _exit(0)
    }
}
#endif
