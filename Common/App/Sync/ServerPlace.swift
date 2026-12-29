import Foundation

/// A server the user runs over a Postgres of their own, see `Server/` in the repository. It also shows the library in a browser.
///
/// Every write names the version it was made from. When another device was faster the server refuses it, and the next
/// pass looks at both again.
actor ServerPlace: SyncPlace {
    enum Failure: LocalizedError, Equatable {
        case address, insecure, key, stranger, moved, http(Int), damaged, readOnly

        var errorDescription: String? {
            switch self {
            case .address: loc("Проверьте адрес сервера")
            case .insecure: loc("Нужен адрес с https: без него ключ и записи увидит любой по дороге. Без https можно только в домашней сети")
            case .key: loc("Сервер не принял ключ")
            case .stranger: loc("По этому адресу отвечает не сервер Murmeow")
            case .moved: loc("Запись изменилась на другом устройстве. Попробую ещё раз")
            case .http(let code): loc("Сервер ответил ошибкой \(code)")
            case .readOnly: loc("Этот токен только для чтения: синхронизации нужен полный")
            case .damaged: loc("Файл пришёл с ошибкой. Попробую ещё раз")
            }
        }
    }

    struct Account: Equatable, Sendable {
        var address: URL
        var key: String
    }

    private struct Look: Decodable {
        struct Item: Decodable { var id: UUID; var version: Int; var audio: String?; var picture: String? }
        struct Grave: Decodable { var id: UUID; var at: Double }
        var murmeow: Int, library: UUID, part: Int, recordings: [Item], deleted: [Grave]
    }
    private struct Slip: Decodable { var key: String; var version: Int; var paper: SyncShelf.Paper }
    private struct Version: Decodable { var version: Int }
    /// What was read is not read again until it changes.
    private struct Cards: Codable {
        struct Card: Codable { var version: Int; var card: SyncCard }
        var library: UUID?
        var all: [UUID: Card] = [:]
    }

    private let account: Account
    private let memory: URL
    private let session: URLSession
    private var seen: Look?
    private var items: [UUID: Look.Item] = [:]
    private var papers: [String: [String: Slip]] = [:]
    private var cards = Cards()

    init(_ account: Account, root: URL) {
        self.account = account
        memory = root.appending(path: "sync-server-cards.json")
        session = Self.session()
    }

    private static func session() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.httpCookieStorage = nil
        c.timeoutIntervalForRequest = 30
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }

    // MARK: Address

    /// "notes.example.com" → https. Plain http only where nobody else can listen in: on this device or at home.
    static func address(_ typed: String) throws -> URL {
        let s = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, let c = URLComponents(string: s.contains("://") ? s : "https://" + s), let host = c.host, !host.isEmpty,
              ["http", "https"].contains(c.scheme?.lowercased()), c.user == nil else { throw Failure.address }
        guard c.scheme?.lowercased() == "https" || isHome(host) else { throw Failure.insecure }
        var clean = URLComponents()
        (clean.scheme, clean.host, clean.port) = (c.scheme?.lowercased(), host, c.port)
        guard let url = clean.url else { throw Failure.address }
        return url
    }

    static func isHome(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if h == "localhost" || h == "::1" || h.hasSuffix(".local") { return true }
        let p = h.split(separator: ".", omittingEmptySubsequences: false).map { UInt8($0) }
        guard p.count == 4, let a = p[0], let b = p[1], p[2] != nil, p[3] != nil else { return false }
        return a == 127 || a == 10 || a == 192 && b == 168 || a == 172 && (16...31).contains(b) || a == 169 && b == 254
    }

    /// Changes whenever anything on the server does. Cheap enough to ask every minute.
    static func revision(_ account: Account) async throws -> Int {
        struct Answer: Decodable { var revision: Int }
        let s = session()
        defer { s.finishTasksAndInvalidate() }
        let d = try await send(s, request(account, "GET", "revision"))
        guard let a = try? JSONDecoder().decode(Answer.self, from: d) else { throw Failure.stranger }
        return a.revision
    }

    // MARK: Requests

    private static func request(_ a: Account, _ method: String, _ path: String, _ query: [String: String] = [:]) -> URLRequest {
        var url = a.address.appending(path: "api/\(path)")
        if !query.isEmpty { url.append(queryItems: query.map { URLQueryItem(name: $0.key, value: $0.value) }) }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        r.httpMethod = method
        r.setValue("Bearer \(a.key)", forHTTPHeaderField: "Authorization")
        return r
    }

    private static func send(_ s: URLSession, _ r: URLRequest) async throws -> Data {
        let (d, answer) = try await s.data(for: r)
        switch (answer as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200, 206: return d
        case 401: throw Failure.key
        case 409: throw Failure.moved
        case 300..<400, 404: throw Failure.stranger
        case let code: throw Failure.http(code)
        }
    }

    private func get(_ path: String, _ query: [String: String] = [:]) async throws -> Data {
        try await Self.send(session, Self.request(account, "GET", path, query))
    }

    /// `seen`: the version this was made from, 0 when there was none.
    @discardableResult
    private func post(_ method: String, _ path: String, _ query: [String: String], _ body: Data? = nil, seen: Int? = nil) async throws -> Data {
        var r = Self.request(account, method, path, query)
        if let seen { r.setValue("\(seen)", forHTTPHeaderField: "X-Seen") }
        // A long transcript with every word's time is several megabytes, and mostly digits.
        if let body, body.count > 4096, !["part", "picture"].contains(path), let small = try? (body as NSData).compressed(using: .zlib) as Data {
            r.setValue("deflate", forHTTPHeaderField: "X-Packed")
            r.httpBody = small
        } else { r.httpBody = body }
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        return try await Self.send(session, r)
    }

    private func version(_ d: Data) throws -> Int { try JSONDecoder().decode(Version.self, from: d).version }

    // MARK: Recordings

    func open() async throws -> UUID {
        let d = try await get("look")
        guard let l = try? JSONDecoder().decode(Look.self, from: d), l.murmeow == 1, l.part > 0 else { throw Failure.stranger }
        seen = l
        items = Dictionary(l.recordings.map { ($0.id, $0) }) { a, _ in a }
        cards = (try? JSONDecoder().decode(Cards.self, from: Data(contentsOf: memory))) ?? Cards()
        if cards.library != l.library { cards = Cards(library: l.library) }
        return l.library
    }

    func close() {
        session.finishTasksAndInvalidate()
        guard cards.library != nil else { return }
        cards.all = cards.all.filter { items[$0.key] != nil }
        try? JSONEncoder().encode(cards).write(to: memory, options: .atomic)
    }

    func look() throws -> (recordings: Set<UUID>, deleted: [UUID: Date]) {
        guard let seen else { throw Failure.stranger }
        return (Set(items.keys), Dictionary(seen.deleted.map { ($0.id, Date(timeIntervalSince1970: $0.at)) }) { a, _ in a })
    }

    func card(_ id: UUID) async -> SyncCard? {
        guard let i = items[id] else { return nil }
        if let c = cards.all[id], c.version == i.version { return c.card }
        guard let e = try? await envelope(id), e.version == 1 else { return nil }
        let c = SyncCard(print: e.record.fingerprint, modified: e.modified)
        cards.all[id] = .init(version: i.version, card: c)
        return c
    }

    func envelope(_ id: UUID) async throws -> SyncEnvelope {
        try JSONDecoder().decode(SyncEnvelope.self, from: await get("record", ["id": id.uuidString]))
    }

    func keep(_ loser: SyncEnvelope) async throws {
        try await post("POST", "conflict", ["id": loser.record.id.uuidString], JSONEncoder().encode(loser))
    }

    /// The server makes its own readable text, so `note` stays here.
    func put(_ e: SyncEnvelope, note: Data, sound: URL?, picture: URL) async throws {
        let id = e.record.id, there = items[id]
        if let sound, there?.audio == nil { try await upload(sound, "audio", id, nil) }
        if e.record.picture != nil { try await upload(picture, "picture", id, there?.picture) }
        let v = try version(await post("PUT", "record", ["id": id.uuidString], JSONEncoder().encode(e), seen: there?.version ?? 0))
        items[id] = .init(id: id, version: v, audio: there?.audio, picture: there?.picture)
        cards.all[id] = .init(version: v, card: SyncCard(print: e.record.fingerprint, modified: e.modified))
    }

    func bury(_ id: UUID) async throws {
        try await post("DELETE", "record", ["id": id.uuidString], seen: items[id]?.version ?? 0)
        items[id] = nil
    }

    // MARK: Files

    /// In parts, each a request of its own. A file is known by its hash, so after a broken connection only what is missing goes.
    private func upload(_ file: URL, _ kind: String, _ id: UUID, _ there: String?) async throws {
        guard let part = seen?.part, FileManager.default.fileExists(atPath: file.path) else { return }
        let (hash, size) = try await SyncFiles.hash(file)
        guard hash != there, size > 0 else { return }
        let have = Set(try JSONDecoder().decode([Int].self, from: await get("parts", ["hash": hash])))
        let h = try FileHandle(forReadingFrom: file)
        defer { try? h.close() }
        for n in 0..<((size + part - 1) / part) where !have.contains(n) {
            try h.seek(toOffset: UInt64(n * part))
            guard let d = try h.read(upToCount: part), !d.isEmpty else { throw Failure.damaged }
            try await post("PUT", "part", ["hash": hash, "n": "\(n)"], d)
        }
        struct Whole: Encodable { var kind: String, hash: String, size: Int }
        try await post("POST", "file", ["id": id.uuidString], JSONEncoder().encode(Whole(kind: kind, hash: hash, size: size)))
    }

    func fetch(_ id: UUID, sound: URL?, picture: URL, hasPicture: Bool) async throws {
        try FileManager.default.createDirectory(at: picture.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let sound, !FileManager.default.fileExists(atPath: sound.path) {
            guard let hash = items[id]?.audio else { throw FolderPlace.Failure.notReady }
            try await download(id, "audio", hash, to: sound)
        }
        if hasPicture, let hash = items[id]?.picture {
            if FileManager.default.fileExists(atPath: picture.path), try await SyncFiles.hash(picture).0 == hash { return }
            try? await download(id, "picture", hash, to: picture)
        }
    }

    private func download(_ id: UUID, _ kind: String, _ hash: String, to file: URL) async throws {
        guard let part = seen?.part else { throw Failure.stranger }
        try await SyncFiles.fill(file, hash: hash, part: part) { range in
            var r = Self.request(self.account, "GET", "file", ["id": id.uuidString, "kind": kind])
            r.setValue(range, forHTTPHeaderField: "Range")
            let (d, answer) = try await self.session.data(for: r)
            guard let a = answer as? HTTPURLResponse else { throw Failure.stranger }
            // Everything had arrived before.
            if a.statusCode == 416 { return nil }
            guard a.statusCode == 206 else { throw a.statusCode == 401 ? Failure.key : Failure.http(a.statusCode) }
            guard let all = a.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int($0) }) else { throw Failure.stranger }
            return (d, all)
        }
    }

    // MARK: Small things

    func keys(_ shelf: String) async throws -> Set<String> {
        let all = try JSONDecoder().decode([Slip].self, from: await get("papers", ["shelf": shelf]))
        papers[shelf] = Dictionary(all.map { ($0.key, $0) }) { a, _ in a }
        return Set(all.map(\.key))
    }

    func paper(_ shelf: String, _ key: String) -> SyncShelf.Paper? { papers[shelf]?[key]?.paper }

    func write(_ paper: SyncShelf.Paper, _ shelf: String, _ key: String) async throws {
        let v = try version(await post("PUT", "paper", ["shelf": shelf, "key": key], JSONEncoder().encode(paper), seen: papers[shelf]?[key]?.version ?? 0))
        papers[shelf, default: [:]][key] = Slip(key: key, version: v, paper: paper)
    }

    func notePictures() async throws -> Set<UUID> { Set(try JSONDecoder().decode([UUID].self, from: await get("pictures"))) }
    func notePicture(_ id: UUID) async throws -> Data { try await get("picture", ["id": id.uuidString]) }
    func add(notePicture d: Data, _ id: UUID) async throws { try await post("PUT", "picture", ["id": id.uuidString], d) }
    func remove(notePicture id: UUID) async throws { try await post("DELETE", "picture", ["id": id.uuidString]) }

    // MARK: Who has access, and to what

    /// What a device signs in with. The server gives it once.
    struct Token: Decodable, Identifiable, Sendable { var id: UUID; var name: String; var rights: String; var created: String; var used: String?; var mine: Bool }
    /// A link as the server sees it: it knows neither the note nor the key.
    struct Share: Decodable, Identifiable, Sendable { var id: UUID; var created: String; var expires: String?; var most: Int?; var views: Int; var password: Bool }

    static func date(_ s: String?) -> Date? { s.flatMap { try? Date($0, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) } }

    static func ask(_ a: Account, _ method: String, _ path: String, _ query: [String: String] = [:], _ body: Data? = nil) async throws -> Data {
        let s = session()
        defer { s.finishTasksAndInvalidate() }
        var r = request(a, method, path, query)
        r.httpBody = body
        r.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        return try await send(s, r)
    }

    static func isToken(_ key: String) -> Bool { key.hasPrefix("mt_") }

    /// The owner's key opens everything and cannot be taken from one device alone, so it is used once, for a token of this
    /// device. A server from before tokens keeps being asked with the key.
    static func exchange(_ a: Account, name: String) async throws -> Account {
        if isToken(a.key) {
            let own = try JSONDecoder().decode([Token].self, from: await ask(a, "GET", "tokens")).first(where: \.mine)
            guard own?.rights == "full" else { throw Failure.readOnly }
            return a
        }
        struct Wish: Encodable { var name: String, rights = "full" }
        struct Answer: Decodable { var token: String }
        do {
            let d = try await ask(a, "POST", "token", [:], JSONEncoder().encode(Wish(name: name)))
            return Account(address: a.address, key: try JSONDecoder().decode(Answer.self, from: d).token)
        } catch Failure.stranger { return a }
    }
}
