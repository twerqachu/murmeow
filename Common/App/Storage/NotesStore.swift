import CryptoKit
import Foundation
import Observation

/// The notes, in `notes.json`. The words of locked ones are in memory only while the vault is open, and reach the disk only
/// sealed; so do they go to the other devices. They are not in the search over recordings, in the models' prompts or in widgets.
@MainActor
@Observable
final class NotesStore {
    static let shared = NotesStore(root: FileStore.root, safe: DeviceSafe())

    struct File: Codable { var version = 1; var notes: [Note] = []; var vaults: [NoteVault.Header]?; /* before there could be several */ var vault: NoteVault.Header? }

    private(set) var notes: [Note] = []
    /// Usually one. A second one comes from a device that had made its own before the two met.
    private(set) var vaults: [NoteVault.Header] = []
    /// Something could not be written to the disk.
    private(set) var failed = false
    private var keys: [UUID: SymmetricKey] = [:]
    /// Grows when pictures have come from another device.
    private(set) var arrivals = 0
    private var opened: [UUID: NoteText] = [:]
    /// Encrypted in the web version, in memory only while the vault is open.
    private(set) var fromWeb: [WebNote] = []
    /// Why they could not be brought.
    private(set) var webTrouble: String?
    @ObservationIgnored private var dirty: Set<UUID> = []
    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var later: Task<Void, Never>?
    /// Being typed in: what comes from other devices waits.
    @ObservationIgnored private(set) var editing: Set<UUID> = []
    /// When something was last typed: an editor that only stands open keeps nothing waiting.
    @ObservationIgnored private var typed: [UUID: Date] = [:]
    static let pause: TimeInterval = 6
    /// Changed since they were last handed out to be sent: what they say now nobody else has seen.
    @ObservationIgnored private var unseen: Set<UUID> = []
    @ObservationIgnored private var editedPictures: [UUID: Set<UUID>] = [:]
    /// Grows with every locking: an answer to Face ID that comes after it no longer counts.
    @ObservationIgnored private var locks = 0
    @ObservationIgnored private let file: JSONFile<File>
    @ObservationIgnored private let root: URL
    @ObservationIgnored private let safe: any KeySafe
    /// Hears what was changed and deleted, and passes it on to the other places.
    @ObservationIgnored private let sync: FolderSync

    @ObservationIgnored private let books: NotebookStore

    init(root: URL, safe: any KeySafe, sync: FolderSync? = nil, books: NotebookStore? = nil) {
        (self.root, self.safe, self.sync, self.books) = (root, safe, sync ?? .shared, books ?? .shared)
        file = JSONFile("notes.json", in: root)
        guard let f = file.load() else { return }
        vaults = (f.vaults ?? f.vault.map { [$0] } ?? []).sorted(by: NoteVault.Header.order)
        notes = f.notes
        for i in notes.indices where notes[i].isLocked && notes[i].vault == nil { notes[i].vault = f.vault?.id }
    }

    var isOpen: Bool { !keys.isEmpty }
    /// The one new notes go into. Only one whose key is here: what another device or a server says cannot make this one
    /// seal anything under a key it has not got from the user.
    var vault: NoteVault.Header? { current.first { keys[$0.id] != nil } ?? current.first ?? vaults.first }
    /// Those a newer code has not put out of use.
    private var current: [NoteVault.Header] { let old = retired; return vaults.filter { !old.contains($0.id) } }
    private var retired: Set<UUID> { Set(vaults.flatMap { $0.replaces ?? [] }) }
    /// Other versions of locked notes that wait for the key.
    var waiting: [Note] { notes.filter { $0.waits == true } }
    /// Locked on another device under a key that is not here.
    var foreign: [Note] { isOpen ? locked.filter { n in n.vault.map { keys[$0] == nil } ?? true } : [] }
    var locked: [Note] { notes.filter(\.isLocked).sorted(by: Self.order) }
    var plain: [Note] { notes.filter { !$0.isLocked && $0.waits != true }.sorted(by: Self.order) }
    private static func order(_ a: Note, _ b: Note) -> Bool { a.pinned != b.pinned ? a.pinned : a.modified > b.modified }

    subscript(id: UUID) -> Note? { notes.first { $0.id == id } }

    /// nil for a locked note while the vault is closed, or when it cannot be opened.
    func text(_ id: UUID) -> NoteText? { opened[id] ?? self[id].flatMap { $0.waits == true ? nil : $0.text } }

