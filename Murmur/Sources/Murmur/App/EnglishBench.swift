#if DEBUG
import Foundation

/// `Murmur -MurmurEnglishBench Training/eval/english.txt -MurmurBenchOut out.json [-MurmurBenchModel <gguf>]`: promises, tasks, names and dates
/// in English notes; without a model only what the rules find. `-MurmurRulesDump <text file>` writes what the rules make of every line, to compare two versions.
enum EnglishBench {
    private struct Row: Codable { var id: String; var promises, candidates, tasks, names, links: [String]; var raw = ""; var seconds = 0.0 }

    static func runIfAsked() async {
        let d = UserDefaults.standard
        guard let out = d.string(forKey: "MurmurBenchOut") else { return }
        if let path = d.string(forKey: "MurmurRulesDump") { dump(path, out) }
        guard let path = d.string(forKey: "MurmurEnglishBench"), let all = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        let cal = LibraryIndex.calendar, said = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
        let iso = DateFormatter(); iso.dateFormat = "yyyy-MM-dd"
        var engine: LLMEngine?
        #if canImport(llama)
        if let m = d.string(forKey: "MurmurBenchModel") { engine = LlamaEngine(modelURL: URL(fileURLWithPath: m), displayName: "bench") }
        #endif
        checks(said, iso)
        var rows: [Row] = []
        let only = d.string(forKey: "MurmurBenchFull")?.split(separator: ",").map(String.init)
        // `-MurmurBenchHeard transcripts.json -MurmurBenchVoice clean`: what the speech model heard instead of the written text.
        let voice = d.string(forKey: "MurmurBenchVoice") ?? "clean"
        let heard = d.string(forKey: "MurmurBenchHeard").flatMap { try? Data(contentsOf: URL(fileURLWithPath: $0)) }.map { (try? JSONDecoder().decode([String: Transcript].self, from: $0)) ?? [:] }
        for block in all.components(separatedBy: "\n## ").dropFirst() {
            let l = block.split(separator: "\n").map(String.init), head = l[0].split(separator: " ", maxSplits: 1).map(String.init)
            if let only, !only.contains(head[0]) { continue }
            let speaker = Speaker(raw: head[1]), start = Date(), spoken = heard?[head[0] + "." + voice]
            if heard != nil, spoken == nil { continue }
            let text = spoken?.plainText ?? l[1]
            let t = spoken ?? Transcript(engineName: "", modelID: "", language: "en", segments: [.init(start: 0, end: Double(text.count) / 14, text: text)])
            // `-MurmurBenchFull d1,d5`: the whole analysis, as in the app.
            if only != nil, let engine {
                let a = try? await AnalysisService.analyze(transcript: t, duration: Double(text.count) / 14, engine: engine, options: .init(memory: speaker == .me ? "The speaker is the owner of this app. Speak to them as \"you\". Everyone named in the recording is someone else, not the speaker.\n\n" : "", said: said, speaker: speaker), progress: { _, _, _ in })
                print("[English]", head[0], a.map { "\($0.title) | \($0.tldr) | \($0.summary) | \($0.sentiment.label) \($0.sentiment.emotions) | \($0.tags) | do \($0.actionItems) | watch \($0.followUps) | \($0.entities.map { "\($0.kind.rawValue):\($0.name) (\($0.detail))" }) | \($0.perspectives.map(\.text))" } ?? "FAILED")
                continue
            }
            let lines = PromiseFinder.sentences(t)
            var row = Row(id: head[0], promises: [], candidates: TaskReader.candidates(lines, said: said, speaker: speaker).map { lines[$0].text }, tasks: [], names: [], links: [])
            var names: [RecordingAnalysis.Entity] = []
            if let engine {
                names = (try? await NameReader.read(text, engine: engine)) ?? []
                row.raw = names.map { "\($0.kind.rawValue):\($0.name)|\($0.detail)" }.joined(separator: "; ")
                row.tasks = ((try? await TaskReader.read(t, said: said, speaker: speaker, engine: engine)) ?? []).map { ($0.later ? "watch" : "do") + "|" + $0.task + "|" + $0.quote }
            }
            names = NameReader.settle(names, in: text, model: EntityModel.shared, head: nil)
            row.names = names.map { "\($0.kind.rawValue):\($0.name)|\($0.detail)" }
            row.promises = PromiseFinder.find(in: t, speaker: speaker ?? .several, said: said, people: names.filter { $0.kind == .person }.map(\.name)).map {
                ($0.mine ? "me>" + $0.person : $0.person + ">me") + "|" + ($0.due.map(iso.string) ?? "") + "|" + $0.quote
            }
            row.links = EntityLinks.find(in: text, model: EntityModel.shared, head: nil).map { "\($0.kind.rawValue):\($0.name)" }
            row.seconds = Date().timeIntervalSince(start)
            rows.append(row)
            try? JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: out))
        }
        await engine?.unload()
        exit(0)
    }

    /// Said on Monday 21 December 2026.
    private static func checks(_ said: Date, _ iso: DateFormatter) {
        func check(_ what: String, _ got: String, _ want: String) { print("[English]", got == want ? "ok  " : "FAIL", what, got == want ? "" : "\(got) instead of \(want)") }
        for (s, day) in [("tomorrow", "2026-12-22"), ("the day after tomorrow", "2026-12-23"), ("on Friday", "2026-12-25"), ("this Friday", "2026-12-25"), ("next Friday", "2027-01-01"), ("next Monday", "2026-12-28"), ("on Monday", "2026-12-28"),
                         ("last Friday", "-"), ("every Friday", "-"), ("on Fridays", "-"), ("by the weekend", "2026-12-26"), ("next week", "2027-01-03"), ("in two weeks", "2027-01-04"), ("in a couple of days", "2026-12-23"), ("two weeks from now", "2027-01-04"),
                         ("a week from Friday", "2027-01-01"), ("by the end of the month", "2026-12-31"), ("March 15th", "2027-03-15"), ("March the third", "2027-03-03"), ("the 3rd of March", "2027-03-03"), ("15 March", "2027-03-15"),
                         ("on the 28th", "2026-12-28"), ("by the 5th", "2027-01-05"), ("on the 5th floor", "-"), ("on the first try", "-"), ("I may go", "-"), ("we march on", "-"), ("in 20 minutes", "2026-12-21"), ("he's second to none", "-"), ("Have a nice weekend", "-"), ("February 30th", "-")] {
            check("day of “\(s)”", DueDate.parse(s, said: said).map(iso.string) ?? "-", day)
        }
        for (s, m) in [("at 7 p.m.", 1140), ("at 7:30", 450), ("at noon", 720), ("at 5", 1020), ("at nine", 540), ("3pm", 900), ("at 9 in the evening", 1260), ("tonight", 1140), ("at 12 a.m.", 0), ("at 20 percent", -1), ("at one of the shops", -1), ("in 2024", -1), ("buy 5 eggs", -1), ("at 15:30", 930)] {
            check("hour of “\(s)”", "\(ReminderFinder.time(in: s) ?? -1)", "\(m)")
        }
        for (s, yes) in [("Remind me to buy milk", true), ("Don't forget the tickets", true), ("You remind me of her", false), ("It reminds me of Rome", false), ("He reminded me yesterday", false), ("Remember to call mom", true), ("I remember him well", false)] { check("asks “\(s)”", "\(ReminderFinder.asks(s))", "\(yes)") }
        for (s, b) in [("Remind me to buy milk.", "Buy milk"), ("Please remind me tomorrow to call mom.", "Tomorrow to call mom"), ("Don't forget to pay rent.", "Pay rent")] { check("bare “\(s)”", ReminderFinder.bare(s), b) }
        for (s, n) in [("I'll meet Dr. Patel at 9 a.m. on Friday. Then lunch.", 2), ("See you at 5 p.m. Bring cash.", 2), ("If it rains, I'll stay.", 1), ("I'll find a doctor, and you'll get the tests.", 2), ("He said, I'll do it.", 1),
                       ("Talked to Ben about the lease he agreed to lower the rent.", 2), ("I'm sure he'll call.", 1), ("I told Hannah I'll do it.", 1), ("You need to listen first, you know.", 1), ("Get coffee, call the vet, eggs and milk.", 2),
                       ("She'll come, bring the cake and leave.", 1), ("If he calls, tell him I'm out.", 1), ("A quick recap, she's going to send it, I told her I'd wait.", 3), ("The mechanic said he'd look at it, I have to drop it off.", 2), ("He was like, I'll call you, I'll call you.", 1), ("I have to pay the rent on the 31st, my roommate Oliver will help me.", 2), ("I like tea, coffee and book clubs.", 1), ("She bought a red dress, book, and a hat.", 1)] {
            check("lines in “\(s)”", "\(PromiseFinder.sentences(.init(engineName: "", modelID: "", language: "en", segments: [.init(start: 0, end: 5, text: s)])).count)", "\(n)")
        }
    }

    private static func dump(_ path: String, _ out: String) {
        let said = LibraryIndex.calendar.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 12))!
        var s = ""
        for (n, text) in ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init).enumerated() {
            let t = Transcript(engineName: "", modelID: "", language: "ru", segments: [.init(start: 0, end: Double(text.count) / 14, text: text)]), lines = PromiseFinder.sentences(t)
            s += "\(n) \(lines.map(\.text))\n"
            for who in [Speaker.me, .person("Олег")] {
                s += "  p \(PromiseFinder.find(in: t, speaker: who, said: said, people: ["Марина", "Олег", "Катя"]).map { "\($0.mine) \($0.person) \($0.text) \($0.due?.description ?? "-")" })\n"
                s += "  t \(TaskReader.candidates(lines, said: said, speaker: who))\n"
            }
            s += "  d \(DueDate.parse(text, said: said)?.description ?? "-") \(DueDate.isTime(text)) \(ReminderFinder.asks(text)) \(ReminderFinder.bare(text)) \(ReminderFinder.time(in: text) ?? -1) \(TaskReader.stems(text).sorted())\n"
            s += "  l \(EntityLinks.find(in: text, model: EntityModel.shared, head: nil).map { "\($0.range) \($0.kind.rawValue) \($0.name)" })\n"
            s += "  n \(NameReader.settle([], in: text, model: EntityModel.shared, head: nil).map { "\($0.kind.rawValue) \($0.name)" })\n"
        }
        try? s.write(toFile: out, atomically: true, encoding: .utf8)
        exit(0)
    }
}
#endif
