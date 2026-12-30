import Foundation

/// What a recording says, without its sound, for reading in the browser. Goes to the Neon database only when the user has
/// asked for it, see `FolderSync.takesTexts`, and only from the apps to there: nothing is ever read back.
struct RecordingText: Codable, Equatable, Sendable {
    struct Task: Codable, Equatable, Sendable { var text: String; var done: Bool }
    struct Promise: Codable, Equatable, Sendable { var mine: Bool; var person: String; var text: String; var due: Date?; var done: Bool }
    struct Moment: Codable, Equatable, Sendable { var time: Double?; var text: String }
    struct Line: Codable, Equatable, Sendable { var start: Double; var who: String?; var text: String }

    var id: String
    var title: String
    var created: Date
    var duration: Double
    var source: String
    var isFavorite: Bool
    /// The recording this one answers.
    var answers: String?
    var short: String
    var summary: [String]
    var tasks: [Task]
    var promises: [Promise]
    var moments: [Moment]
    var tags: [String]
    /// `SquareArt` lines of its picture.
    var squares: [String]?
    var said: [Line]

    /// nil while there are no words.
    init?(_ r: SyncRecord) {
        func read<T: Decodable>(_ d: Data?, _ t: T.Type) -> T? { d.flatMap { try? JSONDecoder().decode(t, from: $0) } }
        // Postgres takes no zero in JSON.
        func clean(_ s: String) -> String { s.replacingOccurrences(of: "\0", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
        guard let t = read(r.transcript, Transcript.self) else { return nil }
        let many = Set(t.segments.compactMap(\.speaker)).count > 1
        said = t.segments.map { .init(start: $0.start, who: many ? $0.speaker.map(clean) : nil, text: clean($0.text)) }.filter { !$0.text.isEmpty }
        guard !said.isEmpty else { return nil }
        let a = read(r.analysis, RecordingAnalysis.self), states = read(r.states, [String: ItemState].self) ?? [:]
        func state(_ k: ItemKind, _ s: String) -> ItemState { states[ItemState.key(k, s)] ?? ItemState() }
        func tasks(_ k: ItemKind, _ all: [String]) -> [Task] {
            // What the user has turned down is not shown.
            all.compactMap { let s = state(k, $0); return s.rating == -1 ? nil : Task(text: clean($0), done: s.done) }
        }
        id = r.id.uuidString; title = clean(r.title); created = r.createdAt; duration = r.duration; source = r.source; isFavorite = r.isFavorite
        answers = read(r.replyTo, ReplyTarget.self)?.recordingID.uuidString
        short = clean(a?.tldr ?? "")
        summary = (a?.summary ?? []).map(clean)
        self.tasks = tasks(.action, a?.actionItems ?? []) + tasks(.followUp, a?.followUps ?? [])
        promises = (read(r.promises, [Murmur.Promise].self) ?? []).compactMap {
            let s = state(.promise, $0.stateKey)
            return s.rating == -1 ? nil : Promise(mine: $0.mine, person: clean($0.person), text: clean($0.text), due: $0.due, done: s.done)
        }
        moments = (a?.keyMoments ?? []).map { .init(time: $0.time, text: clean($0.text)) }
        tags = (a?.tags ?? []).map(clean)
        squares = read(r.picture, Picture.self)?.squares
    }

    /// Written the same way for the same content. By the id of the recording.
    @concurrent static func all(_ records: [SyncRecord]) async -> [String: Data] {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return Dictionary(records.compactMap { r in RecordingText(r).flatMap { try? e.encode($0) }.map { (r.id.uuidString, $0) } }) { a, _ in a }
    }
}

/// A place that takes them.
protocol TextPlace: Sendable {
    func texts() async throws -> Set<String>
    func put(texts: [String: Data]) async throws
    /// nil: all of them.
    func erase(texts: Set<String>?) async throws
}
