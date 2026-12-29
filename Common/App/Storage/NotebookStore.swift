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
    /// What the model thought of recordings that lie nowhere. Every device thinks for itself: this is not synced.
    private(set) var guesses: [UUID: NotebookAdvisor.Guess] = [:]

    @ObservationIgnored private let file: JSONFile<Saved>
    @ObservationIgnored private let guessFile: JSONFile<[UUID: NotebookAdvisor.Guess]>
    @ObservationIgnored private let sync: FolderSync

    init(root: URL = FileStore.root, sync: FolderSync? = nil) {
        self.sync = sync ?? .shared
        file = JSONFile("notebooks.json", in: root)
        guessFile = JSONFile("places.json", in: root)
        if let s = file.load() { notebooks = s.notebooks; alone = s.alone }
        guesses = guessFile.load() ?? [:]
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
        drop(id)
        sync.deleted(AppModel.notebookShelf, id.uuidString)
    }

    func put(_ recording: UUID, into id: UUID) {
        alone.remove(recording)
        change(id) { n in if !n.entries.contains(where: { $0.recording == recording }) { n.entries.append(.init(recording: recording)) } }
    }

    func take(_ recording: UUID, from id: UUID) { change(id) { $0.entries.removeAll { $0.recording == recording } } }

    func put(note: UUID, into id: UUID) {
        change(id) { n in if n.notes?.contains(where: { $0.note == note }) != true { n.notes = (n.notes ?? []) + [.init(note: note)] } }
    }

    /// Puts notes into the notebook of a path of documents, which is made if there is none. false: it could not be saved.
    func put(notes: [UUID], at path: String, created: Date) -> Bool {
        guard health != .locked else { return false }
        let id = Notebook.id(path: path), known = self[id] ?? at(path)
        var n = known ?? Notebook(path: path, created: created)
        let inside = Set(n.notes?.map(\.note) ?? [])
        n.notes = (n.notes ?? []) + notes.filter { !inside.contains($0) }.map { .init(note: $0) }
        if n != known { adopt(n) }
        return !failed
    }

    /// The one of that name, however it came to be.
    func at(_ path: String) -> Notebook? { notebooks.first { $0.path.localizedCaseInsensitiveCompare(NeonPlace.path(path)) == .orderedSame } }

    func take(note: UUID, from id: UUID) { change(id) { $0.notes?.removeAll { $0.note == note } } }

    func holding(note: UUID) -> [Notebook] { notebooks.filter { $0.notes?.contains { $0.note == note } == true } }

    func forget(note: UUID) { for n in holding(note: note) { take(note: note, from: n.id) } }

    func leaveAlone(_ recording: UUID) {
        alone.insert(recording)
        write()
    }

    func guess(_ g: NotebookAdvisor.Guess?, for recording: UUID) {
        guard guesses[recording] != g else { return }
        guesses[recording] = g
        guessFile.save(guesses)
    }

    func setChapter(_ c: Chapter, for recording: UUID, in id: UUID) {
        change(id) { n in if let i = n.entries.firstIndex(where: { $0.recording == recording }) { n.entries[i].chapter = c } }
    }

    func changeChapter(_ recording: UUID, in id: UUID, _ edit: (inout Chapter) -> Void) {
        guard var c = chapter(recording, in: id) else { return }
        edit(&c)
        setChapter(c, for: recording, in: id)
    }

    func forget(_ recording: UUID) {
        guess(nil, for: recording)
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

    /// The last change is not on the disk.
    @ObservationIgnored private var failed = false

    // MARK: From another device

    var health: SyncShelf.Health { file.health }

    func adopt(_ n: Notebook) {
        if let i = notebooks.firstIndex(where: { $0.id == n.id }) { notebooks[i] = n } else {
            notebooks.insert(n, at: notebooks.firstIndex { $0.created < n.created } ?? notebooks.endIndex)
        }
        write()
    }

    func adopt(alone all: Set<UUID>) {
        alone = all
        write()
    }

    func drop(_ id: UUID) {
        notebooks.removeAll { $0.id == id }
        write()
    }

    private func write() {
        failed = !file.save(Saved(notebooks: notebooks, alone: alone))
        // The last one was taken out by the user, not lost.
        if alone.isEmpty { sync.deleted(AppModel.placeShelf, "all") }
        sync.touched()
    }
}
