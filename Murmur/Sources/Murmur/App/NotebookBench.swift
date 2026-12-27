#if DEBUG && os(macOS)
import SwiftData
import SwiftUI

/// `Murmur -MurmurNotebooks <folder>`: where recordings are offered a place, then a memory all the way to a chapter with
/// the real model of this copy: written, asked about, answered, written again. Only in a copy with a home of its own.
@MainActor
enum NotebookBench {
    static let stories = [
        ("Дедушкина лодка", "Ну вот, я помню, мне было лет семь, и мы с дедушкой Колей поехали на озеро. Ээ, у него была старая зелёная лодка, она всё время протекала. Короче говоря, мы заплыли на середину, и лодка начала тонуть. Я очень испугался, а дедушка засмеялся и сказал, греби, капитан. И мы гребли, гребли, и доплыли до берега мокрые. А потом бабушка ругалась и сушила нас у печки. До сих пор помню, как пахло от этой печки."),
        ("Переезд в Казань", "Это был девяносто второй год. Мы тогда с мужем переехали в Казань, денег не было совсем. Жили в общежитии, одна комната, маленький сын спал в чемодане, представляете, мы просто крышку сняли. Я устроилась на завод, в лабораторию, и вот там познакомилась с Тамарой, она мне отдала свою зимнюю куртку. Просто так отдала. Я тогда плакала весь вечер."),
        ("Экзамен", "Когда я учился в институте, в восемьдесят седьмом году, я завалил экзамен по физике. Профессор Левин поставил мне двойку и сказал, что физика не для меня. Я вышел и три часа ходил под дождём. Потом сел и за месяц выучил весь учебник. На пересдаче он поставил пять и пожал руку."),
    ]

    /// The real window with its tabs, page after page: pushes have crashed there before where a lone view was fine.
    /// Needs a home that a full run has filled.
    private static func tour(_ app: AppModel, _ dir: String) async {
        for step in ["shelf", "notebook", "chapter", "library", "notebooks"] {
            if step != "shelf" { app.debugTab = step }
            try? await Task.sleep(for: .seconds(1.5))
            guard let v = NSApp.windows.first(where: { $0.isVisible && $0.frame.height > 300 })?.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { print("[Murmur] FAIL no window"); continue }
            v.cacheDisplay(in: v.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(filePath: dir + "/tour-\(step).png"))
        }
        print("[Murmur] finished"); fflush(stdout)
        _exit(0)
    }

