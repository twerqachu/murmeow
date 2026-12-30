import CryptoKit
import Foundation

/// The user's Neon database, spoken to directly: Neon takes SQL over HTTPS, so nothing has to stand between.
///
/// Notes, their locks and pictures, notebooks and reminders go there; recordings do not, sound would fill a small database.
/// Their words do when the user wants to read them in the browser, see `RecordingText`.
/// They lie in the schema `murmeow`, in the same tables as the server's. Where Pumice lives in the database too, open
/// notes are its documents: `absorb` takes over what was changed there, and `write` changes both in one transaction.
/// What Pumice has encrypted, and its drawings, are left alone. Locked notes never become documents.
actor NeonPlace: SyncPlace, TextPlace {
    enum Failure: LocalizedError, Equatable {
        case address, key, full, busy, database(String)

        var errorDescription: String? {
            switch self {
            case .address: loc("Нужна строка подключения Neon: postgresql://…neon.tech/…")
            case .key: loc("База не приняла имя или пароль")
            case .full: loc("В базе Neon кончилось место")
            case .busy: loc("База Neon сейчас не отвечает. Попробую позже")
            case .database(let s): loc("База ответила ошибкой: \(s)")
            }
        }
    }

    struct Account: Equatable, Sendable {
        /// With the password: only for the Keychain and Neon itself.
        let connection: String
        let host: String, name: String
        let endpoint: URL

        /// Takes what Neon and Vercel give to copy, also with `psql '…'` or `DATABASE_URL=` around it.
        init(_ pasted: String) throws {
            guard let m = pasted.firstMatch(of: /postgres(?:ql)?:\/\/[^\s'"`]+/), let c = URLComponents(string: String(m.0)),
                  let host = c.host?.lowercased(), host.hasSuffix(".neon.tech"), host.split(separator: ".").count > 3,
                  c.user?.isEmpty == false, c.password?.isEmpty == false, c.path.count > 1,
                  // The same address Neon's own driver uses.
                  let u = URL(string: "https://api." + host.split(separator: ".").dropFirst().joined(separator: ".") + "/sql") else { throw Failure.address }
            (connection, self.host, name, endpoint) = (String(m.0), host, String(c.path.dropFirst()), u)
        }

        /// For tests.
        init(connection: String, endpoint: URL) { (self.connection, host, name, self.endpoint) = (connection, "localhost", "test", endpoint) }
    }

    struct Query: Encodable, Sendable {
        var query: String, params: [String?]
        init(_ q: String, _ p: String?...) { (query, params) = (q, p) }
    }
    typealias Rows = [[String?]]

    private struct Batch: Encodable { var queries: [Query] }
    private struct Answer: Decodable { struct One: Decodable { var rows: [[String?]] }; var results: [One] }
    private struct Trouble: Decodable { var message: String?; var code: String? }

    let holdsRecordings = false
    private let account: Account
    private let session: URLSession
    private var has = Has()
    private var papers: [String: [String: (version: String, paper: SyncShelf.Paper)]] = [:]
    /// Which document a note is, and the print of its text when they were last the same.
    private var links: [UUID: Link] = [:]
    private var documents: [String: Document] = [:]
    /// Pumice's names of pictures.
    private var images: [UUID: String] = [:]

    private struct Has { var documents = false, versions = false, images = false, vector = false }
    private struct Link { var id: String; var print: String }
    private struct Document { var print: String; var isPublic: Bool; var isSealed: Bool }

    /// Missing at once: more than that is an accident rather than the user's wish.
    static let deletionsAtOnce = 5

    init(_ account: Account) {
        self.account = account
        session = Self.makeSession()
    }

    private static func makeSession() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        // A database that was asleep takes a moment.
        c.timeoutIntervalForRequest = 60
        return URLSession(configuration: c, delegate: NoRedirects(), delegateQueue: nil)
    }

    // MARK: SQL

    /// All or nothing.
    @discardableResult
    static func run(_ s: URLSession, _ a: Account, _ q: [Query]) async throws -> [Rows] {
        var r = URLRequest(url: a.endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        r.httpMethod = "POST"
        r.setValue(a.connection, forHTTPHeaderField: "Neon-Connection-String")
        r.setValue("true", forHTTPHeaderField: "Neon-Raw-Text-Output")
        r.setValue("true", forHTTPHeaderField: "Neon-Array-Mode")
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.httpBody = try JSONEncoder().encode(Batch(queries: q))
        let (d, answer) = try await s.data(for: r)
        let status = (answer as? HTTPURLResponse)?.statusCode ?? 0
        if status == 200 {
            guard let a = try? JSONDecoder().decode(Answer.self, from: d), a.results.count == q.count else { throw Failure.busy }
            return a.results.map(\.rows)
        }
        let t = try? JSONDecoder().decode(Trouble.self, from: d), said = t?.message ?? ""
        switch t?.code ?? "" {
        // Not there as it was seen (see `sure`), made by another device a moment ago, or two at once.
        case "22012", "23505", "40001", "40P01": throw ServerPlace.Failure.moved
        case "28P01", "28000": throw Failure.key
        case "53100": throw Failure.full
        default: break
        }
        if status == 401 || status == 403 || said.contains("password authentication failed") { throw Failure.key }
        if said.contains("project size limit") { throw Failure.full }
        throw status == 400 && !said.isEmpty ? Failure.database(String(said.prefix(200))) : Failure.busy
    }

    @discardableResult
    private func run(_ q: [Query]) async throws -> [Rows] { try await Self.run(session, account, q) }

    /// Ends the transaction where `what` finds nothing.
    private func sure(_ what: String, _ p: [String?]) -> Query {
        var q = Query("SELECT 1 / (CASE WHEN EXISTS (\(what)) THEN 1 ELSE 0 END)")
        q.params = p
        return q
    }

    private static let next = "nextval('murmeow.version')"

    /// As `Server/lib/db.js` makes them, and two that tie notes to Pumice's documents.
    private static let schema = [
        "SELECT pg_advisory_xact_lock(7236481)",
        "CREATE SCHEMA IF NOT EXISTS murmeow",
        "CREATE SEQUENCE IF NOT EXISTS murmeow.version",
        "CREATE TABLE IF NOT EXISTS murmeow.library (one BOOLEAN PRIMARY KEY DEFAULT TRUE CHECK (one), id UUID NOT NULL)",
        "CREATE TABLE IF NOT EXISTS murmeow.papers (shelf TEXT NOT NULL, key TEXT NOT NULL, version BIGINT NOT NULL, paper TEXT NOT NULL, PRIMARY KEY (shelf, key))",
        "CREATE TABLE IF NOT EXISTS murmeow.note_pictures (id UUID PRIMARY KEY, data BYTEA NOT NULL)",
        "CREATE TABLE IF NOT EXISTS murmeow.documents (note UUID PRIMARY KEY, doc TEXT NOT NULL UNIQUE, print TEXT NOT NULL)",
        "CREATE TABLE IF NOT EXISTS murmeow.images (picture UUID PRIMARY KEY, image TEXT NOT NULL UNIQUE)",
        "INSERT INTO murmeow.library (id) VALUES (gen_random_uuid()) ON CONFLICT DO NOTHING",
    ]

    /// Changes whenever anything does, in Pumice as well. nil before Murmeow has ever been there.
    static func revision(_ a: Account) async throws -> String? {
        let s = makeSession()
        defer { s.finishTasksAndInvalidate() }
        let there = try await run(s, a, [Query("SELECT to_regclass('murmeow.images') IS NOT NULL, to_regclass('public.documents') IS NOT NULL")])[0]
        guard there.first?.first == "t" else { return nil }
        let docs = there[0][1] == "t" ? "(SELECT count(*) || '/' || coalesce(max(updated_at)::text, '') FROM public.documents)" : "''"
        return try await run(s, a, [Query("SELECT last_value || '/' || \(docs) FROM murmeow.version")])[0].first?.first ?? nil
    }

    /// What the web version has encrypted, still sealed, and what ties it to the vaults here, see `NoteVault.Link`.
    static func sealed(_ a: Account) async throws -> (links: [NoteVault.Link], notes: [WebNote]) {
        let s = makeSession()
        defer { s.finishTasksAndInvalidate() }
        let there = try await run(s, a, [Query("SELECT to_regclass('murmeow.papers') IS NOT NULL AND to_regclass('public.documents') IS NOT NULL")])[0]
        guard there.first?.first == "t" else { return ([], []) }
        let r = try await run(s, a, [
            Query("SELECT paper FROM murmeow.papers WHERE shelf = 'Passkey'"),
            Query("SELECT id, extract(epoch FROM updated_at), content FROM public.documents WHERE content LIKE 'pumice:enc:%' AND lower(id) NOT LIKE '%.excalidraw'"),
        ])
        let links = r[0].compactMap { row in
            row[0].flatMap { try? JSONDecoder().decode(SyncShelf.Paper.self, from: Data($0.utf8)) }?.value.flatMap { try? JSONDecoder().decode(NoteVault.Link.self, from: $0) }
        }
        return (links, r[1].compactMap { row in
            guard let id = row[0], let text = row[2] else { return nil }
            return WebNote(id: id, modified: Date(timeIntervalSince1970: row[1].flatMap(Double.init) ?? 0), body: text)
        })
    }

    // MARK: Coming and going

    func open() async throws -> UUID {
        let there = try await run([Query("""
            SELECT to_regclass('murmeow.images') IS NOT NULL, to_regclass('public.documents') IS NOT NULL, to_regclass('public.document_versions') IS NOT NULL,
              to_regclass('public.images') IS NOT NULL,
              EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'documents' AND column_name = 'embedding')
            """)])[0][0].map { $0 == "t" }
        if !there[0] { try await run(Self.schema.map { Query($0) }) }
        has = Has(documents: there[1], versions: there[2], images: there[3], vector: there[4])
        guard let id = try await run([Query("SELECT id FROM murmeow.library")])[0].first?.first.flatMap({ $0.flatMap(UUID.init(uuidString:)) }) else { throw ServerPlace.Failure.damaged }
        if has.documents { try await absorb() }
        return id
    }

    func close() { session.finishTasksAndInvalidate() }

    // Recordings stay with the other places.
    func look() -> (recordings: Set<UUID>, deleted: [UUID: Date]) { ([], [:]) }
    func card(_ id: UUID) -> SyncCard? { nil }
    func envelope(_ id: UUID) throws -> SyncEnvelope { throw ServerPlace.Failure.damaged }
    func keep(_ loser: SyncEnvelope) {}
    func put(_ e: SyncEnvelope, note: Data, sound: URL?, picture: URL) {}
    func fetch(_ id: UUID, sound: URL?, picture: URL, hasPicture: Bool) {}
    func bury(_ id: UUID) {}

    // MARK: Papers

    private func load(_ shelf: String) async throws {
        var all: [String: (version: String, paper: SyncShelf.Paper)] = [:]
        for r in try await run([Query("SELECT key, version, paper FROM murmeow.papers WHERE shelf = $1", shelf)])[0] {
            if let k = r[0], let v = r[1], let p = r[2].flatMap({ try? JSONDecoder().decode(SyncShelf.Paper.self, from: Data($0.utf8)) }) { all[k] = (v, p) }
        }
        papers[shelf] = all
    }

    func keys(_ shelf: String) async throws -> Set<String> {
        try await load(shelf)
        return Set(papers[shelf]!.keys)
    }

    func paper(_ shelf: String, _ key: String) -> SyncShelf.Paper? { papers[shelf]?[key]?.paper }

    private func store(_ json: String, _ shelf: String, _ key: String) -> [Query] {
        guard let seen = papers[shelf]?[key]?.version else {
            return [Query("INSERT INTO murmeow.papers (shelf, key, version, paper) VALUES ($1, $2, \(Self.next), $3)", shelf, key, json)]
        }
        return [Query("UPDATE murmeow.papers SET version = \(Self.next), paper = $3 WHERE shelf = $1 AND key = $2 AND version = $4::bigint", shelf, key, json, seen),
                sure("SELECT 1 FROM murmeow.papers WHERE shelf = $1 AND key = $2 AND version > $3::bigint AND paper = $4", [shelf, key, seen, json])]
    }

    private static func json(_ p: SyncShelf.Paper) throws -> String { String(decoding: try JSONEncoder().encode(p), as: UTF8.self) }

    func write(_ paper: SyncShelf.Paper, _ shelf: String, _ key: String) async throws {
        var q = store(try Self.json(paper), shelf, key)
        var after: (() -> Void)?
        if has.documents, shelf == AppModel.noteShelf, let id = UUID(uuidString: key) {
            let n = try paper.value.map { try JSONDecoder().decode(Note.self, from: $0) }
            let (more, done) = document(n, id)
            q += more
            after = done
        }
        q.append(Query("SELECT version FROM murmeow.papers WHERE shelf = $1 AND key = $2", shelf, key))
        let v = try await run(q).last?.first?.first ?? nil
        papers[shelf, default: [:]][key] = (v ?? "0", paper)
        after?()
    }

    // MARK: Texts of recordings

    static let textShelf = "Recording texts"

    func texts() async throws -> Set<String> {
        Set(try await run([Query("SELECT key FROM murmeow.papers WHERE shelf = $1", Self.textShelf)])[0].compactMap(\.[0]))
    }

    func put(texts: [String: Data]) async throws {
        try await run(texts.map { key, d in
            Query("INSERT INTO murmeow.papers (shelf, key, version, paper) VALUES ($1, $2, \(Self.next), $3) ON CONFLICT (shelf, key) DO UPDATE SET version = EXCLUDED.version, paper = EXCLUDED.paper",
                  Self.textShelf, key, try Self.json(.init(modified: .now, value: d)))
        })
    }

    /// Erased and not only marked, as words nobody wants there any longer. The number after makes others look.
    func erase(texts: Set<String>?) async throws {
        var q = [Query("DELETE FROM murmeow.papers WHERE shelf = $1", Self.textShelf)]
        if let texts { q = texts.map { Query("DELETE FROM murmeow.papers WHERE shelf = $1 AND key = $2", Self.textShelf, $0) } }
        try await run(q + [Query("SELECT \(Self.next)")])
    }

    // MARK: Pumice's documents

    /// What makes the document say what the note says.
    private func document(_ n: Note?, _ id: UUID) -> ([Query], (() -> Void)?) {
        let link = links[id], key = id.uuidString, there = link.flatMap { documents[$0.id] }
        // Encrypted there since: that is up to Pumice now.
        if there?.isSealed == true { return ([], nil) }
        guard let t = n?.text, n?.isLocked == false else {
            guard let link else { return ([], nil) }
            var q: [Query] = []
            if there != nil {
                if has.versions {
                    // The words of a locked note must not live on in the history; those of a deleted one may be wanted back.
                    q.append(n == nil ? snapshot(link.id) : Query("DELETE FROM public.document_versions WHERE doc_id = $1", link.id))
                }
                q += [sure("SELECT 1 FROM public.documents WHERE id = $1 AND md5(content) = $2", [link.id, link.print]), Query("DELETE FROM public.documents WHERE id = $1", link.id)]
            }
            q.append(Query("DELETE FROM murmeow.documents WHERE note = $1::uuid", key))
            return (q, { self.links[id] = nil; self.documents[link.id] = nil })
        }
        let text = Self.outward(t.body, images)
        if there == nil, t.title.isEmpty, text.isEmpty { return ([], nil) }
        let print = Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
        // Others know an open document by its name.
        let name = there?.isPublic == true ? link!.id : name(t.title, n!.folder, now: there == nil ? nil : link?.id)
        var q: [Query] = []
        if let link, there != nil {
            if link.id == name, link.print == print { return ([], nil) }
            if has.versions, link.print != print { q.append(snapshot(link.id)) }
            q += [sure("SELECT 1 FROM public.documents WHERE id = $1 AND md5(content) = $2 FOR UPDATE", [link.id, link.print]),
                  Query("UPDATE public.documents SET id = $2, content = $3, updated_at = now()\(has.vector ? ", embedding = NULL" : "") WHERE id = $1", link.id, name, text)]
        } else {
            q.append(Query("INSERT INTO public.documents (id, content, is_public, share_mode, updated_at) VALUES ($1, $2, FALSE, 'private_plain', now())", name, text))
        }
        q.append(Query("INSERT INTO murmeow.documents (note, doc, print) VALUES ($1::uuid, $2, $3) ON CONFLICT (note) DO UPDATE SET doc = EXCLUDED.doc, print = EXCLUDED.print", key, name, print))
        return (q, {
            if let link { self.documents[link.id] = nil }
            self.links[id] = Link(id: name, print: print)
            self.documents[name] = Document(print: print, isPublic: there?.isPublic ?? false, isSealed: false)
        })
    }

    /// As Pumice does before it saves: not more often than every three minutes.
    private func snapshot(_ doc: String) -> Query {
        Query("""
            INSERT INTO public.document_versions (doc_id, content, share_mode, created_at) SELECT id, content, share_mode, now() FROM public.documents d WHERE id = $1
              AND NOT EXISTS (SELECT 1 FROM public.document_versions v WHERE v.doc_id = d.id AND v.created_at > now() - interval '3 minutes')
            """, doc)
    }

    /// "Work/Plans" and "Trip" → "Work/Plans/Trip.md". `now`: what it is called at present.
    private func name(_ title: String, _ folder: String, now: String?) -> String {
        let ending = now.map { $0.lowercased().hasSuffix(".md") } == false ? "" : ".md"
        let plain = Self.name(title, folder, ending)
        if plain == now { return plain }
        // Its number is part of what it is called at present.
        if let now, now.hasPrefix(plain.dropLast(ending.count) + " "), now.dropFirst(plain.count - ending.count + 1).dropLast(ending.count).allSatisfy(\.isNumber) { return now }
        var free = plain, i = 2
        while documents[free] != nil { free = Self.name(title, folder, " \(i)" + ending); i += 1 }
        return free
    }

    static func name(_ title: String, _ folder: String, _ ending: String) -> String {
        let t = clean(title), dir = path(folder)
        // 128 is all Pumice takes.
        var head = (dir.isEmpty ? "" : dir + "/") + (t.isEmpty ? "Untitled" : t)
        while head.utf16.count + ending.utf16.count > 128 { head.removeLast() }
        return head.trimmingCharacters(in: .whitespaces) + ending
    }

    /// Pumice takes no two dots in a row, and has its own use for a slash.
    private static func clean(_ s: String) -> String {
        s.replacing(/[\/\p{Cc}]/, with: "-").replacing(/\.{2,}/, with: "…").trimmingCharacters(in: .whitespaces)
    }

    /// " Work / Plans/" → "Work/Plans".
    static func path(_ s: String) -> String { s.split(separator: "/").map { clean(String($0)) }.filter { !$0.isEmpty }.joined(separator: "/") }

    /// The other way round.
    static func place(_ doc: String) -> (title: String, folder: String) {
        (NoteMarks.name(doc), NotesStore.path(doc.split(separator: "/").dropLast().joined(separator: "/")))
    }

    /// What was made, changed, renamed or deleted in Pumice becomes a paper like any other.
    private func absorb() async throws {
        let all = try await run([
            Query("SELECT note, doc, print FROM murmeow.documents"),
            Query("""
                SELECT d.id, md5(d.content), extract(epoch FROM d.updated_at), d.share_mode = 'public', d.content LIKE 'pumice:enc:%',
                  CASE WHEN m.print IS DISTINCT FROM md5(d.content) AND d.content NOT LIKE 'pumice:enc:%' AND lower(d.id) NOT LIKE '%.excalidraw' THEN d.content END, m.note
                FROM public.documents d LEFT JOIN murmeow.documents m ON m.doc = d.id
                """),
            Query("SELECT picture, image FROM murmeow.images"),
        ])
        links = Dictionary(all[0].compactMap { r in r[0].flatMap(UUID.init(uuidString:)).map { ($0, Link(id: r[1]!, print: r[2]!)) } }) { a, _ in a }
        documents = Dictionary(all[1].map { ($0[0]!, Document(print: $0[1]!, isPublic: $0[3] == "t", isSealed: $0[4] == "t")) }) { a, _ in a }
        images = Dictionary(all[2].compactMap { r in r[0].flatMap(UUID.init(uuidString:)).map { ($0, r[1]!) } }) { a, _ in a }
        let shelf = AppModel.noteShelf
        try await load(shelf)

        var gone = links.filter { documents[$0.value.id] == nil }
        var work: [[Query]] = [], size = 0, part: [Query] = []
        func add(_ q: [Query]) {
            part += q
            size += q.reduce(0) { $0 + $1.params.reduce(0) { $0 + ($1?.utf8.count ?? 0) } }
            if part.count > 120 || size > 4_000_000 { work.append(part); (part, size) = ([], 0) }
        }

        for r in all[1] {
            guard let doc = r[0], let print = r[1], let content = r[5] else { continue }
            let at = Date(timeIntervalSince1970: r[2].flatMap(Double.init) ?? 0)
            var id = r[6].flatMap(UUID.init(uuidString:)), renamed = false
            if id == nil {
                // The same words under another name, while the old name is gone.
                let same = gone.filter { $0.value.print == print }
                if same.count == 1, let one = same.first { id = one.key; renamed = true; gone[one.key] = nil }
            }
            var note = Note(id: id ?? UUID(), created: at, modified: at, text: NoteText())
            if let id, let v = papers[shelf]?[id.uuidString]?.paper.value {
                guard let old = try? JSONDecoder().decode(Note.self, from: v), !old.isLocked, old.text != nil else { continue }
                note = old
                note.leaveStep()
                note.modified = max(at, old.modified)
            }
            if id == nil || renamed || note.text!.title.isEmpty { (note.text!.title, note.folder) = Self.place(doc) }
            let (body, new) = Self.inward(content, images)
            for (p, name) in new {
                images[p] = name
                add([Query("INSERT INTO murmeow.images (picture, image) VALUES ($1::uuid, $2) ON CONFLICT DO NOTHING", p.uuidString, name)])
            }
            note.text!.body = body
            let shown = NoteMarks.pictures(body)
            note.pictures = shown.isEmpty ? nil : shown
            let paper = SyncShelf.Paper(modified: note.modified, value: try JSONEncoder().encode(note))
            add(store(try Self.json(paper), shelf, note.id.uuidString) + [
                Query("INSERT INTO murmeow.documents (note, doc, print) VALUES ($1::uuid, $2, $3) ON CONFLICT (note) DO UPDATE SET doc = EXCLUDED.doc, print = EXCLUDED.print", note.id.uuidString, doc, print)])
            links[note.id] = Link(id: doc, print: print)
        }

        for (id, _) in gone {
            links[id] = nil
            // An emptied table must not empty the library: then the notes stay, and are only no documents any longer.
            if gone.count <= Self.deletionsAtOnce, papers[shelf]?[id.uuidString]?.paper.value != nil {
                add(store(try Self.json(.init(modified: .now)), shelf, id.uuidString))
            }
            add([Query("DELETE FROM murmeow.documents WHERE note = $1::uuid", id.uuidString)])
        }
        if !part.isEmpty { work.append(part) }
        for w in work { try await run(w) }
    }

    // MARK: Pictures

    /// Pumice's pictures get the same name on every device.
    private static func picture(_ image: String) -> UUID {
        if let m = image.wholeMatch(of: /murmeow_([0-9a-f-]{36})\.jpg/), let id = UUID(uuidString: String(m.1)) { return id }
        let h = Array(SHA256.hash(data: Data("pumice:\(image)".utf8)))
        return UUID(uuid: (h[0], h[1], h[2], h[3], h[4], h[5], h[6], h[7], h[8], h[9], h[10], h[11], h[12], h[13], h[14], h[15]))
    }

    private static func image(_ id: UUID) -> String { "murmeow_\(id.uuidString.lowercased()).jpg" }

    /// `![](/api/img?id=…)` → `![](picture:…)`, with the pictures that were not known yet.
    static func inward(_ s: String, _ known: [UUID: String]) -> (String, [UUID: String]) {
        var new: [UUID: String] = [:]
        let body = s.replacing("\r\n", with: "\n").replacing(/(!\[[^\]\n]*\]\()\/api\/img\?id=([^)\s&"]+)\)/) { m in
            let name = String(m.2).removingPercentEncoding ?? String(m.2), id = picture(name)
            if known[id] == nil { new[id] = name }
            return "\(m.1)picture:\(id.uuidString.lowercased()))"
        }
        return (body, new)
    }

    static func outward(_ s: String, _ known: [UUID: String]) -> String {
        s.replacing("\0", with: "").replacing(/(!\[[^\]\n]*\]\()picture:([0-9A-Fa-f-]{36})\)/) { m in
            guard let id = UUID(uuidString: String(m.2)) else { return String(m.0) }
            var free = CharacterSet.alphanumerics
            free.insert(charactersIn: "-_.!~*'")
            let name = known[id] ?? image(id)
            return "\(m.1)/api/img?id=\(name.addingPercentEncoding(withAllowedCharacters: free) ?? name))"
        }
    }

    func notePictures() async throws -> Set<UUID> {
        let r = try await run([Query("SELECT id FROM murmeow.note_pictures" + (has.images ? " UNION SELECT m.picture FROM murmeow.images m JOIN public.images i ON i.id = m.image" : ""))])[0]
        return Set(r.compactMap { $0[0].flatMap(UUID.init(uuidString:)) })
    }

    func notePicture(_ id: UUID) async throws -> Data {
        // Read as bytes in hex, which is what Neon would send anyway, only without the line breaks base64 gets.
        let q = "SELECT encode(data, 'hex') FROM murmeow.note_pictures WHERE id = $1::uuid"
            + (has.images ? " UNION ALL SELECT encode(i.data, 'hex') FROM public.images i JOIN murmeow.images m ON m.image = i.id WHERE m.picture = $1::uuid" : "")
        guard let s = try await run([Query(q, id.uuidString)])[0].first?.first ?? nil, let d = Self.bytes(s) else { throw ServerPlace.Failure.damaged }
        // Pumice keeps PNG and others too; a sealed one is no picture and stays as it is.
        return NoteImage.isJPEG(d) ? d : NoteImage.jpeg(d) ?? d
    }

    private static func bytes(_ hex: String) -> Data? {
        var out = Data(capacity: hex.utf8.count / 2), high: UInt8?
        for c in hex.utf8 {
            let v: UInt8
            switch c { case 48...57: v = c - 48; case 97...102: v = c - 87; default: return nil }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        return high == nil ? out : nil
    }

    /// Those of open notes go where Pumice shows them from. Sealed ones are for Murmeow alone.
    func add(notePicture d: Data, _ id: UUID) async throws {
        let data = d.base64EncodedString()
        guard has.images, has.documents, NoteImage.isJPEG(d) else {
            try await run([Query("INSERT INTO murmeow.note_pictures (id, data) VALUES ($1::uuid, decode($2, 'base64')) ON CONFLICT DO NOTHING", id.uuidString, data)])
            return
        }
        try await run([Query("INSERT INTO public.images (id, mime, data) VALUES ($1, 'image/jpeg', decode($2, 'base64')) ON CONFLICT DO NOTHING", Self.image(id), data),
                       Query("INSERT INTO murmeow.images (picture, image) VALUES ($1::uuid, $2) ON CONFLICT DO NOTHING", id.uuidString, Self.image(id))])
        images[id] = Self.image(id)
    }

    /// A picture that came from Pumice stays there: other documents may show it.
    func remove(notePicture id: UUID) async throws {
        var q = [Query("DELETE FROM murmeow.note_pictures WHERE id = $1::uuid", id.uuidString)]
        if has.images {
            q += [Query("DELETE FROM public.images WHERE id = $1", Self.image(id)), Query("DELETE FROM murmeow.images WHERE picture = $1::uuid AND image = $2", id.uuidString, Self.image(id))]
        }
        try await run(q)
    }
}
