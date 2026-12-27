import AVFoundation
import SwiftData
import XCTest
@testable import Murmur

private func folder() throws -> URL {
    let u = FileManager.default.temporaryDirectory.appending(path: "murmur-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
    return u
}

@MainActor
final class StorageTests: XCTestCase {
    func testTestsNeverSeeTheRealLibrary() {
        XCTAssertTrue(FileStore.isTesting)
        XCTAssertFalse(FileStore.root.path.contains("Application Support"))
    }

    func testDamagedFileIsKeptAndReplacedFromTheCopy() throws {
        let root = try folder(), day = root.appending(path: "Backups/2026-12-24")
        try FileManager.default.createDirectory(at: day, withIntermediateDirectories: true)
        try Data("[1,2]".utf8).write(to: day.appending(path: "a.json"))
        try Data("[1,2,".utf8).write(to: root.appending(path: "a.json"))
        let f = JSONFile<[Int]>("a.json", in: root)
        XCTAssertEqual(f.load(), [1, 2])
        XCTAssertTrue(f.save([3]))
        let aside = try FileManager.default.contentsOfDirectory(atPath: root.path).filter { $0.contains("damaged") }
        XCTAssertEqual(aside.count, 1)
        XCTAssertEqual(try String(contentsOf: root.appending(path: aside[0]), encoding: .utf8), "[1,2,")
    }

    private func library(_ root: URL, _ titles: [String]) throws -> ModelContainer {
        let schema = Schema([Recording.self])
        let c = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, url: root.appending(path: Backups.library)))
        for t in titles { c.mainContext.insert(Recording(title: t, duration: 1, source: .recorded)) }
        try c.mainContext.save()
        return c
    }

    func testBackupAndRestore() throws {
        let root = try folder()
        do {
            let c = try library(root, ["one", "two"])
            try Backups.make(in: root)
            _ = c
        }
        let copy = try XCTUnwrap(Backups.newest(in: root))
        XCTAssertEqual(Backups.recordings(in: copy.appending(path: Backups.library)), 2)
        for s in ["-wal", "-shm"] { try? FileManager.default.removeItem(at: root.appending(path: Backups.library + s)) }
        try Data("not a database at all, only some words".utf8).write(to: root.appending(path: Backups.library))
        XCTAssertFalse(Backups.isSound(root.appending(path: Backups.library)))
        XCTAssertThrowsError(try library(root, []).mainContext.fetchCount(FetchDescriptor<Recording>()), "opening it says so, as in AppModel")
        try Backups.restore(from: copy, in: root)
        let back = try library(root, [])
        XCTAssertEqual(try back.mainContext.fetchCount(FetchDescriptor<Recording>()), 2)
        // The broken one is still there.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.appending(path: "Damaged").path).count, 1)
    }

    func testFiveCopiesAreKeptAndAnEmptyLibraryDoesNotReplaceThem() throws {
        let root = try folder()
        let c = try library(root, ["one"])
        for d in 0..<7 { try Backups.make(in: root, now: Date(timeIntervalSince1970: 1_780_000_000 + Double(d) * 86_400)) }
        let days = Backups.days(in: root.appending(path: Backups.folder))
        XCTAssertEqual(days.count, 5)
        try c.mainContext.delete(model: Recording.self)
        try c.mainContext.save()
        try Backups.make(in: root, now: Date(timeIntervalSince1970: 1_780_000_000 + 20 * 86_400))
        XCTAssertEqual(Backups.days(in: root.appending(path: Backups.folder)), days)
    }

    func testUnfinishedRecordingIsFoundAndPacked() async throws {
        let d = Draft(language: "en", duration: 3)
        let url = Draft.audio(d.id)
        do {
            let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1])
            let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 48_000 * 4))
            b.frameLength = b.frameCapacity
            for i in 0..<Int(b.frameLength) { b.floatChannelData![0][i] = sin(Float(i) * 0.05) * 0.4 }
            try f.write(from: b)
        }
        // Cut off in the middle, as after a crash.
        let whole = try Data(contentsOf: url)
        try whole.prefix(whole.count * 3 / 4).write(to: url)
        XCTAssertTrue(Draft.all().contains { $0.id == d.id }, "found even without its description")
        let to = try folder().appending(path: "audio.m4a")
        let length = try await Draft.pack(url, to: to)
        XCTAssertEqual(length, 3, accuracy: 0.5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "the original stays until the library has it")
        d.delete()
    }

    func testPendingJobsSurviveTheDisk() throws {
        let p = try XCTUnwrap(ProcessingCenter.Pending(ticket: UUID(), id: UUID(), .transcribe(modelID: "x", language: .ru)))
        let back = try JSONDecoder().decode(ProcessingCenter.Pending.self, from: JSONEncoder().encode(p))
        XCTAssertEqual(back.job, .transcribe(modelID: "x", language: .ru))
        XCTAssertNil(ProcessingCenter.Pending(ticket: UUID(), id: UUID(), .followUp))
    }
}