    /// What the language model wants drawn, how drawings turn into squares, when a cover is due. The drawing itself only
    /// where this copy has the drawing model.
    private static func covers(_ app: AppModel, _ dir: String, _ add: (String, String, [String]) -> Recording, _ check: (String, Bool) -> Void) async {
        let store = NotebookStore.shared
        let shelves: [(String, Bool, [(String, String)])] = [
            ("Ремонт дачи", false, [("Крыша", "Течёт крыша, нужен кровельщик и новая черепица.")]), ("Книга о жизни", true, stories),
            ("Рецепты", false, [("Борщ", "Свёкла, капуста, варить два часа."), ("Паста", "Паста с грибами на ужин.")]), ("Стамбул", false, [("Билеты", "Нашли билеты и отель на май, летим вдвоём.")]),
            ("Барсик", false, [("Прививка", "Кота надо отвезти к ветеринару.")]), ("Дзюдо", false, [("Пояс", "Сдал на жёлтый пояс, тренер доволен.")]),
            ("Пчёлы", false, [("Ульи", "Проверил три улья, мёда мало.")]), ("Гитара", false, []), ("Молитвы", false, [("Служба", "Сходили в храм на службу.")]),
        ]
        for (name, life, notes) in shelves {
            let n = store.create(name, isLife: life)
            for (t, x) in notes { store.put(add(t, x, []).id, into: n.id) }
        }
        check("all of them are due", store.notebooks.allSatisfy(NotebookCover.isDue))
        app.dressNotebooks()
        if !app.canDrawCovers { check("without the model nothing is downloaded unasked", !app.processing.isBusy && app.models.downloads.isEmpty) }
        func wait() async { while app.processing.isBusy { try? await Task.sleep(for: .milliseconds(100)) } }
        await wait()

        // Emoji on white stand in for drawings.
        func emoji(_ e: String) -> CGImage {
            let c = CGContext(data: nil, width: 496, height: 496, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            c.setFillColor(gray: 0.97, alpha: 1); c.fill(.init(x: 0, y: 0, width: 496, height: 496))
            NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
            (e as NSString).draw(at: .init(x: 110, y: 90), withAttributes: [.font: NSFont.systemFont(ofSize: 240)])
            return c.makeImage()!
        }
        if app.canDrawCovers {
            for n in store.notebooks { print("[Murmur] drew", n.name, "→", n.cover?.subject ?? "nothing", app.processing.pictureErrors[n.id] ?? "") }
            check("every notebook has a drawing", store.notebooks.allSatisfy { $0.cover?.drawn != nil })
            let n = store.notebooks[0], old = n.cover?.subject
            app.processing.drawCover(n.id, .another); await wait(); check("another idea: \(old ?? "") → \(store[n.id]?.cover?.subject ?? "")", store[n.id]?.cover?.subject != old)
            app.processing.drawCover(n.id, .words("старый маяк у моря")); await wait(); check("as asked: \(store[n.id]?.cover?.subject ?? "")", store[n.id]?.cover?.subject?.contains("lighthouse") == true)
        } else if let engine = try? await app.processing.languageEngineForPrompt() {
            for n in store.notebooks.reversed() {
                let notes = n.entries.compactMap { app.recording($0.recording) }.map { (title: $0.title, text: $0.transcript?.plainText ?? "") }
                let a = (try? await CoverWriter.thing(for: n.name, notes: notes, engine: engine)) ?? "-", b = (try? await CoverWriter.thing(for: n.name, notes: notes, not: [a], engine: engine)) ?? "-"
                check("\(n.name) → \(a) → \(b)", a != "-" && b != "-" && a != b)
            }
            for w in ["старый маяк у моря", "кот в очках", "робот поливает цветы", "red bicycle"] { print("[Murmur] wish:", w, "→", (try? await CoverWriter.translated(w, engine: engine)) ?? "-") }
        }
        for (n, e) in zip(store.notebooks.reversed(), ["🏠", "📖", "🍲", "🕌", "🐈", "🥋", "🐝", "🎸", "⛪️"]) where n.cover?.drawn == nil {
            var c = NotebookCover(subject: "test", seed: NotebookCover.seed(n.id), drawn: NotebookCover.squares(of: emoji(e))); c.name = n.name; c.count = n.entries.count
            check("\(e) in squares", c.drawn?.count == NotebookCover.side && c.drawn!.allSatisfy { $0.count == NotebookCover.side }); store.setCover(c, for: n.id)
        }
        let blank = CGContext(data: nil, width: 200, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        blank.setFillColor(gray: 0.9, alpha: 1); blank.fill(.init(x: 0, y: 0, width: 200, height: 200))
        check("an empty sheet is no cover", NotebookCover.squares(of: blank.makeImage()!) == nil)

        let a = store.notebooks.first { $0.name == "Стамбул" }!
        check("drawn: not due", !NotebookCover.isDue(store[a.id]!))
        store.put(add("Обмен денег", "Поменять деньги.", []).id, into: a.id); check("one more recording: still not", !NotebookCover.isDue(store[a.id]!))
        store.put(add("Музеи", "Айя-София и дворец.", []).id, into: a.id); check("three times as many: due", NotebookCover.isDue(store[a.id]!))
        store.rename(a.id, to: "Турция"); check("another name: due", NotebookCover.isDue(store[a.id]!))
        var mine = store[a.id]!.cover!; mine.isChosen = true; store.setCover(mine, for: a.id); check("chosen: never", !NotebookCover.isDue(store[a.id]!))
        let coarse = Array(repeating: String(repeating: "#", count: 24), count: 24)
        var small = NotebookCover(subject: "test", seed: 1, drawn: coarse); small.name = "Стамбул"; small.count = 1
        var before = store[a.id]!; before.name = "Стамбул"; before.entries = Array(before.entries.prefix(1)); before.cover = small; check("in larger squares: due", NotebookCover.isDue(before))
        small.isChosen = true; before.cover = small; check("the same, chosen: stays, in the middle", !NotebookCover.isDue(before) && small.lines.count == NotebookCover.side && small.lines[4][4] == "#" && small.lines[3][3] == ".")
        func old(_ cover: String) -> Notebook? { try? JSONDecoder().decode(Notebook.self, from: Data(#"{"id":"\#(UUID().uuidString)","name":"Старый","isLife":false,"created":0,"entries":[]\#(cover)}"#.utf8)) }
        check("saved before covers: opens, due", old("").map(NotebookCover.isDue) == true)
        check("with a picture from the set: opens, due", old(#","cover":{"motif":"star","seed":5,"isChosen":true}"#).map(NotebookCover.isDue) == true)
        check("kept on disk whole", (try? JSONDecoder().decode(NotebookCover.self, from: JSONEncoder().encode(mine))) == mine)

        store.create("Новый", isLife: false)
        try? app.context.save()
        ViewBench.shoot(app, NotebooksView(), dir + "/cards.png", 780, 1400)
        ViewBench.shoot(app, NotebooksView(), dir + "/phone.png", 390, 1400)
        ViewBench.shoot(app, NotebookSettings(ref: .init(id: a.id)), dir + "/settings.png", 520, 760)
        var painted: [String]?
        let w = ViewBench.window(app, CoverEditor(lines: store[a.id]!.face.lines) { painted = $0 }.frame(width: 440, height: 580)), cell = 392.0 / Double(NotebookCover.side)
        try? await Task.sleep(for: .seconds(1))
        await ViewBench.click(w, 170 + 24 + cell / 2, 460 + 24 + 57 + cell / 2)
        await ViewBench.click(w, 170 + 24 + 80, 460 + 24 + 57 + 392 + 22 + 20)
        await ViewBench.click(w, 170 + 24 + cell * 1.5, 460 + 24 + 57 + cell / 2)
        try? await Task.sleep(for: .seconds(0.5)); ViewBench.save(w, dir + "/painted.png")
        await ViewBench.click(w, 170 + 440 - 24 - 40, 460 + 24 + 17)
        try? await Task.sleep(for: .seconds(0.5)); w.close()
        check("painted and saved", painted?.first?.hasPrefix("#+") == true)
        let cover = store[a.id]!.face, stars = (0..<24).map { _ in UUID() }, t = Date()
        for i in 0..<100 { _ = cover.frame(stars: stars, time: Double(i)) }
        print("[Murmur] one frame:", Int(Date().timeIntervalSince(t) * 10_000), "µs")
        print("[Murmur] finished"); fflush(stdout)
        _exit(0)
    }

    private struct Shelf: View {
        var id: UUID
        var body: some View {
            if let n = NotebookStore.shared[id] { HStack(spacing: 20) { NotebookFace(notebook: n).frame(width: 250); NotebookCard(notebook: n).frame(width: 190) } }
        }
    }

    /// `-MurmurForge YES`: a cover and a picture are made in front of the camera, a frame every third of a second.
    private static func forge(_ app: AppModel, _ dir: String, _ add: (String, String, [String]) -> Recording, _ check: (String, Bool) -> Void) async {
        let store = NotebookStore.shared
        let rec = add("Кот и ветеринар", "Договорились с Леной, что в субботу везём кота к ветеринару, надо купить переноску. Лена поведёт машину, а я подержу кота.", [])
        let n = store.create("Гитара", isLife: false)
        rec.waveform = (0..<120).map { k in let t = Double(k) / 120; return Float(max(0.02, abs(sin(t * 23) * sin(t * 7 + 0.6)) * (0.55 + 0.45 * sin(t * 71)))) }
        let w = ViewBench.window(app, VStack(spacing: 20) {
            Shelf(id: n.id)
            PictureSection(recording: rec)
            PlayerBar(recording: rec, tint: Theme.ink)
            WaveformBars(samples: rec.waveform, progress: 0.55, isPlaying: true).frame(width: 260, height: 38)
            LiveWaveform(levels: rec.waveform, active: true).frame(height: 120)
        }.padding(20).frame(width: 640, height: 900).environment(\.scenePhase, .active))
        var i = 0
        func film(_ name: String, _ seconds: Double, while on: () -> Bool = { true }) async {
            let end = Date().addingTimeInterval(seconds)
            while Date() < end, on() { ViewBench.save(w, dir + "/\(name)-\(String(format: "%03d", i)).png"); i += 1; try? await Task.sleep(for: .milliseconds(300)) }
        }
        await film("a-idle", 1.5)
        if app.canDrawCovers {
            app.processing.enqueue(rec, .picture(.squares, newScene: true)); await film("b-picture", 180) { app.processing.isBusy }
            await film("c-made", 1.5)
            check("the picture has its squares: \(rec.picture?.scene ?? app.processing.pictureErrors[rec.id] ?? "")", rec.picture?.squares?.count == SquareArt.down && rec.picture!.squares!.allSatisfy { $0.count == SquareArt.across } && FileManager.default.fileExists(atPath: rec.pictureURL.path))
            check("the sketch is gone", app.processing.sketches.isEmpty)
            app.processing.drawCover(n.id, .content); await film("d-cover", 120) { app.processing.isBusy }
            await film("e-made", 1.5)
            check("the cover is drawn", store[n.id]?.cover?.drawn?.count == NotebookCover.side && app.processing.sketches.isEmpty)
            app.processing.enqueue(rec, .picture(.cartoon, newScene: false)); while app.processing.isBusy { try? await Task.sleep(for: .milliseconds(100)) }
            check("another style is a file", rec.picture?.style == .cartoon && rec.picture?.squares == nil); await film("f-cartoon", 1.5)
        } else {
            app.processing.enqueue(rec, .picture(.squares, newScene: true)); await film("b-start", 0.6)
        }
        let old = try? JSONDecoder().decode(Picture.self, from: Data(#"{"scene":"a cat","style":"pixel","seed":1,"modelName":"m","createdAt":0}"#.utf8))
        check("pictures made before open", old?.style == .pixel && old?.squares == nil)
        let t = Date(); for k in 0..<20 { _ = PixelForge.clay(SquareArt.across, SquareArt.down, Double(k)) }
        print("[Murmur] one frame of clay:", Int(Date().timeIntervalSince(t) * 50_000), "µs")
        print("[Murmur] finished"); fflush(stdout)
        _exit(0)
    }

    /// `-MurmurPlaces YES`: which notebook the model offers for a recording, in both languages, and what the pages make of it.
    private static func places(_ app: AppModel, _ dir: String, _ add: (String, String, [String]) -> Recording, _ check: (String, Bool) -> Void) async {
        guard let engine = try? await app.processing.languageEngineForPrompt() else { check("a model", false); _exit(1) }
        typealias Case = (title: String, text: String, tags: [String], want: String)
        let russian: ([(String, [(String, String)])], [Case]) = ([
            ("Ремонт", [("Плитка для ванной", "Выбрали серую плитку."), ("Смета на кухню", "Марина прислала смету.")]), ("Работа", [("Созвон с Олегом", "Обсудили релиз."), ("Отчёт за квартал", "Сдать отчёт в пятницу.")]),
            ("Дети", [("Собрание в школе", "Классная просила сдать деньги на экскурсию.")]), ("Подкаст", [("Идея выпуска про привычки", "Позвать психолога в гости.")])], [
            ("Стоматолог и дела", "Завтра забрать лекарство по рецепту. Позвонить доктору Павлову насчёт приёма в понедельник. Обещал Марине вернуть книгу.", ["дом", "планы"], ""),
            ("Обои в спальне", "Обои в спальне надо переклеить, старые отходят, посмотреть бежевые.", ["дом"], "Ремонт"),
            ("Перенос релиза", "На совещании начальник перенёс релиз на неделю, тестировщики не успевают.", ["планы"], "Работа"),
            ("Билеты в Стамбул", "Летим в Стамбул в мае, нашёл дешёвые билеты и отель у моря.", ["отпуск"], ""),
            ("Пётр и математика", "Петя опять получил двойку по математике, надо найти репетитора и поговорить с учительницей.", ["учёба"], "Дети"),
            ("Гость на интервью", "Записать разговор с нейробиологом про сон, спросить, почему мы забываем сны. Выпуск минут на сорок.", ["идеи"], "Подкаст"),
            ("Странный сон", "Приснился кот, который летал над городом и разговаривал голосом бабушки.", ["сон"], ""),
            ("Электрик", "Электрик придёт в среду менять проводку и ставить розетки в коридоре.", ["дом", "планы"], "Ремонт"),
            // Added after the prompt was settled.
            ("Прививка", "Записать Машу на прививку в садик, взять карту.", ["здоровье"], "Дети"), ("Оливье", "Рецепт: картошка, горошек, колбаса, огурцы и майонез.", ["еда"], ""), ("Повышение", "Попросить у директора повышение и подготовить список того, что сделал за год.", ["планы"], "Работа"),
            ("Микрофон", "Купить новый микрофон, на прошлом выпуске голос гудел.", ["покупки"], "Подкаст"), ("Тренировка", "Пробежал пять километров, колено не болело.", ["спорт"], ""), ("Ламинат", "Ламинат привезут в субботу, договориться с грузчиками.", ["дом"], "Ремонт")])
        let english: ([(String, [(String, String)])], [Case]) = ([
            ("Renovation", [("Kitchen estimate", "Marina sent the estimate."), ("Bathroom tiles", "We picked grey tiles.")]), ("Work", [("Call with Oliver", "Talked about the release.")]), ("Kids", [("Parents' evening", "Money for the trip.")]), ("Podcast", [("Episode about habits", "Invite a psychologist.")])], [
            ("Dentist and errands", "Pick up the prescription tomorrow. Call Dr. Patel about the appointment on Monday. I promised Marina I'd bring her book back.", ["home", "plans"], ""),
            ("Bedroom wallpaper", "The wallpaper in the bedroom is coming off, look for a beige one.", ["home"], "Renovation"),
            ("Release moved", "In the meeting my boss moved the release by a week, the testers are behind.", ["plans"], "Work"),
            ("Tickets to Istanbul", "We fly to Istanbul in May, I found cheap tickets and a hotel by the sea.", ["vacation"], ""),
            ("Peter and maths", "Pete failed maths again, find a tutor and talk to the teacher.", ["school"], "Kids"),
            ("Guest for an interview", "Record a talk with a neuroscientist about sleep, ask why we forget our dreams. About forty minutes.", ["ideas"], "Podcast"),
            ("Strange dream", "I dreamt of a cat that flew over the city and spoke with my grandmother's voice.", ["dream"], ""),
            ("Electrician", "The electrician comes on Wednesday to change the wiring and put sockets in the hall.", ["home", "plans"], "Renovation"),
            ("Vaccination", "Sign Mia up for her shots at kindergarten and bring the card.", ["health"], "Kids"), ("Potato salad", "Recipe: potatoes, peas, eggs, pickles and mayo.", ["food"], ""), ("A raise", "Ask the director for a raise and list what I did this year.", ["plans"], "Work"),
            ("Microphone", "Buy a new microphone, my voice hummed in the last episode.", ["shopping"], "Podcast"), ("Training", "Ran five kilometres and the knee didn't hurt.", ["sport"], ""), ("Flooring", "The laminate comes on Saturday, arrange for someone to carry it.", ["home"], "Renovation")])
        for (ru, (shelves, cases)) in [(true, russian), (false, english)] {
            var pages: [UUID: NotebookAdvisor.Page] = [:], right = 0, near = 0
            let books = shelves.map { name, notes in
                Notebook(name: name, entries: notes.map { t, x in let id = UUID(); pages[id] = .init(id: id, title: t, text: x, tags: ru ? ["дом", "планы"] : ["home", "plans"], names: []); return .init(recording: id) })
            }
            for c in cases {
                let page = NotebookAdvisor.Page(id: UUID(), title: c.title, text: c.text, tags: c.tags, names: []), clock = Date()
                do {
                    let g = try await NotebookAdvisor.ask(page, notebooks: books, pages: pages, russian: ru, engine: engine)
                    let got = if case .existing(let id, _)? = NotebookAdvisor.advise(page, notebooks: books, pages: pages, guess: g) { books.first { $0.id == id }!.name } else { "" }
                    let shown = NotebookAdvisor.offers(page, notebooks: books, pages: pages, guess: g).map { a in switch a { case .existing(let id, _): "[\(books.first { $0.id == id }!.name)]"; case .new(let n, _): "+\(n)" } }
                    let offered = got == c.want || shown.contains("[\(c.want)]")
                    if got == c.want { right += 1 }
                    if offered { near += 1 }
                    print("[Murmur]", got == c.want ? "  " : "✗ ", c.title, "→", shown.joined(separator: " "), "|", g.topic, "| \(Int(Date().timeIntervalSince(clock) * 1000)) ms", got == c.want ? "" : "(expected \(c.want.isEmpty ? "none" : c.want))")
                } catch { print("[Murmur] ✗ ", c.title, error) }
            }
            check("\(ru ? "Russian" : "English"): first \(right), among the offers \(near) of \(cases.count)", right >= cases.count - 4 && near >= cases.count - 2)
        }
        // The way it goes in the app: recordings from before, then a new notebook.
        let book = NotebookStore.shared.create("Ремонт", isLife: false), tiles = add("Плитка для ванной", "Выбрали серую плитку.", ["дом", "планы"])
        app.put(tiles, into: book.id)
        let dentist = add("Стоматолог и дела", russian.1[0].text, ["дом", "планы"]), wall = add("Обои в спальне", russian.1[1].text, ["дом"])
        try? app.context.save()
        func wait() async { while app.processing.isBusy { try? await Task.sleep(for: .milliseconds(100)) } }
        app.findPlaces(); await wait()
        let all = [tiles, dentist, wall], store = NotebookStore.shared
        check("both were looked at", store.guesses[dentist.id] != nil && store.guesses[wall.id] != nil && store.guesses[tiles.id] == nil)
        for r in [wall, dentist] { print("[Murmur]   ", r.title, store.guesses[r.id].map { "\($0.topic) | \($0.name) | \($0.notebook.flatMap { store[$0]?.name } ?? "none")" } ?? "nil") }
        check("wallpaper goes to the repairs", app.advice(for: wall, among: all) == .existing(book.id, why: ""))
        check("the dentist does not", { if case .existing? = app.advice(for: dentist, among: all) { false } else { true } }())
        app.findPlaces(); check("not looked at twice", !app.processing.isBusy)
        let health = store.create("Здоровье", isLife: false)
        app.findPlaces(); check("looked at again with another notebook", app.processing.isBusy); await wait()
        check("the dentist goes to health", app.advice(for: dentist, among: all) == .existing(health.id, why: ""))
        check("kept on disk", (try? Data(contentsOf: FileStore.root.appending(path: "places.json")))?.isEmpty == false)
        ViewBench.shoot(app, NotebooksView(), dir + "/places-shelf.png", 780, 1200)
        ViewBench.shoot(app, NavigationStack { RecordingDetailView(recording: dentist) }, dir + "/places-page.png", 780, 1100)
        print("[Murmur] finished"); fflush(stdout)
        _exit(0)
    }

    static func runIfAsked(_ app: AppModel) async {
        guard let dir = UserDefaults.standard.string(forKey: "MurmurNotebooks"), ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { return }
        func check(_ what: String, _ ok: Bool) { print("[Murmur]", ok ? "ok  " : "FAIL", what) }
        let store = NotebookStore.shared
        if UserDefaults.standard.bool(forKey: "MurmurTour") { await tour(app, dir) }
        UserDefaults.standard.set(false, forKey: Prefs.autoAnalyze)

        func add(_ title: String, _ text: String, tags: [String] = []) -> Recording {
            let r = Recording(title: title, duration: 0, source: .typed, requestedLanguage: "ru")
            r.transcript = Transcript(engineName: "", modelID: "", language: "ru", segments: [.init(start: 0, end: 0, text: text)])
            r.analysis = RecordingAnalysis(title: title, tldr: "", summary: [], sentiment: .init(score: 0, label: "", emotions: []), importance: 5, people: [], keyMoments: [], actionItems: [], tags: tags, perspectives: [], entitiesStore: [], followUpsStore: [], modelName: "", language: "ru")
            app.context.insert(r)
            return r
        }

        if UserDefaults.standard.bool(forKey: "MurmurAsk") { await FollowUpBench.run(app, dir, check) }
        if UserDefaults.standard.bool(forKey: "MurmurPlaces") { await places(app, dir, { add($0, $1, tags: $2) }, check) }
        if UserDefaults.standard.bool(forKey: "MurmurForge") { await forge(app, dir, { add($0, $1, tags: $2) }, check) }
        if UserDefaults.standard.bool(forKey: "MurmurCovers") { await covers(app, dir, { add($0, $1, tags: $2) }, check) }

        // What is a memory.
        for (t, s) in stories { check("a memory: \(t)", NotebookAdvisor.isMemory(s)) }
        let today = ["Сегодня говорили с Олегом про ремонт, надо завтра заказать плитку и позвонить мастеру.", "Встреча прошла хорошо, обсудили бюджет, Марина сказала, что пришлёт договор в пятницу.",
                     "Помню, что надо купить молоко, хлеб и позвонить бабушке завтра.", "Идея для приложения: сделать так, чтобы оно само раскладывало заметки.", "Вчера ходили в кино, фильм понравился, потом поужинали и поехали домой."]
        for s in today { check("not a memory: \(s.prefix(30))", !NotebookAdvisor.isMemory(s)) }
        for (s, y) in [("это был девяносто второй год", 1992), ("в восемьдесят седьмом году", 1987), ("в 1975 году", 1975), ("в девяностых", 1990), ("в 87 году", 1987), ("мне было лет семь", nil)] as [(String, Int?)] {
            let t = LifeTime.find(s); print("[Murmur] when:", s, "→", t.label, t.year ?? 0); if y != nil { check("year of «\(s)»", t.year == y) }
        }

        // Where it goes.
        let first = add("Плитка для ванной", "Выбирали плитку для ванной, взяли серую.", tags: ["ремонт"])
        check("nothing there yet: a new notebook", app.advice(for: first, among: [first]) == .new("Ремонт", isLife: false))
        app.follow(.new("Ремонт", isLife: false), for: first)
        let repair = store.notebooks[0]
        let second = add("Мастер по полу", "Мастер придёт смотреть полы.", tags: ["ремонт", "пол"])
        if case .existing(let id, let why)? = app.advice(for: second, among: [first, second]) { check("same tag: that notebook (\(why))", id == repair.id) } else { check("same tag", false) }
        let memory = add(stories[0].0, stories[0].1, tags: ["семья"])
        check("a memory: a book about a life", app.advice(for: memory, among: [first, memory]) == .new("Книга о жизни", isLife: true))
        store.leaveAlone(second.id)
        check("left alone: no more offers", app.advice(for: second, among: [first, second]) == nil)

        // A chapter, with the real model.
        func wait(_ r: Recording) async { while app.processing.isBusy { try? await Task.sleep(for: .milliseconds(200)) } }
        let clock = Date()
        app.follow(.new("Книга о жизни", isLife: true), for: memory)
        let book = store.notebooks.first { $0.isLife }!
        await wait(memory)
        func show(_ r: Recording) { guard let c = store.chapter(r.id, in: book.id) else { print("[Murmur] no chapter", app.processing.errors[r.id] ?? ""); return }; print("[Murmur] ---", r.title, "|", c.time, c.year ?? 0, "\n" + c.text + "\n" + c.questions.map { "  ? \($0.aspect.rawValue): \($0.text)" }.joined(separator: "\n")) }
        show(memory); print("[Murmur] seconds:", Int(Date().timeIntervalSince(clock)))
        let others = stories.dropFirst().map { add($0.0, $0.1) }
        for r in others { app.put(r, into: book.id) }
        await wait(memory)
        others.forEach(show)
        guard let c = store.chapter(memory.id, in: book.id), let q = c.openQuestions.first(where: { $0.aspect == .feeling }) else { check("chapter with questions", false); exit(1) }
        check("chapters go by year", store[book.id]!.chapters.first?.recording == others[1].id)

        // An answer finds its way into the chapter.
        app.saveReply("Мне было страшно, что дедушка утонет, сердце колотилось, а когда он засмеялся, мне сразу стало спокойно.", to: .init(recordingID: memory.id, kind: .memory, text: q.text, sourceTitle: memory.title))
        await wait(memory)
        let after = store.chapter(memory.id, in: book.id)!
        show(memory)
        check("the answer is in the text", after.text.lowercased().contains("колотилось"))
        check("the rest stays word for word", c.text.components(separatedBy: "\n\n").allSatisfy(after.text.contains))
        check("its question is closed, others wait", !after.openQuestions.contains { $0.id == q.id } && !after.openQuestions.isEmpty)
        // Skipping the rest and asking for more brings new ones and leaves the text alone.
        store.changeChapter(memory.id, in: book.id) { c in for i in c.questions.indices where c.questions[i].answer == nil { c.questions[i].skipped = true } }
        app.processing.enqueue(memory, .chapter); await wait(memory)
        let more = store.chapter(memory.id, in: book.id)!
        check("more questions, same text", more.text == after.text && !more.openQuestions.isEmpty && Set(more.questions.map(\.text)).count == more.questions.count)
        print("[Murmur]", more.openQuestions.map { "  ? " + $0.text }.joined(separator: "\n"))
        // A text corrected by hand is never rewritten.
        store.changeChapter(memory.id, in: book.id) { $0.text = "Моя правка."; $0.isEdited = true }
        if let q = more.openQuestions.first { app.saveReply("Озеро было тёмное и тихое.", to: .init(recordingID: memory.id, kind: .memory, text: q.text, sourceTitle: memory.title)); await wait(memory) }
        let edited = store.chapter(memory.id, in: book.id)!.text
        check("a hand-made text stays, the answer comes below", edited.hasPrefix("Моя правка.") && edited.contains("тихое"))
        store.changeChapter(memory.id, in: book.id) { $0.text = after.text; $0.isEdited = false }

        // Short answers.
        if let engine = try? await app.processing.languageEngineForPrompt() {
            for (q, a) in [("Что вы почувствовали, когда лодка начала тонуть?", "страх, конечно"), ("Кто был рядом и что говорил, когда вы пересдали экзамен?", "да никого, один был"), ("Когда это было? Сколько вам тогда было лет?", "восемьдесят первый, мне семь"), ("Что вы видели и слышали вокруг, когда Тамара отдала вам куртку?", "Шёл снег, гудел завод, у неё были красные руки, и она всё время смеялась.")] {
                print("[Murmur] answer:", a, "→", await ChapterWriter.statement(.init(question: q, text: a), female: nil, engine: engine))
            }
        }

        // By meaning, where no word is shared.
        for n in ["Здоровье", "Путешествия", "Работа"] { store.create(n, isLife: false) }
        let all = (try? app.context.fetch(FetchDescriptor<Recording>())) ?? []
        if let engine = try? await app.processing.languageEngineForPrompt() {
            let pages = Dictionary(uniqueKeysWithValues: all.map { ($0.id, NotebookAdvisor.Page($0)) })
            for (text, want) in [("Врач сказал пить таблетки от давления и меньше соли", "Здоровье"), ("Летим в Стамбул в мае, нашёл дешёвые билеты и отель", "Путешествия"), ("На совещании начальник перенёс релиз на неделю", "Работа"), ("Обои в спальне надо переклеить, старые отходят", "Ремонт"), ("Приснился странный сон про летающего кота", "")] {
                let id = try? await NotebookAdvisor.ask(.init(id: UUID(), title: String(text.prefix(30)), text: text, tags: [], names: []), notebooks: store.notebooks, pages: pages, russian: true, engine: engine).notebook
                let got = id.flatMap { store[$0]?.name } ?? ""
                print("[Murmur] guess:", text.prefix(40), "→", got.isEmpty ? "none" : got, got == want ? "" : "(expected \(want.isEmpty ? "none" : want))")
            }
        }

        _ = add("Билеты в Стамбул", "Летим в Стамбул в мае.", tags: ["отпуск"])
        try? app.context.save()
        ViewBench.shoot(app, NotebooksView(), dir + "/shelf.png", 780, 1200)
        ViewBench.shoot(app, NavigationStack { NotebookView(ref: .init(id: book.id)) }, dir + "/book.png", 780, 1400)
        ViewBench.shoot(app, NavigationStack { ChapterView(ref: .init(notebook: book.id, recording: memory.id)) }, dir + "/chapter.png", 780, 1200)
        ViewBench.shoot(app, NavigationStack { RecordingDetailView(recording: all.first { $0.id == second.id }!) }, dir + "/alone.png", 780, 900)
        let loose = add("Обои", "Обои в спальне надо переклеить.", tags: ["ремонт"])
        ViewBench.shoot(app, NavigationStack { RecordingDetailView(recording: loose) }, dir + "/detail.png", 780, 900)
        try? NotebookExporter.markdown(store[book.id]!, all).write(toFile: dir + "/book.md", atomically: true, encoding: .utf8)
        app.delete(memory)
        check("a deleted recording leaves the book", store[book.id]!.entries.count == 2)
        let reread = try? JSONSerialization.jsonObject(with: Data(contentsOf: FileStore.root.appending(path: "notebooks.json")))
        check("kept on disk", (reread as? [String: Any])?["notebooks"] != nil)
        // The model is still in memory, and llama.cpp does not like to be left like that.
        print("[Murmur] finished"); fflush(stdout)
        _exit(0)
    }
}
#endif
