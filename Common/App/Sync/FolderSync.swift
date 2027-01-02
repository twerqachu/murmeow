import Foundation
import Observation
import SwiftData
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Keeps the library and a folder of the user's choice the same. In iCloud Drive or any other cloud the folder is on
/// all their devices, so the libraries become one. The same is done with a server of the user's own and
/// with their Google Drive and their Neon database, see `server`, `drive`, `neon` and `SyncPlace`.
///
///     Murmeow/library.json
///     Murmeow/Recordings/2026-12-25 14-03 <uuid>/{audio.m4a, note.md, picture.png, recording.json}
///     Murmeow/Deleted/<uuid>
///     Murmeow/{Notebooks,No notebook,Reminders,Notes,Note locks,About you}/<key>.json, see `SyncShelf`
///     Murmeow/Note pictures/<uuid>
///
/// `recording.json` is written last: a folder without it is still on its way and is left alone.
@MainActor
@Observable
final class FolderSync {
    /// With the folder.
    static let shared: FolderSync = {
        let s = FolderSync(root: FileStore.root)
        s.partners = [server, drive, neon]
        return s
    }()
    /// With the user's own server.
    static let server = FolderSync(root: FileStore.root, .server)
    /// With the user's Google Drive.
    static let drive = FolderSync(root: FileStore.root, .drive)
    /// With the user's Neon database, for notes and what else is small.
    static let neon = FolderSync(root: FileStore.root, .neon)
    static let all = [shared, server, drive, neon]

