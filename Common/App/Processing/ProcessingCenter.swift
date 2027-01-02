import Foundation
import Observation
import SwiftData
#if os(iOS)
import UIKit
#endif
#if canImport(FoundationModels)
import FoundationModels
#endif

/// User preferences (UserDefaults-backed).
enum Prefs {
    static let speechModel = "speechModelID"
    static let languageModel = "languageModelID"
    static let language = "defaultLanguage"
    static let autoTranscribe = "autoTranscribe"
    static let autoAnalyze = "autoAnalyze"
    static let summaryLanguage = "summaryLanguage"
    /// Not "pictureStyle.2": trying a style on one picture used to change it for all.
    static let pictureStyle = "pictureStyle.3"
    /// Every recording gets a picture without being asked, those from before as well.
    static let autoPicture = "autoPicture"
    /// Set after the first swipe, which hides the hint.
    /// Tasks copied between recordings by earlier versions are gone.
    static let tidiedTasks = "tasks.tidied"
    static let knowsSwipes = "knowsSwipes"
    /// Murmeow asks about earlier recordings.
    static let followUps = "asks.followUps"
    /// The user has seen how much there is to download and agreed.
    static let downloadsAgreed = "downloads.agreed"
    /// Models are large: over mobile data only when asked to.
    static let cellularDownloads = "downloads.cellular"
    /// Every stage of the work is felt.
    static let feelsStages = "feels.stages"
    static let playbackRate = "player.rate"
    static let perspectivePrefix = "perspective."

    static func perspectives() -> [RecordingAnalysis.PerspectiveKind] {
        RecordingAnalysis.PerspectiveKind.allCases.filter {
            UserDefaults.standard.object(forKey: perspectivePrefix + $0.rawValue) as? Bool ?? true
        }
    }

    /// Decided once and kept. An app that has been in use goes on as it was, whatever the system speaks.
    static let startLanguage = "startLanguage"

    /// Russian or English, when that is what Murmur started with.
    static var usualLanguage: SpeechLanguage? {
        switch UserDefaults.standard.string(forKey: startLanguage) { case "ru": .ru; case "en": .en; default: nil }
    }

    static func registerDefaults() {
        let d = UserDefaults.standard
        if d.string(forKey: startLanguage) == nil {
            let used = FileManager.default.fileExists(atPath: URL.applicationSupportDirectory.appending(path: "Murmur/Library.store").path)
            let system = Locale(identifier: Locale.preferredLanguages.first ?? "en").language.languageCode?.identifier
            d.set(used || UILanguage.isRussian ? "ru" : system ?? "en", forKey: startLanguage)
        }
        let start = d.string(forKey: startLanguage) ?? "ru"
        UserDefaults.standard.register(defaults: [
            // Open models by default; they are downloaded on first use.
            speechModel: ModelCatalog.defaultSpeechID,
            languageModel: ModelCatalog.defaultLanguageID,
            language: (SpeechLanguage(rawValue: start) ?? .auto).rawValue,
            autoTranscribe: true,
            autoAnalyze: true,
            cellularDownloads: false,
            followUps: true,
            autoPicture: true,
            summaryLanguage: start == "ru" ? "ru" : "same",
        ])
    }
}

/// Serial on-device job queue: transcription → analysis. Only one heavy model is kept
/// in memory at a time.
@MainActor
@Observable
final class ProcessingCenter {
    enum Stage: Equatable {
        case queued
        case downloading(Double, String)
        case transcribing(Double)
        case analyzing(Double, WorkKind, String)

        var fraction: Double {
            switch self {
            case .queued: 0
            case .downloading(let p, _): p
            case .transcribing(let p): p
            case .analyzing(let p, _, _): p
            }
        }

        var label: String {
            switch self {
            case .queued: loc("В очереди")
            case .downloading(let p, let name): loc("Скачиваю \(name) · \(Int(p * 100))%")
            case .transcribing(let p): p < 0.05 ? loc("Готовлю модель — в первый раз это может занять несколько минут…") : loc("Распознаю речь · \(Int(p * 100))%")
            case .analyzing(_, _, let s): s
            }
        }
    }

    enum JobKind: Equatable { case transcribe(modelID: String?, language: SpeechLanguage?), analyze, full, chapter, followUp, place, picture(PictureStyle, newScene: Bool), missingPicture, cover(CoverWish)
        /// Nobody is waiting for it.
        var canWait: Bool { self == .followUp || self == .place || self == .missingPicture }
    }

    /// What a notebook wants on its cover.
    enum CoverWish: Equatable { case content, another, words(String) }

    private struct Job { let id: UUID; let kind: JobKind; var ticket = UUID() }

    /// A job as it waits on disk, to go on after the app was closed in the middle.
    struct Pending: Codable, Equatable {
        enum Kind: String, Codable { case transcribe, analyze, full, chapter }
        var ticket: UUID
        var id: UUID
        var kind: Kind
        var model: String?
        var language: String?
        /// Times it was begun and never came to an end.
        var begun = 0

        init?(ticket: UUID, id: UUID, _ job: JobKind) {
            (self.ticket, self.id) = (ticket, id)
            switch job {
            case .transcribe(let m, let l): (kind, model, language) = (.transcribe, m, l?.rawValue)
            case .analyze: kind = .analyze
            case .full: kind = .full
            case .chapter: kind = .chapter
            // Pictures and thoughts about the past are asked for again when they are wanted.
            case .followUp, .place, .picture, .missingPicture, .cover: return nil
            }
        }

        var job: JobKind {
            switch kind {
            case .transcribe: .transcribe(modelID: model, language: language.flatMap(SpeechLanguage.init))
            case .analyze: .analyze
            case .full: .full
            case .chapter: .chapter
            }
        }
    }

    /// A job that ends the app every time must not be begun for ever.
    static let maxBegun = 3
    @ObservationIgnored private let pendingFile = JSONFile<[Pending]>("queue.json")
    @ObservationIgnored private lazy var pending: [Pending] = pendingFile.load() ?? []

