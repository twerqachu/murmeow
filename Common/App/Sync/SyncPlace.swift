import CryptoKit
import Foundation

/// Where the libraries of the user's devices meet: a folder in any cloud, a server of their own, their Google Drive, or their Neon database.
/// What is decided about each recording is the same for both, see `SyncPlan`.
protocol SyncPlace: Sendable {
    /// Not every place is for recordings.
    var holdsRecordings: Bool { get }
    /// Which library is there; made when there is none. Called first.
    func open() async throws -> UUID
    /// Always called last.
    func close() async
    func look() async throws -> (recordings: Set<UUID>, deleted: [UUID: Date])
    /// nil: not here yet, not readable, or from a newer Murmeow. Then nothing is decided about it.
    func card(_ id: UUID) async -> SyncCard?
    func envelope(_ id: UUID) async throws -> SyncEnvelope
    /// The version that lost.
    func keep(_ loser: SyncEnvelope) async throws
    /// The record goes last: one that is there has its sound. `sound` is nil for what was typed.
    func put(_ e: SyncEnvelope, note: Data, sound: URL?, picture: URL) async throws
    func fetch(_ id: UUID, sound: URL?, picture: URL, hasPicture: Bool) async throws
    func bury(_ id: UUID) async throws

    func keys(_ shelf: String) async throws -> Set<String>
    func paper(_ shelf: String, _ key: String) async -> SyncShelf.Paper?
    /// Other versions written at the same moment, where the place cannot prevent it. The next `write` replaces them all.
    func twins(_ shelf: String, _ key: String) async -> [SyncShelf.Paper]
    func write(_ paper: SyncShelf.Paper, _ shelf: String, _ key: String) async throws

    /// Pictures in notes. One never changes, and those of locked notes come here sealed.
    func notePictures() async throws -> Set<UUID>
    func notePicture(_ id: UUID) async throws -> Data
    func add(notePicture d: Data, _ id: UUID) async throws
    func remove(notePicture id: UUID) async throws
}

/// The same from the side of the device.
@MainActor
struct SyncPictures {
    let needed: () -> Set<UUID>
    let file: (UUID) -> URL
    /// After some have arrived.
    let changed: () -> Void
}

extension SyncPlace {
    var holdsRecordings: Bool { true }
    func twins(_ shelf: String, _ key: String) async -> [SyncShelf.Paper] { [] }
}

/// A key is for one place only: it does not follow to wherever an answer points.
final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
}

enum SyncFiles {
    @concurrent static func hash(_ file: URL) async throws -> (String, Int) {
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        var sum = SHA256(), size = 0
        while let d = try h.read(upToCount: 1 << 20), !d.isEmpty { sum.update(data: d); size += d.count }
        return (sum.finalize().map { String(format: "%02x", $0) }.joined(), size)
    }

    /// Downloads in parts; what has arrived stays after a broken connection. `get` takes a `Range` header and gives the
    /// bytes with the whole size, or nil when there is nothing after what we have.
    static func fill(_ file: URL, hash: String, part: Int, _ get: (_ range: String) async throws -> (Data, Int)?) async throws {
        let fm = FileManager.default, half = file.deletingLastPathComponent().appending(path: ".part-\(hash)")
        if !fm.fileExists(atPath: half.path) { fm.createFile(atPath: half.path, contents: nil) }
        let h = try FileHandle(forWritingTo: half)
        defer { try? h.close() }
        var at = Int(try h.seekToEnd()), total = Int.max
        while at < total {
            guard let (d, all) = try await get("bytes=\(at)-\(at + part - 1)") else { break }
            guard !d.isEmpty else { throw ServerPlace.Failure.damaged }
            try h.write(contentsOf: d)
            (at, total) = (at + d.count, all)
        }
        try h.close()
        guard try await self.hash(half).0 == hash else {
            try? fm.removeItem(at: half)
            throw ServerPlace.Failure.damaged
        }
        if fm.fileExists(atPath: file.path) { _ = try fm.replaceItemAt(file, withItemAt: half) } else { try fm.moveItem(at: half, to: file) }
    }
}

