import CryptoKit
import Foundation

/// Merging of two versions of the same thing with the one they both come from. What only one side has changed is taken
/// from that side. Without a common ancestor nothing counts as removed.
enum Merge {
    static func value<T: Equatable>(_ base: T?, _ mine: T, _ theirs: T, mineIsLater: Bool) -> T {
        if mine == theirs || theirs == base { return mine }
        if mine == base { return theirs }
        return mineIsLater ? mine : theirs
    }

    /// Item by item: additions of both sides stay, a removal counts unless the other side has gone on changing the item.
    static func list<T: Equatable, K: Hashable>(_ base: [T]?, _ mine: [T], _ theirs: [T], by key: (T) -> K, _ both: (T?, T, T) -> T) -> [T] {
        func table(_ a: [T]) -> [K: T] { Dictionary(a.map { (key($0), $0) }) { x, _ in x } }
        let was = table(base ?? []), here = table(mine), there = table(theirs)
        let kept = mine.compactMap { m -> T? in
            let k = key(m)
            if let t = there[k] { return both(was[k], m, t) }
            return was[k] == m ? nil : m
        }
        return kept + theirs.filter { t in let k = key(t); return here[k] == nil && was[k] != t }
    }
}

extension Notebook {
    static func merged(_ base: Notebook?, _ mine: Notebook, _ theirs: Notebook, mineIsLater later: Bool) -> Notebook {
        var n = mine
        n.name = Merge.value(base?.name, mine.name, theirs.name, mineIsLater: later)
        n.isLife = Merge.value(base?.isLife, mine.isLife, theirs.isLife, mineIsLater: later)
        // An older Murmeow leaves them out: that takes none away.
        if let m = mine.notes, let t = theirs.notes { n.notes = Merge.list(base?.notes, m, t, by: \.note) { _, m, _ in m } } else { n.notes = mine.notes ?? theirs.notes }
        // The same with the notebook it lies in.
        if let m = mine.parent, let t = theirs.parent { n.parent = Merge.value(base?.parent, m, t, mineIsLater: later) } else { n.parent = mine.parent ?? theirs.parent }
        n.cover = Merge.value(base.map(\.cover), mine.cover, theirs.cover, mineIsLater: later)
        n.entries = Merge.list(base?.entries, mine.entries, theirs.entries, by: \.recording) { b, m, t in
            var e = m
            // A chapter is written by a model that takes its time: one that is there is better than none.
            if b == nil, m.chapter == nil || t.chapter == nil { e.chapter = m.chapter ?? t.chapter } else {
                e.chapter = Merge.value(b.map(\.chapter), m.chapter, t.chapter, mineIsLater: later)
            }
            return e
        }
        return n
    }
}

extension Reminder {
    static func merged(_ base: [Reminder]?, _ mine: [Reminder], _ theirs: [Reminder], mineIsLater later: Bool) -> [Reminder] {
        let all = Merge.list(base, mine, theirs, by: \.id) { Merge.value($0, $1, $2, mineIsLater: later) }
        // Both devices may have found the same words: an answered question is not asked again.
        let answered = Set(all.filter { $0.status != .asked }.map { CorrectionBook.key($0.quote) })
        var asked = Set<String>()
        return all.filter { r in
            guard r.status == .asked else { return true }
            let k = CorrectionBook.key(r.quote)
            return !answered.contains(k) && asked.insert(k).inserted
        }
    }
}

extension UserProfile {
    static func merged(_ base: UserProfile?, _ mine: UserProfile, _ theirs: UserProfile, mineIsLater later: Bool) -> UserProfile {
        /// Two devices that meet for the first time fill each other's gaps.
        func one<T: Equatable>(_ k: KeyPath<UserProfile, T>, _ empty: T) -> T {
            let m = mine[keyPath: k], t = theirs[keyPath: k]
            if base == nil, m == empty || t == empty { return m == empty ? t : m }
            return Merge.value(base?[keyPath: k], m, t, mineIsLater: later)
        }
        var p = mine
        p.name = one(\.name, ""); p.form = one(\.form, nil); p.work = one(\.work, ""); p.focus = one(\.focus, ""); p.tone = one(\.tone, nil)
        p.occupations = Merge.list(base?.occupations, mine.occupations, theirs.occupations, by: \.self) { _, m, _ in m }
        p.people = Merge.list(base?.people, mine.people, theirs.people, by: { CorrectionBook.key($0.name) }) { b, m, t in
            if b == nil, m.role.isEmpty { return t }
            if b == nil, t.role.isEmpty { return m }
            return Merge.value(b, m, t, mineIsLater: later)
        }
        return p
    }
}

