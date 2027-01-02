import Foundation
import Observation
import SwiftData
import SwiftUI

/// App-wide services and library actions.
@MainActor
@Observable
final class AppModel {
    let models = ModelManager()
    let processing: ProcessingCenter
    let player = AudioPlayer()
    let recorder = AudioRecorder()
    let reminders = Reminders()
    let container: ModelContainer
    /// The library could not be opened: nothing may be written until the user decides, see `RescueView`.
    private(set) var libraryError: String?

    var showRecorder = false {
        didSet {
            guard showRecorder, !oldValue else { return }
            // Or the microphone would hear what is playing.
            player.pause()
            PixelStage.shared.show(.microphone)
        }
    }
    var showImporter = false
    var selectedRecordingID: UUID?
    /// Opened from the mini player or a widget.
    var openedRecording: Opened?
    /// Recordings whose pages are on the screen, the one in front last. They have a player of their own.
    var shownRecordings: [UUID] = []
    #if os(iOS)
    /// What the widgets were given last.
    @ObservationIgnored var widgetSnapshot = WidgetSnapshot.load()
    #endif
    var toast: String?
    /// Files being copied and converted right now.
    private(set) var importing = 0
    @ObservationIgnored private var draining = false
    /// Name, tag or emotion being corrected.
    var correcting: CorrectionTarget?
    /// Who talks to whom and who mentions whom, rebuilt when recordings change (see `GraphKeeper`).
    private(set) var graph = PeopleGraph()
    /// Names of the whole library put in order (see `EntityBoard`).
    private(set) var board = EntityBoard()
    @ObservationIgnored private var boardTask: Task<Void, Never>?
    /// What has been read for the board, also by a pass that was cut short.
    @ObservationIgnored private var boardParts: [UUID: EntityBoard.Part] = [:]
    @ObservationIgnored private var graphTask: Task<Void, Never>?
    /// Goes up whenever the graph is made anew.
    @ObservationIgnored private var graphEdition = 0
    /// Old recordings are being read again for their names, see `rereadEntities`.
    @ObservationIgnored private var rereading = false
    @ObservationIgnored private var rereads = 0
    private(set) var questions: [GraphQuestion] = []
    /// Without the cap: for those who agreed to answer thirty at once.
    private(set) var moreQuestions: [GraphQuestion] = []
    var showQuiz = false
    var showFollowUps = false
    /// What will be downloaded, asked before the first time.
    var showWelcome = false
    @ObservationIgnored private var graphSources: [UUID: (key: Int, source: GraphSource)] = [:]
    var showProfile = false
    /// The one question the profile is opened for.
    var profileStep: ProfileView.Step?
    /// Recordings whose voices are being told apart at the wish of the user, 0…1.
    var splitting: [UUID: Double] = [:]
    /// The recording whose voice is being asked about.
    var askingSpeaker: Recording?
    /// Recordings with a voice nobody has named, one for each voice.
    var unknownVoices: Set<UUID> = []
    /// A single file just taken in: if its voice is new, the question comes by itself.
    @ObservationIgnored var justImported: UUID?
    /// The task or follow-up the user is answering right now.
    var replying: ReplyTarget?
    /// Set while the recorder is open to answer an item by voice.
    var voiceReply: ReplyTarget?
    #if DEBUG
    var lastImportedID: UUID?
    var debugTab: String?
    #endif
    var tab = AppTab.library
    /// Asked for from anywhere; the tab takes it up once it is there.
    var wantsNote: NewNote?
    var wantsSearch = false
    /// What the first tab shows.
    var feed = FeedSection.all
    /// The buttons of the plus are out.
    var creating = false

    init() {
        Prefs.registerDefaults()
        let schema = Schema([Recording.self])
        let config = ModelConfiguration(schema: schema, url: FileStore.root.appending(path: "Library.store"))
        var opened: ModelContainer?, trouble: String?
        do {
            let c = try ModelContainer(for: schema, configurations: config)
            // Opens lazily: a broken file shows itself only when it is read.
            _ = try c.mainContext.fetchCount(FetchDescriptor<Recording>())
            opened = c
        } catch {
            print("[Murmur] library does not open:", error)
            trouble = error.localizedDescription
        }
        container = opened ?? (try! ModelContainer(for: schema, configurations: ModelConfiguration(isStoredInMemoryOnly: true)))
        libraryError = trouble
        processing = ProcessingCenter(models: models)
        processing.context = container.mainContext
        processing.onNeedsConsent = { [weak self] in self?.showWelcome = true }
        // Those who already use Murmeow have downloaded what they wanted.
        if UserDefaults.standard.object(forKey: Prefs.downloadsAgreed) == nil,
           !models.installed.isEmpty || !models.partials.isEmpty || ((try? container.mainContext.fetchCount(FetchDescriptor<Recording>())) ?? 0) > 0 {
            UserDefaults.standard.set(true, forKey: Prefs.downloadsAgreed)
        }
        processing.onStart = { [weak self] in await self?.listen(to: $0) }
        processing.onVoices = { [weak self] in await self?.tellApart($0, $1) ?? $1 }
        processing.onText = { [weak self] in self?.findPromises(in: $0) }
        processing.onDone = { [weak self] in self?.settled($0); self?.syncFolder() }
        for s in FolderSync.all { s.onTouch = { [weak self] in self?.syncFolder() } }
        if !FileStore.isTesting { watchPlaces() }
        reminders.start(self)
        connectPlayer()
    }

