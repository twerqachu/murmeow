import CryptoKit
import LocalAuthentication
import ImageIO
import XCTest
@testable import Murmur

/// A Keychain in memory, with a user who can refuse.
final class TestSafe: KeySafe, @unchecked Sendable {
    var keys: [UUID: Data] = [:]
    var refuses = false
    var during: (@MainActor () -> Void)?
    func ask(_ reason: String) async throws -> LAContext {
        if refuses { throw NoteVault.Failure.cancelled }
        await during?()
        return LAContext()
    }
    func save(_ key: Data, for vault: UUID) throws { keys[vault] = key }
    func read(_ vault: UUID, _ asked: LAContext) async throws -> Data? { keys[vault] }
}

func fails(_ with: NoteVault.Failure, _ work: () async throws -> Void) async {
    do { try await work(); XCTFail("must fail") } catch { XCTAssertEqual(error as? NoteVault.Failure, with) }
}

@MainActor
final class NoteVaultTests: XCTestCase {
    private func disk(_ root: URL) throws -> String { String(decoding: try Data(contentsOf: root.appending(path: "notes.json")), as: UTF8.self) }

    func testLockedNotesReachTheDiskOnlySealed() async throws {
        let root = try folder(), safe = TestSafe(), s = NotesStore(root: root, safe: safe)
        _ = try await s.setUp()
        let id = try s.createLocked(NoteText(title: "Tinkoff", body: "- CVV: 123"))
        s.write(id) { $0.body += "\n- PIN: 9876" }
        s.lock()
        XCTAssertFalse(s.isOpen)
        XCTAssertNil(s.text(id))
        for word in ["Tinkoff", "CVV", "9876"] { XCTAssertFalse(try disk(root).contains(word)) }
        XCTAssertTrue(s.find("Tinkoff").isEmpty)

        let again = NotesStore(root: root, safe: safe)
        XCTAssertNil(again.text(id))
        safe.refuses = true
        await fails(.cancelled) { try await again.open() }
        XCTAssertNil(again.text(id))
        safe.refuses = false
        try await again.open()
        XCTAssertEqual(again.text(id), NoteText(title: "Tinkoff", body: "- CVV: 123\n- PIN: 9876"))
        XCTAssertEqual(again.find("tinkoff").count, 1)
        XCTAssertTrue(again.find("tinkoff", locked: false).isEmpty)
    }

    func testRecoveryCodeOpensOnAnotherDeviceAndTheOldOneStops() async throws {
        let root = try folder(), s = NotesStore(root: root, safe: TestSafe())
        let first = try await s.setUp()
        let id = try s.createLocked(NoteText(title: "a", body: "b"))
        let second = try s.newCode()
        s.lock()
        let other = NotesStore(root: root, safe: TestSafe())
        await fails(.needsCode) { try await other.open() }
        await fails(.wrongCode) { try await other.recover(first) }
        await fails(.wrongCode) { try await other.recover("nonsense") }
        try await other.recover(second.lowercased().replacingOccurrences(of: "-", with: " ").replacingOccurrences(of: "0", with: "o"))
        XCTAssertEqual(other.text(id)?.body, "b")
        other.lock()
        try await other.open()
        XCTAssertTrue(other.isOpen, "the key stays in the Keychain")
        XCTAssertFalse(try disk(root).contains(second))
    }

    func testAnswerAfterLockingDoesNotOpen() async throws {
        let safe = TestSafe(), s = NotesStore(root: try folder(), safe: safe)
        _ = try await s.setUp()
        s.lock()
        safe.during = { s.lock() }
        await fails(.cancelled) { try await s.open() }
        XCTAssertFalse(s.isOpen)
    }

    func testSealedTextBelongsToItsNote() throws {
        let key = SymmetricKey(size: .bits256), a = UUID(), v = UUID(), d = try NoteVault.seal(.init(title: "x"), note: a, vault: v, key: key)
        XCTAssertEqual(try NoteVault.open(d, note: a, vault: v, key: key).title, "x")
        XCTAssertThrowsError(try NoteVault.open(d, note: UUID(), vault: v, key: key))
        XCTAssertThrowsError(try NoteVault.open(d, note: a, vault: v, key: SymmetricKey(size: .bits256)))
    }