    func title(_ id: UUID) -> String {
        let t = text(id)?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? loc("Без названия") : t
    }

    // MARK: Changing

    /// `book`: the notebook it is written for. In the shared database its document lies under that name.
    @discardableResult
    func create(_ text: NoteText = .init(), in book: UUID? = nil) -> UUID {
        let path = book.map { books.path($0) } ?? ""
        return create(text, folder: path, shelved: path) { if let book { books.put(note: $0, into: book) } }
    }

    #if DEBUG
    /// For `DemoLibrary`: a note of another day.
    func add(demo n: Note) { notes.append(n); touch() }
    #endif

    /// The same for a path, whose notebook may have to be made first.
    @discardableResult
    func create(_ text: NoteText, folder: String) -> UUID { create(text, folder: folder, shelved: nil) { _ in shelve() } }

    private func create(_ text: NoteText, folder: String, shelved: String?, then: (UUID) -> Void) -> UUID {
        let n = Note(folder: folder, shelved: folder.isEmpty ? nil : shelved, text: text, pictures: Self.pictures(text))
        notes.append(n)
        touch()
        then(n.id)
        return n.id
    }

    /// Folders are notebooks: a note that came with a path, from a time before that, from Pumice or from imported files, goes into
    /// the notebook of the path, once. If its document has moved, it leaves the notebook of the old one. What the user takes
    /// out of a notebook stays out.
    func shelve() {
        let loose = notes.filter { !$0.isLocked && $0.waits != true && !$0.folder.isEmpty && $0.shelved != $0.folder }
        guard !loose.isEmpty, file.health != .locked else { return }
        // The oldest first: it gives a new notebook its name where paths differ in capital letters.
        let groups = Dictionary(grouping: loose.sorted { ($0.created, $0.id.uuidString) < ($1.created, $1.id.uuidString) }, by: \.folder).sorted { ($0.value[0].created, $0.key) < ($1.value[0].created, $1.key) }
        for (path, group) in groups {
            guard books.put(notes: group.map(\.id), at: path, created: group[0].created) else { continue }
            for n in group {
                if let old = n.shelved, let b = books[Notebook.id(path: old)] ?? books.at(old), b.id != (books[Notebook.id(path: path)] ?? books.at(path))?.id { books.take(note: n.id, from: b.id) }
                change(n.id) { $0.shelved = path }
            }
        }
        flush()
    }

    func createLocked(_ text: NoteText) throws -> UUID {
        guard let vault, let key = keys[vault.id] else { throw NoteVault.Failure.needsCode }
        var n = Note(vault: vault.id)
        n.sealed = try NoteVault.seal(text, note: n.id, vault: vault.id, key: key)
        opened[n.id] = text
        notes.append(n)
        touch()
        return n.id
    }

    func write(_ id: UUID, _ change: (inout NoteText) -> Void) {
        guard let i = notes.firstIndex(where: { $0.id == id }), var t = text(id) else { return }
        let was = t
        change(&t)
        guard t != was else { return }
        if notes[i].isLocked { opened[id] = t; dirty.insert(id) } else { leaveStep(i); notes[i].text = t }
        notes[i].pictures = Self.pictures(t)
        notes[i].modified = .now
        if editing.contains(id) { typed[id] = .now }
        touch()
    }

    private func leaveStep(_ i: Int) { if unseen.insert(notes[i].id).inserted { notes[i].leaveStep() } }

    private static func pictures(_ t: NoteText) -> [UUID]? { let p = NoteMarks.pictures(t.body); return p.isEmpty ? nil : p }

    func startEditing(_ id: UUID) {
        guard editing.insert(id).inserted else { return }
        editedPictures[id] = Set(self[id]?.pictures ?? [])
        typed[id] = .now
    }

    private func isTyped(_ id: UUID) -> Bool { editing.contains(id) && typed[id].map { -$0.timeIntervalSinceNow < Self.pause } == true }

    /// Pictures that were taken out go only now: until then they can be put back with "Undo".
    func endEditing(_ id: UUID) {
        guard editing.remove(id) != nil else { return }
        typed[id] = nil
        let had = editedPictures.removeValue(forKey: id) ?? []
        if text(id)?.pictureKeys != nil {
            let left = Set((self[id]?.pictures ?? []).map(\.uuidString))
            write(id) { $0.pictureKeys = $0.pictureKeys?.filter { left.contains($0.key) } }
        }
        flush()
        release(had)
        sync.touched()
    }