/// Small things beside the recordings, one file each: `Murmeow/<name>/<key>.json`, or one row each on a server.
@MainActor
struct SyncShelf {
    let name: String
    /// Everything there is here, always written the same way for the same content.
    let all: () -> [String: Data]
    /// nil when a version cannot be read by this app.
    let merge: (_ base: Data?, _ mine: Data, _ theirs: Data, _ mineIsLater: Bool) -> Data?
    /// The same content in this app's own writing.
    let read: (Data) -> Data?
    /// nil takes it away.
    let put: (String, Data?) -> Void
    /// After something was put here.
    let changed: () -> Void
    let one: (String) -> Data?
    /// The user is at it right now: it waits for the next pass.
    let busy: (String) -> Bool
    /// Whether what is here is only an older copy, or cannot be opened at all.
    let health: () -> Health

    enum Health { case good, old, locked }

    init<V: Codable & Equatable>(_ name: String, health: @escaping () -> Health = { .good }, all: @escaping () -> [String: V], one: ((String) -> V?)? = nil, busy: @escaping (String) -> Bool = { _ in false },
                                 merge: @escaping (V?, V, V, Bool) -> V, put: @escaping (String, V?) -> Void, changed: @escaping () -> Void = {}) {
        func write(_ v: V) -> Data? {
            let e = JSONEncoder()
            e.outputFormatting = .sortedKeys
            return try? e.encode(v)
        }
        func read(_ d: Data) -> V? { try? JSONDecoder().decode(V.self, from: d) }
        self.name = name
        self.all = { all().compactMapValues(write) }
        self.one = { k in (one.map { $0(k) } ?? all()[k]).flatMap(write) }
        self.busy = busy
        self.merge = { b, m, t, later in
            guard let m = read(m), let t = read(t) else { return nil }
            return write(merge(b.flatMap(read), m, t, later))
        }
        self.read = { read($0).flatMap(write) }
        self.put = { k, d in
            guard let d else { put(k, nil); return }
            if let v = read(d) { put(k, v) }
        }
        self.changed = changed
        self.health = health
    }

    /// What lies in the folder. Without a value it was deleted by the user.
    struct Paper: Codable, Sendable { var version = 1; var modified: Date; var value: Data? }

    struct Known: Codable {
        var base: Data?; var seen: String?; var seenAt: Date?
        /// Instead of `base`, when its words must not lie here any longer.
        var print: String?

        var isAgreed: Bool { base != nil || print != nil }
        func isBase(_ d: Data?) -> Bool { d.map { d in base.map { $0 == d } ?? (print == SyncShelf.print(d)) } ?? false }
    }

    nonisolated static func print(_ d: Data) -> String { SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() }
}

extension AppModel {
    nonisolated static let notebookShelf = "Notebooks", placeShelf = "No notebook", reminderShelf = "Reminders", noteShelf = "Notes", lockShelf = "Note locks", profileShelf = "About you"

    /// "About you" only when the user has asked for it: the rest is about recordings, this is about them.
    func shelves(profile: Bool) -> [SyncShelf] {
        let books = NotebookStore.shared, reminding = ReminderStore.shared, notes = NotesStore.shared, me = ProfileStore.shared
        var out = [
            SyncShelf(Self.notebookShelf, health: { books.health },
                      all: { Dictionary(books.notebooks.map { ($0.id.uuidString, $0) }) { a, _ in a } },
                      merge: { Notebook.merged($0, $1, $2, mineIsLater: $3) },
                      put: { k, n in if let n { books.adopt(n) } else if let id = UUID(uuidString: k) { books.drop(id) } }),
            SyncShelf(Self.placeShelf, health: { books.health },
                      all: { books.alone.isEmpty ? [:] : ["all": books.alone.sorted { $0.uuidString < $1.uuidString }] },
                      merge: { b, m, t, _ in Merge.list(b, m, t, by: \.self) { _, m, _ in m }.sorted { $0.uuidString < $1.uuidString } },
                      put: { _, a in books.adopt(alone: Set(a ?? [])) }),
            SyncShelf(Self.reminderShelf, health: { reminding.health },
                      all: { Dictionary(grouping: reminding.items, by: \.recording.uuidString) },
                      merge: { Reminder.merged($0, $1, $2, mineIsLater: $3) },
                      put: { k, r in if let id = UUID(uuidString: k) { reminding.adopt(r ?? [], for: id) } },
                      changed: { [weak self] in self?.reminders.sync() }),
        ] + notes.shelves
        if profile {
            out.append(SyncShelf(Self.profileShelf, health: { me.health }, all: { me.profile.isEmpty ? [:] : ["me": me.profile] },
                                 merge: { UserProfile.merged($0, $1, $2, mineIsLater: $3) }, put: { _, p in me.save(p ?? UserProfile(), told: false) },
                                 changed: { [weak self] in self?.profileChanged() }))
        }
        return out
    }
}
