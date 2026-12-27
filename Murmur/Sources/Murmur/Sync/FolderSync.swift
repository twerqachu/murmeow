import Foundation
import Observation
import SwiftData

/// Keeps the library and a folder of the user's choice the same. In iCloud Drive or any other cloud the folder is on
/// all their devices, so the libraries become one; Murmeow itself talks to no server.
///
///     Murmeow/library.json
///     Murmeow/Recordings/2026-12-25 14-03 <uuid>/{audio.m4a, note.md, picture.png, recording.json}
///     Murmeow/Deleted/<uuid>
///     Murmeow/{Notebooks,No notebook,Reminders,About you}/<key>.json, see `SyncShelf`
///
/// `recording.json` is written last: a folder without it is still on its way and is left alone.
@MainActor
@Observable
final class FolderSync {
    static let shared = FolderSync(root: FileStore.root)

    struct Known: Codable { var base: String?; var seen: String?; var seenAt: Date? }
    struct State: Codable {
        /// The folder this is about. Another folder starts from nothing.
        var library: UUID?
        var known: [UUID: Known] = [:]
        var deleted: Set<UUID> = []
        var last: Date?
        /// By shelf and key. Optional, as files written before have none.
        var small: [String: SyncShelf.Known]?
        var buried: Set<String>?
    }
    private struct Library: Codable { var id = UUID() }
    struct Envelope: Codable { var version = 1; var modified: Date; var record: SyncRecord }

    enum Failure: LocalizedError {
        case noFolder, notReady
        var errorDescription: String? {
            switch self {
            case .noFolder: loc("Папка недоступна. Выберите её ещё раз")
            case .notReady: loc("Файл ещё не скачан из облака")
            }
        }
    }

    private(set) var isRunning = false
    private(set) var error: String?
    private(set) var last: Date?
    private(set) var folderName: String?
    /// Deleted on another device, but so many that the user is asked first.
    private(set) var heldDeletions = 0
    static let deletionsAtOnce = 5

    @ObservationIgnored private let root: URL
    @ObservationIgnored private let file: JSONFile<State>
    @ObservationIgnored private var state: State
    @ObservationIgnored private var again = false
    @ObservationIgnored var folder: (() -> URL?)?
    @ObservationIgnored var shelves: [SyncShelf] = []
    /// Asked for a pass a little after the last change.
    @ObservationIgnored var onTouch: (() -> Void)?
    /// Shelves loaded from an old copy that have been compared with the folder since.
    @ObservationIgnored private var compared: Set<String> = []
    @ObservationIgnored private var touch: Task<Void, Never>?
    private static let profileKey = "sync.profile"
    var takesProfile = UserDefaults.standard.bool(forKey: FolderSync.profileKey) { didSet { UserDefaults.standard.set(takesProfile, forKey: Self.profileKey) } }
    private static let key = "sync.folder"

    init(root: URL) {
        self.root = root
        file = JSONFile("sync-state.json", in: root)
        state = file.load() ?? State()
        last = state.last
        folderName = Self.bookmarked()?.lastPathComponent
    }

    var isOn: Bool { folderName != nil || folder != nil }

    // MARK: The folder