    private(set) var stages: [UUID: Stage] = [:]
    private(set) var errors: [UUID: String] = [:]
    /// What went wrong with drawing, apart from the rest: the recording itself is fine.
    private(set) var pictureErrors: [UUID: String] = [:]
    /// What is being drawn right now, as far as it has come.
    private(set) var sketches: [UUID: ImageEngine.Sketch] = [:]
    /// Recordings whose analysis failed because no suitable language model is installed.
    private(set) var needsLanguageModel: Set<UUID> = []
    var banner: String?

    private var queue: [Job] = []
    private var running = false
    /// Questions being answered: until then no new job begins.
    private var prompts = 0
    /// A question waits until a recording is done.
    var isPromptWaiting: Bool { prompts > 0 && running && !isUnasked }
    @ObservationIgnored private var current: (kind: JobKind, task: Task<Void, Never>)?
    /// What is being done now is Murmeow's own idea: nobody waits for it.
    private(set) var isUnasked = false
    private var speechEngine: (id: String, engine: TranscriptionEngine)?
    private var languageEngine: (id: String, engine: LLMEngine)?

    let models: ModelManager
    var context: ModelContext?
    /// Called before the first step, to find out whose voice it is.
    var onStart: ((Recording) async -> Void)?
    /// Writes next to the lines who says them, when there are several voices.
    var onVoices: ((Recording, Transcript) async -> Transcript)?
    /// Called when the transcript or the names in it are new.
    var onText: ((Recording) -> Void)?
    /// Called when everything asked for has been done with a recording.
    var onDone: ((Recording) -> Void)?

    init(models: ModelManager) {
        self.models = models
    }

    func stage(for id: UUID) -> Stage? { stages[id] }
    var isBusy: Bool { !stages.isEmpty }
    var activeCount: Int { stages.count }

    func enqueue(_ recording: Recording, _ kind: JobKind) {
        if case .picture = kind {
            pictureErrors[recording.id] = nil
        } else {
            errors[recording.id] = nil
            needsLanguageModel.remove(recording.id)
        }
        if stages[recording.id] != nil, kind == .full { return }
        let job = Job(id: recording.id, kind: kind)
        if let p = Pending(ticket: job.ticket, id: job.id, kind) { pending.append(p); pendingFile.save(pending) }
        add(job)
    }

    private func add(_ job: Job) {
        stages[job.id] = .queued
        queue.append(job)
        pump()
    }

    /// Goes on with what was waiting or under way when the app was closed.
    func resumeAfterLaunch() {
        let known = Set(queue.map(\.ticket))
        for p in pending where !known.contains(p.ticket) {
            guard let rec = recording(p.id), !(p.kind == .full && rec.analysis != nil) else { settle(p.ticket); continue }
            if p.begun >= Self.maxBegun {
                settle(p.ticket)
                errors[p.id] = loc("Обработка несколько раз прервалась. Попробуйте модель поменьше или нажмите «Повторить».")
            } else {
                add(Job(id: p.id, kind: p.job, ticket: p.ticket))
            }
        }
    }

    private func settle(_ ticket: UUID) {
        guard pending.contains(where: { $0.ticket == ticket }) else { return }
        pending.removeAll { $0.ticket == ticket }
        pendingFile.save(pending)
    }

    /// Recordings that wait for the user to agree to a download.
    private(set) var needsConsent: Set<UUID> = []
    var onNeedsConsent: (() -> Void)?

    func consentGiven() {
        let waiting = needsConsent
        needsConsent = []
        for id in waiting { if let r = recording(id) { enqueue(r, r.transcript == nil ? .full : .analyze) } }
    }

    /// The cover of a notebook, which is no recording: it only waits in the same line.
    func drawCover(_ notebook: UUID, _ wish: CoverWish) {
        guard stages[notebook] == nil else { return }
        pictureErrors[notebook] = nil
        stages[notebook] = .queued
        queue.append(Job(id: notebook, kind: .cover(wish)))
        pump()
    }

    /// A model is there already: nobody downloads one just to be asked something.
    var canThink: Bool {
        let chosen = UserDefaults.standard.string(forKey: Prefs.languageModel).flatMap(models.descriptor)
        #if canImport(llama)
        if let chosen, chosen.runtime == .llamaCpp { return models.isReady(chosen) }
        return models.languageModels.contains { $0.runtime == .llamaCpp && models.isReady($0) }
        #else
        return chosen != nil
        #endif
    }

    /// Recordings waiting to be thought over, or being thought over.
    private(set) var thinking: Set<UUID> = []
    /// Recordings a notebook has been looked for, and the notebooks there were.
    @ObservationIgnored private var searched: [UUID: String] = [:]

    /// Reads new answers and decides whether anything is left to ask.
    func think(about recording: Recording) {
        guard !queue.contains(where: { $0.id == recording.id && $0.kind == .followUp }) else { return }
        thinking.insert(recording.id)
        if stages[recording.id] == nil { stages[recording.id] = .queued }
        queue.append(Job(id: recording.id, kind: .followUp))
        pump()
    }

    /// Called right after a recording is created.
    func autoProcess(_ recording: Recording) {
        let d = UserDefaults.standard
        if d.bool(forKey: Prefs.autoTranscribe) {
            enqueue(recording, d.bool(forKey: Prefs.autoAnalyze) ? .full : .transcribe(modelID: nil, language: nil))
        }
    }

    func cancel(_ id: UUID) {
        queue.removeAll { $0.id == id }
        pending.removeAll { $0.id == id }
        pendingFile.save(pending)
        thinking.remove(id)
        if case .queued = stages[id] { stages[id] = nil }
    }

    private func pump() {
        guard !running, prompts == 0 else { return }
        if queue.isEmpty { lineUpMissingPicture() }
        guard !queue.isEmpty else { return }
        running = true
        // What the user is waiting for goes before thinking about the past.
        let job = queue.remove(at: queue.firstIndex { !$0.kind.canWait } ?? 0)
        isUnasked = job.kind.canWait
        let task = Task {
            if let i = pending.firstIndex(where: { $0.ticket == job.ticket }) { pending[i].begun += 1; pendingFile.save(pending) }
            await run(job)
            settle(job.ticket)
            // Had to make way for a question: it has its turn again afterwards.
            if Task.isCancelled {
                if job.kind == .place, recording(job.id) != nil { stages[job.id] = .queued; queue.append(job) }
                if job.kind == .missingPicture { tried.remove(job.id) }
            }
            running = false
            current = nil
            pump()
        }
        current = (job.kind, task)
    }

