import Foundation
import Observation

/// The user's answers about people and connections, on disk. Never leaves the device by itself.
@MainActor
@Observable
final class GraphStore {
    static let shared = GraphStore()
    private(set) var answers: [String: GraphAnswer] = [:]

    @ObservationIgnored private let url = FileStore.root.appending(path: "graph-answers.json")

    private init() {
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([GraphAnswer].self, from: data) {
            answers = Dictionary(saved.map { ($0.id, $0) }) { $1 }
        }
    }

    func save(_ a: GraphAnswer) {
        answers[a.id] = a
        write()
    }

    /// The old ones stay: undoing the rename brings them back.
    func rename(_ from: String, to: String) {
        for a in answers.values.compactMap({ $0.renaming(from, to: to) }) where answers[a.id] == nil { answers[a.id] = a }
        write()
    }

    private func write() {
        try? JSONEncoder().encode(answers.values.sorted { $0.date < $1.date }).write(to: url, options: .atomic)
    }
}
