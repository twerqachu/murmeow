import Foundation

struct AnalysisOptions {
    var perspectives: [RecordingAnalysis.PerspectiveKind] = RecordingAnalysis.PerspectiveKind.allCases
    /// nil = same language as the transcript.
    var outputLanguage: String?
    /// What the user has already told the app; background for the model, not material to summarise.
    var memory = ""
    /// When it was said and by whom, for the tasks.
    var said = Date()
    var speaker: Speaker?
    /// Tasks the user has turned down or already answered: never offered again.
    var unwanted: [String] = []
    /// How to talk to the user, for the perspectives.
    var guidance = ""
    /// Earlier mistakes the user corrected, as examples for the model.
    var corrections = ""
    /// The last layer of the entity model, trained on this user's answers.
    var entityHead: EntityModel.Head?
    /// What the user has said about names.
    var confirmedNames: [String: EntityModel.Kind] = [:]
    /// What the user has said about this recording since: as true as the recording itself.
    var added: [String] = []
    /// People the user has said were not there.
    var gone: [String] = []
    /// The summary in the user's own words.
    var own: OwnSummary?
}

/// Turns a transcript into a `RecordingAnalysis` with any `LLMEngine`.
/// Long transcripts are condensed chunk-by-chunk first (map-reduce) so tiny models with
/// small contexts still see the whole recording.
enum AnalysisService {
    static func analyze(transcript: Transcript, duration: Double, engine: LLMEngine, options: AnalysisOptions,
                        progress: @escaping @Sendable (Double, WorkKind, String) -> Void) async throws -> RecordingAnalysis {
        let language = languageName(options.outputLanguage ?? transcript.language)
        var material = transcript.timestampedText

        material = try await condense(material, limit: engine.maxInputChars) { part, i, count, round in
            // Later rounds are short and share what is left of the bar.
            progress(round == 0 ? Double(i) / Double(count + 1) * 0.65 : 0.65 + Double(i) / Double(count + 1) * 0.1, .read, loc("Читаю часть \(i + 1) из \(count)"))
            let note = try await engine.complete(
                system: "You condense parts of a voice recording transcript into dense notes. Keep [m:ss] timestamps of important moments, names of people, facts, feelings, health mentions and tasks. Write in \(language). Output plain bullet points only.",
                user: part, json: false, maxTokens: 500, onProgress: { _ in })
            return cleanThink(note)
        }

        // Names get a question of their own; in one answer with everything else a small model is careless about them.
        let spoken = transcript.plainText
        let russian = matchesLanguage(spoken, code: "ru")
        let english = !russian && English.speaks(spoken)
        let asksNames = (russian || english) && engine.readsNames
        let told = options.added.joined(separator: "\n"), heard = told.isEmpty ? spoken : spoken + "\n" + told
        let gone = options.gone + NameProof.denied(in: told, heard: spoken) + (russian ? NameProof.misheard(in: spoken, heard: heard) : [])
        // Before anything is written: a word that is no name must not become somebody in the summary.
        var named: [RecordingAnalysis.Entity] = [], hints = ""
        if asksNames {
            progress(0.68, .entities, loc("Ищу людей, места и даты"))
            // Without an answer the names both checks are sure of are still there.
            let found = (try? await NameReader.read(heard, engine: engine)) ?? []
            try Task.checkCancellation()
            named = NameReader.settle(found, in: heard, model: EntityModel.shared, head: options.entityHead)
            named.removeAll { e in e.kind == .person && gone.contains { CorrectionBook.key($0) == CorrectionBook.key(e.name) } }
            if russian {
                for d in NameProof.doubtful(in: spoken, people: named.filter { $0.kind == .person }.map(\.name)) { hints += "\n\"\(d.word)\" in the transcript is a misheard word, not a person: there is no \(d.name) in it." }
            }
        }
        for n in gone { hints += "\nThere was no \(n): never write this name." }
        progress(0.75, .read, loc("Читаю запись"))
        let system = systemPrompt(language: language, perspectives: options.perspectives, names: !asksNames, tasks: !asksNames) + options.corrections + hints
            + (options.guidance.isEmpty || options.perspectives.isEmpty ? "" : "\nOnly for \(options.perspectives.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")): \(options.guidance)")
        let user = options.memory + "Recording length: \(TimeFormat.short(duration)).\nTranscript:\n\(material)"
            + (told.isEmpty ? "" : "\n\nThe user added this about the recording later. It is true, and where it differs from the transcript it is right:\n" + told)
            + (options.own.map { "\n\nThe user has written what this recording says in their own words, and they are right:\n" + ([$0.tldr] + $0.summary).joined(separator: "\n") } ?? "")
            // Small models follow what they read last.
            + (options.memory.isEmpty ? "" : "\n\nEnd of transcript. Describe only what is said in it\(told.isEmpty ? "" : " and in what the user added"). People, companies, plans and dates that appear only in the background notes must not be in your answer.")
        let obj = try await engine.analyze(system: system, user: user) { p in
            let (kind, label) = step(p.field)
            progress(min(0.98, 0.75 + Double(p.tokens) / 1400 * 0.23), kind, label)
        }
        var result = build(from: obj, engine: engine, language: options.outputLanguage ?? transcript.language, perspectives: options.perspectives)
        // Small models sometimes answer in the transcript's language (or English) anyway.
        // One retry with the instruction repeated in the target language itself.
        let target = options.outputLanguage ?? transcript.language
        if !Self.matchesLanguage(result.title + " " + result.tldr + " " + result.summary.joined(separator: " "), code: target) {
            progress(0.8, .summary, loc("Перевожу сводку"))
            let strict = (language == "Russian" ? "ОТВЕЧАЙ ТОЛЬКО НА РУССКОМ ЯЗЫКЕ. Даже если запись на другом языке, все строки JSON пиши по-русски.\n" : "Answer ONLY in \(language).\n") + system
            if let again = try? await engine.analyze(system: strict, user: user, onProgress: { _ in }) {
                let retry = build(from: again, engine: engine, language: target, perspectives: options.perspectives)
                if Self.matchesLanguage(retry.title + " " + retry.tldr + " " + retry.summary.joined(separator: " "), code: target) {
                    result = retry
                }
            }
        }
        // What isn't in the recording was made up or leaked from the background notes.
        result.entities.removeAll { !isMentioned($0.name, in: heard) }
        result.people.removeAll { !isMentioned($0.name, in: heard) }
        // Deterministic second pass: Apple's NaturalLanguage tagger catches names the
        // small model skipped. Only adds, never removes.
        if asksNames {
            result.entities = named.map { e in
                var e = e
                e.kind = options.confirmedNames[CorrectionBook.key(e.name)] ?? e.kind
                return e
            }
            result.people = result.entities.filter { $0.kind == .person }.map { .init(name: $0.name, role: $0.detail) }
        }
        if asksNames {
            progress(0.93, .tasks, loc("Собираю задачи"))
            let found = (try? await TaskReader.read(transcript, said: options.said, speaker: options.speaker, engine: engine)) ?? []
            try Task.checkCancellation()
            result.actionItems = found.filter { !$0.later }.map(\.task)
            result.followUps = found.filter(\.later).map(\.task)
            result.taskQuotes = found.map { .init(task: $0.task, quote: $0.quote, start: $0.start) }
        } else {
            // The model wrote these on its own: at least their words must be in the recording.
            result.actionItems.removeAll { !TaskReader.rests($0, on: spoken) }
            result.followUps.removeAll { !TaskReader.rests($0, on: spoken) }
            result.taskQuotes = []
        }
        for u in options.unwanted {
            result.actionItems.removeAll { TaskReader.same($0, u) }
            result.followUps.removeAll { TaskReader.same($0, u) }
        }
        if russian, let model = EntityModel.shared {
            EntityFinder.complete(&result, with: EntityFinder.entities(in: transcript, model: model, head: options.entityHead ?? model.base, confirmed: options.confirmedNames))
        } else if english {
            // Names have proved themselves above; those of an engine that was not asked separately do it here.
            if !asksNames {
                let dates = result.entities.filter { $0.kind == .date || $0.kind == .other }
                result.entities = English.Names.settle(result.entities, in: spoken)
                for d in dates where !result.entities.contains(where: { sharesWord($0.name, d.name) }) { result.entities.append(d) }
                result.people = result.entities.filter { $0.kind == .person }.map { .init(name: $0.name, role: $0.detail) }
            }
        } else {
            for e in EntityTagger.entities(in: spoken) where !result.entities.contains(where: { sharesWord($0.name, e.name) }) { result.entities.append(e) }
        }
        result.settleNames()
        result.entities.removeAll { CorrectionBook.isPronoun($0.name) }
        if !gone.isEmpty { result.entities.removeAll { e in e.kind == .person && gone.contains { CorrectionBook.key($0) == CorrectionBook.key(e.name) } } }
        // Timestamps past the end are hallucinated.
        result.keyMoments = result.keyMoments.map { m in
            var m = m
            if let t = m.time, t > duration + 1 { m.time = nil }
            return m
        }