    func testHidingAlsoCleansTheDailyCopies() async throws {
        let root = try folder(), s = NotesStore(root: root, safe: TestSafe())
        let id = s.create(NoteText(title: "Wifi", body: "hunter2"), folder: "Home")
        let other = s.create(NoteText(title: "Plain", body: "stays"))
        s.flush()
        let day = root.appending(path: "Backups/2026-12-26")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: root.appending(path: "notes.json"), to: day.appending(path: "notes.json"))
        XCTAssertThrowsError(try s.hide(id))
        _ = try await s.setUp()
        try s.hide(id)
        for url in [root, day] {
            let t = String(decoding: try Data(contentsOf: url.appending(path: "notes.json")), as: UTF8.self)
            for word in ["hunter2", "Wifi", "Home"] { XCTAssertFalse(t.contains(word)) }
            XCTAssertTrue(t.contains("stays"))
        }
        XCTAssertEqual(s.text(id)?.body, "hunter2")
        try s.reveal(id)
        XCTAssertFalse(try XCTUnwrap(s[id]).isLocked)
        XCTAssertEqual(NotesStore(root: root, safe: TestSafe()).text(id)?.body, "hunter2")
        XCTAssertNotNil(s[other])
    }
}

@MainActor
final class NoteTests: XCTestCase {
    func testFields() throws {
        let card = try XCTUnwrap(NoteField("Номер карты: 4242 4242 4242 4242"))
        XCTAssertTrue(card.isCardNumber && card.isSecret)
        XCTAssertEqual(card.covered, "•••• 4242")
        XCTAssertEqual(card.copied, "4242424242424242")
        XCTAssertEqual(NoteField("n: 4242424242424243")?.isSecret, false, "wrong check digit")
        XCTAssertEqual(NoteField("Пароль: a: #b")?.value, "a: #b")
        XCTAssertEqual(NoteField("PIN-код: 1")?.isSecret, true)
        XCTAssertEqual(NoteField("CVV:")?.value, "")
        XCTAssertEqual(NoteField("Срок: 12/29")?.isSecret, false)
        XCTAssertNil(NoteField("https://a.b/c"))
        XCTAssertNil(NoteField("no colon"))
        for t in NoteTemplate.allCases { for l in t.text.body.split(separator: "\n") { XCTAssertNotNil(NoteField(l.dropFirst(2).trimmingCharacters(in: .whitespaces))) } }
    }

    func testTagsAndLinks() {
        let body = "---\ntags: [Дом, work]\n---\nТекст #идея и `#not` http://a.b/#c #42\n```\n#code [[no]]\n```\n[[Work/План.md|план]] [[План#дальше]]"
        XCTAssertEqual(NoteMarks.tags(body), ["дом", "work", "идея"])
        XCTAssertEqual(NoteMarks.links(body), [.init(target: "Work/План.md", shown: "план"), .init(target: "План", shown: "План")])
        XCTAssertEqual(NoteMarks.relink("[[План|x]] [[план#y]] [[Планы]]", from: "План", to: "B"), "[[B|x]] [[B#y]] [[Планы]]")
    }

    func testBlocks() {
        let body = "# A\none\ntwo\n\n- x\n  - y\n- [ ] do\n1. n\n> [!TIP] T\n> in\n> \n\n| a | b |\n|---|---|\n| 1 |\n---\n```sh\nls\n```"
        XCTAssertEqual(NoteBlock.parse(body), [
            .heading(1, "A"), .text("one\ntwo"), .bullet(0, "x"), .bullet(1, "y"), .task(line: 6, 0, done: false, "do"), .number(0, "1.", "n"),
            .callout("tip", title: "T", ["in", ""]), .table([["a", "b"], ["1", ""]]), .rule, .code("sh", "ls")])
        XCTAssertTrue(NoteBlock.toggleTask(body, line: 6).contains("- [x] do"))
        XCTAssertEqual(NoteBlock.toggleTask(NoteBlock.toggleTask(body, line: 6), line: 6), body)
        for odd in ["", ">", "```", "|", "---", "- [ ]", "|\n|-|"] { _ = NoteBlock.parse(odd) }
    }