@MainActor
final class SyncTests: XCTestCase {
    /// A device with a library of its own and the folder both see.
    @MainActor private final class Device {
        let root: URL, sync: FolderSync, container: ModelContainer
        var context: ModelContext { container.mainContext }
        var books: [String: Notebook] = [:], me = UserProfile(), health = SyncShelf.Health.good

        init(_ shared: URL) throws {
            root = try folder()
            sync = FolderSync(root: root)
            sync.folder = { shared }
            container = try ModelContainer(for: Recording.self, configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            sync.shelves = [
                SyncShelf("Notebooks", health: { self.health }, all: { self.books }, merge: { Notebook.merged($0, $1, $2, mineIsLater: $3) }, put: { self.books[$0] = $1 }),
                SyncShelf("About you", all: { self.me.isEmpty ? [:] : ["me": self.me] }, merge: { UserProfile.merged($0, $1, $2, mineIsLater: $3) }, put: { self.me = $1 ?? .init() }),
            ]
        }

        @discardableResult
        func add(_ title: String, id: UUID = UUID(), at: Date = .now.addingTimeInterval(-1000)) throws -> Recording {
            let r = Recording(id: id, title: title, createdAt: at, duration: 5, source: .recorded, waveform: [0.1, 0.33333, 0.7])
            let dir = root.appending(path: "Recordings/\(id.uuidString)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data("sound of \(title)".utf8).write(to: dir.appending(path: "audio.m4a"))
            context.insert(r)
            try context.save()
            return r
        }

        func delete(_ r: Recording) throws { sync.deleted(r.id); context.delete(r); try context.save() }
        func run(allow: Bool = false) async { await sync.run(context, allowDeletions: allow) { r in self.sync.deleted(r.id); self.context.delete(r) } }
        var titles: [String] { ((try? context.fetch(FetchDescriptor<Recording>())) ?? []).map(\.title).sorted() }
        func get(_ id: UUID) -> Recording? { ((try? context.fetch(FetchDescriptor<Recording>())) ?? []).first { $0.id == id } }
    }

    func testBothSidesGetEverything() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let one = try a.add("one")
        try b.add("two")
        await a.run(); await b.run(); await a.run()
        XCTAssertNil(a.sync.error)
        XCTAssertEqual(a.titles, ["one", "two"])
        XCTAssertEqual(b.titles, ["one", "two"])
        XCTAssertEqual(try String(contentsOf: b.root.appending(path: "Recordings/\(one.id.uuidString)/audio.m4a"), encoding: .utf8), "sound of one")
        XCTAssertEqual(SyncRecord(try XCTUnwrap(b.get(one.id))).fingerprint, SyncRecord(one).fingerprint)
    }

