import Foundation
import SwiftData

@Model
final class Recording {
    enum Source: String, Codable { case recorded, imported, typed }

    @Attribute(.unique) var id: UUID
    var title: String
    var hasCustomTitle: Bool
    var createdAt: Date
    var duration: Double
    var sourceRaw: String
    var originalFileName: String?
    var isFavorite: Bool
    /// Seconds where the user tapped "mark" while recording.
    var markers: [Double]
    /// ~96 normalized bars for list cards.
    var waveform: [Float]
    /// Language requested for transcription ("auto", "ru", "en", …).
    var requestedLanguage: String

    // JSON blobs keep the schema simple and migration-proof.
    var transcriptData: Data?
    var transcriptHistoryData: Data?
    var analysisData: Data?
    /// Per-item user state (done, rating) for tasks, follow-ups and other analysis items.
    var itemStateData: Data?
    /// Set when this recording answers a task or follow-up from another one.
    var replyToData: Data?
    /// Whose voice it is, see `Speaker`; nil while the user hasn't said.
    var speakerRaw: String?
    /// Promises found in the transcript; nil when nobody has looked yet.
    var promisesData: Data?
    /// What is drawn for this recording, see `Picture`; nil when nothing is.
    var pictureData: Data?

    init(id: UUID = UUID(), title: String, createdAt: Date = .now, duration: Double, source: Source,
         originalFileName: String? = nil, markers: [Double] = [], waveform: [Float] = [], requestedLanguage: String = "auto") {
        self.id = id
        self.title = title
        self.hasCustomTitle = false
        self.createdAt = createdAt
        self.duration = duration
        self.sourceRaw = source.rawValue
        self.originalFileName = originalFileName
        self.isFavorite = false
        self.markers = markers
        self.waveform = waveform
        self.requestedLanguage = requestedLanguage
    }

    var source: Source { Source(rawValue: sourceRaw) ?? .recorded }

    /// Notes are the user's own voice until said otherwise; an imported file can be anyone's.
    var speaker: Speaker? {
        get { Speaker(raw: speakerRaw) ?? (source == .imported ? nil : .me) }
        set { speakerRaw = newValue?.raw }
    }

    var promises: [Promise] {
        get { Decoded.read(promisesData, as: [Promise].self) ?? [] }
        set { promisesData = try? JSONEncoder().encode(newValue) }
    }

    func state(_ p: Promise) -> ItemState { state(.promise, p.stateKey) }

    func updateState(_ p: Promise, _ change: (inout ItemState) -> Void) { updateState(.promise, p.stateKey, change) }

    /// Changes when anything the graph is made of does.
    var graphKey: Int {
        var h = Hasher()
        h.combine(title); h.combine(speakerRaw)
        // Hashing `Data` looks only at its beginning. All of the bytes are quicker to go through than to decode.
        for d in [transcriptData, analysisData, promisesData, itemStateData] { h.combine(d?.count); d?.withUnsafeBytes { h.combine(bytes: $0) } }
        return h.finalize()
    }

    /// Neither done nor rejected.
    var openPromises: [Promise] { promises.filter { let s = state($0); return !s.done && s.rating != -1 } }

    /// Says something, is mentioned or owes something here. Takes a `CorrectionBook.key`.
    func concerns(_ person: String) -> Bool {
        speaker?.name.map(CorrectionBook.key) == person
            || promises.contains { CorrectionBook.key($0.person) == person }
            || analysis?.entities.contains { $0.kind == .person && CorrectionBook.key($0.name) == person } == true
    }

    var audioURL: URL { FileStore.audioURL(for: id) }

    var pictureURL: URL { FileStore.pictureURL(for: id) }

