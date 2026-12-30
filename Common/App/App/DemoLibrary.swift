#if DEBUG
import Foundation
import SwiftData

/// `Murmur -MurmurDemo <folder>`: fills an empty library with the made-up one of Common/Docs/Demo, for the pictures in the
/// readme. Only in a copy with a home of its own or in a simulator, so that nobody's own recordings are ever touched.
/// The drawing model's folder in `-MurmurDemoDraw` draws the pictures that `art.json` does not have yet.
@MainActor
enum DemoLibrary {
    private struct Demo: Decodable {
        struct Owed: Decodable { var mine: Bool; var person, text: String; var days: Double }
        struct Rec: Decodable {
            var id: UUID; var title: String; var days: Double; var favorite: Bool?; var short: String
            var summary: [String]; var tasks: [Task]; var promises: [Owed]; var moments: [Moment]
            var tags: [String]; var people: [[String]]; var mood: Double; var said: [[String]]; var scene: String
        }
        struct Task: Decodable {
            var text: String, done: Bool
            init(from d: Decoder) throws { var c = try d.unkeyedContainer(); text = try c.decode(String.self); done = try c.decode(Bool.self) }
        }
        struct Moment: Decodable {
            var time: Double, text: String
            init(from d: Decoder) throws { var c = try d.unkeyedContainer(); time = try c.decode(Double.self); text = try c.decode(String.self) }
        }
        struct Page: Decodable { var title, body: String; var days: Double; var pinned: Bool? }
        struct Book: Decodable { var name, subject: String; var recordings, notes: [Int] }
        var recordings: [Rec], notes: [Page], notebooks: [Book]
    }

    static func fillIfAsked(_ app: AppModel) async {
        guard let path = UserDefaults.standard.string(forKey: "MurmurDemo") else { return }
        #if targetEnvironment(simulator)
        let isSafe = true
        #else
        let isSafe = FileStore.isCopy && Bundle.main.bundleIdentifier != "app.murmeow.voice"
        #endif
        guard isSafe, ((try? app.context.fetchCount(FetchDescriptor<Recording>())) ?? 1) == 0 else { return }
        let dir = URL(fileURLWithPath: path)
        do {
            let demo = try JSONDecoder().decode(Demo.self, from: Data(contentsOf: dir.appending(path: "demo.json")))
            try fill(app, demo, try await art(demo, dir), sound: UserDefaults.standard.string(forKey: "MurmurDemoSound").map { URL(fileURLWithPath: $0) })
        } catch { print("[Murmur] no demo library:", error) }
    }

    private static func fill(_ app: AppModel, _ demo: Demo, _ art: [String: [String]], sound: URL?) throws {
        func ago(_ days: Double) -> Date { .now.addingTimeInterval(-days * 86_400) }
        for r in demo.recordings {
            var at = 0.0
            let said = r.said.map { l in
                let start = at
                at += Double(l[1].count) / 15 + 0.6
                return TranscriptSegment(start: start, end: at - 0.3, text: l[1], speaker: l[0].isEmpty ? nil : l[0])
            }
            let rec = Recording(id: r.id, title: r.title, createdAt: ago(r.days), duration: at, source: .recorded,
                                waveform: (0..<96).map { Float(0.15 + 0.8 * PixelScene.noise($0, r.title.count, 3) * (0.6 + 0.4 * sin(Double($0) / 5))) }, requestedLanguage: "en")
            rec.hasCustomTitle = true
            rec.isFavorite = r.favorite ?? false
            rec.transcript = Transcript(engineName: "TinyASR", modelID: "tinyasr", language: "en", segments: said)
            rec.speaker = Set(said.compactMap(\.speaker)).count > 1 ? .several : .me
            rec.analysis = RecordingAnalysis(title: r.title, tldr: r.short, summary: r.summary, sentiment: .init(score: r.mood, label: "", emotions: ["calm", "joy"]), importance: 6, people: [],
                                             keyMoments: r.moments.map { .init(time: $0.time, text: $0.text) }, actionItems: r.tasks.map(\.text), tags: r.tags, perspectives: [],
                                             entitiesStore: r.people.map { .init(kind: .person, name: $0[0], detail: $0[1]) }, followUpsStore: [], modelName: "Qwen 3.5", language: "en")
            for t in r.tasks where t.done { rec.updateState(.action, t.text) { $0.done = true } }
            rec.promises = r.promises.map { Promise(mine: $0.mine, person: $0.person, text: $0.text, due: ago(-$0.days), quote: $0.text) }
            if let s = art[r.scene] { rec.picture = Picture(scene: r.scene, style: .squares, seed: 1, modelName: "DreamShaper 8 LCM", squares: s) }
            if let from = sound?.appending(path: "\(r.id.uuidString).m4a"), FileManager.default.fileExists(atPath: from.path) {
                try FileManager.default.createDirectory(at: FileStore.recordingDir(for: r.id), withIntermediateDirectories: true)
                try FileManager.default.copyItem(at: from, to: rec.audioURL)
            }
            app.context.insert(rec)
        }
        try app.context.save()
        let notes = demo.notes.map { n in
            let note = Note(created: ago(n.days), modified: ago(n.days), pinned: n.pinned ?? false, text: NoteText(title: n.title, body: n.body))
            NotesStore.shared.add(demo: note)
            return note.id
        }
        for b in demo.notebooks.reversed() {
            let made = NotebookStore.shared.create(b.name, isLife: false)
            for i in b.recordings { NotebookStore.shared.put(demo.recordings[i].id, into: made.id) }
            for i in b.notes { NotebookStore.shared.put(note: notes[i], into: made.id) }
            if let lines = art[b.subject] { NotebookStore.shared.setCover(NotebookCover(subject: b.subject, seed: NotebookCover.seed(made.id), drawn: lines, isChosen: true), for: made.id) }
        }
        NotesStore.shared.flush()
        ProfileStore.shared.decline()
        print("[Murmur] demo library is there")
    }

    /// The squares by what they show.
    private static func art(_ demo: Demo, _ dir: URL) async throws -> [String: [String]] {
        let file = dir.appending(path: "art.json")
        var art = (try? JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: file))) ?? [:]
        guard let model = UserDefaults.standard.string(forKey: "MurmurDemoDraw") else { return art }
        let painter = ImageEngine(folder: URL(fileURLWithPath: model)), style = PictureStyle.squares
        for r in demo.recordings where art[r.scene] == nil {
            art[r.scene] = SquareArt.make(from: try await painter.draw(style.prompt(r.scene), avoiding: style.avoided, seed: 7, on: style.sheet))
        }
        for b in demo.notebooks where art[b.subject] == nil {
            var best: (lines: [String], mark: Double)?
            for seed in 0..<4 where (best?.mark ?? 0) < 0.92 {
                let image = try await painter.draw(CoverWriter.prompt(b.subject), avoiding: CoverWriter.avoided(people: false), seed: UInt64(seed), on: .square)
                if let next = NotebookCover.laidOut(image), next.mark > best?.mark ?? -1 { best = next }
            }
            art[b.subject] = best?.lines
        }
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .prettyPrinted]
        try e.encode(art).write(to: file)
        return art
    }
}
#endif
