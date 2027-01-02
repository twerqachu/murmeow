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

    /// Made by `Web/public/js/locks.js` and `crypto.js`; `Web/tests/locks.test.js` has what is sealed here.
    func testOpensWhatTheWebVersionEncrypted() throws {
        let link = try JSONDecoder().decode(NoteVault.Link.self, from: Data(#"{"id": "5B1C0E6A-0F3D-4C55-9A53-1D2E3F405162", "key": "PMWHUyOV2vJn+YGga/ly1R+g96uAzeREeGpGnLqA++brGueVofduxeFg+bbPHA9qEAf8jw2V1DRuQELT", "master": "F/9h1jiF/k7y28RqhonKrQgF2t11PxlYmKv///KpK9Y7l3ydto32dfses0uVF7LY2CMyNno0eOwK7+IO"}"#.utf8)), key = SymmetricKey(data: Data((0..<32).map { UInt8($0) }))
        let master = try NoteVault.master(link, key: key)
        XCTAssertEqual(try NoteVault.open(web: "pumice:enc:v1:dM0-azdacLYX9kyf:NqYesToku8vgLfmhvm9cH6rIVO_jVj4ZfAsSlC9Ida76e3xNkA", master: master), "Привет\n- PIN: 1")
        XCTAssertEqual(try NoteVault.open(web: "pumice:enc:link:v1:BRn8Roa7_80X39Zz.yu2qvP4Xe3gc6akKIk6OhYkwLI1F_7uM77r-cR6x5OCm2UHtP6RoNDOMVfwep-mI:U3SRqICrh3KQO4zf:Wwl9mN6pd8wroyJlDEUfiYjcx5rN_Fx5dIw", master: master), "Общая")
        XCTAssertThrowsError(try NoteVault.master(link, key: SymmetricKey(size: .bits256)))
        for s in ["", "pumice:enc:v1:", "pumice:enc:v1:a:b", "pumice:enc:link:v1:a:b:c", "words"] { XCTAssertThrowsError(try NoteVault.open(web: s, master: master), s) }
    }

    func testWhatCameFromTheWebGoesWithTheLock() async throws {
        let s = NotesStore(root: try folder(), safe: TestSafe())
        await s.openFromWeb { XCTFail("not while it is closed"); return ([], []) }
        _ = try await s.setUp()
        await s.openFromWeb { throw URLError(.notConnectedToInternet) }
        XCTAssertNotNil(s.webTrouble)
        await s.openFromWeb { ([], [WebNote(id: "Work/a.md", modified: .now, body: "pumice:enc:v1:a:b")]) }
        XCTAssertNil(s.webTrouble)
        XCTAssertTrue(s.fromWeb.isEmpty, "nothing without its key")
        s.lock()
        await s.openFromWeb { XCTFail("not while it is closed"); return ([], []) }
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
        XCTAssertEqual(show(edit("- a\n  - |").returned()), "- a\n- |", "out of the depth first")
        XCTAssertEqual(show(edit("- |b").returned()), "- \n- |b", "the words are not taken out of the list")
        XCTAssertEqual(show(edit("1. a|\n2. b\n   - c\n3. d\n\n1. e").returned()), "1. a\n2. |\n3. b\n   - c\n4. d\n\n1. e")
    }

    func testBackspaceTakesAWholeMark() {
        for (a, b) in [("- |a", "|a"), ("- [x] |a", "|a"), ("  - |a", "- |a"), ("12. |a", "|a"), ("## |a", "|a"), ("> |a", "|a"), ("> > |a", "> |a"), ("a **|** b", "a | b"), ("a `|`", "a |"),
                       ("[Оля](murmur://person/a)| b", "Оля| b"), ("см. [[Дом/План|план]]", nil), ("a\n![](picture:6E1B7B1C-0B3C-4B7E-9D51-2B2E5C1B8A11)|\nb", "a\n|\nb")] as [(String, String?)] {
            if let b { XCTAssertEqual(show(edit(a).erased()), b, a) }
        }
        let link = NoteEdit("см. [[Дом/План|план]]", NSRange(location: 21, length: 0)).erased()
        XCTAssertEqual(link?.text, "см. план")
        for s in ["a|", "- a|", "|- a", "a) b|", "f(x)|", "|"] { XCTAssertNil(edit(s).erased(), s) }
    }

    func testTypingOverChosenWords() {
        let chosen = NoteEdit("a word b", NSRange(location: 2, length: 4))
        XCTAssertEqual(chosen.typed("*"), NoteEdit("a *word* b", NSRange(location: 3, length: 4)))
        XCTAssertEqual(chosen.typed("*")?.typed("*")?.text, "a **word** b")
        XCTAssertEqual(chosen.typed("=")?.text, "a ==word== b")
        XCTAssertNil(chosen.typed("x"))
        XCTAssertNil(NoteEdit("a\nb", NSRange(location: 0, length: 3)).typed("*"))
        XCTAssertEqual(show(edit("[]|").typed(" ")), "- [ ] |")
        XCTAssertNil(edit("a []|").typed(" "))
        XCTAssertEqual(chosen.pasted(" https://a.b/c \n")?.text, "a [word](https://a.b/c) b")
        for s in ["word", "https://a b", "ftp://a"] { XCTAssertNil(chosen.pasted(s)) }
        XCTAssertNil(edit("a |").pasted("https://a.b"))
    }

    func testTheCursorIsNeverAmongHiddenMarks() {
        func at(_ s: String, from: Int) -> Int? { edit(s).settled(from: NSRange(location: from, length: 0)) }
        XCTAssertEqual(at("a\n|- [ ] b", from: 9), 8, "to the start of the line")
        XCTAssertEqual(at("a\n- [ ]| b", from: 8), 1, "on the way left")
        XCTAssertEqual(at("-| b", from: 2), 2, "there is no line above")
        XCTAssertEqual(at("|> a", from: 4), 2)
        for s in ["a|", "- |b", "|## a", "|1. a", "|---", "|- - -"] where s != "|- - -" { XCTAssertNil(at(s, from: 0), s) }
    }

    func testWhereABlockEnds() {
        let s = "# A\none\ntwo\n\n```\nls\n```\n> q\n- x"
        XCTAssertEqual(NoteBlock.pieces(s).map { (s as NSString).substring(to: NoteBlock.end(ofLine: $0.last, in: s)).split(separator: "\n").last.map(String.init) ?? "" }, ["# A", "two", "ls", "> q", "- x"])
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
        func all(_ s: String, _ mark: String = "**") -> NoteEdit { NoteEdit(s, NSRange(location: 0, length: (s as NSString).length)).wrapped(mark) }
        let many = all("- раз\n\n два \n# три\n---")
        XCTAssertEqual(many.text, "- **раз**\n\n **два** \n# **три**\n---")
        XCTAssertEqual(many.wrapped("**").text, "- раз\n\n два \n# три\n---")
        XCTAssertEqual(all("а **б\nв\nг** д").text, "**а б**\n**в**\n**г д**", "halves of a pair are gathered")
        XCTAssertEqual(NoteEdit("a b c", NSRange(location: 1, length: 3)).wrapped("**"), NoteEdit("a **b** c", NSRange(location: 4, length: 1)))
        XCTAssertEqual(all("**a**").text, "a")
        XCTAssertEqual(NoteEdit("x **a\nb** y", NSRange(location: 4, length: 3)).wrapped("**").text, "x a\nb y", "both marks are beside it")
        XCTAssertEqual(NoteEdit("x **a\nb\nc** y", NSRange(location: 4, length: 3)).wrapped("**").text, "x **a**\n**b**\nc** y")
        XCTAssertEqual(NoteEdit("x **a\nb\nc** y", NSRange(location: 3, length: 4)).wrapped("**").text, "x **a**\n**b**\nc** y", "from between the two stars")
        XCTAssertEqual(NoteEdit("**a**b", NSRange(location: 5, length: 1)).wrapped("**").text, "**a****b**", "a whole pair is left alone")
        XCTAssertEqual(all("**a** b **c**").text, "**a b c**")
        XCTAssertEqual(NoteEdit("**a**", NSRange(location: 2, length: 1)).wrapped("*").text, "***a***", "bold is no italic")
        XCTAssertEqual(NoteEdit("***a***", NSRange(location: 3, length: 1)).wrapped("*").text, "**a**")
        XCTAssertEqual(edit("a |").wrapped("**"), NoteEdit("a ****", NSRange(location: 4, length: 0)))
    }

    func testBoldAcrossLines() {
        func bold(_ s: String) -> [String] {
            MarkdownSyntax.spans(in: s, range: NSRange(location: 0, length: (s as NSString).length), blocks: []).filter { $0.style == .bold }.map { (s as NSString).substring(with: $0.range) }
        }
        XCTAssertEqual(bold("а **ыв\nавы\nаы**в"), ["ыв\nавы\nаы"])
        XCTAssertEqual(bold("**a\n\nb**"), [], "not out of a paragraph")
        XCTAssertEqual(bold("**a\n- b**"), [])
        XCTAssertEqual(bold("**a\nb **c** d"), ["c"], "what is whole in its line comes first")
        XCTAssertEqual(bold("**a**,b\nc,**d**"), ["a", "d"])
    }

    func testAnchors() {
        let id = UUID()
        for a in [NoteAnchor.name(.person, "Оля Петрова-Ким"), .name(.place, "Бар (на углу) 50% / 2"), .notebook(id), .recording(id)] {
            XCTAssertEqual(NoteAnchor(a.address), a)
            XCTAssertNil(a.address.firstMatch(of: /[\s()]/))
            let line = "к [слову](\(a.address)) и", at = MarkdownSyntax.link(in: line, at: 4)
            XCTAssertEqual(at, .address(a.address))
            XCTAssertEqual(NotePage.inline(line).runs.compactMap(\.link).map { NoteAnchor($0.absoluteString) }, [a], "the page opens what was written")
        }
        XCTAssertNil(NoteAnchor("murmur://record")); XCTAssertNil(NoteAnchor("https://person/a"))
        XCTAssertEqual(NoteMarks.plain("к [Оле](murmur://person/Оля)"), "к Оле")

        func link(_ s: String, _ from: Int, _ n: Int) -> String { NoteEdit(s, NSRange(location: from, length: n)).linked(title: "Имя") { "[\($0)](x:y)" }.text }
        XCTAssertEqual(link("звонил Оле вчера", 6, 5), "звонил [Оле](x:y) вчера")
        XCTAssertEqual(link("- раз\n- два", 0, 11), "- [раз](x:y)\n- два")
        XCTAssertEqual(link("а ", 2, 0), "а [Имя](x:y)")
        XCTAssertEqual(link("а [Оле](murmur://person/Оля) б", 3, 3), "а [Оле](x:y) б", "another aim for the same words")
        XCTAssertEqual(link("а [[План|плану]] б", 9, 3), "а [плану](x:y) б")
        XCTAssertEqual(NoteEdit("а [Оле](x:y) б", NSRange(location: 4, length: 0)).unlinked().text, "а Оле б")
        XCTAssertNil(NoteEdit("[a](b) c", NSRange(location: 7, length: 1)).linkHere)

        for (w, n) in [("Олей", "Оля"), ("оле", "Оля"), ("Марине", "Марина"), ("Петрову", "Петров")] { XCTAssertTrue(NoteAnchor.resembles(w, n), "\(w) \(n)") }
        for (w, n) in [("Олег", "Ольга"), ("дом", "Марина"), ("а", "Анна")] { XCTAssertFalse(NoteAnchor.resembles(w, n), "\(w) \(n)") }
    }

    func testThePlusGoesTwoWays() {
        XCTAssertEqual(Creation.at(CGSize(width: -60, height: -10)), .voice)
        XCTAssertEqual(Creation.at(CGSize(width: -60, height: 30)), .voice)
        XCTAssertEqual(Creation.at(CGSize(width: 12, height: -60)), .note)
        for w in [CGSize(width: -10, height: -10), CGSize(width: 60, height: 5), CGSize(width: 0, height: 60), .zero] { XCTAssertNil(Creation.at(w)) }
    }

    func testFocus() {
        let s = "Раз. Два два! Три\n\n- пункт" as NSString
        func lit(_ f: NoteFocus, _ at: Int, _ n: Int = 0) -> String? { f.lit(s as String, NSRange(location: at, length: n)).map { s.substring(with: $0) } }
        XCTAssertNil(lit(.off, 3))
        XCTAssertEqual(lit(.paragraph, 7), "Раз. Два два! Три\n")
        XCTAssertEqual(lit(.sentence, 7), "Два два! ")
        XCTAssertEqual(lit(.sentence, 2, 5), "Раз. Два два! ")
        XCTAssertEqual(lit(.sentence, s.length), "- пункт", "at the very end")
        XCTAssertEqual(lit(.paragraph, 18), "\n", "an empty line: all the rest steps back")
        XCTAssertNil(NoteFocus.sentence.lit("а", NSRange(location: 5, length: 0)))
        XCTAssertEqual(NoteFocus.sentence.lit("", NSRange(location: 0, length: 0)), NSRange(location: 0, length: 0))
    }

    func testAsking() {
        XCTAssertEqual(edit("see [[Пл|").ask, .link("Пл", NSRange(location: 4, length: 4)))
        XCTAssertNil(edit("see [[Пл]]|").ask)
        XCTAssertEqual(edit("a\n/та|").ask, .command("та", NSRange(location: 2, length: 3)))
        XCTAssertNil(edit("and/or|").ask)
    }

    func testLinksAndRenaming() throws {
        let s = NotesStore(root: try folder(), safe: TestSafe())
        let plan = s.create(NoteText(title: "План", body: ""), folder: "Работа/2027")
        let a = s.create(NoteText(title: "A", body: "[[план]] #x"))
        XCTAssertEqual(s.resolve("Работа/2027/План"), plan)
        XCTAssertEqual(s.backlinks(plan).map(\.id), [a])
        s.write(plan) { $0.title = "Цели" }
        s.renamed(plan, from: "План")
        XCTAssertEqual(s.text(a)?.body, "[[Цели]] #x")
        XCTAssertEqual(s.backlinks(plan).map(\.id), [a])
        XCTAssertEqual(s.find("", tag: "x").map(\.id), [a])
        XCTAssertEqual(s.daily(), s.daily())
    }

    func testBringingAFolderOfMarkdown() throws {
        let dir = try folder().appending(path: "Vault"), root = try folder(), books = NotebookStore(root: root), s = NotesStore(root: root, safe: TestSafe(), books: books)
        try FileManager.default.createDirectory(at: dir.appending(path: "Work"), withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: dir.appending(path: "One.md"))
        try Data("yo".utf8).write(to: dir.appending(path: "Work/Two.md"))
        try Data("no".utf8).write(to: dir.appending(path: "x.png"))
        let url = URL(fileURLWithPath: dir.path, isDirectory: true)
        XCTAssertEqual(s.bring([url]), 2)
        XCTAssertEqual(Set(books.labelled.map(\.name)), ["Vault", "Vault / Work"])
        XCTAssertEqual(books.children(of: nil).map(\.name), ["Vault"])
        XCTAssertEqual(s.find("work").compactMap { s.text($0.id)?.title }, ["Two"], "a note is found by its notebook")
        XCTAssertEqual(s.bring([url]), 0, "the same files again add nothing")
    }
}

/// Folders have become notebooks.
@MainActor
final class ShelvingTests: XCTestCase {
    private func write(_ notes: [Note], to root: URL) throws { try JSONEncoder().encode(NotesStore.File(notes: notes)).write(to: root.appending(path: "notes.json")) }
    private func stores(_ root: URL) -> (NotesStore, NotebookStore) { let b = NotebookStore(root: root); return (NotesStore(root: root, safe: TestSafe(), books: b), b) }
    private func note(_ title: String, _ folder: String, _ created: Double = 0) -> Note { Note(created: Date(timeIntervalSinceReferenceDate: created), folder: folder, text: NoteText(title: title)) }

    func testFoldersMoveIntoNotebooksOnce() throws {
        let root = try folder(), a = note("A", "Работа/2027", 5), b = note("B", "работа/2027", 7), c = note("C", ""), d = note("D", "Дом")
        try write([a, b, c, d], to: root)
        var (s, books) = stores(root)
        let mine = books.create("Дом", isLife: false).id
        s.shelve()
        XCTAssertEqual(Set(books.notebooks.map(\.name)), ["Дом", "Работа / 2027"])
        XCTAssertEqual(books[mine]?.notes?.map(\.note), [d.id], "into the one that is there")
        let work = try XCTUnwrap(books.holding(note: a.id).first)
        XCTAssertEqual(work.id, Notebook.id(path: "РАБОТА/2027")); XCTAssertEqual(Set(work.notes?.map(\.note) ?? []), [a.id, b.id])
        XCTAssertTrue(books.holding(note: c.id).isEmpty)
        XCTAssertEqual(s[a.id]?.folder, "Работа/2027", "the document stays where others look for it")
        // What the user does with the notebooks afterwards stays, also after a restart.
        books.take(note: a.id, from: work.id)
        books.rename(mine, to: "Дача")
        (s, books) = stores(root)
        s.shelve()
        XCTAssertTrue(books.holding(note: a.id).isEmpty)
        XCTAssertEqual(books.notebooks.count, 2)
        books.delete(work.id)
        s.shelve()
        XCTAssertEqual(books.notebooks.map(\.name), ["Дача"])
        XCTAssertEqual(s.notes.count, 4)
    }

    func testTheIdOfAPathIsTheSameEverywhere() {
        // Web/tests/api.test.js has the same two.
        XCTAssertEqual(Notebook.id(path: "Work").uuidString.lowercased(), "c3a68c8d-3a4b-8483-0033-cb22166299a2")
        XCTAssertEqual(Notebook.id(path: "Работа/Йога").uuidString.lowercased(), "2c4143eb-ca89-b133-ce02-67e35ba6249e")
        XCTAssertEqual(Notebook.id(path: "Работа/Йога".decomposedStringWithCanonicalMapping), Notebook.id(path: "работа/йога"))
    }

    func testAnOlderMurmeowDoesNotPutANoteBack() throws {
        let root = try folder(), was = note("A", "Work")
        try write([was], to: root)
        let (s, books) = stores(root)
        s.shelve()
        books.take(note: was.id, from: Notebook.id(path: "Work"))
        // It knows nothing of `shelved` and has changed the text.
        var old = was
        old.text?.body = "more"
        XCTAssertEqual(NotesStore.merged(s[was.id], s[was.id]!, old, mineIsLater: false).note.shelved, "Work")
        let shelf = try XCTUnwrap(s.shelves.first { $0.name == AppModel.noteShelf })
        shelf.put(was.id.uuidString, try JSONEncoder().encode(old))
        s.shelve()
        XCTAssertEqual(s.text(was.id)?.body, "more")
        XCTAssertTrue(books.holding(note: was.id).isEmpty)
    }

    func testADocumentThatMovedChangesItsNotebook() throws {
        let root = try folder()
        var n = note("A", "Home")
        n.shelved = "Work"
        try write([n], to: root)
        let (s, books) = stores(root), extra = books.create("Extra", isLife: false).id
        XCTAssertTrue(books.put(notes: [n.id], at: "Work", created: .now))
        books.put(note: n.id, into: extra)
        s.shelve()
        XCTAssertEqual(Set(books.holding(note: n.id).map(\.name)), ["Home", "Extra"])
        XCTAssertEqual(s[n.id]?.shelved, "Home")
    }

    func testANoteWrittenInANotebookLiesUnderItsName() throws {
        let root = try folder(), (s, books) = stores(root), b = books.create("Дом / Ремонт", isLife: false).id
        let id = s.create(NoteText(title: "Обои"), in: b)
        XCTAssertEqual(books.holding(note: id).map(\.id), [b]); XCTAssertEqual(s[id]?.folder, "Дом/Ремонт")
        books.take(note: id, from: b)
        s.shelve()
        XCTAssertTrue(books.holding(note: id).isEmpty)
        XCTAssertEqual(NeonPlace.name("Обои", "Дом/Ремонт", ".md"), "Дом/Ремонт/Обои.md")
    }

    func testTwoDevicesMakeOneNotebook() async throws {
        let f = try folder(), x = note("X", "Work"), y = note("Y", "Work")
        func device(_ n: Note) throws -> (SyncTests.Device, NotesStore, NotebookStore) {
            let d = try SyncTests.Device { _ in FolderPlace(f) }
            try write([n], to: d.root)
            let books = NotebookStore(root: d.root, sync: d.sync), s = NotesStore(root: d.root, safe: TestSafe(), sync: d.sync, books: books)
            d.sync.shelves = [SyncShelf(AppModel.notebookShelf, all: { Dictionary(uniqueKeysWithValues: books.notebooks.map { ($0.id.uuidString, $0) }) }, merge: { Notebook.merged($0, $1, $2, mineIsLater: $3) },
                                        put: { k, n in if let n { books.adopt(n) } else if let id = UUID(uuidString: k) { books.drop(id) } })] + s.shelves
            return (d, s, books)
        }
        let a = try device(x), b = try device(y)
        a.1.shelve(); b.1.shelve()
        for d in [a, b, a, b] { await d.0.run(); XCTAssertNil(d.0.sync.error); d.1.shelve() }
        for d in [a, b] {
            XCTAssertEqual(d.2.notebooks.map(\.name), ["Work"])
            XCTAssertEqual(Set(d.2.notebooks[0].notes?.map(\.note) ?? []), [x.id, y.id])
        }
        XCTAssertEqual(a.2.notebooks, b.2.notebooks)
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

    /// Against `/sql` over a scratch Postgres with Pumice's tables: TEST_RUNNER_MURMEOW_NEON=http://localhost:8198/sql
    private func neon() throws -> NeonPlace.Account {
        guard let u = ProcessInfo.processInfo.environment["MURMEOW_NEON"].flatMap(URL.init(string:)) else { throw XCTSkip("no database") }
        return .init(connection: "postgresql://user:scratch@localhost/test", endpoint: u)
    }

    func testNeonTakesTheWordsOfRecordings() async throws {
        let n = try neon(), p = NeonPlace(n), context = try SyncTests.Device(try folder()), r = try context.add("Смета")
        r.transcript = Transcript(engineName: "", modelID: "", language: "ru", segments: [.init(start: 0, end: 2, text: "Привет", speaker: "Аня"), .init(start: 65, end: 70, text: "Да, договорились", speaker: "Оля")])
        r.analysis = RecordingAnalysis(title: "Смета", tldr: "Коротко о смете", summary: ["Раз", "Два"], sentiment: .init(score: 0, label: "", emotions: []), importance: 5, people: [], keyMoments: [.init(time: 65, text: "Договорились")], actionItems: ["Купить краску"], tags: ["дом"], perspectives: [], modelName: "", language: "ru")
        r.promises = [.init(mine: true, person: "Аня", text: "позвонить", due: .now, quote: "")]
        let all = await RecordingText.all([SyncRecord(r)]), before = try await NeonPlace.revision(n)
        _ = try await p.open()
        try await p.put(texts: all)
        try await p.put(texts: all)
        let there = try await p.texts(), after = try await NeonPlace.revision(n)
        XCTAssertTrue(there.contains(r.id.uuidString))
        XCTAssertNotEqual(before, after, "the browser hears of it")
        if ProcessInfo.processInfo.environment["MURMEOW_KEEP"] == nil {
            try await p.erase(texts: [r.id.uuidString])
            let left = try await p.texts(), last = try await NeonPlace.revision(n)
            XCTAssertFalse(left.contains(r.id.uuidString))
            XCTAssertNotEqual(after, last)
        }
        await p.close()
    }

    func testNeon() async throws {
        let n = try neon()
        try await travels(try Device { _ in NeonPlace(n) }, try Device { _ in NeonPlace(n) })
        let wrong = try Device { _ in NeonPlace(.init(connection: "postgresql://user:wrong@localhost/test", endpoint: n.endpoint)) }
        await wrong.sync.run()
        XCTAssertEqual(wrong.sync.sync.error, NeonPlace.Failure.key.errorDescription)
    }

    func testPumicesDocumentsAreNotes() async throws {
        let n = try neon(), mark = UUID().uuidString.lowercased()
        func sql(_ q: String, _ p: String?...) async throws -> NeonPlace.Rows { var x = NeonPlace.Query(q); x.params = p; return try await NeonPlace.run(.shared, n, [x])[0] }
        func doc(_ id: String) async throws -> String? { try await sql("SELECT content FROM public.documents WHERE id = $1", id).first?[0] }
        func edit(_ id: String, _ text: String) async throws { _ = try await sql("UPDATE public.documents SET content = $2, updated_at = now() WHERE id = $1", id, text) }
        func make(_ id: String, _ text: String, _ mode: String = "private_plain") async throws { _ = try await sql("INSERT INTO public.documents (id, content, share_mode, is_public) VALUES ($1, $2, $3, $3 = 'public')", id, text, mode) }
        let png = try Self.drawing(), dir = "T \(mark)"
        _ = try await sql("INSERT INTO public.images (id, mime, data) VALUES ($1, 'image/png', decode($2, 'base64'))", "\(mark)_a.png", png.base64EncodedString())
        try await make("\(dir)/Plan.md", "one\n\n![](/api/img?id=\(mark)_a.png)")
        try await make("\(dir)/open.md", "for all", "public")
        try await make("\(dir)/sealed.md", "pumice:enc:v1:xyz", "private")
        try await make("\(dir)/draw.excalidraw", "{}")
        let a = try Device { _ in NeonPlace(n) }, b = try Device { _ in NeonPlace(n) }
        func find(_ d: Device, _ title: String) -> Note? { d.store.notes.first { $0.folder == dir && d.store.title($0.id) == title } }
        _ = try await a.store.setUp()
        await a.run(); await b.run()
        XCTAssertEqual(a.store.notes.filter { $0.folder == dir }.map { a.store.title($0.id) }.sorted(), ["Plan", "open"])
        let plan = try XCTUnwrap(find(a, "Plan")).id, open = try XCTUnwrap(find(a, "open")).id
        XCTAssertEqual(find(b, "Plan")?.id, plan)
        let p = try XCTUnwrap(a.store[plan]?.pictures?.first)
        XCTAssertTrue(NoteImage.isJPEG(try XCTUnwrap(a.store.source(p, in: plan).load())))
        // Nothing left to say.
        let still = try await NeonPlace.revision(n)
        await a.run(); await b.run()
        let after = try await NeonPlace.revision(n)
        XCTAssertEqual(still, after)

        // Edited here: the document follows, its picture keeps the name, and its history has the old words.
        a.store.write(plan) { $0.body = $0.body.replacingOccurrences(of: "one", with: "two") }
        a.store.write(open) { $0.title = "Another name"; $0.body = "for all, still" }
        await a.run()
        let two = try await doc("\(dir)/Plan.md"), past = try await sql("SELECT content FROM public.document_versions WHERE doc_id = $1", "\(dir)/Plan.md")
        XCTAssertEqual(two, "two\n\n![](/api/img?id=\(mark)_a.png)")
        XCTAssertEqual(past.count, 1)
        let shared = try await doc("\(dir)/open.md")
        XCTAssertEqual(shared, "for all, still", "its address must go on working")
        // Edited there.
        try await edit("\(dir)/Plan.md", "three")
        await b.run(); await a.run()
        XCTAssertEqual([a.store.text(plan)?.body, b.store.text(plan)?.body], ["three", "three"])
        // Both at once: nobody's words are lost.
        a.store.write(plan) { $0.body = "mine" }
        try await edit("\(dir)/Plan.md", "theirs")
        await a.run(); await a.run(); await b.run()
        let both = try await sql("SELECT content FROM public.documents WHERE id LIKE $1", "\(dir)/Plan%").map { $0[0] ?? "" }.sorted()
        XCTAssertEqual(both, ["mine", "theirs"])
        XCTAssertEqual(b.store.notes.filter { $0.folder == dir }.count, 3)
        // Renamed on either side.
        a.store.write(plan) { $0.title = "Trip/2026" }
        await a.run()
        let kept = try await sql("SELECT d.id FROM public.documents d JOIN murmeow.documents m ON m.doc = d.id WHERE m.note = $1::uuid", plan.uuidString)
        XCTAssertEqual(kept.first?[0], "\(dir)/Trip-2026.md")
        _ = try await sql("UPDATE public.documents SET id = $2 WHERE id = $1", "\(dir)/Trip-2026.md", "\(dir)/deep/Trip.md")
        await a.run()
        XCTAssertEqual(a.store.title(plan), "Trip"); XCTAssertEqual(a.store[plan]?.folder, "\(dir)/deep")

        // Made here: only what is open.
        let new = a.store.create(NoteText(title: "New", body: "x"), folder: dir), twin = a.store.create(NoteText(title: "New", body: "y"), folder: dir)
        let image = try jpeg(), q = try a.store.add(picture: image, to: new)
        a.store.write(new) { $0.body += "\n" + NoteMarks.mark(q) }
        _ = try a.store.createLocked(NoteText(title: "Secret \(mark)", body: "zzz"))
        await a.run()
        let news = try await sql("SELECT id FROM public.documents WHERE id LIKE $1 ORDER BY id", "\(dir)/New%").map { $0[0] ?? "" }
        XCTAssertEqual(news, ["\(dir)/New 2.md", "\(dir)/New.md"])
        let shown = try await sql("SELECT mime FROM public.images WHERE id = $1", "murmeow_\(q.uuidString.lowercased()).jpg")
        XCTAssertEqual(shown.first?[0], "image/jpeg")
        let secret = try await sql("SELECT 1 FROM public.documents WHERE id LIKE $1 OR content LIKE '%zzz%'", "%Secret \(mark)%")
        XCTAssertTrue(secret.isEmpty)
        // While it is still being typed, under a name that changes.
        let typed = a.store.create(.init(), folder: dir)
        a.store.startEditing(typed)
        a.store.write(typed) { $0.title = "Ty" }
        await a.run()
        a.store.write(typed) { $0 = NoteText(title: "Typed", body: "t") }
        await a.run()
        let half = try await doc("\(dir)/Ty.md"), whole = try await doc("\(dir)/Typed.md")
        XCTAssertNil(half); XCTAssertEqual(whole, "t")
        a.store.endEditing(typed)
        // Locked: neither the document nor its history stays.
        a.store.write(new) { $0.body += " y" }
        await a.run()
        try a.store.hide(new)
        await a.run()
        let name = try await sql("SELECT id FROM public.documents WHERE content LIKE 'x%' AND id LIKE $1", "\(dir)/%"), trace = try await sql("SELECT 1 FROM public.document_versions WHERE doc_id LIKE $1", "\(dir)/New%")
        XCTAssertTrue(name.isEmpty); XCTAssertTrue(trace.isEmpty)

        // Deleted on either side. What Pumice has sealed was never touched.
        a.store.delete(twin)
        _ = try await sql("DELETE FROM public.documents WHERE id = $1", "\(dir)/deep/Trip.md")
        await a.run(); await b.run()
        XCTAssertNil(a.store[plan]); XCTAssertNil(b.store[plan]); XCTAssertNil(b.store[twin])
        // An emptied table empties nothing here.
        for i in 0..<7 { a.store.create(NoteText(title: "many \(i)", body: "\(i)"), folder: dir) }
        await a.run()
        let before = a.store.notes.count, sealed = try await doc("\(dir)/sealed.md")
        XCTAssertEqual(sealed, "pumice:enc:v1:xyz")
        _ = try await sql("DELETE FROM public.documents WHERE id LIKE $1", "\(dir)/%")
        await a.run()
        XCTAssertEqual(a.store.notes.count, before)
    }

    func testNeonsAddress() throws {
        let a = try NeonPlace.Account("DATABASE_URL=\"postgresql://me:pw@ep-x-1-pooler.eu-central-1.aws.neon.tech/neondb?sslmode=require\"")
        XCTAssertEqual(a.endpoint.absoluteString, "https://api.eu-central-1.aws.neon.tech/sql")
        XCTAssertEqual([a.name, a.connection], ["neondb", "postgresql://me:pw@ep-x-1-pooler.eu-central-1.aws.neon.tech/neondb?sslmode=require"])
        // Nobody else gets the password.
        for s in ["", "https://neon.tech", "postgres://me:pw@db.example.com/x", "postgres://me:pw@x.y.neon.tech.evil.com/x", "postgres://me@ep.eu.aws.neon.tech/x", "postgres://me:pw@ep.eu.aws.neon.tech"] { XCTAssertThrowsError(try NeonPlace.Account(s), s) }
        XCTAssertLessThanOrEqual(NeonPlace.name(String(repeating: "ё", count: 200), "a/../b", ".md").utf16.count, 128)
        XCTAssertEqual(NeonPlace.name("", " Work / Plans ", ".md"), "Work/Plans/Untitled.md")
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

    /// A locks a note while B, which has no key, goes on writing it.
    func testALockAndAnEditLeaveNothingOpen() async throws {
        // Words, not digits: those turn up by chance in ids and prints.
        let f = try folder(), a = try Device(f), b = try Device(f), image = try jpeg()
        let code = try await a.store.setUp()
        let id = a.store.create(NoteText(title: "Card", body: "quince"), folder: "Bank")
        await a.run(); await b.run()
        let day = b.sync.root.appending(path: "Backups/2026-12-26")
        b.store.flush()
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: b.sync.root.appending(path: "notes.json"), to: day.appending(path: "notes.json"))
        try a.store.hide(id)
        let p = try b.store.add(picture: image, to: id)
        b.store.write(id) { $0.body = "quince pin walrus\n" + NoteMarks.mark(p) }
        await a.run(); await b.run(); await b.run(); await a.run()
        XCTAssertFalse(words(f).contains("walrus")); XCTAssertFalse(words(f).contains("quince"))
        XCTAssertFalse(words(day).contains("quince"))
        XCTAssertEqual(b.store.waiting.count, 1)
        XCTAssertEqual(b.store.plain.count, 0); XCTAssertTrue(b.store.find("walrus").isEmpty)
        XCTAssertNil(b.store.text(b.store.waiting[0].id))
        XCTAssertEqual(a.store.notes.count, 1)
        try await b.store.recover(code)
        XCTAssertEqual(b.store.waiting.count, 0)
        XCTAssertFalse(words(b.sync.root).contains("walrus"))
        await b.run(); await a.run()
        XCTAssertFalse(words(f).contains("walrus"))
        XCTAssertEqual(a.store.locked.count, 2)
        XCTAssertEqual(a.titles, ["Card", loc("\("Card") (другая версия)")])
        let other = try XCTUnwrap(a.store.locked.first { $0.id != id })
        XCTAssertEqual(a.store.source(try XCTUnwrap(other.pictures?.first), in: other.id).load(), image)
        // The other way round: the edit is there first, and the one who locks merges with the vault open.
        let two = a.store.create(NoteText(title: "Door", body: "1"))
        await a.run(); await b.run()
        b.store.write(two) { $0.body = "code zephyr" }
        await b.run()
        try a.store.hide(two)
        await a.run(); await a.run(); await b.run()
        XCTAssertFalse(words(f).contains("zephyr")); XCTAssertFalse(words(a.sync.root).contains("zephyr"))
        XCTAssertEqual(b.store.locked.count, 4)
        XCTAssertEqual(b.titles, a.titles)
    }

    func testANewCodeMakesANewKey() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let first = try await a.store.setUp(), id = try a.store.createLocked(NoteText(title: "x", body: "old words"))
        let late = try a.store.createLocked(NoteText(title: "y", body: "1"))
        await a.run(); await b.run()
        try await b.store.recover(first)
        let old = a.store.vaults[0], sealed = try XCTUnwrap(a.store[id]?.sealed)
        a.store.flush()
        let day = a.sync.root.appending(path: "Backups/2026-12-26")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: a.sync.root.appending(path: "notes.json"), to: day.appending(path: "notes.json"))

        let second = try a.store.newCode()
        a.store.write(id) { $0.body = "new words" }
        XCTAssertEqual(a.store.vaults.count, 1)
        let key = try NoteVault.unwrap(old, code: first)
        XCTAssertNoThrow(try NoteVault.open(sealed, note: id, vault: old.id, key: key), "what was copied before cannot be taken back")
        a.store.flush()
        let now = try XCTUnwrap(a.store[id]?.sealed)
        XCTAssertThrowsError(try NoteVault.open(now, note: id, vault: old.id, key: key))
        XCTAssertThrowsError(try NoteVault.unwrap(a.store.vaults[0], code: first))
        // The daily copy opens with the new key.
        let copy = try JSONDecoder().decode(NotesStore.File.self, from: Data(contentsOf: day.appending(path: "notes.json")))
        XCTAssertEqual(copy.vaults?.map(\.id), a.store.vaults.map(\.id))
        XCTAssertEqual(Set(copy.notes.map(\.vault)), [a.store.vaults[0].id])

        // B is open and has written something under the old key.
        b.store.write(late) { $0.body = "from b" }
        await a.run(); await b.run(); await a.run()
        let header = try Data(contentsOf: f.appending(path: "Murmeow/Note locks/\(old.id.uuidString).json"))
        XCTAssertNil(try JSONDecoder().decode(SyncShelf.Paper.self, from: header).value, "the old header is gone from there")
        b.store.lock()
        await fails(.needsCode) { try await b.store.open() }
        await fails(.wrongCode) { try await b.store.recover(first) }
        try await b.store.recover(second)
        XCTAssertEqual(b.store.text(id)?.body, "new words")
        await b.run(); await a.run(); await b.run()
        XCTAssertEqual(a.store.vaults, b.store.vaults)
        XCTAssertEqual(a.store.vaults.count, 1)
        XCTAssertTrue(a.store.notes.contains { a.store.text($0.id)?.body == "from b" })
        a.store.lock()
        try await a.store.open()
        XCTAssertEqual(a.store.text(id)?.body, "new words")
        XCTAssertEqual(a.store.foreign, [])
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

    func testANoteBeingTypedGoesOut() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let id = a.store.create()
        a.store.startEditing(id)
        a.store.write(id) { $0 = NoteText(title: "New", body: "1") }
        await a.run(); await b.run()
        XCTAssertEqual(b.store.text(id)?.body, "1")
        a.store.write(id) { $0.body = "1 2" }
        await a.run(); await b.run()
        XCTAssertEqual(b.store.text(id)?.body, "1 2")
        // Both at once: it waits for the end, and then nothing is lost and nothing is there twice.
        b.store.write(id) { $0.body = "b" }
        await b.run()
        a.store.write(id) { $0.body = "a" }
        await a.run(); await a.run()
        XCTAssertEqual(a.store.text(id)?.body, "a"); XCTAssertEqual(a.store.notes.count, 1)
        a.store.endEditing(id)
        await a.run()
        XCTAssertEqual(Set(a.store.notes.compactMap { $0.text?.body }), ["a", "b"])
        // The other version is a note of its own from here on, and goes with the next pass.
        await a.run(); await b.run()
        XCTAssertEqual(Set(b.store.notes.compactMap { $0.text?.body }), ["a", "b"]); XCTAssertEqual(b.store.notes.count, 2)
    }

    /// Two places are synced with, and what comes by one of them is behind what came by the other.
    func testAnOlderTextIsNoRival() async throws {
        let p = try folder(), q = try folder(), a = try Device(p), b = try Device(p)
        func second(_ d: Device) -> @MainActor () async -> Void {
            let s = FolderSync(root: d.sync.root, .server)
            s.place = { FolderPlace(q) }
            s.shelves = d.store.shelves
            return { await s.run(d.sync.context) { _ in }; XCTAssertNil(s.error) }
        }
        let a2 = second(a), b2 = second(b)
        for locked in [false, true] {
            if locked { _ = try await a.store.setUp(); await a.run(); await b.run() }
            let n = a.store.notes.count
            let id = locked ? try a.store.createLocked(NoteText(title: "x", body: "1")) : a.store.create(NoteText(title: "x", body: "1"))
            func says(_ d: Device) -> Data? { locked ? d.store[id]?.sealed : d.store[id]?.text.map { Data($0.body.utf8) } }
            await a.run(); await a2(); await b.run(); await b2()
            a.store.write(id) { $0.body = "second" }
            await a.run()
            a.store.write(id) { $0.body = "third" }
            await a2()
            await b.run(); await b2()
            XCTAssertEqual(says(b), says(a)); XCTAssertEqual(b.store.notes.count, n + 1)
            // The newer one first.
            a.store.write(id) { $0.body = "4th" }
            await a.run()
            a.store.write(id) { $0.body = "5th" }
            await a2()
            await b2(); await b.run()
            XCTAssertEqual(says(b), says(a)); XCTAssertEqual(b.store.notes.count, n + 1)
            await a.run(); await a2(); await b.run(); await b2(); await a.run(); await a2()
            XCTAssertEqual(says(b), says(a)); XCTAssertEqual(a.store.notes.count, n + 1)
            XCTAssertEqual(a.store.text(id)?.body, "5th")
        }
        // Really changed on both: both stay.
        let id = a.store.create(NoteText(title: "y", body: "0"))
        await a.run(); await b.run()
        let n = a.store.notes.count
        a.store.write(id) { $0.body = "from a" }; b.store.write(id) { $0.body = "by b" }
        await a.run(); await b.run(); await b.run(); await a.run(); await a2(); await b2(); await a2()
        for d in [a, b] {
            XCTAssertEqual(d.store.notes.count, n + 1)
            XCTAssertEqual(Set(d.store.notes.compactMap { $0.text?.body }).intersection(["from a", "by b"]), ["from a", "by b"])
        }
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

@MainActor
final class NotebookNotesTests: XCTestCase {
    func testMerging() {
        let x = UUID(), y = UUID(), z = UUID()
        var base = Notebook(name: "Trip"); base.notes = [.init(note: x)]
        var a = base, b = base, before = base
        a.notes = base.notes! + [.init(note: y)]
        b.notes = [.init(note: z)]
        XCTAssertEqual(Set(Notebook.merged(base, a, b, mineIsLater: true).notes!.map(\.note)), [y, z])
        // From a Murmeow that does not know of notes.
        before.notes = nil; before.name = "Journey"
        let m = Notebook.merged(base, a, before, mineIsLater: false)
        XCTAssertEqual(m.name, "Journey"); XCTAssertEqual(m.notes?.count, 2)
        XCTAssertNil(try JSONDecoder().decode(Notebook.self, from: Data(#"{"id":"\#(x)","name":"n","isLife":false,"created":1,"entries":[]}"#.utf8)).notes)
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

    func testMarkdownIsShownStyled() async throws {
        let editor = NoteEditor()
        var stored = "# Big\n- [ ] **go** ==now==\n\nplain", opened: MarkdownSyntax.Link?
        editor.opens = { opened = $0 }
        for secret in [false, true] {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: .titled, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: MarkdownEditor(text: stored, editor: editor, secret: secret, current: { stored }) { stored = $0 })
            w.contentView?.layoutSubtreeIfNeeded()
            let v = try XCTUnwrap(editor.view), text = v.string as NSString
            func font(_ s: String) -> NSFont { v.textStorage!.attribute(.font, at: text.range(of: s).location, effectiveRange: nil) as! NSFont }
            XCTAssertEqual(font("Big").pointSize > font("plain").pointSize, !secret)
            XCTAssertEqual(font("Big").fontDescriptor.symbolicTraits.contains(.bold), !secret)
            XCTAssertEqual(font("go").fontDescriptor.symbolicTraits.contains(.bold), !secret)
            if !secret {
                XCTAssertTrue(w.makeFirstResponder(v))
                v.setSelectedRange(NSRange(location: text.length, length: 0))
                editor.run { $0.ticked(at: text.range(of: "[ ]").location + 1) ?? $0 }
                XCTAssertTrue(stored.contains("- [x] **go**")); XCTAssertEqual(v.selectedRange().location, text.length)
                // Tab in a list, and what follows an opened block of code.
                v.setSelectedRange(NSRange(location: text.range(of: "- [").location + 8, length: 0))
                v.doCommand(by: #selector(NSResponder.insertTab(_:)))
                XCTAssertTrue(stored.contains("\n  - [x]"))
                v.doCommand(by: #selector(NSResponder.insertBacktab(_:)))
                XCTAssertTrue(stored.contains("\n- [x]"))
                v.setSelectedRange(NSRange(location: 0, length: 0))
                v.insertText("```\n", replacementRange: NSRange(location: NSNotFound, length: 0))
                let at = (v.string as NSString).range(of: "plain").location
                XCTAssertTrue((v.textStorage!.attribute(.font, at: at, effectiveRange: nil) as! NSFont).fontDescriptor.symbolicTraits.contains(.monoSpace))
                v.undoManager?.undo()
                try await Task.sleep(for: .milliseconds(50))
                XCTAssertEqual(stored, v.string)
            }
            w.close()
        }
        XCTAssertNil(opened)
        XCTAssertEqual(MarkdownSyntax.link(in: "see [[Work/Plan|the plan]]", at: 8), .note("Work/Plan|the plan"))
        XCTAssertEqual(MarkdownSyntax.link(in: "[a](https://b.c)", at: 1), .address("https://b.c"))
    }

    func testMarksStepBackAndAddressesFold() async throws {
        let editor = NoteEditor()
        var stored = "# Big\n\n**go** now [Ann](murmur://person/Ann)\n\n| a | b |\n|---|---|\n| long cell | c |\n"
        editor.offers = { ask in if case .command = ask { [NoteChoice(title: "one", symbol: "1") { _ in }, NoteChoice(title: "two", symbol: "2") { $0.run { $0.answered { $0.inserted("TWO") } } }] } else { [] } }
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: .titled, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        func show() { w.contentView = NSHostingView(rootView: MarkdownEditor(text: stored, editor: editor, secret: false, current: { stored }) { stored = $0 }); w.contentView?.layoutSubtreeIfNeeded() }
        show()
        let v = try XCTUnwrap(editor.view)
        func isSeen(_ s: String) -> Bool { (v.textStorage!.attribute(.font, at: (v.string as NSString).range(of: s).location, effectiveRange: nil) as! NSFont).pointSize > 1 }
        func color(_ s: String) -> NSColor? { v.textStorage!.attribute(.foregroundColor, at: (v.string as NSString).range(of: s).location, effectiveRange: nil) as? NSColor }
        func isFaded(_ s: String) -> Bool { v.layoutManager!.temporaryAttribute(.foregroundColor, atCharacterIndex: (v.string as NSString).range(of: s).location, effectiveRange: nil) as? NSColor == MarkdownStyle.faint }
        for s in ["# Big", "**go", "](murmur", "|---"] { XCTAssertFalse(isSeen(s), s) }
        XCTAssertEqual(color("now"), .labelColor)
        XCTAssertFalse(isFaded("Big"), "nobody writes: all of it is there to be read")
        let focus = UserDefaults.standard.string(forKey: NoteFocus.key)
        defer { UserDefaults.standard.set(focus, forKey: NoteFocus.key) }
        UserDefaults.standard.set(NoteFocus.paragraph.rawValue, forKey: NoteFocus.key)
        XCTAssertTrue(w.makeFirstResponder(v))
        v.setSelectedRange((v.string as NSString).range(of: "now"))
        XCTAssertFalse(isSeen("**go"), "chosen words do not run away"); XCTAssertTrue(isFaded("Big")); XCTAssertFalse(isFaded("now"))
        UserDefaults.standard.set(NoteFocus.off.rawValue, forKey: NoteFocus.key)
        editor.repaint?()
        XCTAssertFalse(isFaded("Big"))
        // Only the marks around the cursor come up, and the words beside them stay where they are.
        let text = v.string as NSString
        func place(_ s: String) -> CGRect { (v as! MarkdownTextView).place(of: text.range(of: s)) }
        v.setSelectedRange(NSRange(location: text.range(of: "go**").location + 1, length: 0))
        XCTAssertTrue(isSeen("**go")); XCTAssertFalse(isSeen("](murmur")); XCTAssertEqual(color("**go"), MarkdownStyle.faint)
        v.setSelectedRange(NSRange(location: text.range(of: "Ann]").location + 1, length: 0))
        XCTAssertFalse(isSeen("**go")); XCTAssertTrue(isSeen("](murmur"))
        let big = place("Big")
        v.setSelectedRange(NSRange(location: 4, length: 0))
        XCTAssertTrue(isSeen("# Big")); XCTAssertEqual(place("Big").minX, big.minX, accuracy: 0.6, "the mark hangs in the margin"); XCTAssertEqual(place("Big").minY, big.minY, accuracy: 0.6)
        UserDefaults.standard.set(NoteFocus.paragraph.rawValue, forKey: NoteFocus.key)
        v.setSelectedRange(NSRange(location: (v.string as NSString).range(of: "long").location, length: 0))
        XCTAssertTrue(isSeen("|---")); XCTAssertFalse(isSeen("](murmur")); XCTAssertTrue(isFaded("now")); XCTAssertFalse(isFaded("long"))
        XCTAssertEqual(stored, v.string)
        // The list for "/" is worked with the keys.
        v.setSelectedRange(NSRange(location: 6, length: 0))
        v.insertText("/", replacementRange: v.selectedRange())
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(editor.choices.count, 2)
        v.doCommand(by: #selector(NSResponder.moveDown(_:)))
        v.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertTrue(stored.hasPrefix("# Big\nTWO\n"))
        w.close()
        // A change from elsewhere moves the cursor along with its words.
        XCTAssertEqual(NoteEdit.following(NoteEdit("one two", NSRange(location: 7, length: 0)), "zero one two"), NoteEdit("zero one two", NSRange(location: 12, length: 0)))
        XCTAssertEqual(NoteEdit.following(NoteEdit("one two", NSRange(location: 1, length: 0)), "one two three"), NoteEdit("one two three", NSRange(location: 1, length: 0)))
        XCTAssertEqual(NoteBlock.headings("a\n# B\n```\n# c\n```\n## **D**").map(\.title), ["B", "D"])
    }

    func testMarksAreDrawnAndErasedAsOne() async throws {
        let editor = NoteEditor()
        var stored = "- [ ] one\n- two\n  - three\n> said\n"
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 400), styleMask: .titled, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: MarkdownEditor(text: stored, editor: editor, secret: false, current: { stored }) { stored = $0 })
        w.contentView?.layoutSubtreeIfNeeded()
        let v = try XCTUnwrap(editor.view as? MarkdownTextView), here = NSRange(location: NSNotFound, length: 0)
        XCTAssertTrue(w.makeFirstResponder(v))
        func has(_ k: NSAttributedString.Key, _ i: Int) -> Bool { v.textStorage!.attribute(k, at: i, effectiveRange: nil) != nil }
        XCTAssertTrue(has(.noteBox, 2)); XCTAssertTrue(has(.noteDot, 10)); XCTAssertTrue(has(.noteBar, 27))
        XCTAssertEqual(v.place(of: NSRange(location: 12, length: 1)).minX + 22, v.place(of: NSRange(location: 20, length: 1)).minX, accuracy: 0.6, "one step deeper")
        v.setSelectedRange(NSRange(location: 1, length: 0))
        XCTAssertEqual(v.selectedRange().location, 6)
        v.moveToEndOfLine(nil); v.moveToBeginningOfLine(nil)
        XCTAssertEqual(v.selectedRange().location, 6)
        v.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        XCTAssertEqual(stored, "one\n- two\n  - three\n> said\n")
        v.undoManager?.undo()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(stored, "- [ ] one\n- two\n  - three\n> said\n")
        v.setSelectedRange(NSRange(location: 6, length: 3))
        v.insertText("*", replacementRange: here); v.insertText("*", replacementRange: here)
        XCTAssertTrue(stored.hasPrefix("- [ ] **one**\n"), stored)
        v.setSelectedRange(NSRange(location: 13, length: 0))
        v.doCommand(by: #selector(NSResponder.insertLineBreak(_:)))
        XCTAssertTrue(stored.hasPrefix("- [ ] **one**\n\n- two"), stored)
        w.close()
    }

    /// A long note must not be slower to write in than a short one.
    func testTypingInALongNoteIsQuick() throws {
        let editor = NoteEditor()
        var stored = String(repeating: "## Day\nWords with **bold** ones, a [[link]] and `code`.\n- [ ] one\n- two\n\n> said\n\n", count: 1500)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 600), styleMask: .titled, backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = NSHostingView(rootView: MarkdownEditor(text: stored, editor: editor, secret: false, current: { stored }) { stored = $0 })
        w.contentView?.layoutSubtreeIfNeeded()
        let v = try XCTUnwrap(editor.view as? MarkdownTextView)
        XCTAssertTrue(w.makeFirstResponder(v))
        v.setSelectedRange((v.string as NSString).range(of: "Words"))
        v.insertText("W", replacementRange: NSRange(location: NSNotFound, length: 0))
        let start = Date()
        for _ in 0..<40 { v.insertText("a", replacementRange: NSRange(location: NSNotFound, length: 0)); w.displayIfNeeded() }
        let each = Date().timeIntervalSince(start) / 40
        print("TYPING", each)
        XCTAssertLessThan(each, 0.05)
        w.close()
    }

    func testPixelPicturesFitTheStrip() {
        for s in PixelShape.allCases { for p in s.fine { XCTAssertLessThanOrEqual(p.count, PixelScene.rows); XCTAssertEqual(Set(p.map(\.count)).count, 1, s.rawValue) } }
        for k in WorkKind.allCases { for c in [20, 66, 170] { XCTAssertEqual(PixelWork(kind: k, progress: 1).frame(columns: c, time: 2).count, c * PixelScene.rows) } }
        for m in SyncMark.allCases {
            XCTAssertEqual(Set(m.picture.map(\.count)), [12], m.rawValue); XCTAssertLessThanOrEqual(m.picture.count, 10)
            for c in [20, 66, 170] { XCTAssertEqual(PixelWork(kind: .sync, place: m).frame(columns: c, time: 2).count, c * PixelScene.rows) }
        }
        for t in stride(from: 0.0, to: 90, by: 0.7) { XCTAssertTrue(PixelScene().frame(columns: 66, time: t).allSatisfy { (0...1).contains($0) }); _ = PixelScene().cat(columns: 66, time: t) }
    }

    /// For a look: TEST_RUNNER_MURMEOW_SHOTS=<folder>
    func testPagesAreDrawn() async throws {
        let store = NotesStore.shared, picture = try XCTUnwrap(NoteImage.jpeg(NoteSyncTests.drawing()))
        let id = store.create(NoteText(title: "Trip plan", body: "# Spring\nTwo weeks with **Ann**, *perhaps* three. The ==dates== are in `plan.md` and on [the site](https://example.com/a/long/address), which has all that one has to know before one goes.\n\n## Before\n- [x] tickets\n- [ ] hotel, see [[Budget]]\n- one\n  - under it, with so many words that they take a second line and one can see where that begins\n1. first\n2. second\n\n> [!TIP] Cheap\n> go in **May** #travel\n\n| What | How much |\n|---|---|\n| Plane | 200 |\n| Hotel | 450 |\n\n```sh\nls -la\n```\n---\n### After"))
        let p = try store.add(picture: picture, to: id)
        store.write(id) { $0.body += "\n\n" + NoteMarks.mark(p) }
        for editing in [false, true] {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 1100), styleMask: .titled, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            let v = NSHostingView(rootView: NavigationStack { NoteView(ref: NoteRef(id: id, editing: editing)) })
            w.contentView = v
            v.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(600))
            // Where a cursor brings the marks up.
            func texts(_ v: NSView) -> [MarkdownTextView] { (v as? MarkdownTextView).map { [$0] } ?? v.subviews.flatMap(texts) }
            if editing, let t = texts(v).first { w.makeFirstResponder(t); t.setSelectedRange(NSRange(location: (t.string as NSString).range(of: "Ann").location, length: 0)); try await Task.sleep(for: .milliseconds(200)) }
            let b = try XCTUnwrap(v.bitmapImageRepForCachingDisplay(in: v.bounds))
            v.cacheDisplay(in: v.bounds, to: b)
            if let to = ProcessInfo.processInfo.environment["MURMEOW_SHOTS"] { try b.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: to).appending(path: "note-\(editing).png")) }
            w.close()
        }
        store.delete(id)
    }
}
#endif

@MainActor
final class FeedTests: XCTestCase {
    func testTheFeedPutsRecordingsAndNotesInOneOrder() {
        func note(_ day: Double, pinned: Bool = false, folder: String = "") -> Note {
            var n = Note()
            n.modified = Date(timeIntervalSince1970: day * 86400); n.pinned = pinned; n.folder = folder
            return n
        }
        func recording(_ day: Double) -> Recording { Recording(title: "r", createdAt: Date(timeIntervalSince1970: day * 86400), duration: 1, source: .recorded) }
        let old = note(1, pinned: true), filed = note(3, folder: "Дом"), new = note(5), r4 = recording(4), r2 = recording(2)
        func ids(_ s: FeedSection) -> [UUID] { FeedItem.list(s, recordings: [r4, r2], notes: [old, new, filed]).map(\.id) }
        XCTAssertEqual(ids(.all), [new.id, r4.id, filed.id, r2.id, old.id])
        XCTAssertEqual(ids(.recordings), [r4.id, r2.id])
        XCTAssertEqual(ids(.notes), [old.id, new.id, filed.id])
        XCTAssertEqual(ids(.locked), [])
    }
}

/// Notebooks in notebooks.
@MainActor
final class NestingTests: XCTestCase {
    func testANotebookHoldsNotebooksRecordingsAndNotes() throws {
        let root = try folder(), r1 = UUID(), r2 = UUID(), n1 = UUID(), n2 = UUID()
        var books = NotebookStore(root: root)
        let home = books.create("Дом", isLife: false).id, garden = books.create("Сад", isLife: false, in: home).id, beds = books.create("Грядки", isLife: false, in: garden).id
        books.put(r1, into: home); books.put(note: n1, into: home); books.put(r1, into: garden); books.put(r2, into: beds); books.put(note: n2, into: beds)
        books = NotebookStore(root: root)
        XCTAssertEqual(books.children(of: nil).map(\.id), [home]); XCTAssertEqual(books.children(of: home).map(\.id), [garden])
        XCTAssertEqual(books.labelled.map(\.name), ["Дом", "Дом / Сад", "Дом / Сад / Грядки"])
        let whole = books.whole(books[home]!)
        XCTAssertEqual(whole.entries.map(\.recording), [r1, r2], "once, even if it lies in two"); XCTAssertEqual(whole.notes?.map(\.note), [n1, n2])
        XCTAssertEqual(books[home]?.entries.count, 1)
        XCTAssertEqual(books.at("дом/сад")?.id, garden)
    }

    func testMovingAndDeleting() throws {
        let books = NotebookStore(root: try folder()), a = books.create("A", isLife: false).id, b = books.create("B", isLife: false, in: a).id, c = books.create("C", isLife: false, in: b).id
        XCTAssertFalse(books.canMove(a, into: c)); books.move(a, into: c)
        XCTAssertNil(books.parent(of: a), "not into what lies in it")
        books.delete(b)
        XCTAssertEqual(books.parent(of: c)?.id, a, "one level up")
        books.move(c, into: nil)
        XCTAssertNil(books.parent(of: c)); XCTAssertEqual(books[c]?.parent, c)
        books.move(c, into: a); books.delete(a)
        XCTAssertEqual(books.children(of: nil).map(\.id), [c])
    }

    func testNamesWithASlashNestByThemselves() throws {
        let root = try folder(), books = NotebookStore(root: root)
        let deep = Notebook(path: "aurora/kb/old", created: .now), kb = Notebook(path: "aurora/kb", created: .now), top = Notebook(path: "aurora", created: .now)
        books.adopt(deep); books.adopt(kb)
        XCTAssertEqual(books.labelled.count, 2)
        books.adopt(top)
        XCTAssertEqual(books.labelled.map(\.name), ["aurora", "aurora / kb", "aurora / kb / old"])
        // Renamed and moved, it is still the one of its path.
        let story = books.create("Аврора", isLife: false).id
        books.rename(top.id, to: "Разработка"); books.move(top.id, into: story); books.rename(kb.id, to: "База знаний")
        XCTAssertEqual(books.at("aurora/kb")?.id, kb.id); XCTAssertEqual(books.label(kb.id), "Аврора / Разработка / База знаний")
        let late = Notebook(path: "aurora/kb/new", created: .now)
        books.adopt(late)
        XCTAssertEqual(books.parent(of: late.id)?.id, kb.id)
        books.move(late.id, into: nil); books.rename(late.id, to: "Аврора / X")
        XCTAssertNil(NotebookStore(root: root).parent(of: late.id), "the user said where it lies")
    }

    func testARingLiesOnTheShelf() {
        var a = Notebook(name: "A"), b = Notebook(name: "B"), c = Notebook(name: "C"), d = Notebook(name: "D")
        a.parent = b.id; b.parent = a.id; c.parent = a.id; d.parent = UUID()
        XCTAssertEqual(Notebook.places([a, b, c, d]), [c.id: a.id])
    }

    func testAnOlderMurmeowDoesNotTakeItOut() {
        let up = UUID(), other = UUID()
        var mine = Notebook(name: "A"); mine.parent = up
        var old = mine; old.parent = nil; old.name = "B"
        let n = Notebook.merged(mine, mine, old, mineIsLater: false)
        XCTAssertEqual(n.parent, up); XCTAssertEqual(n.name, "B")
        var moved = mine; moved.parent = other
        XCTAssertEqual(Notebook.merged(mine, mine, moved, mineIsLater: true).parent, other)
        XCTAssertEqual(Notebook.merged(mine, old, mine, mineIsLater: true).parent, up)
    }
}