        // Tiny models often skip the long free-text fields inside JSON. Ask for each missing
        // perspective separately — a short focused prompt works much better for 0.5–2B models.
        // Drop perspectives written in the wrong language so they are regenerated below.
        let code = options.outputLanguage ?? transcript.language
        result.perspectives.removeAll { !Self.matchesLanguage($0.text, code: code) }
        let missing = options.perspectives.filter { result.perspective($0) == nil }
        for (i, kind) in missing.enumerated() {
            progress(0.9 + 0.1 * Double(i) / Double(max(1, missing.count)), .views, loc("Взгляд: \(kind.title.lowercased())"))
            let text = try? await engine.complete(
                system: "You are \(kind.promptRole). Write 2-4 warm, specific sentences in \(language) about the speaker of this voice note. No headings, no lists. Use only \(language)\(language == "Russian" ? " — пиши только по-русски" : "").\(options.guidance.isEmpty ? "" : " " + options.guidance)",
                user: material, json: false, maxTokens: 260, onProgress: { _ in })
            let cleaned = text.map { cleanThink($0) } ?? ""
            if !cleaned.isEmpty, Self.matchesLanguage(cleaned, code: code) { result.perspectives.append(.init(kind: kind, text: cleaned)) }
        }
        // Told or not, a small model sometimes brings in somebody else. The list of names is checked above, the sentences here.
        if russian || !gone.isEmpty {
            func strangers() -> [String] { NameProof.strangers(in: result.prose, heard: heard, people: result.entities.filter { $0.kind == .person }.map(\.name), denied: gone) }
            result.leaveOut(strangers())
        }
        result.perspectives.sort { a, b in
            RecordingAnalysis.PerspectiveKind.allCases.firstIndex(of: a.kind)! < RecordingAnalysis.PerspectiveKind.allCases.firstIndex(of: b.kind)!
        }
        progress(1, .views, loc("Готово"))
        return result
    }

    /// Top-level keys of the analysis, as the model writes them.
    static let fields = ["title", "tldr", "summary", "sentiment", "importance", "people", "entities", "key_moments",
                         "action_items", "follow_ups", "tags"] + RecordingAnalysis.PerspectiveKind.allCases.map(\.rawValue)

    /// What writing this part of the JSON means to the user.
    static func step(_ field: String?) -> (WorkKind, String) {
        switch field {
        case "sentiment", "importance": (.summary, loc("Оцениваю настроение и важность"))
        case "people", "entities": (.entities, loc("Ищу людей, места и даты"))
        case "key_moments": (.moments, loc("Отмечаю ключевые моменты"))
        case "action_items", "follow_ups": (.tasks, loc("Собираю задачи"))
        case "tags": (.entities, loc("Подбираю теги"))
        case let f? where RecordingAnalysis.PerspectiveKind(rawValue: f) != nil: (.views, loc("Пишу взгляды специалистов"))
        default: (.summary, loc("Пишу сводку"))
        }
    }

    // MARK: Prompt

    static func systemPrompt(language: String, perspectives: [RecordingAnalysis.PerspectiveKind], names: Bool = true, tasks: Bool = true) -> String {
        let p = RecordingAnalysis.PerspectiveKind.allCases.map { kind in
            perspectives.contains(kind)
                ? "  \"\(kind.rawValue)\": \"2-4 sentences from the viewpoint of \(kind.promptRole)\""
                : "  \"\(kind.rawValue)\": \"\""
        }.joined(separator: ",\n")
        return """
        You analyze transcripts of personal voice recordings (notes, voice messages, meetings, calls). \
        Rely only on the transcript, be specific and warm, never invent facts. \
        Write every text value in \(language). Reply with ONE JSON object exactly in this shape:
        {
          "title": "short catchy title, max 7 words",
          "tldr": "1-2 sentence summary",
          "summary": ["3-5 key bullet points"],
          "sentiment": {"score": -1.0 to 1.0, "label": "overall mood in 1-2 words", "emotions": ["up to 4 emotions"]},
          "importance": 1-10 (1-3 thoughts and chat, 4-6 useful information, 7-8 a decision or a deadline, 9-10 urgent),\(names ? """

          "people": [{"name": "person mentioned or speaking", "role": "who they are to the speaker"}],
          "entities": [{"type": "person|organization|place|product|event|date|other", "name": "exact name as said", "detail": "short context"}],
        """ : "")
          "key_moments": [{"time": "m:ss from transcript", "text": "what happens"}],
        \(tasks ? """
          "action_items": ["concrete tasks the speaker should do, starting with a verb"],
          "follow_ups": ["things to check on, reply to, ask about or revisit later"],

        """ : "")  "tags": ["3-5 short lowercase tags"],
        \(p)
        }
        Use empty arrays when nothing applies. If it is unclear who did something, say it without a name.\(names ? " Entities: every named person, company, place, product, project, event and date or deadline that is actually mentioned; never invent names." : "")
        IMPORTANT: every string value — title, tldr, summary, sentiment label, emotions, roles, moments, tasks, tags \
        and every perspective — must be written in \(language), even if the transcript or these instructions use \
        another language. Never mix languages.\(language == "Russian" ? " Пиши все значения только по-русски." : "")
        """
    }

    /// Whether any word of the name occurs in the text, whatever its ending. Names written in
    /// another alphabet than the text can't be compared and count as mentioned.
    static func isMentioned(_ name: String, in text: String) -> Bool {
        func cyrillic(_ s: String) -> Bool { s.unicodeScalars.contains { (0x0400...0x04FF).contains($0.value) } }
        guard cyrillic(name) == cyrillic(text) else { return true }
        let text = CorrectionBook.key(text)
        let words = CorrectionBook.key(name).split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 }
        let spoken = Set(text.split { !$0.isLetter && !$0.isNumber })
        // From the beginning of a word: "Инна" is not in "длинной". Endings differ by three letters at most.
        return words.isEmpty || words.contains { w in
            let stem = String(w.prefix(max(3, w.count - 2)))
            return spoken.contains { $0.hasPrefix(stem) && $0.count <= w.count + 3 }
        }
    }

    /// "Олег приедет" is not a second person next to "Олег Северов".
    private static func sharesWord(_ a: String, _ b: String) -> Bool {
        let words = { (s: String) in Set(CorrectionBook.key(s).split(separator: " ").filter { $0.count > 2 }) }
        return CorrectionBook.key(a) == CorrectionBook.key(b) || !words(a).isDisjoint(with: words(b))
    }

    /// Generic stand-ins models like to emit instead of real names.
    static func isPlaceholder(_ name: String) -> Bool {
        ["speaker", "user", "пользователь", "спикер", "автор", "говорящий", "я", "self", "colleague", "коллега"].contains(name.lowercased())
    }

    /// True when the text is mostly written in the expected script (only checked for Cyrillic languages).
    static func matchesLanguage(_ text: String, code: String) -> Bool {
        guard ["ru", "uk"].contains(String(code.prefix(2))) else { return true }
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }
        guard letters.count > 10 else { return true }
        let cyr = letters.filter { (0x0400...0x04FF).contains($0.value) }.count
        return Double(cyr) / Double(letters.count) > 0.6
    }

    // MARK: Parsing

    static func build(from o: [String: Any], engine: LLMEngine, language: String, perspectives: [RecordingAnalysis.PerspectiveKind]) -> RecordingAnalysis {
        let s = o["sentiment"] as? [String: Any] ?? [:]
        let sentiment = RecordingAnalysis.Sentiment(
            score: max(-1, min(1, number(s["score"]) ?? 0)),
            label: string(s["label"]) ?? loc("нейтрально"),
            emotions: strings(s["emotions"]))
        let people = (o["people"] as? [Any] ?? []).compactMap { item -> RecordingAnalysis.Person? in
            if let d = item as? [String: Any], let name = string(d["name"]), !name.isEmpty {
                return .init(name: name, role: string(d["role"]) ?? "")
            }
            if let name = item as? String, !name.isEmpty { return .init(name: name, role: "") }
            return nil
        }
        let moments = (o["key_moments"] as? [Any] ?? o["keyMoments"] as? [Any] ?? []).compactMap { item -> RecordingAnalysis.Moment? in
            if let d = item as? [String: Any], let text = string(d["text"]), !text.isEmpty {
                return .init(time: parseTime(d["time"]), text: text)
            }
            if let text = item as? String { return .init(time: nil, text: text) }
            return nil
        }
        let views = perspectives.compactMap { kind -> RecordingAnalysis.Perspective? in
            guard let text = string(o[kind.rawValue]), !text.isEmpty else { return nil }
            return .init(kind: kind, text: text)
        }
        var seenPeople = Set<String>()
        var seenEntities = Set<String>()
        var entities = (o["entities"] as? [Any] ?? []).compactMap { item -> RecordingAnalysis.Entity? in
            guard let d = item as? [String: Any], let name = string(d["name"])?.trimmingCharacters(in: .whitespaces), name.count > 1 else { return nil }
            return .init(kind: .parse(string(d["type"]) ?? string(d["kind"]) ?? ""), name: name, detail: string(d["detail"]) ?? string(d["role"]) ?? "")
        }
        // People from the dedicated field count as person entities too.
        for p in people where !entities.contains(where: { $0.name.lowercased() == p.name.lowercased() }) {
            entities.append(.init(kind: .person, name: p.name, detail: p.role))
        }
        entities = entities.filter { seenEntities.insert($0.name.lowercased()).inserted && !Self.isPlaceholder($0.name) }
        return RecordingAnalysis(
            title: string(o["title"])?.trimmingCharacters(in: CharacterSet(charactersIn: "\"#* ")) ?? loc("Без названия"),
            tldr: string(o["tldr"]) ?? "",
            summary: strings(o["summary"]),
            sentiment: sentiment,
            importance: Int(max(1, min(10, number(o["importance"]) ?? 5))),
            people: people.filter { seenPeople.insert($0.name.lowercased()).inserted },
            keyMoments: moments,
            actionItems: strings(o["action_items"] ?? o["actionItems"]),
            tags: strings(o["tags"]).map { $0.lowercased().replacingOccurrences(of: "#", with: "") },
            perspectives: views,
            entitiesStore: entities,
            followUpsStore: strings(o["follow_ups"] ?? o["followUps"]),
            modelName: engine.displayName,
            language: language)
    }

    static func parseTime(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        guard let s = (v as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "[] ")) else { return nil }
        let parts = s.split(separator: ":").compactMap { Double($0) }
        switch parts.count {
        case 2: return parts[0] * 60 + parts[1]
        case 3: return parts[0] * 3600 + parts[1] * 60 + parts[2]
        case 1: return parts[0]
        default: return nil
        }
    }

    private static func string(_ v: Any?) -> String? {
        if let s = v as? String { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let n = v as? NSNumber { return n.stringValue }
        return nil
    }

    private static func strings(_ v: Any?) -> [String] {
        if let a = v as? [Any] {
            return a.compactMap { item in
                if let d = item as? [String: Any] { return string(d["text"] ?? d["task"] ?? d.values.first) }
                return string(item)
            }.filter { !$0.isEmpty }
        }
        if let s = v as? String, !s.isEmpty { return [s] }
        return []
    }

    private static func number(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        if let s = v as? String { return Double(s.replacingOccurrences(of: ",", with: ".")) }
        return nil
    }

    /// Parts of about the same length: a short last one got notes as long as the rest, and the summary was all about the ending.
    /// Notes on every part of a long text, and notes on those notes, until everything fits. What still does not is
    /// shortened evenly: the end of a recording matters as much as its beginning.
    static func condense(_ text: String, limit: Int, note: (_ part: String, _ index: Int, _ count: Int, _ round: Int) async throws -> String) async throws -> String {
        var text = text
        for round in 0..<4 where text.count > limit {
            let parts = chunk(text, size: limit / 2)
            var notes: [String] = []
            for (i, p) in parts.enumerated() {
                try Task.checkCancellation()
                notes.append(try await note(p, i, parts.count, round))
            }
            let next = notes.joined(separator: "\n")
            // A model that only repeats what it reads will not get any further.
            if next.count > limit, round == 3 || Double(next.count) > Double(text.count) * 0.9 {
                let share = max(1, limit / notes.count - 1)
                return notes.map { String($0.prefix(share)) }.joined(separator: "\n")
            }
            text = next
        }
        return text
    }

    private static func chunk(_ text: String, size: Int) -> [String] {
        let count = max(1, Int((Double(text.count) / Double(size)).rounded(.up))), share = text.count / count
        var chunks: [String] = []
        var current = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            current += line + "\n"
            if current.count >= share, chunks.count < count - 1 {
                chunks.append(current)
                current = ""
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    static func cleanThink(_ s: String) -> String {
        s.replacingOccurrences(of: "<think>[\\s\\S]*?</think>", with: "", options: .regularExpression)
            // An unterminated think block means the model ran out of tokens while reasoning.
            .replacingOccurrences(of: "<think>[\\s\\S]*$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func languageName(_ code: String) -> String {
        switch code.prefix(2) {
        case "ru": "Russian"
        case "en": "English"
        case "uk": "Ukrainian"
        case "de": "German"
        case "fr": "French"
        case "es": "Spanish"
        case "it": "Italian"
        case "pt": "Portuguese"
        case "tr": "Turkish"
        case "zh": "Chinese"
        case "ja": "Japanese"
        default: "the same language as the transcript"
        }
    }
}