struct SyncEnvelope: Codable, Sendable { var version = 1; var modified: Date; var record: SyncRecord }

/// As much of an envelope as it takes to decide.
struct SyncCard: Codable, Sendable { var print: String; var modified: Date }

/// The shared folder, see `FolderSync` for what lies in it.
actor FolderPlace: SyncPlace {
    enum Failure: LocalizedError {
        case noFolder, notReady
        var errorDescription: String? {
            switch self {
            case .noFolder: loc("Папка недоступна. Выберите её ещё раз")
            case .notReady: loc("Файл ещё не скачан из облака")
            }
        }
    }

    private struct Library: Codable { var id = UUID() }

    private let chosen: URL, home: URL
    private var isScoped = false
    private var folders: [UUID: URL] = [:]

    init(_ chosen: URL) {
        self.chosen = chosen
        home = chosen.appending(path: "Murmeow", directoryHint: .isDirectory)
    }

    func open() throws -> UUID {
        isScoped = chosen.startAccessingSecurityScopedResource()
        let fm = FileManager.default, card = home.appending(path: "library.json")
        for d in ["Recordings", "Deleted"] { try fm.createDirectory(at: home.appending(path: d), withIntermediateDirectories: true) }
        if let l = try? JSONDecoder().decode(Library.self, from: Self.read(card)) { return l.id }
        // There, but not downloaded or damaged: a new one would make every device start over.
        if fm.fileExists(atPath: card.path) || fm.fileExists(atPath: home.appending(path: ".library.json.icloud").path) { throw Failure.notReady }
        let new = Library()
        try Self.write(JSONEncoder().encode(new), to: card)
        return new.id
    }

    func close() {
        if isScoped { chosen.stopAccessingSecurityScopedResource() }
        isScoped = false
    }

    func look() throws -> (recordings: Set<UUID>, deleted: [UUID: Date]) {
        let fm = FileManager.default
        var deleted: [UUID: Date] = [:]
        folders = [:]
        for u in try fm.contentsOfDirectory(at: home.appending(path: "Recordings"), includingPropertiesForKeys: nil) {
            if let id = UUID(uuidString: String(u.lastPathComponent.suffix(36))) { folders[id] = u }
        }
        for u in try fm.contentsOfDirectory(at: home.appending(path: "Deleted"), includingPropertiesForKeys: nil) {
            guard let id = UUID(uuidString: u.lastPathComponent) else { continue }
            // Without its date it still counts when the recording is gone from the folder as well.
            deleted[id] = (try? Double(String(decoding: Self.read(u), as: UTF8.self))).flatMap { $0 }.map(Date.init(timeIntervalSince1970:)) ?? .distantPast
        }
        return (Set(folders.keys), deleted)
    }

    func card(_ id: UUID) -> SyncCard? {
        guard let e = try? envelope(id), e.version == 1 else { return nil }
        return SyncCard(print: e.record.fingerprint, modified: e.modified)
    }

    func envelope(_ id: UUID) throws -> SyncEnvelope {
        guard let f = folders[id] else { throw Failure.notReady }
        return try JSONDecoder().decode(SyncEnvelope.self, from: Self.read(f.appending(path: "recording.json")))
    }

    func keep(_ loser: SyncEnvelope) throws {
        guard let f = folders[loser.record.id] else { return }
        try Self.write(JSONEncoder().encode(loser), to: f.appending(path: "conflict \(Self.stamp(.now, seconds: true)).json"))
    }

    func put(_ e: SyncEnvelope, note: Data, sound: URL?, picture: URL) throws {
        let fm = FileManager.default, id = e.record.id
        let dir = folders[id] ?? home.appending(path: "Recordings/\(Self.stamp(e.record.createdAt)) \(id.uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let audio = dir.appending(path: "audio.m4a"), grave = home.appending(path: "Deleted/\(id.uuidString)")
        if let sound, fm.fileExists(atPath: sound.path), !fm.fileExists(atPath: audio.path) { try Self.copy(sound, to: audio) }
        if fm.fileExists(atPath: picture.path) { try Self.copy(picture, to: dir.appending(path: "picture.png")) }
        try Self.write(note, to: dir.appending(path: "note.md"))
        try Self.write(JSONEncoder().encode(e), to: dir.appending(path: "recording.json"))
        if fm.fileExists(atPath: grave.path) { try? fm.removeItem(at: grave) }
    }

    func fetch(_ id: UUID, sound: URL?, picture: URL, hasPicture: Bool) throws {
        guard let dir = folders[id] else { throw Failure.notReady }
        let fm = FileManager.default
        try fm.createDirectory(at: picture.deletingLastPathComponent(), withIntermediateDirectories: true)
        // Sound never changes after it was recorded.
        if let sound, !fm.fileExists(atPath: sound.path) { try Self.copy(dir.appending(path: "audio.m4a"), to: sound) }
        // Squares are drawn from the record itself and may have no file.
        if hasPicture { try? Self.copy(dir.appending(path: "picture.png"), to: picture) }
    }

    func bury(_ id: UUID) throws {
        try Self.write(Data("\(Date.now.timeIntervalSince1970)".utf8), to: home.appending(path: "Deleted/\(id.uuidString)"))
        guard let folder = folders[id] else { return }
        try Self.coordinate(writing: folder, .forDeleting) { try FileManager.default.removeItem(at: $0) }
    }

    func keys(_ shelf: String) throws -> Set<String> {
        let dir = home.appending(path: shelf, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return Set(try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasPrefix(".") }.map { $0.deletingPathExtension().lastPathComponent })
    }

    func paper(_ shelf: String, _ key: String) -> SyncShelf.Paper? {
        try? JSONDecoder().decode(SyncShelf.Paper.self, from: Self.read(home.appending(path: "\(shelf)/\(key).json")))
    }

    func write(_ paper: SyncShelf.Paper, _ shelf: String, _ key: String) throws {
        try Self.write(JSONEncoder().encode(paper), to: home.appending(path: "\(shelf)/\(key).json"))
    }

    private var pictures: URL { home.appending(path: "Note pictures", directoryHint: .isDirectory) }

    func notePictures() throws -> Set<UUID> {
        try FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        return Set(try FileManager.default.contentsOfDirectory(at: pictures, includingPropertiesForKeys: nil).compactMap { UUID(uuidString: $0.lastPathComponent) })
    }
    func notePicture(_ id: UUID) throws -> Data { try Self.read(pictures.appending(path: id.uuidString)) }
    func add(notePicture d: Data, _ id: UUID) throws { try Self.write(d, to: pictures.appending(path: id.uuidString)) }
    func remove(notePicture id: UUID) throws { try Self.coordinate(writing: pictures.appending(path: id.uuidString), .forDeleting) { try FileManager.default.removeItem(at: $0) } }

    // MARK: Files

    private static func stamp(_ d: Date, seconds: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = seconds ? "yyyy-MM-dd HH-mm-ss" : "yyyy-MM-dd HH-mm"
        return f.string(from: d)
    }

    /// Waits for a file that is still in the cloud.
    private static func read(_ url: URL) throws -> Data {
        var out: Result<Data, Error> = .failure(Failure.notReady), trouble: NSError?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &trouble) { u in out = Result { try Data(contentsOf: u) } }
        if let trouble { throw trouble }
        return try out.get()
    }

    private static func write(_ d: Data, to url: URL) throws {
        try coordinate(writing: url, .forReplacing) { try d.write(to: $0, options: .atomic) }
    }

    /// Whole or not at all.
    private static func copy(_ from: URL, to: URL) throws {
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

    private static func coordinate(writing url: URL, _ o: NSFileCoordinator.WritingOptions, _ work: (URL) throws -> Void) throws {
        var out: Result<Void, Error> = .failure(Failure.noFolder), trouble: NSError?
        NSFileCoordinator().coordinate(writingItemAt: url, options: o, error: &trouble) { u in out = Result { try work(u) } }
        if let trouble { throw trouble }
        try out.get()
    }
}
