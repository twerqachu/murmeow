import Foundation
import SQLite3

/// Copies of the library and of the small files next to it, one a day, the last five. Sound and models are not in them:
/// sound is never rewritten, and models can be downloaded again.
enum Backups {
    static let folder = "Backups"
    static let kept = 5
    static let library = "Library.store"

    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? { loc("Не удалось скопировать библиотеку") }
    }

    private static func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    /// The newest first.
    static func days(in backups: URL) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: backups, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.lastPathComponent.wholeMatch(of: /\d{4}-\d\d-\d\d/) != nil }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func newest(in root: URL) -> URL? {
        days(in: root.appending(path: folder)).first { isSound($0.appending(path: library)) }
    }

    /// Made at most once a day. An empty library never pushes out copies of a full one.
    static func make(in root: URL, now: Date = .now) throws {
        let fm = FileManager.default, all = root.appending(path: folder, directoryHint: .isDirectory)
        let day = all.appending(path: stamp(now), directoryHint: .isDirectory)
        guard !fm.fileExists(atPath: day.path), fm.fileExists(atPath: root.appending(path: library).path) else { return }
        // Finished under another name: a copy cut short must not look like a whole one.
        let part = all.appending(path: "part-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: part, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: part) }
        try copyDatabase(from: root.appending(path: library), to: part.appending(path: library))
        guard let count = recordings(in: part.appending(path: library)) else { throw Failure.unreadable }
        if count == 0, days(in: all).contains(where: { (recordings(in: $0.appending(path: library)) ?? 0) > 0 }) { return }
        // Not what was agreed on in the sync: an old one would pass changes of others for deletions, and it holds words of notes.
        for f in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        where ["json", "jsonl"].contains(f.pathExtension) && !f.lastPathComponent.contains(".damaged-") && !f.lastPathComponent.hasPrefix("sync-") {
            try? fm.copyItem(at: f, to: part.appending(path: f.lastPathComponent))
        }
        try fm.moveItem(at: part, to: day)
        for old in days(in: all).dropFirst(kept) { try? fm.removeItem(at: old) }
    }

    /// Puts the current library aside, whole, and the copy in its place. Nothing is deleted.
    static func restore(from day: URL, in root: URL) throws {
        guard isSound(day.appending(path: library)) else { throw Failure.unreadable }
        try putAside(in: root)
        try FileManager.default.copyItem(at: day.appending(path: library), to: root.appending(path: library))
    }

    static func putAside(in root: URL, now: Date = .now) throws {
        let fm = FileManager.default
        let aside = root.appending(path: "Damaged/\(Int(now.timeIntervalSince1970))-\(UUID().uuidString.prefix(4))", directoryHint: .isDirectory)
        try fm.createDirectory(at: aside, withIntermediateDirectories: true)
        // What was agreed on with the shared folder, the server and the Drive was about this library: another one would pass for the user's latest changes.
        for name in [library, library + "-wal", library + "-shm", "sync-state.json", "sync-server.json", "sync-drive.json", "sync-neon.json"] {
            let from = root.appending(path: name)
            if fm.fileExists(atPath: from.path) { try fm.moveItem(at: from, to: aside.appending(path: name)) }
        }
    }

    static func isSound(_ url: URL) -> Bool { recordings(in: url) != nil }

    /// How many recordings are in it; nil when it is no library or a broken one.
    static func recordings(in url: URL) -> Int? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, text(db, "PRAGMA quick_check(1)") == "ok" else { return nil }
        return text(db, "SELECT COUNT(*) FROM ZRECORDING").flatMap(Int.init)
    }

    private static func text(_ db: OpaquePointer?, _ sql: String) -> String? {
        var s: OpaquePointer?
        defer { sqlite3_finalize(s) }
        guard sqlite3_prepare_v2(db, sql, -1, &s, nil) == SQLITE_OK, sqlite3_step(s) == SQLITE_ROW else { return nil }
        return sqlite3_column_text(s, 0).map { String(cString: $0) }
    }

    /// SQLite's own way: whole even while the library is in use, with what is still in the write-ahead log.
    private static func copyDatabase(from: URL, to: URL) throws {
        var a: OpaquePointer?, b: OpaquePointer?
        defer { sqlite3_close(a); sqlite3_close(b) }
        guard sqlite3_open_v2(from.path, &a, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_open_v2(to.path, &b, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK,
              let copy = sqlite3_backup_init(b, "main", a, "main") else { throw Failure.unreadable }
        let step = sqlite3_backup_step(copy, -1)
        guard sqlite3_backup_finish(copy) == SQLITE_OK, step == SQLITE_DONE else { throw Failure.unreadable }
        // One file, not three.
        sqlite3_exec(b, "PRAGMA journal_mode=DELETE", nil, nil, nil)
    }
}