    private static func bookmarked() -> URL? {
        guard !FileStore.isTesting, let d = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: d, bookmarkDataIsStale: &stale) else { return nil }
        if stale { remember(url) }
        return url
    }

    @discardableResult
    private static func remember(_ url: URL) -> Bool {
        let open = url.startAccessingSecurityScopedResource()
        defer { if open { url.stopAccessingSecurityScopedResource() } }
        guard let d = try? url.bookmarkData() else { return false }
        UserDefaults.standard.set(d, forKey: key)
        return true
    }

    func choose(_ url: URL) {
        guard Self.remember(url) else { error = Failure.noFolder.errorDescription; return }
        folderName = url.lastPathComponent
        error = nil
    }

    /// The files stay where they are.
    func turnOff() {
        UserDefaults.standard.removeObject(forKey: Self.key)
        folderName = nil
        error = nil
        heldDeletions = 0
    }

    /// The user deleted it, which is something else than not having it.
    func deleted(_ id: UUID) {
        guard isOn, state.known[id]?.base != nil else { return }
        state.deleted.insert(id)
        file.save(state)
    }

    /// The same for the small things.
    func deleted(_ shelf: String, _ key: String) {
        guard isOn, state.small?[Self.name(shelf, key)]?.base != nil else { return }
        state.buried = (state.buried ?? []).union([Self.name(shelf, key)])
        file.save(state)
    }

    private static func name(_ shelf: String, _ key: String) -> String { shelf + "/" + key }

    /// Something small was changed. Several changes in a row make one pass.
    func touched() {
        guard isOn, onTouch != nil else { return }
        touch?.cancel()
        touch = Task {
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { onTouch?() }
        }
    }

    /// The library was put back or built anew: it is older than what was last agreed on, and must not pass for a newer one.
    func startOver() { state = State(); last = nil }

    // MARK: One pass

    /// `busy`: recordings being worked on wait for the next time. `remove` deletes one here.
    func run(_ context: ModelContext, busy: (UUID) -> Bool = { _ in false }, allowDeletions: Bool = false, remove: (Recording) -> Void) async {
        guard isOn else { return }
        guard !isRunning else { again = true; return }
        isRunning = true
        repeat {
            again = false
            do {
                guard let place = folder?() ?? Self.bookmarked() else { throw Failure.noFolder }
                let open = place.startAccessingSecurityScopedResource()
                defer { if open { place.stopAccessingSecurityScopedResource() } }
                try await pass(place.appending(path: "Murmeow", directoryHint: .isDirectory), context, busy, allowDeletions, remove)
                error = nil
                state.last = .now
                last = state.last
            } catch {
                print("[Murmur] sync:", error)
                self.error = error.localizedDescription
            }
            file.save(state)
        } while again
        isRunning = false
    }

    private func pass(_ home: URL, _ context: ModelContext, _ busy: (UUID) -> Bool, _ allowDeletions: Bool, _ remove: (Recording) -> Void) async throws {
        let library = try await Self.open(home)
        if state.library != library { state = State(library: library) }

        let there = try await Self.look(home)
        let mine = try context.fetch(FetchDescriptor<Recording>())
        let here = Dictionary(mine.map { ($0.id, $0) }) { a, _ in a }
        let records = mine.map(SyncRecord.init)
        let prints = await Self.prints(records)
        for r in records where state.known[r.id]?.seen != prints[r.id] {
            // Seen for the first time: nobody knows when it changed, so it does not win over a later version in the folder.
            let first = state.known[r.id]?.seen == nil
            state.known[r.id, default: .init()].seen = prints[r.id]
            state.known[r.id]?.seenAt = first ? r.createdAt : .now
        }

        var doomed: [Recording] = []
        for id in Set(here.keys).union(there.folders.keys).union(state.deleted) {
            guard !busy(id) else { continue }
            var remote: Envelope?
            if let f = there.folders[id] {
                // Not here yet, or not readable: nothing is decided about it now.
                guard let e = await Self.read(f), e.version == 1 else { continue }
                remote = e
            }
            let print = remote?.record.fingerprint
            let local = here[id].flatMap { _ in prints[id].map { SyncPlan.Side(print: $0, modified: state.known[id]?.seenAt ?? .distantPast) } }
            let action = SyncPlan.decide(local: local, remote: remote.flatMap { r in print.map { .init(print: $0, modified: r.modified) } },
                                         base: state.known[id]?.base, deletedHere: state.deleted.contains(id), deletedThere: there.deleted[id])
            do {
                switch action {
                case .nothing:
                    if local != nil, local?.print == print { state.known[id]?.base = print }
                case .forget: forget(id)
                case .upload:
                    if let r = here[id] { try await upload(r, local!, home, there.folders[id]) }
                case .download:
                    if let remote { try await download(remote, print!, there.folders[id]!, here[id], context) }
                case .conflict(let keepLocal):
                    guard let r = here[id], let remote, let f = there.folders[id] else { continue }
                    let loser = keepLocal ? remote : Envelope(modified: local!.modified, record: SyncRecord(r))
                    try await Self.write(JSONEncoder().encode(loser), to: f.appending(path: "conflict \(Self.stamp(.now, seconds: true)).json"))
                    if keepLocal { try await upload(r, local!, home, f) } else { try await download(remote, print!, f, r, context) }
                case .deleteThere:
                    try await Self.bury(id, in: home, there.folders[id])
                    forget(id)
                case .deleteHere:
                    if let r = here[id] { doomed.append(r) }
                }
            } catch {
                // One bad file must not keep the others waiting.
                Swift.print("[Murmur] not synced:", id, error)
                self.error = error.localizedDescription
            }
        }
        if doomed.count > Self.deletionsAtOnce, !allowDeletions {
            heldDeletions = doomed.count
        } else {
            heldDeletions = 0
            for r in doomed where !busy(r.id) { let id = r.id; remove(r); forget(id) }
        }
        try context.save()
        // While the user is being asked, what goes with those recordings waits as well.
        if heldDeletions == 0 { for s in shelves { await pass(home, s) } }
    }

    private func pass(_ home: URL, _ shelf: SyncShelf) async {
        guard shelf.health() != .locked else { return }
        let dir = home.appending(path: shelf.name, directoryHint: .isDirectory), prefix = shelf.name + "/"
        var known = state.small ?? [:]
        if shelf.health() == .old, !compared.contains(shelf.name) { for k in known.keys where k.hasPrefix(prefix) { known[k] = nil } }
        let here = shelf.all()
        for (k, d) in here {
            let n = prefix + k, print = SyncShelf.print(d)
            guard known[n]?.seen != print else { continue }
            // As with recordings: seen for the first time it does not win.
            known[n, default: .init()].seenAt = known[n]?.seen == nil ? .distantPast : .now
            known[n]?.seen = print
        }
        state.small = known
        let there: Set<String>
        do { there = try await Self.keys(dir) } catch { self.error = error.localizedDescription; return }
        let buried = (state.buried ?? []).filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }

        var changed = false
        for key in Set(here.keys).union(there).union(buried) {
            let n = prefix + key, file = dir.appending(path: key + ".json"), mine = here[key], base = known[n]?.base
            do {
                var paper: SyncShelf.Paper?
                if there.contains(key) {
                    // Not here yet, or from a newer Murmeow.
                    guard let p = await Self.paper(file), p.version == 1 else { continue }
                    paper = p
                }
                var theirs: Data?
                if let v = paper?.value { guard let own = shelf.read(v) else { continue }; theirs = own }
                /// nil: changed by the user in the meantime, the next pass takes it.
                func put(_ d: Data?) -> Bool {
                    guard shelf.all()[key] == mine else { return false }
                    shelf.put(key, d)
                    changed = true
                    return true
                }
                func agree(_ d: Data) { state.small?[n] = .init(base: d, seen: SyncShelf.print(d), seenAt: paper?.modified ?? .now) }
                func forget() { state.small?[n] = nil; state.buried?.remove(n) }
                func upload(_ d: Data?, _ at: Date) async throws { try await Self.write(JSONEncoder().encode(SyncShelf.Paper(modified: at, value: d)), to: file) }

                if mine == nil, state.buried?.contains(n) == true {
                    if let theirs, theirs != base { if put(theirs) { agree(theirs); state.buried?.remove(n) }; continue }
                    if theirs != nil { try await upload(nil, .now) }
                    forget()
                } else if let mine {
                    state.buried?.remove(n)
                    let at = max(known[n]?.seenAt ?? .distantPast, Date(timeIntervalSince1970: 0))
                    if let theirs {
                        if mine == theirs { agree(mine); continue }
                        if mine == base { if put(theirs) { agree(theirs) }; continue }
                        if theirs == base { try await upload(mine, at); agree(mine); continue }
                        guard let one = shelf.merge(base, mine, theirs, at > paper!.modified) else { continue }
                        if one != mine { guard put(one) else { continue } }
                        if one != theirs { try await upload(one, .now) }
                        agree(one)
                    } else if paper != nil, mine == base {
                        if put(nil) { forget() }
                    } else {
                        try await upload(mine, at)
                        agree(mine)
                    }
                } else if let theirs, put(theirs) { agree(theirs) }
            } catch {
                Swift.print("[Murmur] not synced:", n, error)
                self.error = error.localizedDescription
            }
        }
        if shelf.health() == .old { compared.insert(shelf.name) }
        if changed { shelf.changed() }
    }

    private func forget(_ id: UUID) {
        state.deleted.remove(id)
        state.known[id] = nil
    }

    private func upload(_ r: Recording, _ side: SyncPlan.Side, _ home: URL, _ old: URL?) async throws {
        // Read again: it may have changed while others were copied. Then the next pass takes it.
        let record = SyncRecord(r), note = Data(MarkdownExporter.markdown(for: r).utf8), id = r.id
        let to = old ?? home.appending(path: "Recordings/\(Self.stamp(r.createdAt)) \(id.uuidString)", directoryHint: .isDirectory)
        let data = try JSONEncoder().encode(Envelope(modified: side.modified, record: record))
        try await Self.put(data, note, sound: record.hasAudio ? sound(id) : nil, picture: picture(id), into: to, grave: home.appending(path: "Deleted/\(id.uuidString)"))
        state.known[id, default: .init()].base = record.fingerprint
    }

    private func download(_ e: Envelope, _ print: String, _ from: URL, _ old: Recording?, _ context: ModelContext) async throws {
        let id = e.record.id
        try await Self.fetch(from, sound: e.record.hasAudio ? sound(id) : nil, picture: picture(id), hasPicture: e.record.picture != nil)
        if let old, !old.isDeleted { e.record.write(to: old) } else { context.insert(e.record.make()) }
        try context.save()
        state.deleted.remove(id)
        state.known[id] = Known(base: print, seen: print, seenAt: e.modified)
    }

    private func sound(_ id: UUID) -> URL { root.appending(path: "Recordings/\(id.uuidString)/audio.m4a") }
    private func picture(_ id: UUID) -> URL { root.appending(path: "Recordings/\(id.uuidString)/picture.png") }

    // MARK: Files, away from the screen's thread

    private nonisolated static func stamp(_ d: Date, seconds: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = seconds ? "yyyy-MM-dd HH-mm-ss" : "yyyy-MM-dd HH-mm"
        return f.string(from: d)
    }

    @concurrent private nonisolated static func prints(_ all: [SyncRecord]) async -> [UUID: String] {
        Dictionary(all.map { ($0.id, $0.fingerprint) }) { a, _ in a }
    }

    @concurrent private nonisolated static func open(_ home: URL) async throws -> UUID {
        let fm = FileManager.default, card = home.appending(path: "library.json")
        for d in ["Recordings", "Deleted"] { try fm.createDirectory(at: home.appending(path: d), withIntermediateDirectories: true) }
        if let l = try? JSONDecoder().decode(Library.self, from: readData(card)) { return l.id }
        // There, but not downloaded or damaged: a new one would make every device start over.
        if fm.fileExists(atPath: card.path) || fm.fileExists(atPath: home.appending(path: ".library.json.icloud").path) { throw Failure.notReady }
        let new = Library()
        try writeData(JSONEncoder().encode(new), to: card)
        return new.id
    }

    @concurrent private nonisolated static func look(_ home: URL) async throws -> (folders: [UUID: URL], deleted: [UUID: Date]) {
        let fm = FileManager.default
        var folders: [UUID: URL] = [:], deleted: [UUID: Date] = [:]
        for u in try fm.contentsOfDirectory(at: home.appending(path: "Recordings"), includingPropertiesForKeys: nil) {
            if let id = UUID(uuidString: String(u.lastPathComponent.suffix(36))) { folders[id] = u }
        }
        for u in try fm.contentsOfDirectory(at: home.appending(path: "Deleted"), includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: u.lastPathComponent) else { continue }
            // Without its date it still counts when the recording is gone from the folder as well.
            deleted[id] = (try? Double(String(decoding: readData(u), as: UTF8.self))).flatMap { $0 }.map(Date.init(timeIntervalSince1970:)) ?? .distantPast
        }
        return (folders, deleted)
    }

    @concurrent private nonisolated static func read(_ folder: URL) async -> Envelope? {
        try? JSONDecoder().decode(Envelope.self, from: readData(folder.appending(path: "recording.json")))
    }

    @concurrent private nonisolated static func keys(_ dir: URL) async throws -> Set<String> {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Set(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }.map { $0.deletingPathExtension().lastPathComponent })
    }

    @concurrent private nonisolated static func paper(_ url: URL) async -> SyncShelf.Paper? {
        try? JSONDecoder().decode(SyncShelf.Paper.self, from: readData(url))
    }

    @concurrent private nonisolated static func write(_ d: Data, to url: URL) async throws { try writeData(d, to: url) }

    @concurrent private nonisolated static func put(_ record: Data, _ note: Data, sound: URL?, picture: URL, into dir: URL, grave: URL) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let audio = dir.appending(path: "audio.m4a")
        if let sound, fm.fileExists(atPath: sound.path), !fm.fileExists(atPath: audio.path) { try copy(sound, to: audio) }
        if fm.fileExists(atPath: picture.path) { try copy(picture, to: dir.appending(path: "picture.png")) }
        try writeData(note, to: dir.appending(path: "note.md"))
        try writeData(record, to: dir.appending(path: "recording.json"))
        if fm.fileExists(atPath: grave.path) { try? fm.removeItem(at: grave) }
    }

    @concurrent private nonisolated static func fetch(_ dir: URL, sound: URL?, picture: URL, hasPicture: Bool) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: picture.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Sound never changes after it was recorded.
        if let sound, !fm.fileExists(atPath: sound.path) { try copy(dir.appending(path: "audio.m4a"), to: sound) }
        // Squares are drawn from the record itself and may have no file.
        if hasPicture { try? copy(dir.appending(path: "picture.png"), to: picture) }
    }

    @concurrent private nonisolated static func bury(_ id: UUID, in home: URL, _ folder: URL?) async throws {
        try writeData(Data("\(Date.now.timeIntervalSince1970)".utf8), to: home.appending(path: "Deleted/\(id.uuidString)"))
        guard let folder else { return }
        try coordinate(writing: folder, .forDeleting) { try FileManager.default.removeItem(at: $0) }
    }

    /// Waits for a file that is still in the cloud.
    private nonisolated static func readData(_ url: URL) throws -> Data {
        var out: Result<Data, Error> = .failure(Failure.notReady), trouble: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &trouble) { u in out = Result { try Data(contentsOf: u) } }
        if let trouble { throw trouble }
        return try out.get()
    }

    private nonisolated static func writeData(_ d: Data, to url: URL) throws {
        try coordinate(writing: url, .forReplacing) { try d.write(to: $0, options: .atomic) }
    }

    /// Whole or not at all.
    private nonisolated static func copy(_ from: URL, to: URL) throws {
        let fm = FileManager.default
        let part = to.deletingLastPathComponent().appending(path: ".part-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: part) }
        var out: Result<Void, Error> = .failure(Failure.notReady), trouble: NSError?
        NSFileCoordinator().coordinate(readingItemAt: from, options: .withoutChanges, error: &trouble) { u in out = Result { try fm.copyItem(at: u, to: part) } }
        if let trouble { throw trouble }
        try out.get()
        try coordinate(writing: to, .forReplacing) { u in
            if fm.fileExists(atPath: u.path) { _ = try fm.replaceItemAt(u, withItemAt: part) } else { try fm.moveItem(at: part, to: u) }
        }
    }

    private nonisolated static func coordinate(writing url: URL, _ o: NSFileCoordinator.WritingOptions, _ work: (URL) throws -> Void) throws {
        var out: Result<Void, Error> = .failure(Failure.noFolder), trouble: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: o, error: &trouble) { u in out = Result { try work(u) } }
        if let trouble { throw trouble }
        try out.get()
    }
}

extension AppModel {
    /// Safe to call often.
    func syncFolder(allowDeletions: Bool = false) {
        guard libraryError == nil, FolderSync.shared.isOn else { return }
        FolderSync.shared.shelves = shelves
        Task {
            await FolderSync.shared.run(context, busy: { [processing] in processing.stage(for: $0) != nil }, allowDeletions: allowDeletions) { [weak self] in self?.delete($0) }
        }
    }
}