    private func recording(_ id: UUID) -> Recording? {
        guard let context else { return nil }
        var d = FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id })
        d.fetchLimit = 1
        return try? context.fetch(d).first
    }

    private func run(_ job: Job) async {
        if case .cover(let wish) = job.kind {
            do { try await cover(job.id, wish) } catch is CancellationError {} catch { pictureErrors[job.id] = error.localizedDescription; print("[Murmur] no cover:", error) }
            stages[job.id] = nil
            sketches[job.id] = nil
            return
        }
        guard let rec = recording(job.id) else { stages[job.id] = nil; thinking.remove(job.id); return }
        if job.kind == .followUp {
            // Not the user's business when it fails: it is tried again another day.
            do {
                if !NotebookStore.shared.holding(rec.id).contains(where: \.isLife) { try await followUp(rec) }
                try await translateQuestions(rec)
            } catch { print("[Murmur] no follow-up:", error) }
            if !queue.contains(where: { $0.id == job.id && $0.kind == .followUp }) { thinking.remove(job.id) }
            stages[job.id] = queue.contains { $0.id == job.id } ? .queued : nil
            return
        }
        if job.kind == .missingPicture {
            catchingUp = job.id
            await drawIfWanted(rec)
            try? context?.save()
            catchingUp = nil
            stages[job.id] = queue.contains { $0.id == job.id } ? .queued : nil
            return
        }
        if job.kind == .place {
            do { if let engine = try await loadLanguageEngine(for: rec.id, language: rec.transcript?.language ?? "ru") { await guessNotebook(rec, engine) } } catch { print("[Murmur] no place found:", error) }
            stages[job.id] = queue.contains { $0.id == job.id } ? .queued : nil
            return
        }
        switch job.kind {
        case .transcribe, .full, .analyze: await onStart?(rec)
        default: break
        }
        do {
            switch job.kind {
            case .transcribe(let modelID, let language):
                try await transcribe(rec, modelID: modelID, language: language)
            case .analyze:
                try await analyze(rec)
                await drawIfWanted(rec)
            case .full:
                if rec.transcript == nil { try await transcribe(rec, modelID: nil, language: nil) }
                try await analyze(rec)
                await drawIfWanted(rec)
            case .chapter:
                try await writeChapters(rec)
            case .picture(let style, let newScene):
                try await draw(rec, style: style, newScene: newScene)
            case .cover, .followUp, .place, .missingPicture: break
            }
            stages[job.id] = queue.contains { $0.id == job.id } ? .queued : nil
        } catch is CancellationError {
            stages[job.id] = nil
        } catch {
            stages[job.id] = nil
            print("[Murmur] job failed:", error)
            if case .picture = job.kind { pictureErrors[job.id] = error.localizedDescription; return }
            let message: String
            if "\(error)".contains("unsupportedLanguageOrLocale") {
                message = Self.noModelMessage
                needsLanguageModel.insert(job.id)
            } else {
                if case LLMError.unavailable(let m) = error, m == Self.noModelMessage { needsLanguageModel.insert(job.id) }
                message = error.localizedDescription
            }
            errors[job.id] = message
        }
        try? context?.save()
        // Also after a failed analysis: the transcript is there.
        if case .picture = job.kind { return }
        if job.kind != .chapter, rec.transcript != nil, !queue.contains(where: { $0.id == job.id }) { onDone?(rec) }
    }

    // MARK: Steps

    private func transcribe(_ rec: Recording, modelID: String?, language: SpeechLanguage?) async throws {
        let id = rec.id
        stages[id] = .transcribing(0)
        let mid = modelID ?? UserDefaults.standard.string(forKey: Prefs.speechModel) ?? ModelCatalog.appleSpeechID
        guard let model = models.descriptor(mid) ?? models.descriptor(ModelCatalog.appleSpeechID) else { return }
        let lang = language ?? SpeechLanguage(rawValue: rec.requestedLanguage) ?? .auto
        let (engine, spoken) = try await speechEngine(for: rec, model: model, language: lang)
        var transcript = try await engine.transcribe(audioURL: rec.audioURL, language: spoken) { p in
            Task { @MainActor in
                if case .transcribing = self.stages[id] { self.stages[id] = .transcribing(p) }
            }
        }
        rec.requestedLanguage = lang.rawValue
        // Names the user has already corrected are misheard the same way again.
        CorrectionStore.shared.book.apply(to: &transcript)
        if let onVoices { transcript = await onVoices(rec, transcript) }
        rec.setNewTranscript(transcript)
        onText?(rec)
        try? context?.save()
    }

    /// The engine to use and the language to tell it. GigaAM knows only Russian, so anything else goes to Whisper,
    /// which also finds out the language when the user has not named it. TinyASR has a pack per group of languages.
    private func speechEngine(for rec: Recording, model: ModelDescriptor, language: SpeechLanguage) async throws -> (TranscriptionEngine, SpeechLanguage) {
        if model.runtime == .tinyASR { return try await tinyEngine(for: rec, language: language) }
        guard model.runtime == .gigaAM, language != .ru, let whisper = models.bestWhisper else {
            return (try await loadSpeechEngine(model, for: rec.id), language)
        }
        let engine = try await loadSpeechEngine(whisper, for: rec.id)
        guard language == .auto, let detected = try await (engine as? WhisperKitEngine)?.language(of: rec.audioURL) else { return (engine, language) }
        if detected == SpeechLanguage.ru.rawValue { return (try await loadSpeechEngine(model, for: rec.id), .ru) }
        return (engine, SpeechLanguage(rawValue: detected) ?? .auto)
    }

    private func tinyEngine(for rec: Recording, language: SpeechLanguage) async throws -> (TranscriptionEngine, SpeechLanguage) {
        guard let base = models.descriptor(ModelCatalog.tinyID) else { throw TranscriptionError.modelNotInstalled("TinyASR") }
        try await ensureDownloaded(base, for: rec.id)
        stages[rec.id] = .transcribing(0)
        var spoken = language
        if language == .auto, let common = models.localURL(for: base.id) {
            let ready = SpeechLanguage.allCases.filter { l in ModelCatalog.tinyPack(for: l).map(models.isReady) == true }
            switch try await TinyASREngine.language(of: rec.audioURL, commonFolder: common, ready: ready) {
            case .ours(let l): spoken = l
            case .nobody: throw TranscriptionError.empty
            case .foreign:
                if let whisper = models.bestWhisper { return (try await loadSpeechEngine(whisper, for: rec.id), .auto) }
            }
        }
        guard let pack = ModelCatalog.tinyPack(for: spoken) else { throw TranscriptionError.languageUnsupported(spoken.label) }
        return (try await loadSpeechEngine(pack, for: rec.id), spoken)
    }

    private func loadSpeechEngine(_ model: ModelDescriptor, for id: UUID) async throws -> TranscriptionEngine {
        try await ensureDownloaded(model, for: id)
        stages[id] = .transcribing(0)
        await languageEngine?.engine.unload()
        languageEngine = nil
        if let speechEngine, speechEngine.id == model.id { return speechEngine.engine }
        await speechEngine?.engine.unload()
        speechEngine = nil
        let engine = try TranscriptionEngineFactory.make(for: model, manager: models)
        speechEngine = (model.id, engine)
        return engine
    }

    /// Downloads a model on demand, reflecting progress in the recording's stage.
    private func ensureDownloaded(_ m: ModelDescriptor, for id: UUID) async throws {
        guard !models.isReady(m) else { return }
        // Pictures are only drawn when asked for, next to the size of the model.
        if m.kind != .image, models.downloads[m.id] == nil, models.partials[m.id] == nil, !UserDefaults.standard.bool(forKey: Prefs.downloadsAgreed) {
            needsConsent.insert(id)
            onNeedsConsent?()
            throw LLMError.unavailable(loc("Нужна модель «\(m.name)», \(m.sizeLabel). Без вашего согласия она не скачивается."))
        }
        if models.downloads[m.id] == nil { models.download(m) }
        stages[id] = .downloading(0, m.name)
        while let d = models.downloads[m.id] {
            stages[id] = .downloading(d.fraction, m.name)
            try await Task.sleep(for: .milliseconds(400))
        }
        guard models.isReady(m) else {
            if models.partials[m.id]?.paused == true, models.lastError == nil {
                throw LLMError.unavailable(loc("Загрузка «\(m.name)» приостановлена. Нажмите «Повторить», чтобы продолжить с того же места."))
            }
            throw LLMError.unavailable(models.lastError ?? loc("Не удалось скачать «\(m.name)». Проверьте интернет."))
        }
    }

    static let noModelMessage = loc("Apple Intelligence пока не понимает этот язык. Скачайте Qwen 3.5 — она работает с русским.")

    static func appleIntelligenceSupports(_ code: String) -> Bool {
        #if canImport(FoundationModels)
        let lang = Locale.Language(identifier: code)
        return SystemLanguageModel.default.supportedLanguages.contains { $0.languageCode == lang.languageCode }
        #else
        return false
        #endif
    }

    /// Downloads the recommended small multilingual model, makes it the default and
    /// re-runs analysis for recordings that were waiting for it.
    func installRecommendedLanguageModel(thenAnalyze recording: Recording?) {
        guard let qwen = models.descriptor(ModelCatalog.defaultLanguageID) else { return }
        UserDefaults.standard.set(qwen.id, forKey: Prefs.languageModel)
        if let recording { pendingAfterDownload.insert(recording.id) }
        if models.isReady(qwen) { resumePending(); return }
        models.download(qwen)
        Task {
            while models.downloads[qwen.id] != nil { try? await Task.sleep(for: .seconds(1)) }
            if models.isReady(qwen) { resumePending() }
        }
    }

    private var pendingAfterDownload: Set<UUID> = []

    private func resumePending() {
        for id in pendingAfterDownload {
            if let r = recording(id) { enqueue(r, .analyze) }
        }
        pendingAfterDownload = []
    }

    /// Answers something the user waits for: before everything in the queue, and with the model to itself until the end.
    func prompt<T>(_ body: (LLMEngine) async throws -> T) async throws -> T {
        prompts += 1
        defer {
            prompts -= 1
            quietUntil = Date().addingTimeInterval(180)
            pump()
        }
        return try await body(languageEngineForPrompt())
    }

    /// Loads the current language model for a one-off prompt. Waits for the job under way, so two generations never share a model.
    func languageEngineForPrompt() async throws -> LLMEngine {
        // What nobody is waiting for steps aside. Follow-ups are short and keep what they have found, so they may end.
        quietUntil = Date().addingTimeInterval(180)
        while running {
            if let current, current.kind == .place || current.kind == .missingPicture { current.task.cancel() }
            try await Task.sleep(for: .milliseconds(100))
        }
        let mid = UserDefaults.standard.string(forKey: Prefs.languageModel) ?? ModelCatalog.defaultLanguageID
        guard var model = models.descriptor(mid) else { throw LLMError.unavailable(Self.noModelMessage) }
        #if canImport(llama)
        if model.runtime == .appleFoundation {
            // Style prompts are usually Russian: prefer an installed open model.
            if let gguf = models.languageModels.first(where: { $0.runtime == .llamaCpp && models.isReady($0) }) { model = gguf }
        }
        #else
        if model.runtime == .llamaCpp, let ai = models.descriptor(ModelCatalog.appleIntelligenceID) { model = ai }
        #endif
        if model.runtime == .llamaCpp, !models.isReady(model) {
            throw LLMError.unavailable(loc("Сначала скачайте «\(model.name)» в «Настройках» → «Модели»."))
        }
        await speechEngine?.engine.unload()
        speechEngine = nil
        if languageEngine?.id != model.id {
            await languageEngine?.engine.unload()
            languageEngine = (model.id, try LLMEngineFactory.make(for: model, manager: models))
        }
        return languageEngine!.engine
    }

    /// Who speaks and what this recording answers. Earlier tasks and answers stay out of it: a small model
    /// retells them as if they were said here (see `unwanted`, which keeps them from coming back).
    private func memory(for rec: Recording) -> String {
        let text = rec.transcript?.plainText ?? ""
        var out = ProfileStore.shared.profile.background(for: text, mine: rec.speaker == .me)
        let english = English.speaks(text), summary = UserDefaults.standard.string(forKey: Prefs.summaryLanguage) ?? "ru"
        let (i, you) = english ? ("I", "you") : ("я", "ты")
        switch rec.speaker {
        case .person(let n)?:
            out += "This is a voice message from \(n) to the user: \"\(i)\" is \(n), \"\(you)\" is the user. action_items are what the user has to do.\n\n"
        case .me?:
            // Unless the user has shown that it should be "я", see `SummaryTaste`.
            out += taste(for: rec).firstPerson ? "The speaker is the owner of this app. Everyone named in the recording is someone else, not the speaker.\n\n" : "The speaker is the owner of this app. \(summary == "en" || summary == "same" && english ? "Speak to them as \"you\"" : "Call the speaker \"автор\""). Everyone named in the recording is someone else, not the speaker.\n\n"
        default: break
        }
        if let q = rec.replyTo, q.kind == .context {
            out += "The user adds this to the note \"\(q.sourceTitle)\".\n\n"
        } else if let q = rec.replyTo {
            out += "This recording is the user's answer to \"\(q.text)\" from the note \"\(q.sourceTitle)\".\n\n"
        }
        return out
    }

    /// What the user has added to a recording since, oldest first.
    func contexts(of id: UUID) -> [String] {
        let all = (try? context?.fetch(FetchDescriptor<Recording>(predicate: #Predicate { $0.replyToData != nil }, sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        return all.compactMap { r in r.replyTo.flatMap { $0.kind == .context && $0.recordingID == id ? r.transcript?.plainText : nil } }.filter { !$0.isEmpty }
    }

    /// How the user likes summaries. What they changed in this very one says nothing new about it.
    private func taste(for rec: Recording) -> SummaryTaste {
        SummaryTaste(((try? context?.fetch(FetchDescriptor<Recording>(predicate: #Predicate { $0.analysisData != nil }))) ?? []).compactMap { $0.analysis?.own }, since: SummaryTaste.since)
    }

    /// The model chosen in the settings, downloaded and in memory, or another one that knows the language.
    private func loadLanguageEngine(for id: UUID, language: String) async throws -> LLMEngine? {
        stages[id] = .analyzing(0, .load, loc("Загружаю языковую модель"))
        let mid = UserDefaults.standard.string(forKey: Prefs.languageModel) ?? ModelCatalog.appleIntelligenceID
        guard var model = models.descriptor(mid) else { return nil }
        #if !canImport(llama)
        // Simulator: llama.cpp isn't linked, use the system model.
        if model.runtime == .llamaCpp, let ai = models.descriptor(ModelCatalog.appleIntelligenceID) { model = ai }
        #endif
        if model.runtime == .llamaCpp {
            try await ensureDownloaded(model, for: id)
            stages[id] = .analyzing(0, .load, loc("Загружаю языковую модель"))
        }
        // Apple Intelligence doesn't understand Russian (and many other languages yet):
        // switch to an installed GGUF model automatically instead of failing.
        if model.runtime == .appleFoundation, !Self.appleIntelligenceSupports(language) {
            #if canImport(llama)
            let installed = models.languageModels.filter { $0.runtime == .llamaCpp && models.isReady($0) }
            let fallback = installed.first { $0.id == ModelCatalog.defaultLanguageID } ?? installed.first
            #else
            let fallback: ModelDescriptor? = nil
            #endif
            guard let fallback else { throw LLMError.unavailable(Self.noModelMessage) }
            model = fallback
        }

        await speechEngine?.engine.unload()
        speechEngine = nil
        if languageEngine?.id != model.id {
            await languageEngine?.engine.unload()
            languageEngine = (model.id, try LLMEngineFactory.make(for: model, manager: models))
        }
        return languageEngine?.engine
    }

    // MARK: Picture

    /// The drawing model is large: it is downloaded once, when the user agrees to it, and never unasked.
    var drawsUnasked: Bool {
        UserDefaults.standard.bool(forKey: Prefs.autoPicture) && !StyleStore.shared.isHidden(.picture)
            && models.descriptor(ModelCatalog.defaultImageID).map(models.isReady) == true && (canThink || usesSystemModel)
    }

    /// Chosen in the settings: nothing to download for it.
    private var usesSystemModel: Bool {
        UserDefaults.standard.string(forKey: Prefs.languageModel).flatMap(models.descriptor)?.runtime == .appleFoundation
    }

    /// The recording that gets its missing picture right now.
    private(set) var catchingUp: UUID?
    /// Something the user waits for, not only a picture for an older recording.
    var isNeeded: Bool { stages.keys.contains { $0 != catchingUp } }
    /// Off until the app has started and done what is more urgent.
    @ObservationIgnored private var catchesUp = false
    /// The recording on screen goes first.
    @ObservationIgnored private var opened: UUID?
    /// Not again until the app is started anew.
    @ObservationIgnored private var tried: Set<UUID> = []
    @ObservationIgnored private var quietUntil = Date.distantPast
    @ObservationIgnored private var nextLook: Task<Void, Never>?

    /// Draws for every recording without a picture, one after another, whenever there is nothing else to do.
    func drawMissingPictures() {
        catchesUp = true
        pump()
    }

    /// A page without a picture is on screen.
    func drawNext(_ rec: Recording) {
        guard Self.lacksPicture(rec) else { return }
        opened = rec.id
        pump()
    }

    static func lacksPicture(_ rec: Recording) -> Bool {
        rec.pictureData == nil && rec.transcriptData != nil && SceneWriter.material(transcript: rec.transcript, analysis: rec.analysis).filter(\.isLetter).count >= 10
    }

    private func lineUpMissingPicture() {
        guard catchesUp, drawsUnasked, Self.isInFront else { return }
        // Waiting for the end of an answer, for a cooler device or for the charger.
        let info = ProcessInfo.processInfo
        guard Date() >= quietUntil, !info.isLowPowerModeEnabled, info.thermalState != .serious, info.thermalState != .critical else {
            nextLook?.cancel()
            nextLook = Task { try? await Task.sleep(for: .seconds(30)); if !Task.isCancelled { pump() } }
            return
        }
        guard let rec = nextWithoutPicture() else { return }
        stages[rec.id] = .queued
        queue.append(Job(id: rec.id, kind: .missingPicture))
    }

    private func nextWithoutPicture() -> Recording? {
        if let id = opened, !tried.contains(id), let r = recording(id), Self.lacksPicture(r) { return r }
        let all = FetchDescriptor<Recording>(predicate: #Predicate { $0.pictureData == nil && $0.transcriptData != nil }, sortBy: [SortDescriptor(\.createdAt, order: .reverse)])
        for r in (try? context?.fetch(all)) ?? [] where !tried.contains(r.id) {
            if Self.lacksPicture(r) { return r }
            tried.insert(r.id)
        }
        return nil
    }

    /// The system lets nobody use the graphics chip from behind.
    private static var isInFront: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState != .background
        #else
        true
        #endif
    }

    private func drawIfWanted(_ rec: Recording) async {
        guard drawsUnasked, Self.lacksPicture(rec) else { return }
        tried.insert(rec.id)
        do { try await draw(rec, style: .preferred, newScene: true) } catch is CancellationError {} catch {
            print("[Murmur] no picture:", error)
            // Cut off because the user left the app: it has its turn when they are back.
            if Self.isInFront { pictureErrors[rec.id] = error.localizedDescription } else { tried.remove(rec.id) }
        }
    }

    /// The language model thinks of a scene, then makes room for the one that draws it.
    /// Shows how a drawing comes along. Late news about a finished one is dropped.
    private func follow(_ id: UUID) -> @Sendable (ImageEngine.Sketch) -> Void {
        { s in Task { @MainActor in if self.stages[id] != nil { self.sketches[id] = s } } }
    }

    private func draw(_ rec: Recording, style: PictureStyle, newScene: Bool) async throws {
        let id = rec.id
        guard let model = models.descriptor(ModelCatalog.defaultImageID) else { return }
        try await ensureDownloaded(model, for: id)
        guard let folder = models.localURL(for: model.id) else { throw LLMError.modelNotInstalled(model.name) }
        let old = rec.picture?.scene
        defer { sketches[id] = nil }
        var scene = old ?? ""
        if newScene || scene.isEmpty {
            let material = SceneWriter.material(transcript: rec.transcript, analysis: rec.analysis)
            guard material.filter(\.isLetter).count >= 10 else { throw LLMError.unavailable(loc("В записи слишком мало текста, чтобы нарисовать картинку.")) }
            guard let engine = try await loadLanguageEngine(for: id, language: rec.analysis?.language ?? rec.transcript?.language ?? "ru") else {
                throw LLMError.unavailable(Self.noModelMessage)
            }
            stages[id] = .analyzing(0.1, .draw, loc("Придумываю картинку"))
            let author = rec.speaker == .me ? ProfileStore.shared.profile.form.map { $0 == .she ? "a woman" : "a man" } : nil
            scene = try await SceneWriter.scene(for: material, author: author, instead: old, engine: engine)
        }
        await languageEngine?.engine.unload()
        languageEngine = nil
        await speechEngine?.engine.unload()
        speechEngine = nil

        stages[id] = .analyzing(0.2, .draw, loc("Рисую"))
        // The system adapts the model to the chip at first and again after every update of the app, which takes up to a minute.
        let patience = Task {
            try await Task.sleep(for: .seconds(4))
            if case .analyzing(let p, .draw, _) = stages[id], p < 0.45 { stages[id] = .analyzing(p, .draw, loc("Готовлю кисти — это нужно один раз и займёт до минуты")) }
        }
        defer { patience.cancel() }
        let seed = UInt64.random(in: 0...UInt64.max)
        let image = try await ImageEngine(folder: folder).draw(style.prompt(scene), avoiding: style.avoided, seed: seed, on: style.sheet, sketch: follow(id)) { p in
            Task { @MainActor in
                if case .analyzing(_, .draw, let label) = self.stages[id] { self.stages[id] = .analyzing(0.2 + 0.8 * p, .draw, p > 0.2 ? loc("Рисую") : label) }
            }
        }
        let (squares, data) = await Task.detached { () -> ([String]?, Data?) in
            guard style == .squares else { return (nil, style.finish(image).png) }
            let s = SquareArt.make(from: image)
            return (s, s.flatMap { SquareArt.image(of: $0) }?.png)
        }.value
        // Deleted meanwhile: its folder must not come back.
        guard let data, recording(id) != nil else { return }
        try data.write(to: rec.pictureURL, options: .atomic)
        rec.picture = Picture(scene: scene, style: style, seed: seed, modelName: model.name, squares: squares)
    }

    // MARK: Notebooks

    /// The language model names a thing, the drawing one draws it, and the drawing is laid out in squares.
    private func cover(_ id: UUID, _ wish: CoverWish) async throws {
        let store = NotebookStore.shared
        guard let n = store[id], let model = models.descriptor(ModelCatalog.defaultImageID) else { return }
        try await ensureDownloaded(model, for: id)
        guard let folder = models.localURL(for: model.id) else { throw LLMError.modelNotInstalled(model.name) }
        guard let engine = try await loadLanguageEngine(for: id, language: "ru") else { throw LLMError.unavailable(Self.noModelMessage) }
        stages[id] = .analyzing(0.1, .draw, loc("Придумываю обложку"))
        let old = n.cover, before = (old?.before ?? []) + [old?.subject].compactMap(\.self)
        let notes = n.entries.compactMap { recording($0.recording) }.compactMap { r in r.transcript.map { (title: r.title, text: r.analysis?.tldr.isEmpty == false ? r.analysis!.tldr : $0.plainText) } }
        let thing = switch wish {
        case .words(let w): try await CoverWriter.translated(w, engine: engine)
        case .content: try await CoverWriter.thing(for: n.name, notes: notes, engine: engine)
        case .another: try await CoverWriter.thing(for: n.name, notes: notes, not: before, engine: engine)
        }
        await languageEngine?.engine.unload()
        languageEngine = nil
        await speechEngine?.engine.unload()
        speechEngine = nil

        let painter = ImageEngine(folder: folder)
        let people = if case .words = wish { true } else { false }
        var best: (lines: [String], mark: Double)?
        // Not every drawing survives being laid out in so few squares: up to four are made, and the clearest is kept.
        for i in 0..<4 where (best?.mark ?? 0) < 0.92 {
            stages[id] = .analyzing(0.3 + 0.17 * Double(i), .draw, loc("Рисую обложку"))
            let image = try await painter.draw(CoverWriter.prompt(thing), avoiding: CoverWriter.avoided(people: people), seed: UInt64.random(in: 0...UInt64.max), on: .square, sketch: follow(id))
            if let next = await Task.detached(operation: { NotebookCover.laidOut(image) }).value, next.mark > best?.mark ?? -1 { best = next }
        }
        guard let drawn = best?.lines else { throw LLMError.unavailable(loc("Обложка не получилась. Попробуйте ещё раз или опишите её своими словами.")) }
        // Deleted, or given a cover by hand, while this one was being drawn.
        guard let now = store[id], wish != .content || now.cover?.isChosen != true else { return }
        var c = NotebookCover(subject: thing, seed: old?.seed ?? NotebookCover.seed(id), drawn: drawn, isChosen: wish != .content)
        c.before = Array(before.suffix(8))
        c.name = n.name
        c.count = n.entries.count
        store.setCover(c, for: id)
    }

    /// Takes the answers in, then asks one more question or leaves the recording in peace.
    private func followUp(_ rec: Recording) async throws {
        guard let text = rec.transcript?.plainText else { return }
        let id = rec.id, store = FollowUpStore.shared
        // Whatever happens below, not again today.
        store.change(id) { $0.checked = .now }
        let engine = try await loadLanguageEngine(for: id, language: rec.transcript?.language ?? "ru")
        let profile = ProfileStore.shared.profile, female = profile.form.map { $0 == .she }
        for q in store[id]?.questions ?? [] where q.fact == nil {
            guard let a = q.answer, let said = recording(a)?.transcript?.plainText else { continue }
            stages[id] = .analyzing(0.3, .read, loc("Дополняю запись"))
            let fact = said.contains(where: \.isLetter) ? await FollowUpWriter.fact(.init(question: q.text, text: said), female: female, engine: engine) : said
            store.change(id) { f in if let i = f.questions.firstIndex(where: { $0.id == q.id && $0.answer == a }) { f.questions[i].fact = fact } }
        }
        guard let f = store[id], f.open == nil, !f.hasUnread, let engine else { return }
        if f.isExhausted { store.change(id) { $0.isWhole = true }; return }
        stages[id] = .analyzing(0.7, .views, loc("Думаю, всё ли понятно"))
        let note = FollowUpWriter.Note(text: ([text] + contexts(of: id)).joined(separator: "\n"), recorded: rec.createdAt, asked: f.questions.map { ($0.gap, $0.text, $0.fact) },
                                        latest: f.answered.last.flatMap { q in q.fact.flatMap { t in q.answer.flatMap(recording).map { (t, $0.createdAt) } } })
        var asking = note
        asking.known = profile.people.filter { !$0.role.isEmpty }.map(\.name) + [profile.name].filter { !$0.isEmpty }
            + CorrectionStore.shared.book.items.filter { $0.field == .entity && $0.detail?.isEmpty == false }.compactMap(\.to)
        asking.elsewhere = store.all.values.filter { $0.recording != id }.flatMap { $0.questions.map(\.text) }
        let next = try await FollowUpWriter.next(asking, engine: engine)
        // Deleted, or an answer taken back, while the model was thinking.
        guard recording(id) != nil else { store.forget(id); return }
        guard store[id]?.questions == f.questions else { return }
        store.change(id) { f in 
            if let next { f.questions.append(next); return }
            // "Операция в среду": quiet for now, but not for good.
            f.isWhole = !(note.latest.map { FollowUpWriter.looksAhead($0.text) && Date.now.timeIntervalSince($0.date) < 20 * 3600 } ?? false)
        }
    }

    /// Writes the recording down as a chapter of every book about a life it lies in, with the answers given so far.
    private func writeChapters(_ rec: Recording) async throws {
        guard let transcript = rec.transcript, transcript.plainText.contains(where: \.isLetter) else { return }
        let id = rec.id, store = NotebookStore.shared
        // Without a model the memory is still kept, in the teller's own words.
        let engine = try? await loadLanguageEngine(for: id, language: transcript.language)
        for book in store.holding(id) where book.isLife {
            let old = store.chapter(id, in: book.id)
            stages[id] = .analyzing(0.2, .summary, loc("Пишу главу"))
            let given = (old?.questions ?? []).compactMap { q -> (UUID, ChapterWriter.Answer)? in
                guard let a = q.answer, let text = recording(a)?.transcript?.plainText, text.contains(where: \.isLetter) else { return nil }
                return (a, .init(question: q.text, text: text))
            }
            let profile = ProfileStore.shared.profile, female = rec.speaker == .me ? profile.form.map { $0 == .she } : nil
            var c = old ?? Chapter(text: "")
            if c.text.isEmpty {
                let own = ChapterWriter.tidy(transcript.plainText)
                c.text = if let engine { try await ChapterWriter.write(story: transcript.plainText, female: female, engine: engine) } else { own }
                c.used = []
            }
            for (a, answer) in given where !c.used.contains(a) {
                let more = await ChapterWriter.statement(answer, female: female, engine: engine)
                c.text = c.isEdited ? c.text + "\n\n" + more : ChapterWriter.weave(more, about: answer.question, into: c.text)
            }
            c.used = given.map(\.0)
            if c.year == nil {
                let t = LifeTime.find(([transcript.plainText] + given.map(\.1.text)).joined(separator: "\n"))
                if !t.label.isEmpty { c.time = t.label; c.year = t.year }
            }
            if c.openQuestions.isEmpty {
                stages[id] = .analyzing(0.8, .views, loc("Придумываю вопросы"))
                c.questions += await ChapterWriter.questions(about: c.text, asked: c.questions, time: c.time, engine: engine)
            }
            // The user may have answered, skipped or edited something in the meantime.
            if let now = store.chapter(id, in: book.id) {
                if now.isEdited, now.text != old?.text { c.text = now.text; c.isEdited = true }
                if now.year != old?.year || now.time != old?.time { c.year = now.year; c.time = now.time }
                for q in now.questions { if let i = c.questions.firstIndex(where: { $0.id == q.id }) { c.questions[i] = q } }
            }
            store.setChapter(c, for: id, in: book.id)
        }
        try await translateQuestions(rec)
    }

    /// Whatever is still open about a recording is asked in the language of the interface.
    private func translateQuestions(_ rec: Recording) async throws {
        let words = QuestionTranslations.shared, russian = UILanguage.isRussian
        let open = (FollowUpStore.shared[rec.id]?.questions ?? []).filter { !$0.skipped }.map { ($0.text, $0.gap.plain(russian: russian)) }
            + NotebookStore.shared.holding(rec.id).filter(\.isLife).flatMap { NotebookStore.shared.chapter(rec.id, in: $0.id)?.questions ?? [] }.filter { !$0.skipped }.map { ($0.text, $0.aspect.plain(russian: russian)) }
        let missing = open.filter { words[$0.0] == nil }
        guard !missing.isEmpty, let engine = try await loadLanguageEngine(for: rec.id, language: "ru") else { return }
        stages[rec.id] = .analyzing(0.9, .views, loc("Думаю, всё ли понятно"))
        for (q, spare) in missing { words.keep(await FollowUpWriter.translate(q, russian: russian, engine: engine) ?? spare, for: q) }
    }

    /// Which notebook the recording fits by what it is about.
    private func guessNotebook(_ rec: Recording, _ engine: LLMEngine) async {
        let store = NotebookStore.shared
        guard rec.replyTo == nil, rec.transcript != nil, !store.isPlaced(rec.id) else { return }
        let id = rec.id
        stages[id] = .analyzing(0.95, .views, loc("Подбираю блокнот"))
        let pages = Dictionary(uniqueKeysWithValues: Set(store.notebooks.flatMap(\.entries).map(\.recording)).compactMap(recording).map { ($0.id, NotebookAdvisor.Page($0)) })
        do {
            let g = try await NotebookAdvisor.ask(.init(rec), notebooks: store.labelled, pages: pages, russian: UILanguage.isRussian, engine: engine)
            // Deleted while the model was thinking.
            if recording(id) != nil { store.guess(g, for: id) }
        } catch { print("[Murmur] no place found:", error) }
    }

    /// Looks for a notebook some time later, for recordings that were analysed before.
    func findPlace(for recording: Recording) {
        guard !queue.contains(where: { $0.id == recording.id && $0.kind == .place }), searched[recording.id] != NotebookAdvisor.shelves(NotebookStore.shared.labelled) else { return }
        // Whatever comes of it, not again until there are other notebooks or the app is started anew.
        searched[recording.id] = NotebookAdvisor.shelves(NotebookStore.shared.labelled)
        if stages[recording.id] == nil { stages[recording.id] = .queued }
        queue.append(Job(id: recording.id, kind: .place))
        pump()
    }

    /// Turned down anywhere, or answered in this very recording.
    private func unwanted(for rec: Recording) -> [String] {
        let answered = rec.itemStates.filter { $0.value.done }.keys.compactMap { $0.split(separator: ":", maxSplits: 1).last.map(String.init) }
        return FeedbackLog.rejectedTasks() + answered
    }

    private func analyze(_ rec: Recording) async throws {
        guard let transcript = rec.transcript else { return }
        guard transcript.plainText.filter(\.isLetter).count >= 10 else {
            // "Да, сделал" is a complete answer: there is just nothing to analyse in it.
            if rec.replyTo != nil { return }
            throw LLMError.unavailable(loc("В записи слишком мало распознанного текста для анализа. Попробуйте выбрать язык вручную или другую модель."))
        }
        // So is "Ты уже спрашивал": a summary with advice for three words is only noise.
        if rec.replyTo != nil, transcript.wordCount < 12 { return }
        let id = rec.id
        guard let engine = try await loadLanguageEngine(for: id, language: transcript.language) else { return }
        let summaryLang = UserDefaults.standard.string(forKey: Prefs.summaryLanguage) ?? "ru"
        let options = AnalysisOptions(perspectives: Prefs.perspectives(), outputLanguage: summaryLang == "same" ? nil : summaryLang, memory: memory(for: rec),
                                      said: rec.createdAt, speaker: rec.speaker, unwanted: unwanted(for: rec),
                                      guidance: ProfileStore.shared.profile.guidance,
                                      corrections: CorrectionStore.shared.book.promptHints(for: transcript.plainText, recording: id) + taste(for: rec).prompt,
                                      entityHead: EntityLearner.shared.head, confirmedNames: ProfileStore.shared.names.merging(EntityLearner.shared.confirmed) { $1 },
                                      added: contexts(of: id), gone: CorrectionStore.shared.book.gone(from: id), own: rec.analysis?.own)
        var analysis = try await AnalysisService.analyze(transcript: transcript, duration: rec.duration, engine: engine, options: options) { p, kind, label in
            Task { @MainActor in
                // A late callback must not bring back the stage of a finished job.
                if case .analyzing = self.stages[id] { self.stages[id] = .analyzing(p, kind, label) }
            }
        }
        // The model only follows the hints most of the time; this makes sure.
        CorrectionStore.shared.book.apply(to: &analysis, recording: id)
        ProfileStore.shared.profile.apply(to: &analysis)
        if rec.speaker != .me { ProfileStore.shared.profile.dropSelf(from: &analysis) }
        // The user may have rewritten it while the model was reading.
        analysis.keep(rec.analysis?.own)
        rec.analysis = analysis
        if !rec.hasCustomTitle, !analysis.title.isEmpty { rec.title = analysis.title }
        onText?(rec)
        await guessNotebook(rec, engine)
    }
}