    func pin(_ id: UUID) { change(id) { $0.pinned.toggle() } }

    func delete(_ id: UUID) {
        let gone = remove(id)
        sync.deleted(AppModel.noteShelf, id.uuidString)
        touch()
        flush()
        release(gone)
        ShareStore.shared.close(note: id)
        books.forget(note: id)
    }

    /// Its pictures, which may be of no use any longer.
    private func remove(_ id: UUID) -> Set<UUID> {
        let gone = Set(self[id]?.pictures ?? [])
        notes.removeAll { $0.id == id }
        opened[id] = nil
        dirty.remove(id)
        return gone
    }

    private func change(_ id: UUID, _ f: (inout Note) -> Void) {
        guard let i = notes.firstIndex(where: { $0.id == id }) else { return }
        f(&notes[i])
        touch()
    }

    /// " Work / Plans/" → "Work/Plans".
    nonisolated static func path(_ s: String) -> String {
        s.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
    }

    // MARK: Finding

    /// Of plain notes: "#" in a password is not a tag.
    var tags: [(tag: String, count: Int)] {
        let all = plain.flatMap { NoteMarks.tags($0.text?.body ?? "") }
        return Dictionary(grouping: all, by: \.self).map { ($0.key, $0.value.count) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
    }

    /// Locked notes are looked through only while the vault is open.
    func find(_ query: String, tag: String? = nil, locked: Bool = true) -> [Note] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        var shelves: [UUID: String] = [:]
        for b in books.notebooks { for p in b.notes ?? [] { shelves[p.note, default: ""] += "\n" + books.label(b.id) } }
        return notes.filter { n in
            guard locked || !n.isLocked, let t = text(n.id) else { return false }
            if let tag, n.isLocked || !NoteMarks.tags(t.body).contains(tag) { return false }
            let all = t.title + "\n" + t.body + (shelves[n.id] ?? "")
            return words.allSatisfy { all.localizedCaseInsensitiveContains($0) }
        }.sorted(by: Self.order)
    }

    /// The note a [[link]] means. What stands before a slash is its notebook, or its path in the shared database.
    func resolve(_ target: String) -> UUID? {
        let name = NoteMarks.name(target).lowercased(), folder = target.split(separator: "/").dropLast().joined(separator: "/").lowercased()
        let same = notes.filter { text($0.id)?.title.trimmingCharacters(in: .whitespaces).lowercased() == name }.sorted(by: Self.order)
        return (folder.isEmpty ? nil : same.first { n in n.folder.lowercased().hasSuffix(folder) || books.holding(note: n.id).contains { books.path($0.id).lowercased().hasSuffix(folder) } })?.id ?? same.first?.id
    }

    func backlinks(_ id: UUID) -> [Note] {
        notes.filter { n in n.id != id && NoteMarks.links(text(n.id)?.body ?? "").contains { resolve($0.target) == id } }.sorted(by: Self.order)
    }

    /// Links follow a renamed note, unless another one still has the old name.
    func renamed(_ id: UUID, from old: String) {
        let old = old.trimmingCharacters(in: .whitespaces), new = (text(id)?.title ?? "").trimmingCharacters(in: .whitespaces)
        guard !old.isEmpty, !new.isEmpty, old != new, !new.contains(where: { "[]|#".contains($0) }), resolve(old).map({ $0 == id }) ?? true else { return }
        for n in notes { write(n.id) { $0.body = NoteMarks.relink($0.body, from: old, to: new) } }
    }

    /// One note a day, named by its date.
    func daily(_ day: Date = .now) -> UUID {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let name = f.string(from: day)
        return plain.first { $0.text?.title == name }?.id ?? create(NoteText(title: name), folder: loc("Дневник"))
    }