    enum Kind {
        case folder, server, drive, neon
        /// The file with what was agreed on, and the setting about "About you".
        var names: (file: String, profile: String) {
            switch self {
            case .folder: ("sync-state.json", "sync.profile")
            case .server: ("sync-server.json", "sync.server.profile")
            case .drive: ("sync-drive.json", "sync.drive.profile")
            case .neon: ("sync-neon.json", "sync.neon.profile")
            }
        }
    }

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
        /// Pictures of notes that are of no use any longer, and may still lie there.
        var pictures: Set<UUID>?
        /// Prints of the texts of recordings that were sent; nil when none lie there, see `takesTexts`.
        var texts: [String: String]?
        /// Of those, the ones whose recording was deleted.
        var textsGone: Set<String>?
    }
    private(set) var isRunning = false
    private(set) var error: String?
    private(set) var last: Date?
    private(set) var folderName: String?
    private(set) var account: ServerPlace.Account?
    /// Whose Google Drive.
    private(set) var driveOwner: String?
    private(set) var base: NeonPlace.Account?
    @ObservationIgnored private var keys: GoogleKeys?
    /// Deleted on another device, but so many that the user is asked first.
    private(set) var heldDeletions = 0
    static let deletionsAtOnce = 5

    @ObservationIgnored private let root: URL
    @ObservationIgnored private let file: JSONFile<State>
    @ObservationIgnored private var state: State
    @ObservationIgnored private var again = false
    @ObservationIgnored var folder: (() -> URL?)?
    @ObservationIgnored var place: (() -> any SyncPlace)?
    /// Hears of everything the user changes or deletes as well.
    @ObservationIgnored private var partners: [FolderSync] = []
    /// The places take turns: each would add the same new recording.
    private static var line: Task<Void, Never>?
    @ObservationIgnored var shelves: [SyncShelf] = []
    @ObservationIgnored var pictures: SyncPictures?
    /// Asked for a pass a little after the last change.
    @ObservationIgnored var onTouch: (() -> Void)?
    /// Shelves loaded from an old copy that have been compared with the folder since.
    @ObservationIgnored private var compared: Set<String> = []
    @ObservationIgnored private var touch: Task<Void, Never>?
    private let profileKey: String
    private let isDrive: Bool, isNeon: Bool
    var takesProfile: Bool { didSet { UserDefaults.standard.set(takesProfile, forKey: profileKey) } }
    /// Whether the words of the recordings go to the database, to be read in the browser. Off, they are erased there.
    var takesTexts: Bool { didSet { if isNeon { UserDefaults.standard.set(takesTexts, forKey: Self.textsKey) } } }
    private static let textsKey = "sync.neon.texts"
    private static let key = "sync.folder", serverKey = "sync.server", secret = "sync_server_key", driveKey = "sync.drive", driveSecret = "google_drive_key", neonSecret = "neon_connection"

    init(root: URL, _ kind: Kind = .folder) {
        self.root = root
        profileKey = kind.names.profile
        isDrive = if case .drive = kind { true } else { false }
        takesProfile = UserDefaults.standard.bool(forKey: profileKey)
        isNeon = if case .neon = kind { true } else { false }
        takesTexts = isNeon && UserDefaults.standard.bool(forKey: Self.textsKey)
        file = JSONFile(kind.names.file, in: root)
        state = file.load() ?? State()
        last = state.last
        switch kind {
        case .folder: folderName = Self.bookmarked()?.lastPathComponent
        case .server: account = Self.savedAccount()
        case .neon: base = Self.mayRead ? Keychain.read(Self.neonSecret).flatMap { try? NeonPlace.Account($0) } : nil
        case .drive:
            if Self.mayRead, let c = GoogleAccount.clientID, let k = Keychain.read(Self.driveSecret), let who = UserDefaults.standard.string(forKey: Self.driveKey) {
                (driveOwner, keys) = (who, GoogleKeys(client: c, refresh: k))
            }
        }
    }

    var isOn: Bool { folderName != nil || account != nil || driveOwner != nil || base != nil || folder != nil || place != nil }

    private func makePlace() throws -> any SyncPlace {
        if let place { return place() }
        if let account { return ServerPlace(account, root: root) }
        if let base { return NeonPlace(base) }
        if let d = drivePlace() { return d }
        guard let url = folder?() ?? Self.bookmarked() else { throw FolderPlace.Failure.noFolder }
        return FolderPlace(url)
    }

    /// Whether what the user is signed in to is meant for this process.
    private static var mayRead: Bool { !FileStore.isTesting && !FileStore.isCopy }

    // MARK: Google Drive

    private func drivePlace() -> DrivePlace? { keys.map { k in DrivePlace(root: root) { try await k.key(fresh: $0) } } }

    /// `refresh` is what signing in gave.
    func connect(client: String, refresh: String) async throws {
        let k = GoogleKeys(client: client, refresh: refresh)
        let who = try await DrivePlace(root: root) { try await k.key(fresh: $0) }.owner().email
        try Keychain.save(refresh, for: Self.driveSecret)
        UserDefaults.standard.set(who, forKey: Self.driveKey)
        (driveOwner, keys, error) = (who, k, nil)
    }

    /// What a place says when nothing has changed since the last time; nil when it cannot be asked now.
    func news(since mark: String?) async -> (changed: Bool, mark: String)? {
        if let account {
            guard let r = try? await ServerPlace.revision(account) else { return nil }
            return ("\(r)" != mark, "\(r)")
        }
        if let base {
            guard let r = try? await NeonPlace.revision(base) else { return nil }
            return (r != mark, r)
        }
        guard let d = drivePlace() else { return nil }
        let n = try? await d.changes(since: mark)
        await d.end()
        return n
    }

    // MARK: Neon

    /// Asks the database first. The whole line holds the password and lies only in the Keychain.
    func connect(neon pasted: String) async throws {
        let a = try NeonPlace.Account(pasted)
        _ = try await NeonPlace.revision(a)
        try Keychain.save(a.connection, for: Self.neonSecret)
        (base, error) = (a, nil)
    }

    // MARK: The server

    private static func savedAccount() -> ServerPlace.Account? {
        guard Self.mayRead, let a = UserDefaults.standard.url(forKey: serverKey), let k = Keychain.read(secret) else { return nil }
        return .init(address: a, key: k)
    }

    /// Asks the server first: what does not work is not kept.
    func connect(_ address: String, key: String) async throws {
        let a = ServerPlace.Account(address: try ServerPlace.address(address), key: key.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !a.key.isEmpty else { throw ServerPlace.Failure.key }
        _ = try await ServerPlace.revision(a)
        try keep(await ServerPlace.exchange(a, name: Self.deviceName))
        error = nil
    }

    private func keep(_ a: ServerPlace.Account) throws {
        try Keychain.save(a.key, for: Self.secret)
        UserDefaults.standard.set(a.address, forKey: Self.serverKey)
        account = a
    }

    private static var deviceName: String {
        #if os(iOS)
        UIDevice.current.name
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    // MARK: The folder

    private static func bookmarked() -> URL? {
        guard Self.mayRead, let d = UserDefaults.standard.data(forKey: key) else { return nil }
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
        guard Self.remember(url) else { error = FolderPlace.Failure.noFolder.errorDescription; return }
        folderName = url.lastPathComponent
        error = nil
    }

    /// What is in the folder, on the server or in the Drive stays there. Google is not told: it would sign out the other devices as well.
    func turnOff() {
        if let a = account {
            // The server forgets this device as well, when it can be reached.
            if ServerPlace.isToken(a.key) { Task { _ = try? await ServerPlace.ask(a, "DELETE", "token") } }
            UserDefaults.standard.removeObject(forKey: Self.serverKey)
            try? Keychain.save("", for: Self.secret)
            account = nil
        } else if driveOwner != nil {
            UserDefaults.standard.removeObject(forKey: Self.driveKey)
            try? Keychain.save("", for: Self.driveSecret)
            (driveOwner, keys) = (nil, nil)
        } else if base != nil {
            try? Keychain.save("", for: Self.neonSecret)
            base = nil
            // Another database has to be asked for anew.
            takesTexts = false
        } else {
            UserDefaults.standard.removeObject(forKey: Self.key)
            folderName = nil
        }
        error = nil
        heldDeletions = 0
    }

    /// The user deleted it, which is something else than not having it.
    func deleted(_ id: UUID) {
        for p in partners { p.deleted(id) }
        if state.texts?.removeValue(forKey: id.uuidString) != nil {
            state.textsGone = (state.textsGone ?? []).union([id.uuidString])
            file.save(state)
        }
        guard isOn, state.known[id]?.base != nil else { return }
        state.deleted.insert(id)
        file.save(state)
    }

    /// The same for the small things.
    func deleted(_ shelf: String, _ key: String) {
        for p in partners { p.deleted(shelf, key) }
        guard isOn, state.small?[Self.name(shelf, key)]?.isAgreed == true else { return }
        state.buried = (state.buried ?? []).union([Self.name(shelf, key)])
        file.save(state)
    }

    /// A note was locked: what was agreed on is known from here on only by its print, even where the sync is off now.
    func veil(_ shelf: String, _ key: String) {
        for p in partners { p.veil(shelf, key) }
        let n = Self.name(shelf, key)
        if let b = state.small?[n]?.base {
            state.small?[n]?.print = SyncShelf.print(b)
            state.small?[n]?.base = nil
            file.save(state)
        }
        if isDrive { DrivePlace.forgetPapers(in: root) }
    }

    func dropped(notePictures all: Set<UUID>) {
        for p in partners { p.dropped(notePictures: all) }
        guard isOn, !all.isEmpty else { return }
        state.pictures = (state.pictures ?? []).union(all)
        file.save(state)
    }

    private static func name(_ shelf: String, _ key: String) -> String { shelf + "/" + key }

    /// Something small was changed. Several changes in a row make one pass.
    func touched() {
        guard isOn || partners.contains(where: \.isOn), onTouch != nil else { return }
        touch?.cancel()
        touch = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { onTouch?() }
        }
    }

    /// The library was put back or built anew: it is older than what was last agreed on, and must not pass for a newer one.
    func startOver() {
        for p in partners { p.startOver() }
        // The texts still lie there, and have to go when they are switched off.
        state = State(texts: state.texts, textsGone: state.textsGone)
        last = nil
    }

    // MARK: One pass

    /// `busy`: recordings being worked on wait for the next time. `remove` deletes one here.
    func run(_ context: ModelContext, busy: @escaping (UUID) -> Bool = { _ in false }, allowDeletions: Bool = false, remove: @escaping (Recording) -> Void) async {
        guard isOn else { return }
        guard !isRunning else { again = true; return }
        isRunning = true
        let before = Self.line
        let turn = Task { await before?.value; await self.passes(context, busy, allowDeletions, remove) }
        Self.line = turn
        await turn.value
        isRunning = false
    }

    private func passes(_ context: ModelContext, _ busy: (UUID) -> Bool, _ allowDeletions: Bool, _ remove: (Recording) -> Void) async {
        repeat {
            again = false
            // Turned off while it waited.
            guard isOn else { return }
            do {
                // Connected before devices had tokens of their own.
                if self.place == nil, let a = account, !ServerPlace.isToken(a.key) { try keep(await ServerPlace.exchange(a, name: Self.deviceName)) }
                let place = try makePlace()
                error = nil
                do { try await pass(place, context, busy, allowDeletions, remove) } catch { await place.close(); throw error }
                await place.close()
                state.last = .now
                last = state.last
            } catch {
                print("[Murmur] sync:", error)
                self.error = error.localizedDescription
            }
            file.save(state)
        } while again
    }

    /// One bad file must not keep the others waiting.
    private func missed(_ what: Any, _ error: Error) {
        // Another device was faster. Both versions are looked at again in a moment.
        if error as? ServerPlace.Failure == .moved { retry(); return }
        print("[Murmur] not synced:", what, error)
        self.error = error.localizedDescription
    }

    private func retry() {
        guard let onTouch else { return }
        Task { try? await Task.sleep(for: .seconds(8)); onTouch() }
    }

    private func pass(_ place: any SyncPlace, _ context: ModelContext, _ busy: (UUID) -> Bool, _ allowDeletions: Bool, _ remove: (Recording) -> Void) async throws {
        let library = try await place.open()
        if state.library != library { state = state.library == nil ? State(library: library, texts: state.texts, textsGone: state.textsGone) : State(library: library) }

        if place.holdsRecordings { guard try await recordings(place, context, busy, allowDeletions, remove) else { return } }
        // A picture goes before the note that shows it, and comes after it.
        let lying = await send(place)
        for s in shelves { await pass(place, s) }
        if let lying { await fetch(place, lying) }
        if let place = place as? any TextPlace { await texts(place, context) }
    }

    private func texts(_ place: any TextPlace, _ context: ModelContext) async {
        do {
            guard takesTexts else {
                guard state.texts != nil || state.textsGone != nil else { return }
                try await place.erase(texts: nil)
                (state.texts, state.textsGone) = (nil, nil)
                return
            }
            let all = await RecordingText.all(try context.fetch(FetchDescriptor<Recording>()).map(SyncRecord.init)), there = try await place.texts()
            // Known before anything is sent: whatever arrives has to be erased one day.
            state.texts = state.texts ?? [:]
            file.save(state)
            if let gone = state.textsGone {
                try await place.erase(texts: gone)
                state.textsGone = state.textsGone?.subtracting(gone)
                if state.textsGone?.isEmpty == true { state.textsGone = nil }
            }
            var part: [String: Data] = [:], size = 0
            func send() async throws {
                // Deleted or switched off while the others were on their way.
                let some = part.filter { state.textsGone?.contains($0.key) != true }
                (part, size) = ([:], 0)
                guard takesTexts, !some.isEmpty else { return }
                for k in some.keys { state.texts?[k] = "" }
                try await place.put(texts: some)
                for (k, d) in some where state.texts?[k] != nil { state.texts?[k] = SyncShelf.print(d) }
                file.save(state)
            }
            // Sent when it has changed here, not when it is different there: two devices would never come to an end.
            for (k, d) in all where !there.contains(k) || state.texts?[k] != SyncShelf.print(d) {
                part[k] = d
                size += d.count
                if part.count == 50 || size > 2_000_000 { try await send() }
            }
            try await send()
        } catch { missed("texts", error) }
    }

    /// false while the user is being asked: what goes with those recordings waits as well.
    private func recordings(_ place: any SyncPlace, _ context: ModelContext, _ busy: (UUID) -> Bool, _ allowDeletions: Bool, _ remove: (Recording) -> Void) async throws -> Bool {
        let there = try await place.look()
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
        for id in Set(here.keys).union(there.recordings).union(state.deleted) {
            guard !busy(id) else { continue }
            var remote: SyncCard?
            if there.recordings.contains(id) {
                // Not here yet, or not readable: nothing is decided about it now.
                guard let c = await place.card(id) else { continue }
                remote = c
            }
            // A server takes its time, and the user goes on meanwhile.
            if let r = here[id], !Self.isHere(r) { continue }
            let local = here[id].flatMap { _ in prints[id].map { SyncPlan.Side(print: $0, modified: state.known[id]?.seenAt ?? .distantPast) } }
            let action = SyncPlan.decide(local: local, remote: remote.map { .init(print: $0.print, modified: $0.modified) },
                                         base: state.known[id]?.base, deletedHere: state.deleted.contains(id), deletedThere: there.deleted[id])
            do {
                switch action {
                case .nothing:
                    if let local, local.print == remote?.print { state.known[id]?.base = local.print }
                case .forget: forget(id)
                case .upload:
                    if let r = here[id] { try await upload(r, local!, place) }
                case .download:
                    try await download(try await place.envelope(id), here[id], prints[id], place, context)
                case .conflict(let keepLocal):
                    guard let r = here[id] else { continue }
                    let theirs = try await place.envelope(id)
                    guard Self.isHere(r) else { continue }
                    try await place.keep(keepLocal ? theirs : SyncEnvelope(modified: local!.modified, record: SyncRecord(r)))
                    if keepLocal { try await upload(r, local!, place) } else { try await download(theirs, r, prints[id], place, context) }
                case .deleteThere:
                    try await place.bury(id)
                    forget(id)
                case .deleteHere:
                    if let r = here[id] { doomed.append(r) }
                }
                // The first pass can take long, and iOS may end it at any moment.
                if action != .nothing { file.save(state) }
            } catch {
                missed(id, error)
            }
        }
        doomed.removeAll { !Self.isHere($0) || SyncRecord($0).fingerprint != prints[$0.id] }
        if doomed.count > Self.deletionsAtOnce, !allowDeletions {
            heldDeletions = doomed.count
        } else {
            heldDeletions = 0
            for r in doomed where !busy(r.id) { let id = r.id; remove(r); forget(id) }
        }
        try context.save()
        return heldDeletions == 0
    }

    /// Which pictures are there; nil when nobody needs to know.
    private func send(_ place: any SyncPlace) async -> Set<UUID>? {
        guard let pictures, !pictures.needed().isEmpty || state.pictures?.isEmpty == false || shelves.contains(where: { $0.name == AppModel.noteShelf }) else { return nil }
        // A server from before there were any is not asked for nothing.
        var there: Set<UUID> = []
        do { there = try await place.notePictures() } catch {
            if !pictures.needed().isEmpty { missed("pictures", error) }
            return nil
        }
        for id in pictures.needed().subtracting(there) {
            guard let d = try? Data(contentsOf: pictures.file(id)) else { continue }
            do { try await place.add(notePicture: d, id); there.insert(id) } catch { missed(id, error) }
        }
        return there
    }

    private func fetch(_ place: any SyncPlace, _ there: Set<UUID>) async {
        guard let pictures else { return }
        let needed = pictures.needed()
        var arrived = false
        for id in needed.intersection(there) where !FileManager.default.fileExists(atPath: pictures.file(id).path) {
            do {
                let d = try await place.notePicture(id), to = pictures.file(id)
                try FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try d.write(to: to, options: .atomic)
                arrived = true
            } catch { missed(id, error) }
        }
        for id in state.pictures ?? [] {
            if !pictures.needed().contains(id), there.contains(id) {
                do { try await place.remove(notePicture: id) } catch { missed(id, error); continue }
            }
            state.pictures?.remove(id)
        }
        if arrived { pictures.changed() }
    }

    private func pass(_ place: any SyncPlace, _ shelf: SyncShelf) async {
        guard shelf.health() != .locked else { return }
        let prefix = shelf.name + "/"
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
        do { there = try await place.keys(shelf.name) } catch { self.error = error.localizedDescription; return }
        let buried = (state.buried ?? []).filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }

        var changed = false
        for key in Set(here.keys).union(there).union(buried) {
            // What the user is at right now goes out, or a new note would not leave before it is finished. Nothing comes in, see `put`.
            let busy = shelf.busy(key), n = prefix + key, mine = here[key], agreed = known[n] ?? .init(), base = agreed.base
            do {
                var paper: SyncShelf.Paper?
                if there.contains(key) {
                    // Not here yet, or from a newer Murmeow.
                    guard let p = await place.paper(shelf.name, key), p.version == 1 else { continue }
                    paper = p
                }
                var theirs: Data?
                if let v = paper?.value { guard let own = shelf.read(v) else { continue }; theirs = own }
                let twins = await place.twins(shelf.name, key)
                if !twins.isEmpty {
                    if busy { continue }
                    // Written at the same moment: what is in any of them stays.
                    guard twins.allSatisfy({ $0.version == 1 }) else { continue }
                    for v in twins.compactMap(\.value) {
                        guard let own = shelf.read(v), let one = theirs.map({ shelf.merge(nil, $0, own, true) }) ?? own else { throw ServerPlace.Failure.damaged }
                        theirs = one
                    }
                    let one = SyncShelf.Paper(modified: .now, value: theirs)
                    try await place.write(one, shelf.name, key)
                    paper = one
                }
                /// nil: changed by the user in the meantime, the next pass takes it.
                func put(_ d: Data?) -> Bool {
                    guard !shelf.busy(key), shelf.one(key) == mine else { return false }
                    shelf.put(key, d)
                    changed = true
                    return true
                }
                func agree(_ d: Data) { state.small?[n] = .init(base: d, seen: SyncShelf.print(d), seenAt: paper?.modified ?? .now) }
                func forget() { state.small?[n] = nil; state.buried?.remove(n) }
                func upload(_ d: Data?, _ at: Date) async throws { try await place.write(SyncShelf.Paper(modified: at, value: d), shelf.name, key) }

                if mine == nil, state.buried?.contains(n) == true {
                    if let theirs, !agreed.isBase(theirs) { if put(theirs) { agree(theirs); state.buried?.remove(n) }; continue }
                    if theirs != nil { try await upload(nil, .now) }
                    forget()
                } else if let mine {
                    state.buried?.remove(n)
                    let at = max(known[n]?.seenAt ?? .distantPast, Date(timeIntervalSince1970: 0))
                    if let theirs {
                        if mine == theirs { agree(mine); continue }
                        if agreed.isBase(mine) { if put(theirs) { agree(theirs) }; continue }
                        if agreed.isBase(theirs) { try await upload(mine, at); agree(mine); continue }
                        guard !busy, let one = shelf.merge(base, mine, theirs, at > paper!.modified) else { continue }
                        if one != mine { guard put(one) else { continue } }
                        if one != theirs { try await upload(one, .now) }
                        agree(one)
                    } else if paper != nil, agreed.isBase(mine) {
                        if put(nil) { forget() }
                    } else {
                        try await upload(mine, at)
                        agree(mine)
                    }
                } else if let theirs, put(theirs) { agree(theirs) }
            } catch {
                missed(n, error)
            }
        }
        if shelf.health() == .old { compared.insert(shelf.name) }
        if changed { shelf.changed() }
    }

    private func forget(_ id: UUID) {
        state.deleted.remove(id)
        state.known[id] = nil
    }

    private func upload(_ r: Recording, _ side: SyncPlan.Side, _ place: any SyncPlace) async throws {
        guard Self.isHere(r) else { return }
        // Read again: it may have changed while others were copied. Then the next pass takes it.
        let record = SyncRecord(r), note = Data(MarkdownExporter.markdown(for: r).utf8), id = r.id
        try await place.put(SyncEnvelope(modified: side.modified, record: record), note: note, sound: record.hasAudio ? sound(id) : nil, picture: picture(id))
        state.known[id, default: .init()].base = record.fingerprint
    }

    private func download(_ e: SyncEnvelope, _ old: Recording?, _ mine: String?, _ place: any SyncPlace, _ context: ModelContext) async throws {
        let id = e.record.id
        try await place.fetch(id, sound: e.record.hasAudio ? sound(id) : nil, picture: picture(id), hasPicture: e.record.picture != nil)
        if let old {
            // Deleted or changed by the user while the file was on its way: the next pass decides anew.
            guard Self.isHere(old), SyncRecord(old).fingerprint == mine else { return }
            e.record.write(to: old)
        } else { context.insert(e.record.make()) }
        try context.save()
        let print = e.record.fingerprint
        state.deleted.remove(id)
        state.known[id] = Known(base: print, seen: print, seenAt: e.modified)
    }

    /// Reading one that was deleted meanwhile would crash.
    private static func isHere(_ r: Recording) -> Bool { !r.isDeleted && r.modelContext != nil }

    private func sound(_ id: UUID) -> URL { root.appending(path: "Recordings/\(id.uuidString)/audio.m4a") }
    private func picture(_ id: UUID) -> URL { root.appending(path: "Recordings/\(id.uuidString)/picture.png") }

    @concurrent private nonisolated static func prints(_ all: [SyncRecord]) async -> [UUID: String] {
        Dictionary(all.map { ($0.id, $0.fingerprint) }) { a, _ in a }
    }
}