    private func edit(_ s: String) -> NoteEdit {
        let at = (s as NSString).range(of: "|").location
        return NoteEdit((s as NSString).replacingCharacters(in: NSRange(location: at, length: 1), with: ""), NSRange(location: at, length: 0))
    }
    private func show(_ e: NoteEdit?) -> String? { e.map { ($0.text as NSString).replacingCharacters(in: NSRange(location: $0.range.location, length: 0), with: "|") } }

    func testReturnGoesOnWithTheList() {
        XCTAssertEqual(show(edit("- [x] 🐈|\n- b").returned()), "- [x] 🐈\n- [ ] |\n- b")
        XCTAssertEqual(show(edit("  9. a|").returned()), "  9. a\n  10. |")
        XCTAssertEqual(show(edit("- a\n- |").returned()), "- a\n|")
        XCTAssertNil(edit("words|").returned())
        XCTAssertNil(edit("|- a").returned())
    }

    func testReturnGoesToTheNextEmptyField() {
        XCTAssertEqual(show(edit("- A: 1|\n- B: \n- C: ").nextField()), "- A: 1\n- B: |\n- C: ")
        XCTAssertNil(edit("- A: 1|\n- B: 2").nextField())
        XCTAssertNil(edit("- A: 1|").nextField())
    }

    func testAnswerGoesWhereTheQuestionStandsNow() {
        let link: (NoteEdit) -> NoteEdit = { $0.inserted("[[Смета]]") }
        XCTAssertEqual(show(edit("a [[См| b").answered(link)), "a [[Смета]]| b")
        XCTAssertEqual(show(edit("/де|").answered { $0.marked("- [ ] ") }), "- [ ] |")
        // The brackets are gone by the time the button is pressed.
        XCTAssertEqual(show(edit("a |").answered(link)), "a [[Смета]]|")
    }

    func testMarks() {
        XCTAssertEqual(show(edit("a\nb|c").marked("- ")), "a\n- b|c")
        XCTAssertEqual(show(edit("- [ ] b|c").marked("- ")), "- b|c")
        XCTAssertEqual(show(edit("- b|c").marked("- ")), "b|c")
        XCTAssertEqual(show(edit("|").marked("- [ ] ")), "- [ ] |")
        let word = NoteEdit("a b", NSRange(location: 2, length: 1)).wrapped("**")
        XCTAssertEqual(word, NoteEdit("a **b**", NSRange(location: 4, length: 1)))
        XCTAssertEqual(word.wrapped("**"), NoteEdit("a b", NSRange(location: 2, length: 1)))
    }

    func testAsking() {
        XCTAssertEqual(edit("see [[Пл|").ask, .link("Пл", NSRange(location: 4, length: 4)))
        XCTAssertNil(edit("see [[Пл]]|").ask)
        XCTAssertEqual(edit("a\n/та|").ask, .command("та", NSRange(location: 2, length: 3)))
        XCTAssertNil(edit("and/or|").ask)
    }

    func testFoldersLinksAndRenaming() throws {
        let s = NotesStore(root: try folder(), safe: TestSafe())
        let plan = s.create(NoteText(title: "План", body: ""), folder: "Работа/2027")
        let a = s.create(NoteText(title: "A", body: "[[план]] #x"))
        XCTAssertEqual(s.folders(in: "").map(\.path), ["Работа"])
        XCTAssertEqual(s.folders(in: "Работа").map(\.path), ["Работа/2027"])
        XCTAssertEqual(s.backlinks(plan).map(\.id), [a])
        s.write(plan) { $0.title = "Цели" }
        s.renamed(plan, from: "План")
        XCTAssertEqual(s.text(a)?.body, "[[Цели]] #x")
        XCTAssertEqual(s.backlinks(plan).map(\.id), [a])
        XCTAssertEqual(s.find("", tag: "x").map(\.id), [a])
        XCTAssertEqual(s.daily(), s.daily())
    }

    func testBringingAFolderOfMarkdown() throws {
        let dir = try folder().appending(path: "Vault"), s = NotesStore(root: try folder(), safe: TestSafe())
        try FileManager.default.createDirectory(at: dir.appending(path: "Work"), withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: dir.appending(path: "One.md"))
        try Data("yo".utf8).write(to: dir.appending(path: "Work/Two.md"))
        try Data("no".utf8).write(to: dir.appending(path: "x.png"))
        let url = URL(fileURLWithPath: dir.path, isDirectory: true)
        XCTAssertEqual(s.bring([url]), 2)
        XCTAssertEqual(s.allFolders, ["Vault", "Vault/Work"])
        XCTAssertEqual(s.bring([url]), 0, "the same files again add nothing")
    }
}

