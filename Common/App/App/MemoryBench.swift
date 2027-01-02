#if DEBUG
import Foundation
import SwiftData

/// `Murmur -MurmurMemoryBench in.json -MurmurBenchModel <gguf> -MurmurBenchPart k/n -MurmurBenchOut out.json`
/// Analyses saved transcripts the way the app does and quits. Nothing is stored.
enum MemoryBench {
    private struct In: Codable { var id: UUID; var title: String; var date: Double; var speaker: String?; var t: Transcript?; var added: [String]?; var gone: [String]? }
    private struct Row: Codable { var id: UUID; var seconds: Double; var a: RecordingAnalysis?; var candidates: [String]; var promises: [String]; var strict: [String]; var memory: String }

    /// `-MurmurLibraryBench a.m4a|b.m4a`: in a home of its own with a copy of a library, what the first launch tidies up,
    /// what would be asked, and whether the same audio is taken twice.
    @MainActor private static func library(_ files: String) async {
        guard ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] != nil else { return }
        let app = AppModel()
        func all() -> [Recording] { (try? app.context.fetch(FetchDescriptor<Recording>(sortBy: [SortDescriptor(\.createdAt)]))) ?? [] }
        func show(_ when: String) {
            for r in all() where r.analysis != nil {
                print("[Bench]", when, r.title, "| tasks", (r.analysis!.actionItems + r.analysis!.followUps).filter { t in r.state(.action, t) == ItemState() && r.state(.followUp, t) == ItemState() },
                      "| promises", r.openPromises.map(\.text))
            }
        }
        show("before")
        await app.findMissingPromises()
        show("after")
        await app.listenToAll()
        for r in all() { print("[Bench] voice", r.title.prefix(40), r.speakerRaw ?? "-", VoiceStore.shared.isGuessed(r.id) ? "guessed" : "", app.unknownVoices.contains(r.id) ? "ASK" : "") }
        app.rebuildGraph(all())
        await app.graphReady()
        for q in app.moreQuestions { print("[Bench] ask", q.kind, q.text, "«\(q.evidence?.quote.prefix(90) ?? "")»") }
        let n = all().count
        await app.importFiles(files.split(separator: "|").map { URL(fileURLWithPath: String($0)) })
        print("[Bench] imported", all().count - n, app.toast ?? "")
        exit(0)
    }

    /// `-MurmurRemoveCopies copy=kept,copy=kept`: takes out the named copies of a recording and nothing else.
    /// A copy goes only while the one that stays is there, is just as long and has its audio.
    @MainActor private static func removeCopies(_ pairs: String) {
        let app = AppModel()
        let all = (try? app.context.fetch(FetchDescriptor<Recording>())) ?? []
        var gone = 0
        let list = pairs.split(separator: ",").map { $0.split(separator: "=").compactMap { UUID(uuidString: String($0)) } }
        let leaving = Set(list.compactMap(\.first))
        for p in list where p.count == 2 && !leaving.contains(p[1]) {
            guard let copy = all.first(where: { $0.id == p[0] }), let kept = all.first(where: { $0.id == p[1] }), abs(copy.duration - kept.duration) < 0.5,
                  FileManager.default.fileExists(atPath: kept.audioURL.path) else { print("[Copies] skipped", p[0]); continue }
            app.delete(copy)
            gone += 1
        }
        print("[Copies] removed", gone, "left", (try? app.context.fetchCount(FetchDescriptor<Recording>())) ?? -1)
        exit(0)
    }

    static func runIfAsked() async {
        let d = UserDefaults.standard
        if let pairs = d.string(forKey: "MurmurRemoveCopies") { await removeCopies(pairs) }
        if let files = d.string(forKey: "MurmurLibraryBench") { await library(files) }
        guard let path = d.string(forKey: "MurmurMemoryBench"), let model = d.string(forKey: "MurmurBenchModel"), let out = d.string(forKey: "MurmurBenchOut") else { return }
        #if canImport(llama)
        let recs = try! JSONDecoder().decode([In].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
        let part = (d.string(forKey: "MurmurBenchPart") ?? "0/1").split(separator: "/").compactMap { Int($0) }
        let engine = LlamaEngine(modelURL: URL(fileURLWithPath: model), displayName: "bench")
        var rows: [Row] = []
        for (i, r) in recs.enumerated() where i % part[1] == part[0] {
            guard let t = r.t else { continue }
            let start = Date(), said = Date(timeIntervalSince1970: r.date), speaker = Speaker(raw: r.speaker), profile = await ProfileStore.shared.profile
            var memory = profile.background(for: t.plainText, mine: speaker == .me)
            if speaker == .me { memory += "The speaker is the owner of this app. Call the speaker \"автор\". Everyone named in the recording is someone else, not the speaker.\n\n" }
            let lines = PromiseFinder.sentences(t)
            // Tasks alone take seconds instead of minutes.
            if d.bool(forKey: "MurmurBenchTasks") {
                let f = (try? await TaskReader.read(t, said: said, speaker: speaker, engine: engine)) ?? []
                let left = f.filter { x in !FeedbackLog.rejectedTasks().contains { TaskReader.same($0, x.task) } }
                rows.append(Row(id: r.id, seconds: Date().timeIntervalSince(start), a: nil, candidates: TaskReader.candidates(lines, said: said, speaker: speaker).map { lines[$0].text },
                                promises: left.map { ($0.later ? "watch: " : "do: ") + $0.task + "  ← " + $0.quote }, strict: [], memory: memory))
                try? JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: out))
                continue
            }
            let a = d.bool(forKey: "MurmurBenchDry") ? nil : try? await AnalysisService.analyze(transcript: t, duration: t.segments.last?.end ?? 0, engine: engine, options: .init(
                perspectives: [.psychologist, .doctor, .interlocutor], outputLanguage: "ru", memory: memory, said: said, speaker: speaker, unwanted: FeedbackLog.rejectedTasks(), guidance: profile.guidance, added: r.added ?? [], gone: r.gone ?? []), progress: { _, _, _ in })
            func promises(_ strict: Bool) -> [String] {
                PromiseFinder.find(in: t, speaker: speaker ?? .me, said: said, people: a?.people.map(\.name) ?? (d.string(forKey: "MurmurBenchPeople") ?? "").split(separator: ",").map(String.init), strict: strict).map { "\($0.who): \($0.text)" }
            }
            rows.append(Row(id: r.id, seconds: Date().timeIntervalSince(start), a: a, candidates: TaskReader.candidates(lines, said: said, speaker: speaker).map { lines[$0].text },
                            promises: promises(false), strict: promises(true), memory: memory))
            try? JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: out))
        }
        await engine.unload()
        #endif
        exit(0)
    }
}
#endif