    var picture: Picture? {
        get { Decoded.read(pictureData, as: Picture.self) }
        set { pictureData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    /// The user took the picture away. Unlike nil it says that none is wanted, on other devices too.
    static let noPicture = Data("null".utf8)

    var transcript: Transcript? {
        get { Decoded.read(transcriptData, as: Transcript.self) }
        set { transcriptData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    var transcriptHistory: [Transcript] {
        get { Decoded.read(transcriptHistoryData, as: [Transcript].self) ?? [] }
        set { transcriptHistoryData = try? JSONEncoder().encode(newValue) }
    }

    var analysis: RecordingAnalysis? {
        get { Decoded.read(analysisData, as: RecordingAnalysis.self) }
        set { analysisData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    var itemStates: [String: ItemState] {
        get { Decoded.read(itemStateData, as: [String: ItemState].self) ?? [:] }
        set { itemStateData = try? JSONEncoder().encode(newValue) }
    }

    func state(_ kind: ItemKind, _ text: String) -> ItemState {
        itemStates[ItemState.key(kind, text)] ?? ItemState()
    }

    func updateState(_ kind: ItemKind, _ text: String, _ change: (inout ItemState) -> Void) {
        var all = itemStates
        var s = all[ItemState.key(kind, text)] ?? ItemState()
        change(&s)
        all[ItemState.key(kind, text)] = s
        itemStates = all
    }

    var replyTo: ReplyTarget? {
        get { Decoded.read(replyToData, as: ReplyTarget.self) }
        set { replyToData = newValue.flatMap { try? JSONEncoder().encode($0) } }
    }

    /// Answers typed as text have no sound.
    var hasAudio: Bool { source != .typed }

    /// Replace the current transcript, keeping the previous one restorable.
    func setNewTranscript(_ t: Transcript) {
        if let current = transcript {
            var history = transcriptHistory
            history.insert(current, at: 0)
            transcriptHistory = Array(history.prefix(10))
        }
        transcript = t
    }

    func restoreTranscript(_ t: Transcript) {
        var history = transcriptHistory.filter { $0.id != t.id }
        if let current = transcript { history.insert(current, at: 0) }
        transcriptHistory = history
        transcript = t
    }

    /// A title the app made up itself follows the language of the interface; everyone else's words stay as they are.
    @MainActor var shownTitle: String {
        if hasCustomTitle { return title }
        if title.hasPrefix("Ответ: ") || title.hasPrefix("Reply: "), let q = replyTo { return loc("Ответ: \(QuestionTranslations.shared.shown(q))") }
        if analysisData == nil, title.wholeMatch(of: /(?:Запись|Recording) .*\d\d?:\d\d.*/) != nil { return Self.defaultTitle(for: createdAt) }
        return title
    }

    static func defaultTitle(for date: Date) -> String {
        loc("Запись \(date.formatted(.dateTime.day().month(.abbreviated).hour().minute()))")
    }
}

enum ItemKind: String, Codable, CaseIterable {
    case action, followUp = "follow_up", entity, tag, summary, moment, perspective, analysis, promise, memory, question
    /// What the user adds to a recording unasked.
    case context

    var title: String {
        switch self {
        case .action: loc("задача")
        case .followUp: loc("фоллоуап")
        case .entity: loc("сущность")
        case .tag: loc("тег")
        case .summary: loc("пункт сводки")
        case .moment: loc("момент")
        case .perspective: loc("взгляд")
        case .analysis: loc("анализ")
        case .promise: loc("обещание")
        case .memory: loc("вопрос о прошлом")
        case .question: loc("вопрос к записи")
        case .context: loc("контекст")
        }
    }
}

/// The task or follow-up a recording answers, with enough context to make sense of "да, в пятницу".
struct ReplyTarget: Codable, Hashable, Identifiable {
    /// Every addition to a recording stands in one place of its branch.
    static func context(of r: Recording) -> ReplyTarget { .init(recordingID: r.id, kind: .context, text: "context", sourceTitle: r.title) }

    var id: String { recordingID.uuidString + ItemState.key(kind, text) }
    var recordingID: UUID
    var kind: ItemKind
    var text: String
    var sourceTitle: String
}

struct ItemState: Codable, Hashable {
    /// Closed: answered or marked as already done.
    var done = false
    /// The recording that answers this item.
    var replyID: UUID?
    /// +1 useful, -1 not useful, nil not rated.
    var rating: Int?

    static func key(_ kind: ItemKind, _ text: String) -> String {
        kind.rawValue + ":" + text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}