    var context: ModelContext { container.mainContext }

    // MARK: Create

    /// Takes a finished microphone recording into the library and kicks off processing.
    func saveRecording(_ draft: Draft) {
        importing += 1
        Task {
            defer { importing -= 1 }
            do { try await keep(draft) } catch {
                print("[Murmur] recording not kept:", error)
                toast = loc("Не удалось сохранить запись. Звук цел, попробую снова при следующем запуске")
            }
        }
    }

    /// The draft goes only when the library has the recording for certain. Safe to repeat: the recording has the id of its draft.
    private func keep(_ draft: Draft, found: Bool = false) async throws {
        guard recording(draft.id) == nil else { draft.delete(); return }
        let url = FileStore.audioURL(for: draft.id)
        let duration = try await Draft.pack(Draft.audio(draft.id), to: url)
        let date = draft.ended ?? draft.started
        let waveform = draft.waveform.isEmpty || found ? (try? WaveformExtractor.bars(from: url, count: 96)) ?? draft.waveform : draft.waveform
        let rec = Recording(id: draft.id, title: Recording.defaultTitle(for: date), createdAt: date, duration: duration, source: .recorded,
                            markers: draft.markers, waveform: waveform, requestedLanguage: draft.language)
        context.insert(rec)
        do { try context.save() } catch {
            context.delete(rec)
            throw error
        }
        draft.delete()
        if let target = draft.reply {
            attach(rec, to: target)
        } else if let n = draft.notebook {
            // Told right into a notebook, which stays on the screen.
            NotebookStore.shared.put(rec.id, into: n)
            toast = loc("Записал. Расшифровываю")
        } else if !found {
            selectedRecordingID = rec.id
        }
        if found { toast = loc("Нашёл незаконченную запись и сохранил её") }
        PixelStage.shared.show(.voice)
        try? context.save()
        // An answer about the past first has to become text: it goes to what it is about.
        if [.memory, .question, .context].contains(rec.replyTo?.kind) { processing.enqueue(rec, .transcribe(modelID: nil, language: nil)) } else { processing.autoProcess(rec) }
    }

    /// Recordings the app did not live to finish.
    func recoverDrafts() async {
        for d in Draft.all() where recorder.fileURL != Draft.audio(d.id) {
            let length = Draft.length(Draft.audio(d.id))
            if let length, length < 0.8 { d.delete(); continue }
            do { try await keep(d, found: true) } catch { print("[Murmur] unfinished recording stays where it is:", error) }
        }
    }

    // MARK: Answers