@MainActor
final class NoteSyncTests: XCTestCase {
    @MainActor private struct Device {
        let sync: SyncTests.Device, safe = TestSafe(), store: NotesStore
        init(_ place: @escaping (URL) -> any SyncPlace) throws {
            sync = try SyncTests.Device(place)
            store = NotesStore(root: sync.root, safe: safe, sync: sync.sync)
            sync.sync.shelves = store.shelves
            sync.sync.pictures = store.syncPictures
        }
        init(_ f: URL) throws { try self.init { _ in FolderPlace(f) } }
        func run() async { await sync.run(); XCTAssertNil(sync.sync.error) }
        var titles: [String] { store.notes.map { store.title($0.id) }.sorted() }
        func has(_ picture: UUID) -> Bool { FileManager.default.fileExists(atPath: sync.root.appending(path: "Note pictures/\(picture.uuidString)").path) }
    }

    static func drawing() throws -> Data {
        let c = CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.fill(CGRect(x: 0, y: 0, width: 100, height: 100))
        return try XCTUnwrap(c.makeImage()?.pngForTests)
    }
    private func jpeg() throws -> Data { try XCTUnwrap(NoteImage.jpeg(Self.drawing())) }

    /// Everything that lies in a folder, as text.
    private func words(_ dir: URL) -> String {
        let all = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        return all.compactMap { u in (try? Data(contentsOf: u)).map { d in
            // Papers carry their content in Base64.
            let inner = (try? JSONDecoder().decode(SyncShelf.Paper.self, from: d))?.value ?? Data()
            return String(decoding: d, as: UTF8.self) + String(decoding: inner, as: UTF8.self)
        } }.joined()
    }

    private func travels(_ a: Device, _ b: Device) async throws {
        let plain = a.store.create(NoteText(title: "Plan", body: "one"), folder: "Work")
        let code = try await a.store.setUp()
        let locked = try a.store.createLocked(NoteText(title: "Visa", body: "- CVV: 987"))
        let image = try jpeg(), p = try a.store.add(picture: image, to: locked), q = try a.store.add(picture: image, to: plain)
        a.store.write(locked) { $0.body += "\n" + NoteMarks.mark(p) }
        a.store.write(plain) { $0.body += "\n" + NoteMarks.mark(q) }
        await a.run(); await b.run()
        // A server may have notes of others.
        let others = Set(a.store.notes.map(\.id)).subtracting([plain, locked])
        func left(_ d: Device) -> [String] { d.store.notes.filter { !others.contains($0.id) }.map { d.store.title($0.id) } }
        XCTAssertEqual(b.store[plain]?.folder, "Work")
        XCTAssertEqual(b.store.source(q, in: plain).load(), image)
        XCTAssertNil(b.store.text(locked))
        XCTAssertTrue(b.has(p))
        await fails(.needsCode) { try await b.store.open() }
        try await b.store.recover(code)
        XCTAssertEqual(b.store.text(locked)?.title, "Visa")
        XCTAssertEqual(b.store.source(p, in: locked).load(), image)
        // Back, both kinds.
        b.store.write(locked) { $0.body = $0.body.replacingOccurrences(of: "987", with: "654") }
        b.store.write(plain) { $0.body += "\ntwo" }
        await b.run(); await a.run()
        XCTAssertTrue(a.store.text(locked)?.body.contains("654") == true)
        XCTAssertTrue(a.store.text(plain)?.body.hasSuffix("two") == true)
        // Nothing left to say.
        XCTAssertEqual(left(a).count, 2); XCTAssertEqual(left(b).count, 2)
        b.store.delete(locked)
        await b.run(); await a.run()
        XCTAssertEqual(left(a), ["Plan"])
        XCTAssertFalse(a.has(p))
        XCTAssertTrue(a.has(q))
        a.store.delete(plain)
        await a.run(); await b.run()
        XCTAssertEqual(left(b), [])
    }