    func testChangesTravelAndConflictsKeepBoth() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let r = try a.add("one")
        await a.run(); await b.run()
        let twin = try XCTUnwrap(b.get(r.id))
        twin.title = "renamed"
        await b.run(); await a.run()
        XCTAssertEqual(a.titles, ["renamed"])
        r.title = "from a"
        await a.run()
        try await Task.sleep(for: .milliseconds(20))
        twin.title = "from b, later"
        await b.run(); await a.run()
        XCTAssertEqual(a.titles, ["from b, later"])
        XCTAssertEqual(b.titles, a.titles)
        let dir = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: f.appending(path: "Murmeow/Recordings"), includingPropertiesForKeys: nil).first)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.hasPrefix("conflict") }.count, 1)
    }

    func testDeletionTravelsButNotOverNewerWork() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let x = try a.add("x"), y = try a.add("y")
        await a.run(); await b.run()
        try a.delete(x)
        await a.run(); await b.run()
        XCTAssertEqual(b.titles, ["y"])
        try a.delete(y)
        b.get(y.id)?.title = "y, still needed"
        await b.run(); await a.run()
        XCTAssertEqual(a.titles, ["y, still needed"])
    }

    func testALostLibraryEmptiesNothing() async throws {
        let f = try folder(), a = try Device(f)
        try a.add("one"); try a.add("two")
        await a.run()
        try a.context.delete(model: Recording.self)
        try a.context.save()
        await a.run()
        XCTAssertEqual(a.titles, ["one", "two"])
        // The other way round: the folder was emptied by hand.
        try FileManager.default.removeItem(at: f.appending(path: "Murmeow"))
        await a.run()
        XCTAssertEqual(a.titles, ["one", "two"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: f.appending(path: "Murmeow/Recordings").path).count, 2)
    }

    func testManyDeletionsAreAskedAbout() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let all = try (0..<7).map { try a.add("r\($0)") }
        await a.run(); await b.run()
        for r in all { try a.delete(r) }
        await a.run(); await b.run()
        XCTAssertEqual(b.titles.count, 7)
        XCTAssertEqual(b.sync.heldDeletions, 7)
        await b.run(allow: true)
        XCTAssertEqual(b.titles, [])
        await a.run()
        XCTAssertEqual(a.titles, [])
    }

    func testAFolderStillOnItsWayIsLeftAlone() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        try a.add("one")
        await a.run()
        let dir = try XCTUnwrap(FileManager.default.contentsOfDirectory(at: f.appending(path: "Murmeow/Recordings"), includingPropertiesForKeys: nil).first)
        try FileManager.default.removeItem(at: dir.appending(path: "recording.json"))
        await b.run()
        XCTAssertEqual(b.titles, [])
        await a.run()
        XCTAssertEqual(a.titles, ["one"])
    }

    func testARestoredLibraryDoesNotOverwriteTheFolder() async throws {
        let f = try folder(), a = try Device(f)
        let r = try a.add("full text")
        await a.run()
        // Only the sound was left, as after "build the list anew".
        try Data("x".utf8).write(to: a.root.appending(path: Backups.library))
        try Backups.putAside(in: a.root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.root.appending(path: "sync-state.json").path))
        a.sync.startOver()
        r.title = "sound only"
        await a.run()
        XCTAssertEqual(a.titles, ["full text"])
    }

    // MARK: Small things

    private func book(_ name: String, _ inside: UUID...) -> Notebook {
        Notebook(name: name, created: Date(timeIntervalSince1970: 1000), entries: inside.map { .init(recording: $0, added: Date(timeIntervalSince1970: 2000)) })
    }

    func testNotebooksTravelAndMerge() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let one = UUID(), two = UUID(), three = UUID(), n = book("Trip", one), k = n.id.uuidString
        a.books[k] = n
        await a.run(); await b.run()
        XCTAssertEqual(b.books, a.books)
        // Each adds one, a renames it, b takes the first one out.
        a.books[k]?.name = "Istanbul"
        a.books[k]?.entries.append(.init(recording: two))
        b.books[k]?.entries = [.init(recording: three)]
        await a.run(); await b.run(); await a.run()
        XCTAssertNil(a.sync.error)
        XCTAssertEqual(a.books, b.books)
        XCTAssertEqual(a.books[k]?.name, "Istanbul")
        XCTAssertEqual(Set(a.books[k]!.entries.map(\.recording)), [two, three])
        // Nothing left to say.
        let file = f.appending(path: "Murmeow/Notebooks/\(k).json"), before = try Data(contentsOf: file)
        await b.run(); await a.run()
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testADeletedNotebookGoesAndALostOneComesBack() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        let x = book("x"), y = book("y"), z = book("z")
        for n in [x, y, z] { a.books[n.id.uuidString] = n }
        await a.run(); await b.run()
        a.books[x.id.uuidString] = nil; a.sync.deleted("Notebooks", x.id.uuidString)
        a.books[y.id.uuidString] = nil
        a.books[z.id.uuidString] = nil; a.sync.deleted("Notebooks", z.id.uuidString)
        b.books[z.id.uuidString]?.name = "z, still needed"
        await b.run(); await a.run(); await b.run()
        XCTAssertEqual(a.books.values.map(\.name).sorted(), ["y", "z, still needed"])
        XCTAssertEqual(b.books, a.books)
    }

    func testAnOldCopyDoesNotWinAndALockedFileIsLeftAlone() async throws {
        let f = try folder(), a = try Device(f)
        let n = book("old"), k = n.id.uuidString
        a.books[k] = n
        await a.run()
        a.books[k]?.name = "new"
        await a.run()
        a.books[k] = n; a.health = .locked
        await a.run()
        XCTAssertEqual(a.books[k]?.name, "old")
        a.health = .old
        await a.run()
        XCTAssertEqual(a.books[k]?.name, "new")
        // Later changes count again.
        a.books[k]?.name = "newer"
        await a.run()
        XCTAssertEqual(a.books[k]?.name, "newer")
    }

    func testProfilesFillEachOther() async throws {
        let f = try folder(), a = try Device(f), b = try Device(f)
        a.me.name = "Anna"; a.me.people = [.init(name: "Oleg", role: "brother")]
        b.me.focus = "a marathon"; b.me.people = [.init(name: "Oleg"), .init(name: "Mila", role: "boss")]
        await a.run(); await b.run(); await a.run()
        XCTAssertEqual(a.me, b.me)
        XCTAssertEqual(a.me.name, "Anna")
        XCTAssertEqual(a.me.focus, "a marathon")
        XCTAssertEqual(Set(a.me.people.map { $0.name + $0.role }), ["Olegbrother", "Milaboss"])
        a.me = .init(); a.sync.deleted("About you", "me")
        await a.run(); await b.run()
        XCTAssertTrue(b.me.isEmpty)
    }

    func testAnAnsweredReminderIsNotAskedAgain() {
        let r = UUID(), at = Date(timeIntervalSince1970: 5000)
        func ask(_ s: Reminder.Status) -> Reminder { Reminder(recording: r, text: "Milk", quote: "Remind me to buy milk", at: at, status: s) }
        let on = ask(.on), asked = ask(.asked)
        XCTAssertEqual(Reminder.merged(nil, [asked], [on], mineIsLater: true), [on])
        var done = on; done.status = .done
        XCTAssertEqual(Reminder.merged([on], [on], [done], mineIsLater: true), [done])
    }

    func testStateFromBeforeStillOpens() throws {
        let s = try JSONDecoder().decode(FolderSync.State.self, from: Data(#"{"known":[],"deleted":[]}"#.utf8))
        XCTAssertNil(s.small)
    }
}
