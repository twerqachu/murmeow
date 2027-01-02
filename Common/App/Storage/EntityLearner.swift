import Foundation
import Observation

/// The user's answers about names and the last layer trained on them. Both stay on the device.
@MainActor
@Observable
final class EntityLearner {
    static let shared = EntityLearner()
    private(set) var answers: [EntityAnswer] = []
    private(set) var report: EntityTrainer.Report?
    private(set) var training = false
    /// nil while the model is as it came.
    private(set) var head: EntityModel.Head?

    @ObservationIgnored private let answersFile = JSONFile<[EntityAnswer]>("entity-answers.json")
    @ObservationIgnored private let headURL = FileStore.root.appending(path: "entity-head.json")

    private struct Saved: Codable { var head: EntityModel.Head?; var report: EntityTrainer.Report; var base: Int }

    private init() {
        if let a = answersFile.load() { answers = a }
        if let d = try? Data(contentsOf: headURL), let s = try? JSONDecoder().decode(Saved.self, from: d) {
            // A layer trained for another version of the model means nothing to this one.
            if s.base == Self.version { head = s.head; report = s.report }
        }
    }

    private static let version = EntityModel.shared.map { Int($0.base.w.reduce(0, +) * 1000) } ?? 0

    // MARK: Old recordings

    /// Not in the preferences: it belongs to this library.
    @ObservationIgnored private let readURL = FileStore.root.appending(path: "entity-read")
    var hasRead: Bool { (try? String(contentsOf: readURL, encoding: .utf8)) == "\(Self.version)" }
    func markRead() {
        try? "\(Self.version)".write(to: readURL, atomically: true, encoding: .utf8)
        try? FileManager.default.removeItem(at: partURL)
    }

    /// Which recordings have been read, while not all of them have: the app may be closed in the middle.
    private struct Part: Codable { var version: Int; var read: Set<UUID> }
    @ObservationIgnored private let partURL = FileStore.root.appending(path: "entity-read-part.json")
    var readSoFar: Set<UUID> {
        guard let p = (try? Data(contentsOf: partURL)).flatMap({ try? JSONDecoder().decode(Part.self, from: $0) }), p.version == Self.version else { return [] }
        return p.read
    }
    func markRead(_ ids: [UUID]) { try? JSONEncoder().encode(Part(version: Self.version, read: readSoFar.union(ids))).write(to: partURL, options: .atomic) }
    /// From the beginning, and again at the next launch if this one does not come to the end.
    func startReading() { for u in [readURL, partURL] { try? FileManager.default.removeItem(at: u) } }

    var useful: Int { answers.filter { $0.verdict != .unsure }.count }
    /// Names the user has settled. One said to be just a word somewhere is not settled.
    var confirmed: [String: EntityModel.Kind] {
        var out: [String: EntityModel.Kind] = [:], doubtful = Set<String>()
        for a in answers {
            let k = CorrectionBook.key(a.question.name)
            if case .kind(let kind) = a.verdict {
                if let was = out[k], was != kind { doubtful.insert(k) }
                out[k] = kind
            } else if a.verdict == .nothing { doubtful.insert(k) }
        }
        return out.filter { !doubtful.contains($0.key) && $0.value != .date }
    }

    var answered: Set<String> { Set(answers.map(\.question.id)) }

    func save(_ a: EntityAnswer) {
        answers.removeAll { $0.question.id == a.question.id }
        answers.append(a)
        write()
    }

    func forget(_ recording: UUID) {
        guard answers.contains(where: { $0.question.recordingID == recording }) else { return }
        answers.removeAll { $0.question.recordingID == recording }
        write()
    }

    private func write() { answersFile.save(answers) }

    /// Back to the model as it came; the answers stay.
    func reset() {
        head = nil
        report = nil
        try? FileManager.default.removeItem(at: headURL)
    }

    /// False when there is nothing to learn from yet.
    func train() async -> Bool {
        guard !training, let model = EntityModel.shared, useful >= 5 else { return false }
        training = true
        defer { training = false }
        let answers = answers
        let (head, report) = await Task.detached(priority: .userInitiated) { EntityTrainer.train(model, Self.examples(answers, model)) }.value
        self.head = report.kept ? head : self.head
        self.report = report
        try? JSONEncoder().encode(Saved(head: self.head, report: report, base: Self.version)).write(to: headURL, options: .atomic)
        return report.kept
    }

    nonisolated static func examples(_ answers: [EntityAnswer], _ model: EntityModel) -> [EntityTrainer.Example] {
        var out: [EntityTrainer.Example] = []
        for (words, group) in Dictionary(grouping: answers.filter { $0.verdict != .unsure }, by: \.question.words) {
            let x = model.features(words), d = EntityModel.width
            for a in group {
                let q = a.question
                for i in q.from...max(q.from, q.to) where i < words.count {
                    let allowed: Set<Int> = switch a.verdict {
                    case .kind(let k): EntityTrainer.allowed(k, first: i == q.from)
                    case .nothing: [0]
                    default: EntityTrainer.not(q.kind)
                    }
                    out.append(.init(x: Array(x[i * d..<(i + 1) * d]), allowed: allowed, name: CorrectionBook.key(q.name)))
                }
            }
        }
        // Dictionaries come in any order; training must not depend on it.
        return out.sorted { ($0.name, $0.x[0]) < ($1.name, $1.x[0]) }
    }

    /// For the dataset: a sentence, the name in it and what it is.
    var lines: String {
        answers.compactMap { a -> String? in
            let label: String
            switch a.verdict {
            case .kind(let k): label = k.rawValue
            case .nothing: label = "none"
            case .not: label = "not_" + a.question.kind.rawValue
            case .unsure: return nil
            }
            let o: [String: Any] = ["type": "entity", "recording": a.question.recordingID.uuidString, "words": a.question.words, "from": a.question.from, "to": a.question.to,
                                    "suggested": a.question.kind.rawValue, "label": label]
            return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])).map { String(decoding: $0, as: UTF8.self) + "\n" }
        }.joined()
    }
}