    /// Saves a typed answer as a recording of its own, so it is searched and analysed like any other.
    func saveReply(_ text: String, to target: ReplyTarget) {
        let rec = Recording(title: "", duration: 0, source: .typed, requestedLanguage: "ru")
        let language = text.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } ? "ru" : "en"
        rec.requestedLanguage = language
        rec.transcript = Transcript(engineName: loc("Текст"), modelID: "typed", language: language,
                                    segments: [TranscriptSegment(start: 0, end: 0, text: text)])
        context.insert(rec)
        attach(rec, to: target)
        if target.kind == .memory { settled(rec); return }
        findPromises(in: rec)
        if target.kind == .question || target.kind == .context { settled(rec); return }
        if UserDefaults.standard.bool(forKey: Prefs.autoAnalyze) { processing.enqueue(rec, .analyze) } else { settled(rec) }
    }

    private func attach(_ rec: Recording, to target: ReplyTarget) {
        rec.replyTo = target
        rec.title = loc("Ответ: \(QuestionTranslations.shared.shown(target.text))")
        if let source = recording(target.recordingID) {
            if target.kind == .context {
                rec.title = loc("Контекст: \(source.shownTitle)")
                PixelStage.shared.show(.heart)
                toast = loc("Добавлю к записи")
                return
            }
            if target.kind == .question {
                FollowUpStore.shared.answer(source.id, target.text, with: rec.id)
                PixelStage.shared.show(.heart)
                toast = loc("Добавлю к записи")
                return
            }
            source.updateState(target.kind, target.text) { $0.done = true; $0.replyID = rec.id }
            if target.kind == .memory { keepAnswer(rec, to: target); return }
            FeedbackLog.log(target.kind, target.text, .answered, recording: source)
        }
        toast = loc("Ответ сохранён")
    }

    // MARK: Promises

    /// Everyone known by name, most frequent first.
    var people: [String] {
        let speakers = ((try? context.fetch(FetchDescriptor<Recording>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []).compactMap(\.speaker?.name)
        var seen = Set<String>()
        return (speakers + names(like: .init(field: .entity, name: "", kind: .person))).filter { seen.insert(CorrectionBook.key($0)).inserted }
    }

    func setSpeaker(_ s: Speaker, for rec: Recording) {
        // Agreeing with a guess makes it certain.
        VoiceStore.shared.setGuessed(false, rec.id)
        defer { recogniseVoices() }
        guard s != rec.speaker || rec.speakerRaw == nil else { return }
        if let n = s.name { CorrectionStore.shared.change { $0.welcome(.entity, n) } }
        apply(s, to: rec, working: false)
    }

    /// `working`: the recording is being read right now, and the analysis comes after this.
    func apply(_ s: Speaker, to rec: Recording, working: Bool) {
        rec.speaker = s
        // Everything found so far was about someone else.
        rec.promises = []
        findPromises(in: rec)
        if working { return }
        // The analysis took "я" for the user and turned the tasks around.
        var started = rec.analysis != nil
        if case .analyzing = processing.stage(for: rec.id) { started = true }
        if s.name != nil, started { processing.enqueue(rec, .analyze) } else if processing.stage(for: rec.id) == nil { reminders.look(in: rec) }
    }

    /// Reads the transcript again. What the user has already judged or closed stays as it is.
    func findPromises(in rec: Recording) {
        guard let t = rec.transcript, let speaker = rec.speaker else { return }
        take(PromiseFinder.find(in: t, speaker: speaker, said: rec.createdAt, people: people, strict: TasteStore.shared.taste.fewerPromises), in: rec)
        try? context.save()
    }

    private func take(_ found: [Promise], in rec: Recording) {
        let judged = rec.promises.filter { rec.state($0) != ItemState() }
        let quotes = Set(judged.map { CorrectionBook.key($0.quote) })
        let found = found.filter { !quotes.contains(CorrectionBook.key($0.quote)) }.map { p in
            var p = p
            if !p.person.isEmpty { p.person = CorrectionStore.shared.book.resolve(.entity, p.person, in: rec.id)?.name ?? "" }
            return p
        }
        rec.promises = (judged + found).sorted { ($0.start ?? 0) < ($1.start ?? 0) }
    }

    /// Recordings made before promises existed. The reading is done away from the screen's thread, a few recordings at a
    /// time; what the user changed meanwhile is left as it is.
    func findMissingPromises() async {
        let all = (try? context.fetch(FetchDescriptor<Recording>(predicate: #Predicate { $0.transcriptData != nil }))) ?? []
        let tidied = UserDefaults.standard.bool(forKey: Prefs.tidiedTasks)
        for some in all.inParts(of: 50) {
            let was = Dictionary(some.filter(\.isHere).compactMap { r in r.analysisData.map { (r.id, $0) } }) { a, _ in a }
            let settled = await Self.settled(was)
            for rec in some where rec.isHere { if let a = settled[rec.id], rec.analysisData == was[rec.id] { rec.analysis = a } }
        }
        let left = all.filter { $0.isHere && ($0.promisesData == nil || !tidied) }
        let people = left.isEmpty ? [] : people, strict = TasteStore.shared.taste.fewerPromises
        for some in left.inParts(of: 16) {
            let texts = some.filter(\.isHere).compactMap { r in r.transcriptData.flatMap { t in r.speaker.map { Told(id: r.id, transcript: t, speaker: $0, said: r.createdAt) } } }
            let found = await Self.promises(in: texts, people, strict)
            let asked = Dictionary(texts.map { ($0.id, $0) }) { a, _ in a }
            for rec in some where rec.isHere {
                if let f = found[rec.id], let t = asked[rec.id], t.transcript == rec.transcriptData, t.speaker == rec.speaker { take(f, in: rec) }
            }
            try? context.save()
        }
        guard !tidied else { return }
        await dropEchoes(in: all)
        UserDefaults.standard.set(true, forKey: Prefs.tidiedTasks)
        try? context.save()
    }

    private struct Told: Sendable { var id: UUID, transcript: Data, speaker: Speaker, said: Date }

    @concurrent nonisolated private static func promises(in texts: [Told], _ people: [String], _ strict: Bool) async -> [UUID: [Promise]] {
        Dictionary(texts.compactMap { t in
            (try? JSONDecoder().decode(Transcript.self, from: t.transcript)).map { (t.id, PromiseFinder.find(in: $0, speaker: t.speaker, said: t.said, people: people, strict: strict)) }
        }) { a, _ in a }
    }

    /// Only those that changed.
    @concurrent nonisolated private static func settled(_ all: [UUID: Data]) async -> [UUID: RecordingAnalysis] {
        all.compactMapValues { d in
            guard let before = try? JSONDecoder().decode(RecordingAnalysis.self, from: d) else { return nil }
            var a = before
            a.settleNames()
            return a == before ? nil : a
        }
    }

    /// Earlier versions copied tasks from one recording into the next. The first one stays where it was said,
    /// and so does everything the user has rated or answered.
    private func dropEchoes(in all: [Recording]) async {
        let here = all.filter(\.isHere), was = Dictionary(here.map { ($0.id, $0.analysisData) }) { a, _ in a }
        let fresh = await Self.withoutEchoes(here.compactMap { r in r.analysisData.map { ($0, r.itemStateData, r.id) } }, seen: FeedbackLog.rejectedTasks())
        for rec in here where rec.isHere { if let a = fresh[rec.id], rec.analysisData == was[rec.id] { rec.analysis = a } }
    }

    @concurrent nonisolated private static func withoutEchoes(_ all: [(analysis: Data, states: Data?, id: UUID)], seen rejected: [String]) async -> [UUID: RecordingAnalysis] {
        let read = all.compactMap { r in
            (try? JSONDecoder().decode(RecordingAnalysis.self, from: r.analysis)).map { a in (r.id, a, r.states.flatMap { try? JSONDecoder().decode([String: ItemState].self, from: $0) } ?? [:]) }
        }
        var seen = rejected.map(TaskReader.Stems.init), out: [UUID: RecordingAnalysis] = [:]
        for (id, before, states) in read.sorted(by: { $0.1.createdAt < $1.1.createdAt }) where before.taskQuotes == nil {
            var a = before
            func echo(_ kind: ItemKind, _ t: String) -> Bool {
                guard (states[ItemState.key(kind, t)] ?? ItemState()) == ItemState() else { return false }
                let s = TaskReader.Stems(t)
                return seen.contains { $0.same(s) }
            }
            a.actionItems.removeAll { echo(.action, $0) }
            a.followUps.removeAll { echo(.followUp, $0) }
            seen += (before.actionItems + before.followUps).map(TaskReader.Stems.init)
            if a != before { out[id] = a }
        }
        return out
    }

    func flip(_ p: Promise, in rec: Recording) {
        var all = rec.promises
        guard let i = all.firstIndex(where: { $0.id == p.id }) else { return }
        all[i].mine.toggle()
        withAnimation(Theme.motion) {
            rec.promises = all
            rec.updateState(p) { $0.rating = 1 }
        }
        FeedbackLog.log(.promise, p.text, .useful, recording: rec, context: all[i].mine ? "flipped to mine" : "flipped to theirs")
        try? context.save()
    }

    // MARK: About the user

    /// Roles the user gave replace the guesses in every recording at once.
    func profileChanged() {
        let p = ProfileStore.shared.profile
        CorrectionStore.shared.change { book in p.people.forEach { book.welcome(.entity, $0.name) } }
        for rec in (try? context.fetch(FetchDescriptor<Recording>())) ?? [] {
            guard var a = rec.analysis else { continue }
            let before = a
            p.apply(to: &a)
            if a != before { rec.analysis = a }
        }
        try? context.save()
    }

    /// What the search looks through.
    func readDigests(_ recordings: [Recording]) {
        let titles = Dictionary(recordings.map { ($0.id, $0.shownTitle) }, uniquingKeysWith: { a, _ in a })
        var added: [UUID: [String]] = [:]
        for r in recordings where r.replyToData != nil {
            if let q = r.replyTo, q.kind == .context, let t = r.transcript?.plainText, !t.isEmpty { added[q.recordingID, default: []].append(t) }
        }
        LibraryDigests.shared.update(recordings.map {
            .init(id: $0.id, title: $0.title, createdAt: $0.createdAt, duration: $0.duration, transcript: $0.transcriptData, analysis: $0.analysisData,
                  states: $0.itemStates, speaker: $0.speaker?.name, promises: $0.openPromises, favorite: $0.isFavorite,
                  added: (FollowUpStore.shared[$0.id]?.facts ?? []) + (added[$0.id] ?? []), parent: $0.replyTo.flatMap { titles[$0.recordingID] },
                  asked: openQuestion(about: $0.id).map { QuestionTranslations.shared.shown($0.text) })
        })
    }

    // MARK: Connections

    /// Away from the screen's thread, and never two at once. What one that was cut short has read is not read again.
    func rebuildGraph(_ recordings: [Recording]) {
        guard mayRebuild(graphTask) else { return }
        let raw = recordings.map(RawRecording.init), before = graphTask
        before?.cancel()
        graphTask = Task {
            await before?.value
            guard !Task.isCancelled else { return }
            let fresh = await Self.cut(raw, graphSources)
            guard !Task.isCancelled else { graphSources.merge(fresh) { $1 }; return }
            graphSources = fresh
            graphEdition += 1
            let edition = graphEdition, sources = orderedSources, answers = GraphStore.shared.answers, roles = settledRoles, voices = unknownVoices
            let made = await Self.connect(sources, answers, roles, voices)
            guard !Task.isCancelled else { return }
            // Something was answered meanwhile: what was made does not know of it.
            if edition == graphEdition { (graph, questions, moreQuestions) = made } else { refreshGraph() }
        }
    }

    /// For the benches: everything asked for so far has been worked out.
    func graphReady() async { await graphTask?.value }

    /// Cutting transcripts into sentences is the slow part: only for what has changed.
    @concurrent nonisolated private static func cut(_ raw: [RawRecording], _ old: [UUID: (key: Int, source: GraphSource)]) async -> [UUID: (key: Int, source: GraphSource)] {
        var out: [UUID: (key: Int, source: GraphSource)] = [:]
        for r in raw {
            if Task.isCancelled { break }
            out[r.id] = old[r.id].flatMap { $0.key == r.key ? $0 : nil } ?? (r.key, r.graphSource)
        }
        return out
    }

    private typealias Connected = (PeopleGraph, [GraphQuestion], [GraphQuestion])

    @concurrent nonisolated private static func connect(_ sources: [GraphSource], _ answers: [String: GraphAnswer], _ roles: Set<String>, _ voices: Set<UUID>) async -> Connected {
        connected(sources, answers, roles, voices)
    }

    nonisolated private static func connected(_ sources: [GraphSource], _ answers: [String: GraphAnswer], _ roles: Set<String>, _ voices: Set<UUID>) -> Connected {
        let graph = PeopleGraph(sources, answers: answers)
        return (graph, GraphQuestion.all(graph, sources, answers: answers, settledRoles: roles, voices: voices),
                GraphQuestion.all(graph, sources, answers: answers, settledRoles: roles, voices: voices, limit: 30))
    }

    /// Every transcript is read once, later only the changed ones. As with the graph, one at a time.
    func rebuildBoard(_ recordings: [Recording]) {
        guard mayRebuild(boardTask) else { return }
        let raw = recordings.map(RawRecording.init), before = boardTask
        before?.cancel()
        boardTask = Task {
            await before?.value
            guard !Task.isCancelled else { return }
            let fresh = await Self.order(raw, boardParts)
            guard !Task.isCancelled else { boardParts.merge(fresh.parts) { $1 }; return }
            boardParts = fresh.parts
            withAnimation(Theme.motion) { board = fresh }
        }
    }

    @concurrent nonisolated private static func order(_ raw: [RawRecording], _ old: [UUID: EntityBoard.Part]) async -> EntityBoard { EntityBoard(raw.map(\.boardSource), old: old) }

    /// Each name found while the old recordings are read again can be in all the others, so everything would be put in
    /// order again after every few of them. The first time goes on; the rest is one time, at the end.
    private func mayRebuild(_ started: Task<Void, Never>?) -> Bool { !rereading || started == nil }

    private var orderedSources: [GraphSource] { graphSources.values.map(\.source).sorted { $0.date > $1.date } }

    func refreshGraph() {
        graphEdition += 1
        (graph, questions, moreQuestions) = Self.connected(orderedSources, GraphStore.shared.answers, settledRoles, unknownVoices)
    }

    /// A role the user wrote or confirmed is not a guess any more.
    private var settledRoles: Set<String> {
        Set(CorrectionStore.shared.book.items.filter { $0.field == .entity && $0.detail != nil }.compactMap { $0.to.map(CorrectionBook.key) }
            + ProfileStore.shared.profile.people.filter { !$0.role.isEmpty }.map { CorrectionBook.key($0.name) }
            // The user is not one of the people to ask about.
            + [CorrectionBook.key(ProfileStore.shared.profile.name)])
    }

    /// Every answer is remembered; "yes" and "no" also put the library right at once.
    func answer(_ q: GraphQuestion, _ verdict: GraphAnswer.Verdict, correcting ask: Bool = true) {
        GraphStore.shared.save(GraphAnswer(id: q.id, verdict: verdict, question: q.text, quote: q.evidence?.quote, recordingID: q.recordingID))
        withAnimation(Theme.motion) {
            switch (q.kind, verdict) {
            case (.done, .yes):
                if let rec = q.recordingID.flatMap(recording), let p = rec.promises.first(where: { $0.id == q.promiseID }) {
                    rec.updateState(p) { $0.done = true }
                    FeedbackLog.log(.promise, p.text, .done, recording: rec)
                }
            case (.same, .yes):
                let (from, to) = (q.names[0], q.names[1])
                correct(.init(field: .entity, name: from, kind: .person), name: to, kind: .person, detail: "", inText: CorrectionBook.looksMisheard(from, to) && !PersonName.isKnown(from))
            case (.role, .yes), (.role, .no):
                guard let n = graph.node(CorrectionBook.key(q.names[0])) else { break }
                if verdict == .yes {
                    CorrectionStore.shared.change { $0.add(Correction(field: .entity, from: n.name, to: n.name, detail: n.detail)) }
                } else if ask {
                    correcting = .init(field: .entity, name: n.name, kind: .person, detail: n.detail)
                }
            default: break
            }
            refreshGraph()
        }
        try? context.save()
    }

    /// "Кто это для вас?": the answer becomes the person's role everywhere.
    func answerWho(_ q: GraphQuestion, _ role: String) {
        let role = role.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let n = q.names.first, !role.isEmpty else { return }
        GraphStore.shared.save(GraphAnswer(id: q.id, verdict: .yes, question: q.text + " " + role, quote: q.evidence?.quote, recordingID: q.recordingID))
        correct(.init(field: .entity, name: n, kind: .person, detail: graph.node(CorrectionBook.key(n))?.detail ?? ""), name: n, kind: .person, detail: role, inText: false)
        withAnimation(Theme.motion) { refreshGraph() }
    }

    func answerLink(_ l: PeopleGraph.Link, _ verdict: GraphAnswer.Verdict) {
        let text = loc("\(graph.name(l.a)) и \(graph.name(l.b)) связаны?")
        answer(.init(id: "link:" + l.id, kind: .link, text: text, evidence: l.evidence.first, recordingID: l.evidence.first?.recordingID), verdict)
    }

    // MARK: Teaching the entity model

    /// What the user said about a name is true at once, before any training.
    func teach(_ q: EntityQuestion, _ verdict: EntityAnswer.Verdict) {
        EntityLearner.shared.save(EntityAnswer(question: q, verdict: verdict))
        guard let rec = recording(q.recordingID) else { return }
        FeedbackLog.log(.entity, q.name, verdict == .kind(q.kind) ? .useful : .notUseful, recording: rec, context: q.kind.rawValue)
        switch verdict {
        case .kind(let k):
            if var a = rec.analysis {
                if let i = a.entities.firstIndex(where: { EntityFinder.same($0.name, q.name) }) {
                    if a.entities[i].kind != k {
                        CorrectionStore.shared.change { $0.add(Correction(field: .entity, from: a.entities[i].name, to: a.entities[i].name, kind: k)) }
                    }
                    a.entities[i].kind = k
                } else { a.entities.append(.init(kind: k, name: q.name, detail: "")) }
                if a != rec.analysis { rec.analysis = a }
            }
        case .nothing:
            if let e = rec.analysis?.entities.first(where: { EntityFinder.same($0.name, q.name) }) {
                // Only here: "вера" may be a word in one recording and Вера in the next.
                CorrectionStore.shared.change { $0.add(Correction(field: .entity, from: e.name, to: nil, recordingID: rec.id)) }
            }
        case .not, .unsure: return
        }
        applyCorrections(text: false)
    }

    /// Trains on the answers, then reads the old recordings again. Returns how many names were found anew.
    func trainEntities() async -> Int {
        guard await EntityLearner.shared.train() else { return 0 }
        return await rereadEntities()
    }

    /// Recordings made before the model came, or before it learnt something, get the names it finds now.
    /// `goingOn`: those read before the app was closed are left out.
    @discardableResult
    func rereadEntities(goingOn: Bool = false) async -> Int {
        guard let model = EntityModel.shared else { return 0 }
        let learner = EntityLearner.shared
        if !goingOn { learner.startReading() }
        let head = learner.head ?? model.base, confirmed = learner.confirmed, done = learner.readSoFar
        // A second one, after training, knows more: the first stops.
        rereads += 1
        let mine = rereads
        rereading = true
        defer {
            if mine == rereads {
                rereading = false
                let all = (try? context.fetch(FetchDescriptor<Recording>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? []
                rebuildGraph(all)
                rebuildBoard(all)
            }
        }
        var added = 0
        for some in ((try? context.fetch(FetchDescriptor<Recording>())) ?? []).filter({ !done.contains($0.id) }).inParts(of: 16) {
            let ids = some.map(\.id), texts = Dictionary(some.filter { $0.analysisData != nil }.compactMap { r in r.transcriptData.map { (r.id, $0) } }) { a, _ in a }
            let found = await Self.names(in: texts, model, head, confirmed)
            guard mine == rereads else { return added }
            for rec in some where rec.isHere && rec.transcriptData == texts[rec.id] {
                guard let names = found[rec.id], let a = rec.analysis else { continue }
                var b = a
                EntityFinder.complete(&b, with: names)
                b.settleNames()
                CorrectionStore.shared.book.apply(to: &b, recording: rec.id)
                if b != a { added += max(0, b.entities.count - a.entities.count); rec.analysis = b }
            }
            try? context.save()
            learner.markRead(ids)
        }
        learner.markRead()
        return added
    }

    @concurrent nonisolated private static func names(in texts: [UUID: Data], _ model: EntityModel, _ head: EntityModel.Head, _ confirmed: [String: EntityModel.Kind]) async -> [UUID: [(entity: RecordingAnalysis.Entity, sure: Float)]] {
        texts.compactMapValues { d in
            guard let t = try? JSONDecoder().decode(Transcript.self, from: d), AnalysisService.matchesLanguage(t.plainText, code: "ru") else { return nil }
            return EntityFinder.entities(in: t, model: model, head: head, confirmed: confirmed)
        }
    }

    /// Writes the dataset to a file for sharing.
    func exportDataset() -> URL {
        let url = FileStore.tempDir.appending(path: "murmur-dataset.jsonl")
        try? (GraphDataset.lines(graph, orderedSources, answers: GraphStore.shared.answers) + EntityLearner.shared.lines).write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    // MARK: Corrections

    /// Renames, retypes or describes something in every recording and teaches the model.
    func correct(_ t: CorrectionTarget, name: String, kind: RecordingAnalysis.EntityKind, detail: String, inText: Bool) {
        let entity = t.field == .entity
        let renamed = name != t.name
        let newKind = entity && kind != t.kind ? kind : nil
        let newDetail = entity && detail != t.detail ? detail : nil
        CorrectionStore.shared.change { book in
            // Facts learned earlier survive when only one of them changes.
            let known = book.resolve(t.field, t.name, in: nil)
            let kind = newKind ?? known?.kind, detail = newDetail ?? known?.detail
            if renamed { book.add(Correction(field: t.field, from: t.name, to: name, textTo: inText ? name : nil)) }
            if kind != nil || detail != nil { book.add(Correction(field: t.field, from: name, to: name, kind: kind, detail: detail)) }
        }
        if entity, renamed { GraphStore.shared.rename(t.name, to: name); EntityMarks.shared.rename(t.name, to: name) }
        applyCorrections(text: inText)
        PixelStage.shared.show(.pencil)
        toast = renamed ? loc("Запомнил: \(name)") : loc("Запомнил")
    }

    /// Puts names where they belong, in every recording and for the future.
    func sort(_ names: [String], as kind: RecordingAnalysis.EntityKind) {
        let wrong = names.compactMap { board[$0] }.filter { $0.kind != kind }
        guard !wrong.isEmpty else { return }
        for t in wrong { respell(t) }
        for t in wrong { correct(.init(field: .entity, name: t.name, kind: t.kind, detail: t.detail), name: t.name, kind: kind, detail: t.detail, inText: false) }
        toast = wrong.count == 1 ? "\(wrong[0].name): \(kind.one)" : loc("Переложил \(wrong.count) в «\(kind.short)»")
    }

    /// "Маяку" of one recording becomes Маяк for good, before anything is decided about it.
    private func respell(_ t: EntityBoard.Thing) {
        for a in t.also { correct(.init(field: .entity, name: a, kind: t.kind, detail: t.detail), name: t.name, kind: t.kind, detail: t.detail, inText: false) }
    }

    /// Different names of one thing: the first one stays.
    func merge(_ names: [String]) {
        guard let main = names.first.flatMap({ board[$0] }), names.count > 1 else { return }
        respell(main)
        for t in names.dropFirst().compactMap({ board[$0] }) {
            respell(t)
            correct(.init(field: .entity, name: t.name, kind: t.kind, detail: t.detail), name: main.name, kind: main.kind, detail: main.detail.isEmpty ? t.detail : main.detail, inText: false)
        }
        toast = loc("Объединил в «\(main.name)»")
    }

    /// Deletes something from one recording or from all of them.
    func forget(_ t: CorrectionTarget, everywhere: Bool) {
        CorrectionStore.shared.change {
            $0.add(Correction(field: t.field, from: t.name, to: nil, recordingID: everywhere ? nil : t.recordingID))
        }
        if let source = t.recordingID.flatMap(recording), t.field != .emotion {
            FeedbackLog.log(t.field == .tag ? .tag : .entity, t.name, .removed, recording: source, context: t.kind?.rawValue)
        }
        applyCorrections(text: false)
        toast = everywhere ? loc("Удалено везде") : loc("Удалено из записи")
    }

    /// Takes the user's own summary and what it says about the mistakes in the one before. When the people or the story
    /// were wrong, the recording is read again: the title, the moments and the views were made of the same mistake.
    func rewriteSummary(of rec: Recording, tldr: String, summary: [String]) {
        guard var a = rec.analysis else { return }
        let tldr = tldr.trimmingCharacters(in: .whitespacesAndNewlines), summary = summary.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard tldr != a.tldr || summary != a.summary else { return }
        let heard = ([rec.transcript?.plainText ?? ""] + processing.contexts(of: rec.id)).joined(separator: "\n")
        let lesson = SummaryLesson(was: [a.tldr] + a.summary, now: [tldr] + summary, heard: heard)
        let own = OwnSummary(tldr: tldr, summary: summary, modelTldr: a.own?.modelTldr ?? a.tldr, modelSummary: a.own?.modelSummary ?? a.summary)
        FeedbackLog.log(.summary, a.tldr, .removed, recording: rec, context: tldr)
        CorrectionStore.shared.change { book in
            // A name put back is welcome again.
            for n in book.gone(from: rec.id) where !NameProof.strangers(in: ([tldr] + summary).joined(separator: "\n"), heard: "", people: [], denied: [n]).isEmpty { book.welcome(.entity, n) }
            // Only here: somewhere else the same name may well be right. Taken out of a second recording it goes for good.
            for n in lesson.gone { book.add(Correction(field: .entity, from: n, to: nil, recordingID: rec.id)) }
            for r in lesson.renamed { book.add(Correction(field: .entity, from: r.from, to: r.to, textTo: r.to, recordingID: rec.id)) }
        }
        a.leaveOut(lesson.gone)
        CorrectionStore.shared.book.apply(to: &a, recording: rec.id)
        a.keep(own)
        withAnimation(Theme.motion) {
            if !rec.hasCustomTitle { rec.title = a.title }
            rec.analysis = a
        }
        try? context.save()
        if lesson.isEmpty || rec.transcript == nil { toast = loc("Запомнил"); return }
        toast = loc("Запомнил, перечитываю запись")
        processing.enqueue(rec, .analyze)
    }

    /// The model's words again, as they were before the user changed them.
    func restoreSummary(of rec: Recording) {
        guard var a = rec.analysis, let own = a.own else { return }
        a.own = nil
        a.tldr = own.modelTldr
        a.summary = own.modelSummary
        a.leaveOut(CorrectionStore.shared.book.gone(from: rec.id))
        CorrectionStore.shared.book.apply(to: &a, recording: rec.id)
        withAnimation(Theme.motion) { rec.analysis = a }
        try? context.save()
    }

    /// Other names of the same sort, most frequent first.
    func names(like t: CorrectionTarget) -> [String] {
        var count: [String: Int] = [:], spelling: [String: String] = [:]
        for a in ((try? context.fetch(FetchDescriptor<Recording>())) ?? []).compactMap(\.analysis) {
            let names = switch t.field {
            case .entity: a.entities.filter { $0.kind == t.kind }.map(\.name)
            case .tag: a.tags
            case .emotion: a.sentiment.emotions
            }
            for n in names {
                let key = CorrectionBook.key(n)
                count[key, default: 0] += 1
                // "Анна" rather than "анна".
                spelling[key] = min(spelling[key] ?? n, n)
            }
        }
        return count.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.compactMap { spelling[$0.key] }
    }

    /// Brings the whole library in line with what is known now.
    private func applyCorrections(text: Bool) {
        let book = CorrectionStore.shared.book
        withAnimation(Theme.motion) {
            for rec in (try? context.fetch(FetchDescriptor<Recording>())) ?? [] {
                if var a = rec.analysis {
                    let before = a
                    book.apply(to: &a, recording: rec.id)
                    if a != before {
                        // Ratings and answers are stored by the text of the task.
                        for (kind, old, new) in [(ItemKind.action, before.actionItems, a.actionItems), (.followUp, before.followUps, a.followUps)] {
                            for (o, n) in zip(old, new) where o != n {
                                let state = rec.state(kind, o)
                                if state != ItemState() { rec.updateState(kind, n) { $0 = state } }
                            }
                        }
                        if !rec.hasCustomTitle, rec.title == before.title { rec.title = a.title }
                        rec.analysis = a
                    }
                }
                if let n = rec.speaker?.name {
                    let right = book.resolve(.entity, n, in: rec.id)?.name
                    if right != n { rec.speaker = right.map(Speaker.person) }
                }
                let promises = rec.promises
                if !promises.isEmpty {
                    let fixed = promises.map { p in
                        var p = p
                        if !p.person.isEmpty { p.person = book.resolve(.entity, p.person, in: rec.id)?.name ?? "" }
                        p.text = book.fixed(p.text)
                        p.quote = book.fixed(p.quote)
                        return p
                    }
                    if fixed != promises { rec.promises = fixed }
                }
                if text, var t = rec.transcript {
                    let before = t
                    book.apply(to: &t)
                    if t != before { rec.transcript = t }
                }
            }
        }
        try? context.save()
    }

    var recordingsNewestFirst: [Recording] { (try? context.fetch(FetchDescriptor<Recording>(sortBy: [SortDescriptor(\.createdAt, order: .reverse)]))) ?? [] }

    func recording(_ id: UUID) -> Recording? {
        var d = FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    /// Imports audio/video from Files, drag & drop, "Open in…" or the Share Extension.
    /// Returns those that could not be read.
    @discardableResult
    func importFiles(_ urls: [URL]) async -> [URL] {
        var imported = 0, failed: [URL] = []
        importing += urls.count
        if !urls.isEmpty { PixelStage.shared.show(.inbox) }
        for url in urls {
            defer { importing -= 1 }
            let id = UUID()
            do {
                let result = try await AudioImporter.importAudio(from: url, to: FileStore.audioURL(for: id))
                if let twin = recording(soundingLike: result) {
                    FileStore.deleteRecording(id)
                    toast = loc("Уже есть: \(twin.title)")
                    if urls.count == 1 { selectedRecordingID = twin.id }
                    continue
                }
                let name = url.deletingPathExtension().lastPathComponent
                let rec = Recording(id: id, title: Self.niceTitle(name), createdAt: Self.fileDate(url) ?? .now, duration: result.duration,
                                    source: .imported, originalFileName: url.lastPathComponent, waveform: result.waveform,
                                    requestedLanguage: UserDefaults.standard.string(forKey: Prefs.language) ?? "ru")
                context.insert(rec)
                do { try context.save() } catch { context.delete(rec); throw error }
                if urls.count == 1 { justImported = id }
                processing.autoProcess(rec)
                imported += 1
                if urls.count == 1 { selectedRecordingID = id }
                #if DEBUG
                lastImportedID = id
                #endif
            } catch {
                FileStore.deleteRecording(id)
                failed.append(url)
                print("[Murmur] import failed:", url.path, error)
                toast = error.localizedDescription
            }
        }
        // The strip of the first tab shows the import itself.
        if imported > 0, tab != .library { toast = imported == 1 ? loc("Аудио импортировано") : loc("Импортировано: \(imported)") }
        return failed
    }

    /// The very same audio, whatever the file is called: equal length and an equal picture of the sound.
    private func recording(soundingLike r: AudioImporter.Result) -> Recording? {
        let (from, to) = (r.duration - 0.05, r.duration + 0.05)
        guard r.duration > 1, r.waveform.contains(where: { $0 > 0 }) else { return nil }
        let near = (try? context.fetch(FetchDescriptor<Recording>(predicate: #Predicate { $0.duration >= from && $0.duration <= to }))) ?? []
        return near.first { x in x.waveform.count == r.waveform.count && zip(x.waveform, r.waveform).allSatisfy { abs($0 - $1) < 0.02 } }
    }

    /// Pull to refresh: fetches what was shared from other apps and picks up broken downloads.
    func refresh() async {
        models.resumeInterrupted()
        await drainShareInbox()
        syncFolder()
        thinkOver()
    }

    /// Picks up files the Share Extension dropped into the App Group inbox.
    func drainShareInbox() async {
        // Launch, coming to the front and a pull all ask for this, sometimes at once; two passes made two recordings of each file.
        guard !draining else { return }
        draining = true
        defer { draining = false }
        guard let inbox = FileStore.shareInbox,
              let files = try? FileManager.default.contentsOfDirectory(at: inbox, includingPropertiesForKeys: nil),
              !files.isEmpty else { return }
        let failed = Set(await importFiles(files))
        for f in files {
            guard failed.contains(f) else { try? FileManager.default.removeItem(at: f); continue }
            // The only copy the user has given: it waits in the settings.
            try? FileManager.default.moveItem(at: f, to: FileStore.failedDir.appending(path: f.lastPathComponent))
        }
        if !failed.isEmpty { toast = loc("Не удалось прочитать файлов: \(failed.count). Они остались в «Настройках» → «Хранение»") }
    }

    func delete(_ rec: Recording) {
        PixelStage.shared.show(.trash)
        FolderSync.shared.deleted(rec.id)
        if player.loadedURL == rec.audioURL { player.stop() }
        processing.cancel(rec.id)
        FileStore.deleteRecording(rec.id)
        VoiceStore.shared.forget(rec.id)
        EntityLearner.shared.forget(rec.id)
        ReminderStore.shared.forget(rec.id)
        NotebookStore.shared.forget(rec.id)
        FollowUpStore.shared.forget(rec.id)
        reminders.sync()
        if selectedRecordingID == rec.id { selectedRecordingID = nil }
        context.delete(rec)
        try? context.save()
    }

    private static func niceTitle(_ fileName: String) -> String {
        let generic = ["audio", "voice", "recording", "file", "document"]
        if fileName.count < 4 || generic.contains(where: { fileName.lowercased().hasPrefix($0) }) || fileName.allSatisfy({ $0.isNumber || $0 == "_" || $0 == "-" }) {
            return loc("Голосовое \(Date.now.formatted(.dateTime.day().month(.abbreviated).hour().minute()))")
        }
        return fileName.replacingOccurrences(of: "_", with: " ")
    }

    private static func fileDate(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate
    }
}
