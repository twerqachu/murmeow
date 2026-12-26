import Foundation
import Observation

/// Questions about earlier recordings and what was learned from the answers, apart from the recordings themselves.
@MainActor
@Observable
final class FollowUpStore {
    static let shared = FollowUpStore()

    private(set) var all: [UUID: FollowUp] = [:]
    /// Answers shown with the recording they belong to instead of on their own.
    private(set) var answers: Set<UUID> = []

    @ObservationIgnored private let url = FileStore.root.appending(path: "followups.json")

    private init() {
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode([FollowUp].self, from: data) { all = Dictionary(s.map { ($0.recording, $0) }, uniquingKeysWith: { a, _ in a }) }
        collect()
    }

    subscript(id: UUID) -> FollowUp? { all[id] }

    /// The one that has waited longest comes first; what follows from an answer goes to the end.
    var open: [(recording: UUID, question: FollowUp.Question)] {
        all.values.compactMap { f in f.open.map { (f.recording, $0) } }.sorted { ($0.question.asked, $0.recording.uuidString) < ($1.question.asked, $1.recording.uuidString) }
    }

    func change(_ recording: UUID, _ edit: (inout FollowUp) -> Void) {
        var f = all[recording] ?? FollowUp(recording: recording)
        edit(&f)
        guard f != all[recording] else { return }
        all[recording] = f
        write()
    }

    func answer(_ recording: UUID, _ text: String, with answer: UUID) {
        guard all[recording] != nil else { return }
        change(recording) { f in if let i = f.questions.firstIndex(where: { $0.text == text }) { f.questions[i].answer = answer; f.questions[i].skipped = false; f.questions[i].closed = .now } }
    }

    func skip(_ question: UUID, of recording: UUID) {
        change(recording) { f in
            guard let i = f.questions.firstIndex(where: { $0.id == question }) else { return }
            f.questions[i].skipped = true
            f.questions[i].closed = .now
            f.checked = .now
            if f.isExhausted { f.isWhole = true }
        }
    }

    func forget(_ recording: UUID) {
        all[recording] = nil
        for (id, f) in all where f.questions.contains(where: { $0.answer == recording }) {
            var f = f
            // The question is open again.
            for i in f.questions.indices where f.questions[i].answer == recording { f.questions[i].answer = nil; f.questions[i].fact = nil; f.questions[i].closed = nil }
            all[id] = f
        }
        write()
    }

    private func collect() { answers = Set(all.values.flatMap { $0.questions.compactMap(\.answer) }) }

    private func write() {
        collect()
        try? JSONEncoder().encode(all.values.sorted { $0.recording.uuidString < $1.recording.uuidString }).write(to: url, options: .atomic)
    }
}
