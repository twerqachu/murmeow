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
    @ObservationIgnored private var dirty: Set<UUID> = []
    @ObservationIgnored private var unsaved = false
    @ObservationIgnored private var later: Task<Void, Never>?
    /// Being typed in: what comes from other devices waits.
    @ObservationIgnored private(set) var editing: Set<UUID> = []
    @ObservationIgnored private var editedPictures: [UUID: Set<UUID>] = [:]
    /// Grows with every locking: an answer to Face ID that comes after it no longer counts.
    @ObservationIgnored private var locks = 0
    @ObservationIgnored private let file: JSONFile<File>
    @ObservationIgnored private let root: URL
    @ObservationIgnored private let safe: any KeySafe
    /// Hears what was changed and deleted, and passes it on to the other places.
    @ObservationIgnored private let sync: FolderSync

    init(root: URL, safe: any KeySafe, sync: FolderSync? = nil) {
        (self.root, self.safe, self.sync) = (root, safe, sync ?? .shared)
        file = JSONFile("notes.json", in: root)
        guard let f = file.load() else { return }
        vaults = (f.vaults ?? f.vault.map { [$0] } ?? []).sorted(by: NoteVault.Header.order)
        notes = f.notes
        for i in notes.indices where notes[i].isLocked && notes[i].vault == nil { notes[i].vault = f.vault?.id }
    }

    var isOpen: Bool { !keys.isEmpty }
    /// The one new notes go into. Only one whose key is here: what another device or a server says cannot make this one
    /// seal anything under a key it has not got from the user.
    var vault: NoteVault.Header? { vaults.first { keys[$0.id] != nil } ?? vaults.first }
    /// Locked on another device under a key that is not here.
    var foreign: [Note] { isOpen ? locked.filter { n in n.vault.map { keys[$0] == nil } ?? true } : [] }
    var locked: [Note] { notes.filter(\.isLocked).sorted(by: Self.order) }
    var plain: [Note] { notes.filter { !$0.isLocked }.sorted(by: Self.order) }
    private static func order(_ a: Note, _ b: Note) -> Bool { a.pinned != b.pinned ? a.pinned : a.modified > b.modified }

    subscript(id: UUID) -> Note? { notes.first { $0.id == id } }

    /// nil for a locked note while the vault is closed, or when it cannot be opened.
    func text(_ id: UUID) -> NoteText? { opened[id] ?? self[id]?.text }

    func title(_ id: UUID) -> String {
        let t = text(id)?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return t.isEmpty ? loc("Без названия") : t
    }

    // MARK: Changing

    @discardableResult
    func create(_ text: NoteText = .init(), folder: String = "") -> UUID {
        let n = Note(folder: folder, text: text, pictures: Self.pictures(text))
        notes.append(n)
        touch()
        return n.id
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
        if notes[i].isLocked { opened[id] = t; dirty.insert(id) } else { notes[i].text = t }
        notes[i].pictures = Self.pictures(t)
        notes[i].modified = .now
        touch()
    }

    private static func pictures(_ t: NoteText) -> [UUID]? { let p = NoteMarks.pictures(t.body); return p.isEmpty ? nil : p }

    func startEditing(_ id: UUID) {
        guard editing.insert(id).inserted else { return }
        editedPictures[id] = Set(self[id]?.pictures ?? [])
    }

    /// Pictures that were taken out go only now: until then they can be put back with "Undo".
    func endEditing(_ id: UUID) {
        guard editing.remove(id) != nil else { return }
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
    func move(_ id: UUID, to folder: String) { change(id) { if !$0.isLocked { $0.folder = Self.path(folder) } } }

    func delete(_ id: UUID) {
        let gone = remove(id)
        sync.deleted(AppModel.noteShelf, id.uuidString)
        touch()
        flush()
        release(gone)
        ShareStore.shared.close(note: id)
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
    static func path(_ s: String) -> String {
        s.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: "/")
    }

    // MARK: Finding

    /// Folders right inside this one, with how many notes lie in each, however deep.
    func folders(in path: String) -> [(path: String, count: Int)] {
        let prefix = path.isEmpty ? "" : path + "/"
        let inside = notes.filter { !$0.isLocked && !$0.folder.isEmpty && $0.folder.hasPrefix(prefix) }.compactMap { n in
            n.folder.dropFirst(prefix.count).split(separator: "/").first.map { prefix + $0 }
        }
        return Dictionary(grouping: inside, by: \.self).map { ($0.key, $0.value.count) }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    var allFolders: [String] { Set(notes.map(\.folder)).subtracting([""]).sorted { $0.localizedStandardCompare($1) == .orderedAscending } }

    /// Of plain notes: "#" in a password is not a tag.
    var tags: [(tag: String, count: Int)] {
        let all = plain.flatMap { NoteMarks.tags($0.text?.body ?? "") }
        return Dictionary(grouping: all, by: \.self).map { ($0.key, $0.value.count) }.sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
    }

    /// Locked notes are looked through only while the vault is open.
    func find(_ query: String, tag: String? = nil, locked: Bool = true) -> [Note] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        return notes.filter { n in
            guard locked || !n.isLocked, let t = text(n.id) else { return false }
            if let tag, n.isLocked || !NoteMarks.tags(t.body).contains(tag) { return false }
            let all = t.title + "\n" + t.body + "\n" + n.folder
            return words.allSatisfy { all.localizedCaseInsensitiveContains($0) }
        }.sorted(by: Self.order)
    }

    /// The note a [[link]] means.
    func resolve(_ target: String) -> UUID? {
        let name = NoteMarks.name(target).lowercased(), folder = target.split(separator: "/").dropLast().joined(separator: "/").lowercased()
        let same = notes.filter { text($0.id)?.title.trimmingCharacters(in: .whitespaces).lowercased() == name }.sorted(by: Self.order)
        return (folder.isEmpty ? nil : same.first { $0.folder.lowercased().hasSuffix(folder) })?.id ?? same.first?.id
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

    /// Markdown files, or folders of them. Folders stay folders. Returns how many came in.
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
        if count > 0 { touch(); flush() }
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
        for v in vaults { if let d = try await safe.read(v.id, asked) { found[v.id] = SymmetricKey(data: d) } }
        guard !found.isEmpty else { throw NoteVault.Failure.needsCode }
        guard turn == locks else { throw NoteVault.Failure.cancelled }
        unseal(found)
    }

    /// On a new device, or after the passcode was switched off: that takes the key out of the Keychain.
    func recover(_ code: String) async throws {
        let turn = locks
        guard let (id, k) = vaults.lazy.filter({ self.keys[$0.id] == nil }).compactMap({ v in (try? NoteVault.unwrap(v, code: code)).map { (v.id, $0) } }).first else { throw NoteVault.Failure.wrongCode }
        _ = try await safe.ask(loc("Открыть закрытые заметки"))
        guard turn == locks else { throw NoteVault.Failure.cancelled }
        try safe.save(k.withUnsafeBytes { Data($0) }, for: id)
        unseal([id: k])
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
        for n in notes {
            guard n.isLocked, let t = opened[n.id] else { continue }
            if let o = n.origin, o != n.id, opened[o] == t {
                _ = remove(n.id)
                sync.deleted(AppModel.noteShelf, n.id.uuidString)
                touch()
            } else if n.vault != vault.id { dirty.insert(n.id); touch() }
        }
    }

    /// The old code stops working.
    func newCode() throws -> String {
        guard let v = vault, let key = keys[v.id], let i = vaults.firstIndex(where: { $0.id == v.id }) else { throw NoteVault.Failure.needsCode }
        let code = NoteVault.newCode()
        vaults[i].wrapped = try NoteVault.wrap(key, code: code, vault: v.id)
        vaults[i].codeSaved = false
        guard save() else { vaults[i] = v; throw NoteVault.Failure.notSaved }
        return code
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
        notes[i].folder = ""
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
        (notes[i].sealed, notes[i].vault, notes[i].origin) = (nil, nil, nil)
        notes[i].pictures = Self.pictures(t)
        notes[i].modified = .now
        opened[id] = nil
        dirty.remove(id)
        touch()
        flush()
        release(Set(old))
    }

    private func scrub(_ sealed: Note) throws {
        for day in Backups.days(in: root.appending(path: Backups.folder)) {
            let url = day.appending(path: file.url.lastPathComponent)
            guard let d = try? Data(contentsOf: url), var f = try? JSONDecoder().decode(File.self, from: d), let i = f.notes.firstIndex(where: { $0.id == sealed.id && $0.text != nil }) else { continue }
            f.notes[i] = sealed
            // Notes sealed there under the same key need its header, and an older code may be in it.
            f.vaults = vaults
            try JSONEncoder().encode(f).write(to: url, options: .atomic)
        }
    }

    // MARK: Other devices

    var shelves: [SyncShelf] {
        [SyncShelf(AppModel.lockShelf, health: { self.file.health },
                   all: { Dictionary(self.vaults.map { ($0.id.uuidString, $0) }) { a, _ in a } },
                   merge: { NoteVault.Header.merged($0, $1, $2, mineIsLater: $3) },
                   put: { _, h in if let h { self.adopt(h) } },
                   changed: { self.keep() }),
         SyncShelf(AppModel.noteShelf, health: { self.file.health },
                   all: { self.flush(); return Dictionary(self.notes.map { ($0.id.uuidString, $0) }) { a, _ in a } },
                   one: { k in UUID(uuidString: k).flatMap { self[$0] } },
                   busy: { k in UUID(uuidString: k).map { self.editing.contains($0) || self.dirty.contains($0) } ?? false },
                   merge: { base, mine, theirs, later in
                       let r = Self.merged(base, mine, theirs, mineIsLater: later)
                       if let c = r.other, self[c.id] == nil { self.notes.append(c); self.read(c); self.touch() }
                       return r.note
                   },
                   put: { k, n in if let id = UUID(uuidString: k) { self.adopt(n, id) } },
                   changed: { self.settle(); self.keep() })]
    }

    var syncPictures: SyncPictures {
        SyncPictures(needed: { Set(self.notes.flatMap { $0.pictures ?? [] }) }, file: { self.file(picture: $0) }, changed: { self.arrivals += 1 })
    }

    /// What has come is written at once, or an older text here would pass for the later one.
    private func keep() { if unsaved { save(told: false) } }

    private func adopt(_ h: NoteVault.Header) {
        if let i = vaults.firstIndex(where: { $0.id == h.id }) { vaults[i] = h } else { vaults.append(h) }
        vaults.sort(by: NoteVault.Header.order)
        unsaved = true
    }

    private func adopt(_ n: Note?, _ id: UUID) {
        let had = Set(self[id]?.pictures ?? [])
        if let n {
            guard n.id == id else { return }
            if let i = notes.firstIndex(where: { $0.id == id }) { notes[i] = n } else { notes.append(n) }
            opened[id] = nil
            read(n)
        } else { _ = remove(id) }
        unsaved = true
        release(had)
    }

    /// Nobody's words are lost: where both sides have changed the text, the later one stays and the other becomes a note
    /// of its own. A lock wins over changes made to the open text.
    static func merged(_ base: Note?, _ mine: Note, _ theirs: Note, mineIsLater later: Bool) -> (note: Note, other: Note?) {
        struct Words: Equatable { var text: NoteText?, sealed: Data? }
        func words(_ n: Note) -> Words { Words(text: n.text, sealed: n.sealed) }
        func take(_ n: Note, into o: inout Note) { (o.text, o.sealed, o.vault, o.origin, o.pictures) = (n.text, n.sealed, n.vault, n.origin, n.pictures) }
        var out = mine, other: Note?
        out.created = min(mine.created, theirs.created)
        out.modified = max(mine.modified, theirs.modified)
        out.pinned = Merge.value(base?.pinned, mine.pinned, theirs.pinned, mineIsLater: later)
        out.folder = Merge.value(base?.folder, mine.folder, theirs.folder, mineIsLater: later)
        let b = base.map(words), m = words(mine), t = words(theirs)
        if m == t || t == b {} else if m == b { take(theirs, into: &out) } else {
            let mineWins = mine.isLocked == theirs.isLocked ? later : mine.isLocked
            let winner = mineWins ? mine : theirs, loser = mineWins ? theirs : mine
            take(winner, into: &out)
            if let w = winner.text, let l = loser.text {
                out.text?.title = Merge.value(base?.text?.title, mine.text!.title, theirs.text!.title, mineIsLater: later)
                if l.body == w.body || l.body == base?.text?.body {}
                else if w.body == base?.text?.body { out.text?.body = l.body; out.pictures = loser.pictures }
                // One of them has only gone on writing.
                else if l.body.hasPrefix(w.body) { out.text?.body = l.body; out.pictures = loser.pictures }
                else if w.body.hasPrefix(l.body) {}
                else { other = loser; other?.text?.title = loc("\(l.title) (другая версия)") }
            } else if loser.isLocked || loser.text?.body.isEmpty == false { other = loser }
        }
        if out.isLocked { out.folder = "" }
        if var o = other {
            // The same on every device and at every try.
            let mark = (loserData(o) + Data(mine.id.uuidString.utf8)), h = Array(SHA256.hash(data: mark))
            o.id = UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]))
            o.pinned = false
            if o.isLocked { o.origin = o.origin ?? mine.id }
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
        if let vault, let key = keys[vault.id] {
            for id in dirty {
                guard let i = notes.firstIndex(where: { $0.id == id }), let t = opened[id], let s = try? NoteVault.seal(t, note: notes[i].origin ?? id, vault: vault.id, key: key) else { continue }
                notes[i].sealed = s
                notes[i].vault = vault.id
                dirty.remove(id)
            }
        }
        let done = file.save(File(notes: notes, vaults: vaults))
        unsaved = !done
        if failed == done { failed = !done }
        if done, told { sync.touched() }
        return done
    }
}