extension AppModel {
    /// With every place that is on. Safe to call often.
    func syncFolder(allowDeletions: Bool = false) {
        for s in FolderSync.all { sync(s, allowDeletions: allowDeletions) }
        if libraryError == nil, !FolderSync.all.contains(where: \.isOn) { NotesStore.shared.shelve() }
    }

    func sync(_ s: FolderSync, allowDeletions: Bool = false) {
        guard libraryError == nil, s.isOn else { return }
        s.shelves = shelves(profile: s.takesProfile)
        s.pictures = NotesStore.shared.syncPictures
        #if os(iOS)
        // Often the user has just left: iOS gives half a minute to finish.
        var pause = UIBackgroundTaskIdentifier.invalid
        func finish() { UIApplication.shared.endBackgroundTask(pause); pause = .invalid }
        pause = UIApplication.shared.beginBackgroundTask { finish() }
        #endif
        Task {
            #if os(iOS)
            defer { finish() }
            #endif
            await s.run(context, busy: { [processing] in processing.stage(for: $0) != nil }, allowDeletions: allowDeletions) { [weak self] in self?.delete($0) }
            // Only now: a notebook of that name may just have come from another device.
            NotesStore.shared.shelve()
        }
    }

    /// Murmeow can be seen, and the user is at the device.
    private static var isWatched: Bool {
        #if os(iOS)
        UIApplication.shared.applicationState == .active
        #else
        NSApp.occlusionState.contains(.visible) && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < 600
        #endif
    }

    /// What was changed in the browser or on another device arrives while Murmeow is open.
    func watchPlaces() {
        Task { [weak self] in
            var known: [ObjectIdentifier: String] = [:], turn = 0
            while true {
                try? await Task.sleep(for: .seconds(20))
                guard let self else { return }
                turn += 1
                // Neon counts the time its database is awake, and lets it sleep after five quiet minutes: it is asked
                // often only while someone may be looking.
                let due = (turn % 3 == 0 ? [FolderSync.server, .drive] : []) + (Self.isWatched || turn % 30 == 0 ? [FolderSync.neon] : [])
                for s in due where s.isOn && !s.isRunning {
                    guard let n = await s.news(since: known[ObjectIdentifier(s)]) else { continue }
                    known[ObjectIdentifier(s)] = n.mark
                    if n.changed { self.sync(s) }
                }
            }
        }
    }
}
