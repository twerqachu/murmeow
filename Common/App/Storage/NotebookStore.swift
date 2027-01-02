import Foundation
import Observation

/// Notebooks on disk, apart from the recordings themselves.
@MainActor
@Observable
final class NotebookStore {
    static let shared = NotebookStore()

    private struct Saved: Codable { var notebooks: [Notebook] = []; var alone: Set<UUID> = [] }

    private(set) var notebooks: [Notebook] = [] { didSet { above = Notebook.places(notebooks) } }
    /// The notebook around each one that lies in another.
    private var above: [UUID: UUID] = [:]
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
        if let s = file.load() { notebooks = Self.nested(s.notebooks); alone = s.alone }
        above = Notebook.places(notebooks)
        guesses = guessFile.load() ?? [:]
    }

    subscript(id: UUID) -> Notebook? { notebooks.first { $0.id == id } }
    func holding(_ recording: UUID) -> [Notebook] { notebooks.filter { $0.entries.contains { $0.recording == recording } } }
    func isPlaced(_ recording: UUID) -> Bool { alone.contains(recording) || notebooks.contains { $0.entries.contains { $0.recording == recording } } }
    func chapter(_ recording: UUID, in notebook: UUID) -> Chapter? { self[notebook]?.entries.first { $0.recording == recording }?.chapter }

    /// `parent` is the notebook it is made in.
    @discardableResult
    func create(_ name: String, isLife: Bool, in parent: UUID? = nil) -> Notebook {
        let n = Notebook(name: name, isLife: isLife, parent: parent.flatMap { self[$0]?.id })
        notebooks = Self.nested([n] + notebooks)
        write()
        return self[n.id] ?? n
    }

    // MARK: One in another

    /// The notebook it lies in.
    func parent(of id: UUID) -> Notebook? { above[id].flatMap { self[$0] } }

    /// The notebooks in this one; those on the shelf itself for nil.
    func children(of id: UUID?) -> [Notebook] { notebooks.filter { above[$0.id] == id } }

    /// Everything below it, each followed by what it holds.
    func below(_ id: UUID?) -> [Notebook] { children(of: id).flatMap { [$0] + below($0.id) } }

    /// Its name with those around it: "Дом / Сад".
    func label(_ id: UUID) -> String {
        var names: [String] = [], at: UUID? = id
        while let n = at.flatMap({ self[$0] }) { names.insert(n.name, at: 0); at = above[n.id] }
        return names.joined(separator: " / ")
    }

    /// The same as a path of documents.
    func path(_ id: UUID) -> String { NeonPlace.path(label(id)) }

    /// All of them, named in full, for lists where they stand in one row.
    var labelled: [Notebook] { below(nil).map { var n = $0; n.name = label(n.id); return n } }

    /// With what lies in the notebooks below it, without their chapters. A book about a life stays what it is.
    func whole(_ n: Notebook) -> Notebook {
        let inner = n.isLife ? [] : below(n.id)
        guard !inner.isEmpty else { return n }
        var all = n, recordings = Set(n.entries.map(\.recording)), pages = Set(n.notes?.map(\.note) ?? [])
        for e in inner.flatMap(\.entries) where recordings.insert(e.recording).inserted { all.entries.append(.init(recording: e.recording, added: e.added)) }
        for p in inner.flatMap({ $0.notes ?? [] }) where pages.insert(p.note).inserted { all.notes = (all.notes ?? []) + [p] }
        return all
    }

    func canMove(_ id: UUID, into target: UUID) -> Bool { id != target && above[id] != target && !below(id).contains { $0.id == target } }

    /// nil puts it on the shelf.
    func move(_ id: UUID, into target: UUID?) {
        if let target { guard self[target] != nil, canMove(id, into: target) else { return } }
        change(id) { $0.parent = target ?? id }
    }

    /// "Дом / Сад" made from a path, or by an earlier Murmeow, goes into "Дом" where there is one. Only if nobody has said where it lies.
    /// Every device comes to the same.
    private static func nested(_ all: [Notebook]) -> [Notebook] {
        guard all.contains(where: { $0.parent == nil && $0.name.contains("/") }) else { return all }
        var all = all
        // The short ones first: they may hold the longer ones.
        for id in all.filter({ $0.parent == nil }).map({ (id: $0.id, parts: NeonPlace.path($0.name).split(separator: "/").map(String.init)) }).filter({ $0.parts.count > 1 }).sorted(by: { $0.parts.count < $1.parts.count }) {
            for k in (1..<id.parts.count).reversed() {
                let path = id.parts.prefix(k).joined(separator: "/")
                guard let around = find(path, in: all), around.id != id.id, let i = all.firstIndex(where: { $0.id == id.id }) else { continue }
                all[i].parent = around.id
                // It would hold itself.
                if Notebook.places(all)[id.id] == nil { all[i].parent = nil; continue }
                all[i].name = id.parts.dropFirst(k).joined(separator: " / ")
                break
            }
        }
        return all
    }

    /// The one of a path: made for it, or else the one of that name.
    private static func find(_ path: String, in all: [Notebook]) -> Notebook? {
        let id = Notebook.id(path: path)
        if let n = all.first(where: { $0.id == id }) { return n }
        let around = Notebook.places(all), names = Dictionary(all.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        return all.first { n in
            var full = n.name, at = n.id
            while let next = around[at] { full = (names[next] ?? "") + "/" + full; at = next }
            return NeonPlace.path(full).localizedCaseInsensitiveCompare(NeonPlace.path(path)) == .orderedSame
        }
    }

    func rename(_ id: UUID, to name: String) { change(id) { $0.name = name } }

    func setCover(_ c: NotebookCover, for id: UUID) { change(id) { $0.cover = c } }

    /// The recordings stay in the library, and the notebooks in it move up to where it was.
    func delete(_ id: UUID) {
        let up = above[id], inner = children(of: id).map(\.id)
        for i in notebooks.indices where inner.contains(notebooks[i].id) { notebooks[i].parent = up ?? notebooks[i].id }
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
        let known = at(path)
        var n = known ?? Notebook(path: path, created: created)
        let inside = Set(n.notes?.map(\.note) ?? [])
        n.notes = (n.notes ?? []) + notes.filter { !inside.contains($0) }.map { .init(note: $0) }
        if n != known { adopt(n) }
        return !failed
    }

    /// The one of that path, however it came to be.
    func at(_ path: String) -> Notebook? { Self.find(path, in: notebooks) }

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
        var all = notebooks
        if let i = all.firstIndex(where: { $0.id == n.id }) { all[i] = n } else {
            all.insert(n, at: all.firstIndex { $0.created < n.created } ?? all.endIndex)
        }
        notebooks = Self.nested(all)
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
