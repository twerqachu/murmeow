import Foundation
import Observation

/// Notebooks on disk, apart from the recordings themselves.
@MainActor
@Observable
final class NotebookStore {
    static let shared = NotebookStore()

    private struct Saved: Codable { var notebooks: [Notebook] = []; var alone: Set<UUID> = [] }

    private(set) var notebooks: [Notebook] = []
    /// Recordings the user wants in no notebook.
    private(set) var alone: Set<UUID> = []
    /// Set while the recorder is open to tell something for this notebook.
    var recordingInto: UUID?
    /// What the model thought of recordings that share no words with any notebook; nil inside means nothing fits.
    @ObservationIgnored private(set) var guesses: [UUID: UUID?] = [:]

    @ObservationIgnored private let url = FileStore.root.appending(path: "notebooks.json")

    private init() {
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Saved.self, from: data) { notebooks = s.notebooks; alone = s.alone }
    }

    subscript(id: UUID) -> Notebook? { notebooks.first { $0.id == id } }
    func holding(_ recording: UUID) -> [Notebook] { notebooks.filter { $0.entries.contains { $0.recording == recording } } }
    func isPlaced(_ recording: UUID) -> Bool { alone.contains(recording) || notebooks.contains { $0.entries.contains { $0.recording == recording } } }
    func chapter(_ recording: UUID, in notebook: UUID) -> Chapter? { self[notebook]?.entries.first { $0.recording == recording }?.chapter }

    @discardableResult
    func create(_ name: String, isLife: Bool) -> Notebook {
        let n = Notebook(name: name, isLife: isLife)
        notebooks.insert(n, at: 0)
        write()
        return n
    }

    func rename(_ id: UUID, to name: String) { change(id) { $0.name = name } }

    func setCover(_ c: NotebookCover, for id: UUID) { change(id) { $0.cover = c } }

    /// The recordings stay in the library.
    func delete(_ id: UUID) {
        notebooks.removeAll { $0.id == id }
        write()
    }

    func put(_ recording: UUID, into id: UUID) {
        alone.remove(recording)
        change(id) { n in if !n.entries.contains(where: { $0.recording == recording }) { n.entries.append(.init(recording: recording)) } }
    }

    func take(_ recording: UUID, from id: UUID) { change(id) { $0.entries.removeAll { $0.recording == recording } } }

    func leaveAlone(_ recording: UUID) {
        alone.insert(recording)
        write()
    }

    func guess(_ notebook: UUID?, for recording: UUID) { guesses[recording] = .some(notebook) }

    func setChapter(_ c: Chapter, for recording: UUID, in id: UUID) {
        change(id) { n in if let i = n.entries.firstIndex(where: { $0.recording == recording }) { n.entries[i].chapter = c } }
    }

    func changeChapter(_ recording: UUID, in id: UUID, _ edit: (inout Chapter) -> Void) {
        guard var c = chapter(recording, in: id) else { return }
        edit(&c)
        setChapter(c, for: recording, in: id)
    }

    func forget(_ recording: UUID) {
        alone.remove(recording)
        for i in notebooks.indices {
            notebooks[i].entries.removeAll { $0.recording == recording }
            // It may have been an answer: its question is open again.
            for j in notebooks[i].entries.indices {
                for k in notebooks[i].entries[j].chapter?.questions.indices ?? 0..<0 where notebooks[i].entries[j].chapter?.questions[k].answer == recording {
                    notebooks[i].entries[j].chapter?.questions[k].answer = nil
                }
            }
        }
        write()
    }

    private func change(_ id: UUID, _ edit: (inout Notebook) -> Void) {
        guard let i = notebooks.firstIndex(where: { $0.id == id }) else { return }
        var n = notebooks[i]
        edit(&n)
        guard n != notebooks[i] else { return }
        notebooks[i] = n
        write()
    }

    private func write() { try? JSONEncoder().encode(Saved(notebooks: notebooks, alone: alone)).write(to: url, options: .atomic) }
}
