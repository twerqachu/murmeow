import CryptoKit
import Foundation

/// The user's Google Drive, in a folder "Murmeow".
///
/// Drive cannot refuse a write made on top of someone else's, so nothing is ever written over. Every version is a file of
/// its own that names the one it replaces, and only that one is removed. Two devices that write at once leave two files:
/// of a recording the later one stays and the other is set aside, notebooks and the like are merged, see `twins`.
///
/// What it takes to decide is in the files' `appProperties`, so one list tells everything.
actor DrivePlace: SyncPlace {
    typealias Failure = GoogleAccount.Failure

    struct Item: Codable, Sendable {
        var id: String
        var appProperties: [String: String]?
        var createdTime: String?

        subscript(_ k: String) -> String { appProperties?[k] ?? "" }
        var kind: String { self["kind"] }
        var modified: Date { Date(timeIntervalSinceReferenceDate: Double(self["modified"]) ?? 0) }
    }

    /// What outlives a pass: papers by file, as files never change, and uploads under way by hash.
    private struct Memory: Codable { var papers: [String: SyncShelf.Paper] = [:]; var uploads: [String: URL] = [:] }

    private let key: @Sendable (_ fresh: Bool) async throws -> String
    private let session: URLSession
    private let file: URL
    private let pause: Double
    private var memory = Memory()
    private var all: [Item] = []
    private var home: String?
    private var records: [UUID: Item] = [:]
    private static let part = 4 << 20
    private static let api = URL(string: "https://www.googleapis.com/drive/v3/")!
    private static let uploads = URL(string: "https://www.googleapis.com/upload/drive/v3/files")!

    /// `pause`: seconds before the first retry, doubled with each.
    init(root: URL, configuration: URLSessionConfiguration = .ephemeral, pause: Double = 1, key: @escaping @Sendable (_ fresh: Bool) async throws -> String) {
        self.key = key
        self.pause = pause
        file = root.appending(path: "sync-drive-memory.json")
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 60
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    // MARK: Requests

    private func call(_ method: String, _ url: URL, _ query: [String: String] = [:], body: Data? = nil, type: String = "application/json; charset=UTF-8",
                      headers: [String: String] = [:], accept: Set<Int> = [200]) async throws -> (Data, HTTPURLResponse) {
        var fresh = false
        for attempt in 0... {
            var u = url
            if !query.isEmpty { u.append(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) }) }
            var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData)
            r.httpMethod = method
            r.httpBody = body
            if body != nil { r.setValue(type, forHTTPHeaderField: "Content-Type") }
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            r.setValue("Bearer \(try await key(fresh))", forHTTPHeaderField: "Authorization")
            let (d, a) = try await session.data(for: r)
            guard let a = a as? HTTPURLResponse else { throw Failure.http(0) }
            if accept.contains(a.statusCode) { return (d, a) }
            let why = Self.reason(d)
            switch a.statusCode {
            case 401 where !fresh: fresh = true; continue
            case 401: throw Failure.again
            case 403 where why == "storageQuotaExceeded": throw Failure.full
            case 403 where why == "insufficientPermissions": throw Failure.access
            case 403 where !["rateLimitExceeded", "userRateLimitExceeded"].contains(why): throw Failure.http(403)
            case 403, 429, 500...: if attempt >= 5 { throw Failure.http(a.statusCode) }
            default: throw Failure.http(a.statusCode)
            }
            try await Task.sleep(for: .seconds(pause * (pow(2, Double(attempt)) + .random(in: 0...1))))
        }
        throw Failure.http(0)
    }

    private static func reason(_ d: Data) -> String {
        struct Answer: Decodable { struct E: Decodable { struct One: Decodable { var reason: String? }; var errors: [One]? }; var error: E? }
        return (try? JSONDecoder().decode(Answer.self, from: d))?.error?.errors?.first?.reason ?? ""
    }

    /// Whose Drive it is.
    func owner() async throws -> (id: String, email: String) {
        struct About: Decodable { struct User: Decodable { var permissionId: String; var emailAddress: String? }; var user: User }
        let u = try JSONDecoder().decode(About.self, from: await call("GET", Self.api.appending(path: "about"), ["fields": "user(permissionId,emailAddress)"]).0).user
        return (u.permissionId, u.emailAddress ?? "Google")
    }

    /// Whether anything of ours has changed since `mark`, and the mark for the next time.
    func changes(since mark: String?) async throws -> (changed: Bool, mark: String) {
        struct Page: Decodable { struct One: Decodable { var fileId: String? }; var changes: [One]?; var nextPageToken: String?; var newStartPageToken: String?; var startPageToken: String? }
        func page(_ path: String, _ q: [String: String]) async throws -> Page { try JSONDecoder().decode(Page.self, from: await call("GET", Self.api.appending(path: path), q).0) }
        guard var at = mark else { return (true, try await page("changes/startPageToken", [:]).startPageToken ?? "") }
        var any = false
        while true {
            let p = try await page("changes", ["pageToken": at, "pageSize": "1000", "fields": "changes(fileId),nextPageToken,newStartPageToken"])
            any = any || p.changes?.isEmpty == false
            guard let next = p.nextPageToken else { return (any, p.newStartPageToken ?? at) }
            at = next
        }
    }

    // MARK: A pass

    func open() async throws -> UUID {
        memory = (try? JSONDecoder().decode(Memory.self, from: Data(contentsOf: file))) ?? Memory()
        // Two new devices would each make a library of their own: the account itself is the library.
        let h = Array(SHA256.hash(data: Data("murmeow drive \(try await owner().id)".utf8)))
        return UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]))
    }

    /// For those who only asked something.
    func end() { session.finishTasksAndInvalidate() }

    func close() {
        session.finishTasksAndInvalidate()
        let papers = Set(all.map(\.id))
        if !all.isEmpty { memory.papers = memory.papers.filter { papers.contains($0.key) } }
        try? JSONEncoder().encode(memory).write(to: file, options: .atomic)
    }

    func look() async throws -> (recordings: Set<UUID>, deleted: [UUID: Date]) {
        struct Page: Decodable { var files: [Item]; var nextPageToken: String?; var incompleteSearch: Bool? }
        var next: String?, found: [String: Item] = [:]
        repeat {
            var q = ["q": "trashed = false and appProperties has { key='murmeow' and value='1' }", "pageSize": "1000", "spaces": "drive",
                     "fields": "files(id,appProperties,createdTime),nextPageToken,incompleteSearch"]
            q["pageToken"] = next
            let p = try JSONDecoder().decode(Page.self, from: await call("GET", Self.api.appending(path: "files"), q).0)
            // What is missing from the list would pass for what is missing from the Drive.
            if p.incompleteSearch == true { throw Failure.http(206) }
            for f in p.files { found[f.id] = f }
            next = p.nextPageToken
        } while next != nil
        all = Array(found.values)
        home = all.filter { $0.kind == "folder" }.min { ($0.createdTime ?? "", $0.id) < ($1.createdTime ?? "", $1.id) }?.id
        records = [:]
        for (id, versions) in Dictionary(grouping: all.filter { $0.kind == "record" }, by: { UUID(uuidString: $0["id"]) }) {
            guard let id else { continue }
            let left = try await heads(versions).sorted { ($0.modified, $0["print"]) > ($1.modified, $1["print"]) }
            records[id] = left.first
            for loser in left.dropFirst() {
                if loser["print"] == left[0]["print"] { try await remove(loser) } else { try await setAside(loser) }
            }
        }
        var deleted: [UUID: Date] = [:]
        for g in all where g.kind == "deleted" { if let id = UUID(uuidString: g["id"]) { deleted[id] = max(deleted[id] ?? .distantPast, g.modified) } }
        return (Set(records.keys), deleted)
    }

    /// Versions nobody has replaced. Those that were replaced are left from a pass that was cut short.
    private func heads(_ versions: [Item]) async throws -> [Item] {
        guard versions.count > 1 else { return versions }
        let old = Set(versions.flatMap { $0["over"].split(separator: " ").map(String.init) })
        for v in versions where old.contains(v.id) { try await remove(v) }
        return versions.filter { !old.contains($0.id) }
    }

    /// Superseded, and never the user's only copy.
    private func remove(_ i: Item) async throws {
        _ = try await call("DELETE", Self.api.appending(path: "files/\(i.id)"), accept: [200, 204, 404])
        all.removeAll { $0.id == i.id }
    }

    /// The user can take it back from the trash of the Drive.
    private func trash(_ i: Item) async throws {
        _ = try await call("PATCH", Self.api.appending(path: "files/\(i.id)"), ["fields": "id"], body: Data(#"{"trashed":true}"#.utf8), accept: [200, 404])
        all.removeAll { $0.id == i.id }
    }

    private func setAside(_ i: Item) async throws {
        _ = try await call("PATCH", Self.api.appending(path: "files/\(i.id)"), ["fields": "id"], body: Data(#"{"appProperties":{"kind":"conflict"}}"#.utf8), accept: [200, 404])
        if let at = all.firstIndex(where: { $0.id == i.id }) { all[at].appProperties?["kind"] = "conflict" }
    }

    // MARK: Recordings

    func card(_ id: UUID) -> SyncCard? {
        guard let r = records[id], r["version"] == "1", !r["print"].isEmpty else { return nil }
        return SyncCard(print: r["print"], modified: r.modified)
    }

    func envelope(_ id: UUID) async throws -> SyncEnvelope {
        guard let r = records[id] else { throw FolderPlace.Failure.notReady }
        return try JSONDecoder().decode(SyncEnvelope.self, from: await content(r.id))
    }

    private func content(_ id: String) async throws -> Data { try await call("GET", Self.api.appending(path: "files/\(id)"), ["alt": "media"]).0 }

    func keep(_ loser: SyncEnvelope) async throws {
        try await add(name(loser.record) + ".json", JSONEncoder().encode(loser), Self.properties("conflict", loser))
    }

    private static func properties(_ kind: String, _ e: SyncEnvelope) -> [String: String] {
        ["kind": kind, "id": e.record.id.uuidString, "version": "\(e.version)", "print": e.record.fingerprint, "modified": "\(e.modified.timeIntervalSinceReferenceDate)"]
    }

    private func files(_ kind: String, _ id: UUID) -> [Item] {
        all.filter { $0.kind == kind && $0["id"] == id.uuidString }.sorted { ($0.createdTime ?? "", $0.id) > ($1.createdTime ?? "", $1.id) }
    }

    func put(_ e: SyncEnvelope, note: Data, sound: URL?, picture: URL) async throws {
        let id = e.record.id, name = name(e.record)
        if let sound, files("audio", id).isEmpty, FileManager.default.fileExists(atPath: sound.path) {
            try await add(name + ".m4a", sound, "audio/mp4", ["kind": "audio", "id": id.uuidString])
        }
        if e.record.picture != nil, FileManager.default.fileExists(atPath: picture.path) {
            let old = files("picture", id)
            if try await SyncFiles.hash(picture).0 != old.first?["hash"] {
                try await add(name + ".png", picture, "image/png", ["kind": "picture", "id": id.uuidString])
                for o in old { try await remove(o) }
            }
        }
        let old = records[id]
        var p = Self.properties("record", e)
        p["over"] = old?.id
        records[id] = try await add(name + ".json", JSONEncoder().encode(e), p)
        if let old { try await remove(old) }
        for g in files("deleted", id) { try await remove(g) }
    }

    func fetch(_ id: UUID, sound: URL?, picture: URL, hasPicture: Bool) async throws {
        try FileManager.default.createDirectory(at: picture.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let sound, !FileManager.default.fileExists(atPath: sound.path) {
            guard let f = files("audio", id).first else { throw FolderPlace.Failure.notReady }
            try await download(f, to: sound)
        }
        if hasPicture, let f = files("picture", id).first {
            if FileManager.default.fileExists(atPath: picture.path), try await SyncFiles.hash(picture).0 == f["hash"] { return }
            try? await download(f, to: picture)
        }
    }

    private func download(_ f: Item, to file: URL) async throws {
        try await SyncFiles.fill(file, hash: f["hash"], part: Self.part) { range in
            let (d, a) = try await self.call("GET", Self.api.appending(path: "files/\(f.id)"), ["alt": "media"], headers: ["Range": range], accept: [200, 206, 416])
            if a.statusCode == 416 { return nil }
            // A small file may come whole.
            let total = a.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap { Int($0) }
            guard a.statusCode == 206 || range.hasPrefix("bytes=0-") else { throw Failure.http(200) }
            return (d, total ?? d.count)
        }
    }

    func bury(_ id: UUID) async throws {
        let mine = ["record", "audio", "picture", "conflict"].flatMap { files($0, id) }
        try await add("\(id.uuidString).deleted.json", Data("{}".utf8), ["kind": "deleted", "id": id.uuidString, "modified": "\(Date.now.timeIntervalSinceReferenceDate)"])
        for f in mine { try await trash(f) }
        records[id] = nil
    }

    // MARK: Small things

    private func versions(_ shelf: String, _ key: String) -> [Item] { all.filter { $0.kind == "paper" && $0["shelf"] == shelf && $0["key"] == key } }

    func keys(_ shelf: String) async throws -> Set<String> {
        let keys = Set(all.filter { $0.kind == "paper" && $0["shelf"] == shelf }.map { $0["key"] })
        for k in keys { _ = try await heads(versions(shelf, k)) }
        return keys
    }

    func paper(_ shelf: String, _ key: String) async -> SyncShelf.Paper? { await papers(shelf, key)?.first }

    func twins(_ shelf: String, _ key: String) async -> [SyncShelf.Paper] { Array((await papers(shelf, key) ?? []).dropFirst()) }

    /// The latest first. nil when one of them cannot be read now: the others alone would pass for everything.
    private func papers(_ shelf: String, _ key: String) async -> [SyncShelf.Paper]? {
        var out: [SyncShelf.Paper] = []
        for v in versions(shelf, key) {
            if memory.papers[v.id] == nil { memory.papers[v.id] = try? JSONDecoder().decode(SyncShelf.Paper.self, from: await content(v.id)) }
            guard let p = memory.papers[v.id] else { return nil }
            out.append(p)
        }
        return out.sorted { $0.modified > $1.modified }
    }

    func write(_ paper: SyncShelf.Paper, _ shelf: String, _ key: String) async throws {
        let old = versions(shelf, key)
        let new = try await add("\(shelf) \(key).json", JSONEncoder().encode(paper),
                                ["kind": "paper", "shelf": shelf, "key": key, "over": old.prefix(3).map(\.id).joined(separator: " ")])
        memory.papers[new.id] = paper
        for o in old { try await remove(o) }
    }

    func notePictures() -> Set<UUID> { Set(all.filter { $0.kind == "note picture" }.compactMap { UUID(uuidString: $0["id"]) }) }

    func notePicture(_ id: UUID) async throws -> Data {
        guard let f = files("note picture", id).first else { throw FolderPlace.Failure.notReady }
        return try await content(f.id)
    }

    func add(notePicture d: Data, _ id: UUID) async throws { try await add("Note picture \(id.uuidString)", d, ["kind": "note picture", "id": id.uuidString], "application/octet-stream") }
    func remove(notePicture id: UUID) async throws { for f in files("note picture", id) { try await remove(f) } }

    /// The words of a note that has been locked since: they are read again when they are needed.
    static func forgetPapers(in root: URL) {
        let file = root.appending(path: "sync-drive-memory.json")
        guard var m = try? JSONDecoder().decode(Memory.self, from: Data(contentsOf: file)) else { return }
        m.papers = [:]
        try? JSONEncoder().encode(m).write(to: file, options: .atomic)
    }

    // MARK: Uploads

    /// What the user sees in the Drive.
    private func name(_ r: SyncRecord) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH-mm"
        return "\(f.string(from: r.createdAt)) \(r.title.prefix(80))"
    }

    private func folder() async throws -> String {
        if let home { return home }
        struct Folder: Encodable { var name = "Murmeow", mimeType = "application/vnd.google-apps.folder", appProperties = ["murmeow": "1", "kind": "folder"] }
        let i = try JSONDecoder().decode(Item.self, from: await call("POST", Self.api.appending(path: "files"), ["fields": "id,appProperties,createdTime"], body: JSONEncoder().encode(Folder())).0)
        all.append(i)
        home = i.id
        return i.id
    }

    private struct Description: Encodable { var name: String, parents: [String], mimeType: String, appProperties: [String: String] }

    private func description(_ name: String, _ type: String, _ p: [String: String]) async throws -> Data {
        try JSONEncoder().encode(Description(name: name, parents: [await folder()], mimeType: type, appProperties: p.filter { !$0.value.isEmpty }.merging(["murmeow": "1"]) { a, _ in a }))
    }

    @discardableResult
    private func add(_ name: String, _ d: Data, _ p: [String: String], _ type: String = "application/json") async throws -> Item {
        // The simple way is only for small ones.
        if d.count > 4_000_000 {
            let t = FileManager.default.temporaryDirectory.appending(path: "drive-\(UUID().uuidString)")
            try d.write(to: t)
            defer { try? FileManager.default.removeItem(at: t) }
            return try await add(name, t, type, p, keeps: false)
        }
        let edge = "murmeow-\(UUID().uuidString)"
        var b = Data("--\(edge)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".utf8)
        b += try await description(name, type, p)
        b += Data("\r\n--\(edge)\r\nContent-Type: \(type)\r\n\r\n".utf8) + d + Data("\r\n--\(edge)--\r\n".utf8)
        let i = try JSONDecoder().decode(Item.self, from: await call("POST", Self.uploads, ["uploadType": "multipart", "fields": "id,appProperties,createdTime"], body: b, type: "multipart/related; boundary=\(edge)").0)
        all.append(i)
        return i
    }

    /// In parts. An upload that was cut short goes on where it stopped, for a week also after a restart.
    @discardableResult
    private func add(_ name: String, _ file: URL, _ type: String, _ p: [String: String], keeps: Bool = true) async throws -> Item {
        let (hash, size) = try await SyncFiles.hash(file), mark = "\(p["kind"] ?? "") \(p["id"] ?? "") \(hash)"
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        let done: Set<Int> = [200, 201, 308]
        var at = 0, last: (Data, HTTPURLResponse)?
        func arrived(_ a: HTTPURLResponse) -> Int { a.value(forHTTPHeaderField: "Range")?.split(separator: "-").last.flatMap { Int($0) }.map { $0 + 1 } ?? 0 }

        var to = keeps ? memory.uploads[mark] : nil
        if let u = to {
            let r = try await call("PUT", u, body: Data(), headers: ["Content-Range": "bytes */\(size)"], accept: done.union([400, 404, 410]))
            if r.1.statusCode == 308 { at = arrived(r.1) } else if r.1.statusCode < 300 { last = r } else { to = nil }
        }
        if to == nil {
            var q = p
            if keeps { q["hash"] = hash }
            let r = try await call("POST", Self.uploads, ["uploadType": "resumable", "fields": "id,appProperties,createdTime"], body: description(name, type, q),
                                   headers: ["X-Upload-Content-Type": type, "X-Upload-Content-Length": "\(size)"]).1
            guard let u = r.value(forHTTPHeaderField: "Location").flatMap(URL.init), u.scheme == "https", u.host() == Self.uploads.host() else { throw Failure.http(200) }
            to = u
            if keeps { memory.uploads[mark] = u; try? JSONEncoder().encode(memory).write(to: self.file, options: .atomic) }
        }
        while last == nil {
            try h.seek(toOffset: UInt64(at))
            guard let d = try h.read(upToCount: Self.part), !d.isEmpty else { memory.uploads[mark] = nil; throw Failure.http(308) }
            let r = try await call("PUT", to!, body: d, type: type, headers: ["Content-Range": "bytes \(at)-\(at + d.count - 1)/\(size)"], accept: done.union([404, 410]))
            switch r.1.statusCode {
            case 308: at = arrived(r.1)
            case 404, 410: memory.uploads[mark] = nil; throw Failure.http(r.1.statusCode)
            default: last = r
            }
        }
        memory.uploads[mark] = nil
        let i = try JSONDecoder().decode(Item.self, from: last!.0)
        all.append(i)
        return i
    }
}