    func testNotesTravelAndLockedOnesOnlySealed() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        try await travels(a, b)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.appending(path: "Murmeow/Note pictures").path), [])
        let c = try Device(f)
        _ = try c.store.vaults.isEmpty
        await c.run()
        try? await c.store.open()
        let secret = a.store.create(NoteText(title: "Wifi", body: "hunter2 here"))
        await a.run()
        XCTAssertTrue(words(f).contains("hunter2"))
        try await a.store.open()
        try a.store.hide(secret)
        XCTAssertFalse(words(a.sync.root).contains("hunter2"), "not even in what was agreed on")
        await a.run(); await b.run()
        for w in ["hunter2", "Wifi"] { XCTAssertFalse(words(f).contains(w)) }
        XCTAssertTrue(try XCTUnwrap(b.store[secret]).isLocked)
        XCTAssertEqual(b.store.notes.count, 1, "locking is no conflict")
    }

    func testGoogleDrive() async throws {
        FakeDrive.reset()
        func place(_ root: URL) -> DrivePlace { DrivePlace(root: root, configuration: FakeDrive.configuration, pause: 0.001) { _ in "key" } }
        try await travels(try Device { place($0) }, try Device { place($0) })
        XCTAssertEqual(FakeDrive.kind("note picture").count, 0)
    }

    func testTheUsersServer() async throws {
        let e = ProcessInfo.processInfo.environment
        guard let address = e["MURMEOW_SERVER"], let key = e["MURMEOW_KEY"] else { throw XCTSkip("no server") }
        let owner = ServerPlace.Account(address: try ServerPlace.address(address), key: key), s = try await ServerPlace.exchange(owner, name: "Test")
        XCTAssertTrue(ServerPlace.isToken(s.key))
        let same = try await ServerPlace.exchange(s, name: "Test")
        XCTAssertEqual(same, s)
        try await travels(try Device { ServerPlace(s, root: $0) }, try Device { ServerPlace(s, root: $0) })

        // A link: what the server keeps cannot be read, what the link opens is the note.
        let store = NotesStore(root: try folder(), safe: TestSafe()), shares = ShareStore(root: try folder())
        shares.account = { s }
        _ = try await store.setUp()
        let hidden = try store.createLocked(NoteText(title: "Hidden", body: "zzz")), open = store.create(NoteText(title: "Trip", body: "[[More]] [[Hidden]] **bold**")), more = store.create(NoteText(title: "More", body: "x"))
        let url = try await shares.share(open, with: [more, hidden], in: store, seconds: 3600, most: 1, password: "пароль")
        if let out = e["MURMEOW_LINK"] { try url.absoluteString.write(toFile: out, atomically: true, encoding: .utf8) }
        let parts = url.fragment()!.split(separator: "."), id = UUID(uuidString: String(parts[0]))!
        XCTAssertEqual(shares.mine.map(\.id), [id])
        let row = try XCTUnwrap(shares.there?.first { $0.id == id })
        XCTAssertEqual(row.most, 1); XCTAssertTrue(row.password); XCTAssertNotNil(ServerPlace.date(row.expires)); XCTAssertNotNil(ServerPlace.date(row.created))
        var r = URLRequest(url: s.address.appending(path: "api/open").appending(queryItems: [.init(name: "id", value: id.uuidString)]))
        r.httpMethod = "POST"
        r.httpBody = Data(#"{"proof":"\#(NoteShare.proof("пароль", id, shares.mine[0].secret!))"}"#.utf8)
        if e["MURMEOW_LINK"] == nil {
            struct Answer: Decodable { var data: Data }
            let d = try JSONDecoder().decode(Answer.self, from: await URLSession.shared.data(for: r).0).data
            let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: .init(data: shares.mine[0].secret!), salt: Data(id.uuidString.lowercased().utf8), info: Data("murmeow-share-1".utf8), outputByteCount: 32)
            let packet = try JSONDecoder().decode(NoteShare.Packet.self, from: AES.GCM.open(.init(combined: d), using: key, authenticating: Data("murmeow.share.1|\(id.uuidString.lowercased())".utf8)))
            XCTAssertEqual(packet.note.title, "Trip")
            XCTAssertEqual(packet.linked.map(\.title), ["More"], "a locked note never goes along")
        }
        let own = try await shares.share(hidden, with: [], in: store, seconds: nil, most: nil, password: "")
        XCTAssertNotNil(own.fragment())
        XCTAssertNil(shares.mine.last?.secret)
        try await shares.close(shares.mine.last!.id)
        XCTAssertFalse(shares.there!.contains { $0.id == shares.mine.last?.id && $0.id != id })
        if e["MURMEOW_LINK"] == nil {
            _ = try await ServerPlace.ask(s, "DELETE", "token")
            do { _ = try await ServerPlace.revision(s); XCTFail("revoked") } catch { XCTAssertEqual(error as? ServerPlace.Failure, .key) }
        }
    }

    func testBothChangedKeepsBoth() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let id = a.store.create(NoteText(title: "List", body: "milk"))
        await a.run(); await b.run()
        a.store.write(id) { $0.body = "milk, bread" }
        b.store.write(id) { $0.body = "beer" }
        await a.run(); await b.run(); await b.run(); await a.run(); await b.run()
        XCTAssertEqual(a.titles.count, 2)
        XCTAssertEqual(a.titles, b.titles)
        XCTAssertEqual(Set(a.store.notes.compactMap(\.text?.body)), ["milk, bread", "beer"])
        // One has only gone on, and the other gave it a name.
        let more = a.store.create(NoteText(title: "", body: "a"))
        await a.run(); await b.run()
        a.store.write(more) { $0.body = "ab" }
        b.store.write(more) { $0.title = "Named" }
        await a.run(); await b.run(); await a.run()
        XCTAssertEqual(a.store.text(more), NoteText(title: "Named", body: "ab"))
        XCTAssertEqual(a.store.notes.count, 3)
    }

    func testANoteBeingTypedWaits() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let id = a.store.create(NoteText(title: "x", body: "1"))
        await a.run(); await b.run()
        a.store.write(id) { $0.body = "1 from a" }
        await a.run()
        b.store.startEditing(id)
        await b.run()
        XCTAssertEqual(b.store.text(id)?.body, "1")
        b.store.endEditing(id)
        await b.run()
        XCTAssertEqual(b.store.text(id)?.body, "1 from a")
    }

    func testTwoVaultsBecomeOne() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let first = try await a.store.setUp(), second = try await b.store.setUp()
        let x = try a.store.createLocked(NoteText(title: "from a")), y = try b.store.createLocked(NoteText(title: "from b"))
        await a.run(); await b.run(); await a.run()
        XCTAssertEqual(a.store.vaults, b.store.vaults)
        XCTAssertEqual(a.store.foreign.map(\.id), [y])
        XCTAssertEqual(b.store.text(y)?.title, "from b", "one's own stay open")
        try await a.store.recover(second)
        await fails(.wrongCode) { try await a.store.recover(first) }
        XCTAssertEqual(a.titles, ["from a", "from b"])
        await a.run(); await b.run()
        try await b.store.recover(first)
        XCTAssertEqual(b.titles, ["from a", "from b"])
        await b.run(); await a.run(); await b.run()
        XCTAssertEqual(Set(b.store.notes.map(\.vault)), [a.store.vaults[0].id])
        XCTAssertEqual(a.titles, b.titles)
        // The same words sealed twice are no two versions.
        XCTAssertEqual(a.store.notes.count, 2)
        _ = x
    }

    func testPicturesAreSealedWithTheNote() async throws {
        let root = try folder(), s = NotesStore(root: root, safe: TestSafe()), image = try jpeg()
        _ = try await s.setUp()
        let id = s.create(NoteText(title: "Passport")), p = try s.add(picture: image, to: id)
        s.write(id) { $0.body = "a\n" + NoteMarks.mark(p) + "\nb" }
        XCTAssertEqual(NoteBlock.parse(s.text(id)!.body), [.text("a"), .picture(p), .text("b")])
        try s.hide(id)
        let sealed = try XCTUnwrap(s[id]?.pictures?.first), dir = root.appending(path: "Note pictures")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), [sealed.uuidString])
        XCTAssertFalse(NoteImage.isJPEG(try Data(contentsOf: dir.appending(path: sealed.uuidString))))
        XCTAssertEqual(s.source(sealed, in: id).load(), image)
        s.lock()
        XCTAssertNil(s.source(sealed, in: id).load())
        try await s.open()
        // Taken out while typing, it goes when the typing ends.
        s.startEditing(id)
        s.write(id) { $0.body = "a" }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
        s.endEditing(id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 0)
        XCTAssertEqual(s.text(id)?.pictureKeys, [:])
    }

    func testAFileFromBeforeStillOpens() throws {
        let root = try folder(), v = UUID(), n = UUID(), key = SymmetricKey(size: .bits256)
        let sealed = try NoteVault.seal(NoteText(title: "t"), note: n, vault: v, key: key).base64EncodedString()
        try Data(#"{"version":1,"notes":[{"id":"\#(n)","created":1,"modified":2,"pinned":false,"folder":"","sealed":"\#(sealed)"}],"vault":{"id":"\#(v)","wrapped":"AAAA","codeSaved":true}}"#.utf8).write(to: root.appending(path: "notes.json"))
        let s = NotesStore(root: root, safe: TestSafe())
        XCTAssertEqual(s.vault?.id, v)
        XCTAssertEqual(s[n]?.vault, v)
    }

    #if os(macOS)
    /// Without asking for the user, which a test cannot answer.
    func testTheKeyOnAMac() async throws {
        let root = try folder(), safe = DeviceSafe(root: root), v = UUID(), key = Data(repeating: 7, count: 32)
        try safe.save(key, for: v, .privateKeyUsage)
        let back = try await safe.read(v, LAContext())
        XCTAssertEqual(back, key)
        XCTAssertFalse(try Data(contentsOf: root.appending(path: "Note keys/\(v.uuidString)")).range(of: key.base64EncodedData()) != nil)
        let none = try await safe.read(UUID(), LAContext())
        XCTAssertNil(none)
        try safe.save(key, for: v)
        let c = LAContext()
        c.interactionNotAllowed = true
        do { _ = try await safe.read(v, c); XCTFail("opened without the user") } catch {}
    }
    #endif
}