    /// Markdown files, or folders of them. Folders become notebooks. Returns how many came in.
    func bring(_ urls: [URL]) -> Int {
        var count = 0
        func take(_ u: URL, _ folder: String) {
            guard ["md", "markdown", "txt"].contains(u.pathExtension.lowercased()), let body = try? String(contentsOf: u, encoding: .utf8) else { return }
            let t = NoteText(title: u.deletingPathExtension().lastPathComponent, body: body.replacing("\r\n", with: "\n"))
            guard !notes.contains(where: { $0.text == t && $0.folder == folder }) else { return }
            var n = Note(folder: folder, text: t)
            if let d = try? u.resourceValues(forKeys: [.contentModificationDateKey, .creationDateKey]) { n.modified = d.contentModificationDate ?? .now; n.created = d.creationDate ?? n.modified }
            n.pictures = Self.pictures(t)
            notes.append(n)
            count += 1
        }
        func walk(_ dir: URL, _ folder: String) {
            for u in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [] {
                if (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true { walk(u, folder + "/" + u.lastPathComponent) } else { take(u, folder) }
            }
        }
        for u in urls {
            let open = u.startAccessingSecurityScopedResource()
            defer { if open { u.stopAccessingSecurityScopedResource() } }
            if u.hasDirectoryPath { walk(u, u.lastPathComponent) } else { take(u, "") }
        }
        if count > 0 { touch(); shelve(); flush() }
        return count
    }

    // MARK: Pictures

    /// Where to read a picture. Those of locked notes lie there sealed.
    struct Source: Equatable, Sendable {
        var id: UUID, url: URL, key: Data?
        func load() -> Data? {
            guard let d = try? Data(contentsOf: url) else { return nil }
            guard let key else { return NoteImage.isJPEG(d) ? d : nil }
            return try? NoteVault.open(picture: d, id, key: key)
        }
    }

    private func file(picture id: UUID) -> URL { root.appending(path: "Note pictures/\(id.uuidString)") }

    func source(_ picture: UUID, in note: UUID) -> Source { Source(id: picture, url: file(picture: picture), key: text(note)?.pictureKeys?[picture.uuidString]) }

    private func put(_ d: Data, _ id: UUID) throws {
        try FileManager.default.createDirectory(at: file(picture: id).deletingLastPathComponent(), withIntermediateDirectories: true)
        try d.write(to: file(picture: id), options: .atomic)
    }

    private func seal(_ d: Data, _ id: UUID) throws -> Data {
        let key = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try put(NoteVault.seal(picture: d, id, key: key), id)
        return key
    }

    /// The name to write into the note.
    func add(picture d: Data, to note: UUID) throws -> UUID {
        guard let n = self[note], text(note) != nil else { throw NoteVault.Failure.notSaved }
        let id = UUID()
        if n.isLocked {
            let key = try seal(d, id)
            write(note) { $0.pictureKeys = ($0.pictureKeys ?? [:]).merging([id.uuidString: key]) { _, k in k } }
        } else { try put(d, id) }
        editedPictures[note]?.insert(id)
        return id
    }

    /// Takes away what no note shows any longer, here and in the places of the sync.
    private func release(_ all: Set<UUID>) {
        let used = notes.reduce(into: all) { $0.subtract($1.pictures ?? []) }
        guard !used.isEmpty, file.health != .locked else { return }
        for id in used { try? FileManager.default.removeItem(at: file(picture: id)) }
        sync.dropped(notePictures: used)
    }

    // MARK: The vault

    /// Makes the key and gives the recovery code, which is shown once.
    func setUp() async throws -> String {
        guard vaults.isEmpty else { throw NoteVault.Failure.needsCode }
        let turn = locks
        _ = try await safe.ask(loc("Закрыть заметки"))
        guard turn == locks, vaults.isEmpty else { throw NoteVault.Failure.cancelled }
        let key = SymmetricKey(size: .bits256), id = UUID(), code = NoteVault.newCode()
        let header = NoteVault.Header(id: id, wrapped: try NoteVault.wrap(key, code: code, vault: id), created: .now)
        try safe.save(key.withUnsafeBytes { Data($0) }, for: id)
        vaults = [header]
        guard save() else { vaults = []; throw NoteVault.Failure.notSaved }
        keys[id] = key
        return code
    }

    func open() async throws {
        guard !vaults.isEmpty, !isOpen else { return }
        let turn = locks
        let asked = try await safe.ask(loc("Открыть закрытые заметки"))
        var found: [UUID: SymmetricKey] = [:]
        for v in retired.union(vaults.map(\.id)) { if let d = try await safe.read(v, asked) { found[v] = SymmetricKey(data: d) } }
        // An old key alone is not enough: the code was changed so that it would not be.
        guard current.contains(where: { found[$0.id] != nil }) else { throw NoteVault.Failure.needsCode }
        guard turn == locks else { throw NoteVault.Failure.cancelled }
        unseal(found)
    }

    /// On a new device, or after the passcode was switched off: that takes the key out of the Keychain.
    func recover(_ code: String) async throws {
        let turn = locks
        guard let (id, k) = current.lazy.filter({ self.keys[$0.id] == nil }).compactMap({ v in (try? NoteVault.unwrap(v, code: code)).map { (v.id, $0) } }).first else { throw NoteVault.Failure.wrongCode }
        let asked = try await safe.ask(loc("Открыть закрытые заметки"))
        var found = [id: k]
        // What was locked here before the code was changed moves over.
        for v in retired { if let d = try await safe.read(v, asked) { found[v] = SymmetricKey(data: d) } }
        guard turn == locks else { throw NoteVault.Failure.cancelled }
        try safe.save(k.withUnsafeBytes { Data($0) }, for: id)
        unseal(found)
        if found.count > 1 { resealCopies() }
    }

    private func unseal(_ found: [UUID: SymmetricKey]) {
        keys.merge(found) { _, k in k }
        for n in notes { read(n) }
        settle()
    }

    private func read(_ n: Note) {
        opened[n.id] = n.sealed.flatMap { s in n.vault.flatMap { v in keys[v].flatMap { try? NoteVault.open(s, note: n.origin ?? n.id, vault: v, key: $0) } } }
    }

    /// What could not be told while the notes were closed: whether two versions differ at all. And notes of a second vault
    /// move into the first.
    private func settle() {
        guard let vault, keys[vault.id] != nil else { return }
        for n in waiting {
            if let o = n.origin, opened[o]?.body == n.text?.body { release(remove(n.id)); touch() } else { try? hide(n.id) }
        }
        for n in notes {
            guard n.isLocked, let t = opened[n.id] else { continue }
            if let o = n.origin, o != n.id, opened[o] == t {
                _ = remove(n.id)
                sync.deleted(AppModel.noteShelf, n.id.uuidString)
                touch()
            } else if n.vault != vault.id { dirty.insert(n.id); touch() }
        }
    }

    /// The old code stops working, and with it the old key: a new code around the same key would leave the notes open to
    /// whoever has the old one and a copy of its header. Other devices need the new code too.
    func newCode() throws -> String {
        guard let v = vault, keys[v.id] != nil else { throw NoteVault.Failure.needsCode }
        flush()
        let key = SymmetricKey(size: .bits256), id = UUID(), code = NoteVault.newCode(), was = (notes, vaults, dirty)
        let header = NoteVault.Header(id: id, wrapped: try NoteVault.wrap(key, code: code, vault: id), created: .now,
                                      replaces: retired.union(vaults.map(\.id).filter { keys[$0] != nil }).sorted { $0.uuidString < $1.uuidString })
        var moved = notes
        for i in moved.indices where moved[i].isLocked {
            guard let t = opened[moved[i].id] else { continue }
            moved[i].leaveStep()
            moved[i].sealed = try NoteVault.seal(t, note: moved[i].origin ?? moved[i].id, vault: id, key: key)
            moved[i].vault = id
        }
        try safe.save(key.withUnsafeBytes { Data($0) }, for: id)
        (notes, dirty) = (moved, [])
        vaults.append(header)
        vaults.sort(by: NoteVault.Header.order)
        keys[id] = key
        guard save() else { (notes, vaults, dirty) = was; keys[id] = nil; throw NoteVault.Failure.notSaved }
        resealCopies()
        return code
    }

    /// The daily copies move under the present key as well, or they would ask for a code that is no longer kept.
    private func resealCopies() {
        guard let vault, let key = keys[vault.id] else { return }
        try? copies { f in
            var changed = false
            for i in f.notes.indices {
                guard let s = f.notes[i].sealed, let v = f.notes[i].vault ?? f.vault?.id, v != vault.id, let old = keys[v] else { continue }
                let n = f.notes[i].origin ?? f.notes[i].id
                guard let t = try? NoteVault.open(s, note: n, vault: v, key: old), let new = try? NoteVault.seal(t, note: n, vault: vault.id, key: key) else { continue }
                (f.notes[i].sealed, f.notes[i].vault) = (new, vault.id)
                changed = true
            }
            guard changed || (f.vaults ?? f.vault.map { [$0] } ?? []).contains(where: { retired.contains($0.id) }) else { return false }
            let used = Set(f.notes.compactMap(\.vault)), left = (f.vaults ?? f.vault.map { [$0] } ?? []).filter { used.contains($0.id) && $0.id != vault.id }
            (f.vaults, f.vault) = (left + [vault], nil)
            return true
        }
    }

    func codeIsSaved() {
        guard let v = vault, let i = vaults.firstIndex(where: { $0.id == v.id }) else { return }
        vaults[i].codeSaved = true
        save()
    }

    /// Whatever was typed is sealed and written first.
    func lock() {
        locks += 1
        flush()
        keys = [:]
        opened = [:]
        (fromWeb, webTrouble) = ([], nil)
    }

    /// What was encrypted in the web version, as far as it has been tied to the vault there.
    func openFromWeb(_ bring: () async throws -> (links: [NoteVault.Link], notes: [WebNote])) async {
        guard isOpen else { return }
        let turn = locks
        do {
            let (links, sealed) = try await bring()
            guard turn == locks else { return }
            let masters = links.compactMap { l in keys[l.id].flatMap { try? NoteVault.master(l, key: $0) } }
            fromWeb = sealed.compactMap { n in
                masters.lazy.compactMap { try? NoteVault.open(web: n.body, master: $0) }.first.map { WebNote(id: n.id, modified: n.modified, body: $0) }
            }.sorted { $0.modified > $1.modified }
            webTrouble = nil
        } catch {
            if turn == locks, !(error is CancellationError), (error as? URLError)?.code != .cancelled { webTrouble = error.localizedDescription }
        }
    }

    /// Seals a plain note, also in the daily copies, where its words would stay for days. Its links are closed.
    func hide(_ id: UUID) throws {
        guard let vault, let key = keys[vault.id] else { throw NoteVault.Failure.needsCode }
        guard let i = notes.firstIndex(where: { $0.id == id }), var t = notes[i].text else { return }
        let was = notes[i], old = NoteMarks.pictures(t.body)
        var names: [UUID: UUID] = [:], locks: [String: Data] = [:]
        for p in old {
            guard let d = source(p, in: id).load() else { throw NoteVault.Failure.noPicture }
            let new = UUID()
            locks[new.uuidString] = try seal(d, new)
            names[p] = new
        }
        t.body = NoteMarks.swap(t.body, names)
        t.pictureKeys = locks.isEmpty ? nil : locks
        notes[i].sealed = try NoteVault.seal(t, note: id, vault: vault.id, key: key)
        notes[i].vault = vault.id
        notes[i].origin = nil
        notes[i].text = nil
        notes[i].waits = nil
        notes[i].steps = nil
        (notes[i].folder, notes[i].shelved) = ("", nil)
        notes[i].pictures = Self.pictures(t)
        notes[i].modified = .now
        opened[id] = t
        guard save() else { notes[i] = was; opened[id] = nil; throw NoteVault.Failure.notSaved }
        sync.veil(AppModel.noteShelf, id.uuidString)
        release(Set(old))
        ShareStore.shared.close(note: id)
        try scrub(notes[i])
    }

    func reveal(_ id: UUID) throws {
        guard let i = notes.firstIndex(where: { $0.id == id }), var t = opened[id] else { return }
        let old = NoteMarks.pictures(t.body)
        var names: [UUID: UUID] = [:]
        for p in old {
            guard let d = source(p, in: id).load() else { throw NoteVault.Failure.noPicture }
            let new = UUID()
            try put(d, new)
            names[p] = new
        }
        t.body = NoteMarks.swap(t.body, names)
        t.pictureKeys = nil
        notes[i].text = t
        (notes[i].sealed, notes[i].vault, notes[i].origin, notes[i].steps) = (nil, nil, nil, nil)
        notes[i].pictures = Self.pictures(t)
        notes[i].modified = .now
        opened[id] = nil
        dirty.remove(id)
        touch()
        flush()
        release(Set(old))
    }

    private func scrub(_ sealed: Note) throws {
        try copies { f in
            guard let i = f.notes.firstIndex(where: { $0.id == sealed.id && $0.text != nil }) else { return false }
            f.notes[i] = sealed
            // It needs its header there, and the others keep theirs.
            f.vaults = vaults + (f.vaults ?? []).filter { v in !vaults.contains { $0.id == v.id } }
            return true
        }
    }

    /// Goes through the daily copies and writes those that `change` has changed.
    private func copies(_ change: (inout File) -> Bool) throws {
        for day in Backups.days(in: root.appending(path: Backups.folder)) {
            let url = day.appending(path: file.url.lastPathComponent)
            guard let d = try? Data(contentsOf: url), var f = try? JSONDecoder().decode(File.self, from: d), change(&f) else { continue }
            try JSONEncoder().encode(f).write(to: url, options: .atomic)
        }
    }

    // MARK: Other devices

    var shelves: [SyncShelf] {
        [SyncShelf(AppModel.lockShelf, health: { self.file.health },
                   all: { Dictionary(self.current.map { ($0.id.uuidString, $0) }) { a, _ in a } },
                   merge: { NoteVault.Header.merged($0, $1, $2, mineIsLater: $3) },
                   put: { _, h in if let h { self.adopt(h) } },
                   changed: { self.keep() }),
         SyncShelf(AppModel.noteShelf, health: { self.file.health },
                   all: { self.flush(); self.unseen = []; return Dictionary(self.notes.filter { $0.waits != true }.map { ($0.id.uuidString, $0) }) { a, _ in a } },
                   one: { k in UUID(uuidString: k).flatMap { self[$0] }.flatMap { $0.waits == true ? nil : $0 } },
                   busy: { k in UUID(uuidString: k).map { self.isTyped($0) || self.dirty.contains($0) } ?? false },
                   merge: { base, mine, theirs, later in
                       let r = Self.merged(base, mine, theirs, mineIsLater: later)
                       if let c = r.other, self[c.id] == nil, c.waits != true || !self.waiting.contains(where: { $0.origin == c.origin && $0.text == c.text }) {
                           self.notes.append(c); self.read(c); self.touch()
                           // With the vault open there is nothing to wait for.
                           if c.waits == true { try? self.hide(c.id) }
                       }
                       return r.note
                   },
                   put: { k, n in if let id = UUID(uuidString: k) { self.adopt(n, id) } },
                   changed: { self.settle(); self.keep() })]
    }

    var syncPictures: SyncPictures {
        SyncPictures(needed: {
            // What waits for the key is not sent, but it cannot be sealed before its pictures are here.
            Set(self.notes.flatMap { n in (n.pictures ?? []).filter { n.waits != true || !FileManager.default.fileExists(atPath: self.file(picture: $0).path) } })
        }, file: { self.file(picture: $0) }, changed: { self.arrivals += 1; self.settle() })
    }

    /// What has come is written at once, or an older text here would pass for the later one.
    private func keep() { if unsaved { save(told: false) } }

    private func adopt(_ h: NoteVault.Header) {
        if let i = vaults.firstIndex(where: { $0.id == h.id }) { vaults[i] = h } else { vaults.append(h) }
        vaults.sort(by: NoteVault.Header.order)
        unsaved = true
    }

    private func adopt(_ n: Note?, _ id: UUID) {
        let had = Set(self[id]?.pictures ?? []), wasOpen = self[id]?.text != nil
        if var n {
            guard n.id == id else { return }
            // An older Murmeow leaves it out: the note has been put into its notebook all the same.
            if n.shelved == nil, !n.isLocked, !n.folder.isEmpty { n.shelved = self[id]?.shelved }
            if let i = notes.firstIndex(where: { $0.id == id }) { notes[i] = n } else { notes.append(n) }
            opened[id] = nil
            unseen.remove(id)
            read(n)
            // Locked elsewhere: the daily copies here hold its words too.
            if n.isLocked, wasOpen { try? scrub(n) }
        } else { _ = remove(id) }
        unsaved = true
        release(had)
    }

    /// Nobody's words are lost: where both sides have changed the text, the later one stays and the other becomes a note
    /// of its own. A lock wins over changes made to the open text, and what becomes of them is locked too.
    static func merged(_ base: Note?, _ mine: Note, _ theirs: Note, mineIsLater later: Bool) -> (note: Note, other: Note?) {
        struct Words: Equatable { var text: NoteText?, sealed: Data? }
        func words(_ n: Note) -> Words { Words(text: n.text, sealed: n.sealed) }
        func take(_ n: Note, into o: inout Note) { (o.text, o.sealed, o.vault, o.origin, o.pictures) = (n.text, n.sealed, n.vault, n.origin, n.pictures) }
        var out = mine, other: Note?
        out.created = min(mine.created, theirs.created)
        out.modified = max(mine.modified, theirs.modified)
        out.pinned = Merge.value(base?.pinned, mine.pinned, theirs.pinned, mineIsLater: later)
        out.folder = Merge.value(base?.folder, mine.folder, theirs.folder, mineIsLater: later)
        // An older Murmeow leaves it out.
        if let m = mine.shelved, let t = theirs.shelved { out.shelved = Merge.value(base?.shelved, m, t, mineIsLater: later) } else { out.shelved = mine.shelved ?? theirs.shelved }
        let m = words(mine), t = words(theirs)
        // One of them was made from the other, whatever this place has seen of it. Both, where a text was taken back: the later one counts.
        let newer = theirs.steps?.contains(mine.step) == true, older = mine.steps?.contains(theirs.step) == true
        let b = m == t || mine.isLocked != theirs.isLocked || !(newer || older) ? base.map(words) : newer && !(older && later) ? m : t
        // Settled alike on every device.
        func rank(_ n: Note) -> String { String(format: "%03d", n.steps?.count ?? 0) + (n.steps ?? []).joined() }
        if out.isLocked == theirs.isLocked, m == t { out.steps = max(rank(mine), rank(theirs)) == rank(mine) ? mine.steps : theirs.steps }
        if m == t || t == b {} else if m == b { take(theirs, into: &out); out.steps = theirs.steps } else {
            let mineWins = mine.isLocked == theirs.isLocked ? later : mine.isLocked
            let winner = mineWins ? mine : theirs, loser = mineWins ? theirs : mine
            take(winner, into: &out)
            out.steps = mine.isLocked == theirs.isLocked ? Note.steps(loser.steps, (winner.steps ?? []) + [loser.step, winner.step]) : winner.steps
            if let w = winner.text, let l = loser.text {
                out.text?.title = Merge.value(base?.text?.title, mine.text!.title, theirs.text!.title, mineIsLater: later)
                if l.body == w.body || l.body == base?.text?.body {}
                else if w.body == base?.text?.body { out.text?.body = l.body; out.pictures = loser.pictures }
                // One of them has only gone on writing.
                else if l.body.hasPrefix(w.body) { out.text?.body = l.body; out.pictures = loser.pictures }
                else if w.body.hasPrefix(l.body) {}
                else { other = loser; other?.text?.title = loc("\(l.title) (другая версия)") }
            } else if loser.isLocked { other = loser } else if let l = loser.text, !l.body.isEmpty, l != base?.text {
                other = loser
                other?.text?.title = loc("\(l.title) (другая версия)")
                other?.waits = true
                other?.folder = ""
                other?.shelved = nil
            }
        }
        if out.isLocked { out.folder = "" }
        if out.folder.isEmpty { out.shelved = nil }
        if var o = other {
            // The same on every device and at every try. Not where the words are to be locked: they could be guessed from it.
            let mark = (loserData(o) + Data(mine.id.uuidString.utf8)), h = Array(SHA256.hash(data: mark))
            o.id = o.waits == true ? UUID() : UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]))
            o.pinned = false
            // Its place is beside the first.
            (o.steps, o.shelved) = (nil, nil)
            if o.isLocked || o.waits == true { o.origin = o.origin ?? mine.id }
            other = o
        }
        return (out, other)
    }

    private static func loserData(_ n: Note) -> Data { n.sealed ?? Data(((n.text?.title ?? "") + "\n" + (n.text?.body ?? "")).utf8) }

    // MARK: The disk

    private func touch() {
        unsaved = true
        later?.cancel()
        later = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            if !Task.isCancelled { self?.flush() }
        }
    }

    func flush() {
        later?.cancel()
        if unsaved { save() }
    }

    @discardableResult
    private func save(told: Bool = true) -> Bool {
        for id in dirty {
            guard let i = notes.firstIndex(where: { $0.id == id }), let t = opened[id] else { continue }
            // Where the code was changed on another device the old key is the only one here: better that than nothing.
            guard let v = [vault?.id, notes[i].vault].compactMap(\.self).first(where: { keys[$0] != nil }), let key = keys[v],
                  let s = try? NoteVault.seal(t, note: notes[i].origin ?? id, vault: v, key: key) else { continue }
            leaveStep(i)
            notes[i].sealed = s
            notes[i].vault = v
            dirty.remove(id)
        }
        let old = retired, gone = vaults.filter { v in old.contains(v.id) && !notes.contains { $0.vault == v.id } }
        vaults.removeAll { v in gone.contains { $0.id == v.id } }
        let done = file.save(File(notes: notes, vaults: vaults))
        unsaved = !done
        if failed == done { failed = !done }
        for v in gone { sync.deleted(AppModel.lockShelf, v.id.uuidString) }
        if done, told { sync.touched() }
        return done
    }
}