private extension CGImage {
    var pngForTests: Data? {
        let d = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(d, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, self, nil)
        return CGImageDestinationFinalize(to) ? d as Data : nil
    }
}

#if os(macOS)
import SwiftUI

/// The text view of a Mac as the user's fingers meet it.
@MainActor
final class MacEditorTests: XCTestCase {
    func testTypingButtonsAndUndo() async throws {
        let editor = NoteEditor()
        var stored = "- a"
        let page = MarkdownEditor(text: stored, editor: editor, secret: false, current: { stored }) { stored = $0 }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: page)
        w.contentView?.layoutSubtreeIfNeeded()
        let v = try XCTUnwrap(editor.view)
        XCTAssertTrue(w.makeFirstResponder(v))
        v.setSelectedRange(NSRange(location: 3, length: 0))
        v.insertText("\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(stored, "- a\n- ")
        v.insertText("b [[Pl", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(editor.ask, .link("Pl", NSRange(location: 8, length: 4)))
        editor.run { $0.answered { $0.inserted("[[Plan]]") } }
        XCTAssertEqual(stored, "- a\n- b [[Plan]]")
        XCTAssertEqual(v.selectedRange().location, 16)
        v.undoManager?.undo()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertNotEqual(stored, "- a\n- b [[Plan]]")
        XCTAssertEqual(stored, v.string)
        w.close()
    }

    /// For a look: TEST_RUNNER_MURMEOW_SHOTS=<folder>
    func testPagesAreDrawn() async throws {
        let store = NotesStore.shared, picture = try XCTUnwrap(NoteImage.jpeg(NoteSyncTests.drawing()))
        let id = store.create(NoteText(title: "Trip plan", body: "## Before\n- [x] tickets\n- [ ] hotel, see [[Budget]]\n\n> [!TIP] Cheap\n> go in **May** #travel"))
        let p = try store.add(picture: picture, to: id)
        store.write(id) { $0.body += "\n\n" + NoteMarks.mark(p) }
        for editing in [false, true] {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 640), styleMask: .titled, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            let v = NSHostingView(rootView: NavigationStack { NoteView(ref: NoteRef(id: id, editing: editing)) })
            w.contentView = v
            v.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            let b = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.bounds))
            v.cacheDisplay(in: v.bounds, to: b)
            if let to = ProcessInfo.processInfo.environment["MURMEOW_SHOTS"] { try b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: to).appending(path: "note-\(editing).png")) }
            w.close()
        }
        store.delete(id)
    }
}
#endif
