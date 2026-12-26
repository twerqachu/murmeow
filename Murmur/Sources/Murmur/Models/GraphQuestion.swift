import Foundation

/// The user's word on a guess. Also the labels of the dataset.
struct GraphAnswer: Codable, Hashable {
    enum Verdict: String, Codable { case yes, no, later }
    var id: String
    var date = Date()
    var verdict: Verdict
    /// What was asked, so the answer makes sense on its own.
    var question: String
    var quote: String?
    var recordingID: UUID?

    /// Some things change with time: ask again.
    func isSettled(_ kind: GraphQuestion.Kind, now: Date = .now) -> Bool {
        let days = now.timeIntervalSince(date) / 86_400
        return switch (kind, verdict) {
        case (_, .later): days < 2
        case (.done, .no): days < 2
        default: true
        }
    }
}

extension GraphAnswer {
    /// The same answer under someone's new name, so nothing is asked again after a rename or a merge.
    func renaming(_ from: String, to: String) -> GraphAnswer? {
        let from = CorrectionBook.key(from), to = CorrectionBook.key(to)
        for head in ["link:", "same:"] where id.hasPrefix(head) {
            let pair = id.dropFirst(head.count).split(separator: "|").map(String.init)
            guard pair.count == 2, pair.contains(from) else { return nil }
            let (a, b) = (pair[0] == from ? to : pair[0], pair[1] == from ? to : pair[1])
            guard a != b else { return nil }
            var out = self
            out.id = head + PeopleGraph.Link.id(a, b)
            return out
        }
        return nil
    }
}

/// "Всё ли так?": one thing worked out from the recordings that only the user can confirm.
struct GraphQuestion: Identifiable, Hashable {
    enum Kind: Int { case done, voice, who, same, link, role }
    var id: String
    var kind: Kind
    var text: String
    var evidence: Evidence?
    var recordingID: UUID?
    var promiseID: UUID?
    /// Names it is about; for `.same` the first one is absorbed by the second.
    var names: [String] = []

    /// Everything worth asking, most useful first.
    static func all(_ graph: PeopleGraph, _ sources: [GraphSource], answers: [String: GraphAnswer], settledRoles: Set<String> = [], voices: Set<UUID> = [], limit: Int = 3, now: Date = .now) -> [GraphQuestion] {
        var out: [GraphQuestion] = []
        for s in sources {
            if voices.contains(s.id) {
                out.append(.init(id: "voice:\(s.id)", kind: .voice, text: loc("Чей голос в записи «\(s.title)»?"), recordingID: s.id))
            }
            for (p, open) in s.promises where open {
                guard let due = p.due, DueDate.days(due, now: now) < 0 else { continue }
                let who = p.person.isEmpty ? loc("Это уже сделано?") : p.mine ? loc("Вы → \(p.person): уже сделано?") : loc("\(p.person): обещание выполнено?")
                out.append(.init(id: "done:\(p.id)", kind: .done, text: who,
                                 evidence: Evidence(recordingID: s.id, quote: p.quote, start: p.start, end: p.end, date: s.date), recordingID: s.id, promiseID: p.id))
            }
        }
        // "Любовь — это состояние": in a talk about life these are hardly ever names.
        let people = graph.nodes.filter { $0.kind == .person && !["любовь", "вера", "надежда"].contains($0.id) }
        for (i, a) in people.enumerated() {
            for b in people[(i + 1)...] {
                guard let (from, to) = duplicate(a, b) else { continue }
                out.append(.init(id: "same:" + PeopleGraph.Link.id(a.id, b.id), kind: .same, text: loc("\(from.name) и \(to.name) — один человек?"), names: [from.name, to.name]))
            }
        }
        // Whether two people know each other is not asked: hardly anyone cares, and most pairs only share a sentence.
        for p in people where !settledRoles.contains(p.id) && !PersonName.isKin(p.name) {
            let d = p.detail.trimmingCharacters(in: .whitespaces)
            // A name made up for a joke, or one the recogniser made up, is nobody to ask about.
            guard let first = p.id.split(separator: " ").first.map(String.init), PersonName.isKnown(first), !p.id.contains("пупкин") else { continue }
            // Only a role that was said next to the name: the model gives judges and friends to everyone.
            if isRole(d), CorrectionBook.key(d) != p.id, sources.contains(where: { s in s.places(of: p.name, own: false).contains { heard(d, in: s.sentences[$0].text) } }) {
                out.append(.init(id: "role:\(p.id):\(CorrectionBook.key(d))", kind: .role, text: loc("\(p.name) — это \(d)?"), names: [p.name]))
            } else if !isRole(d) || p.recordings > 1 {
                // Worth asking once somebody keeps coming up.
                let said = sources.map { ($0, $0.places(of: p.name, own: false)) }.filter { !$0.1.isEmpty }
                guard said.count > 1 || said.reduce(0, { $0 + $1.1.count }) > 2, let (s, places) = said.max(by: { $0.1.count < $1.1.count }) else { continue }
                let line = s.sentences[places[0]]
                out.append(.init(id: "who:\(p.id)", kind: .who, text: loc("\(p.name) — кто это для вас?"),
                                 evidence: Evidence(recordingID: s.id, quote: line.text, start: line.start, end: line.end, date: s.date), recordingID: s.id, names: [p.name]))
            }
        }
        let asked = out.filter { q in answers[q.id].map { !$0.isSettled(q.kind, now: now) } ?? true }
            .enumerated().sorted { ($0.element.kind.rawValue, $0.offset) < ($1.element.kind.rawValue, $1.offset) }.map(\.element)
        // A long questionnaire gets no answers: a few of each, the next ones come once these are settled.
        var count: [Kind: Int] = [:]
        return asked.filter { count[$0.kind, default: 0] += 1; return count[$0.kind]! <= limit }
    }

    /// "Адвокат", "мой начальник", "друг Лены"; not "был в парке" or "лицо, упоминаемое в контексте".
    static func isRole(_ d: String) -> Bool {
        let words = CorrectionBook.key(d).split { !$0.isLetter }.map(String.init)
        guard (1...4).contains(words.count), d.count <= 32 else { return false }
        // "Женщина" is not "жена", "мужчина" not "муж".
        return words.prefix(2).contains { w in !w.hasPrefix("женщин") && !w.hasPrefix("мужчин") && roles.contains { w.hasPrefix($0) } }
    }

    /// "Лёша, мой адвокат, сказал…" for "адвокат".
    private static func heard(_ role: String, in text: String) -> Bool {
        let said = PromiseRules.words(text)
        return PromiseRules.words(role).contains { w in w.count > 2 && roles.contains { w.hasPrefix($0) } && said.contains { $0.hasPrefix(PromiseRules.stem(w)) } }
    }

    private static let roles = """
    друг подруг прияте коллег начальн директор руковод менедж босс шеф сотрудн партнер партнёр клиент заказчик подрядч исполнит адвокат юрист нотариус судь врач доктор терапевт хирург
    стоматолог психолог психотерап медсестр тренер учител преподав репетитор воспитат няня сосед соседк брат сестр муж жен сын доч мать мам отец пап бабуш дедуш тет дяд племян внук внуч тещ тесть свекр
    зять невест родств парень девушк бывш знаком однокласс однокурс разработ программ дизайн аналитик маркетолог бухгалтер строител мастер водител курьер агент риелтор инвестор основател
    friend colleague coworker co-worker boss manager director partner client customer contractor lawyer attorney notary judge doctor therapist surgeon dentist nurse coach trainer teacher tutor nanny neighbor neighbour
    roommate brother sister husband wife son daughter mother mom father dad grandm grandf aunt uncle nephew niece cousin fiance boyfriend girlfriend ex- developer engineer designer analyst accountant plumber electrician driver agent
    realtor investor founder landlord
    """.split(whereSeparator: \.isWhitespace).map(String.init)

    /// Which of the two is probably another spelling of the other.
    static func duplicate(_ a: PeopleGraph.Node, _ b: PeopleGraph.Node) -> (from: PeopleGraph.Node, to: PeopleGraph.Node)? {
        let x = a.id.split(separator: " ").map(String.init), y = b.id.split(separator: " ").map(String.init)
        guard let f = x.first, let g = y.first else { return nil }
        if x.count != y.count, x.count == 1 || y.count == 1, f == g || short(f, g) { return x.count < y.count ? (a, b) : (b, a) }
        guard x.count == y.count, x.dropFirst().elementsEqual(y.dropFirst()) else { return nil }
        if short(f, g) { return a.recordings < b.recordings ? (a, b) : (b, a) }
        // "Алег" and "Олег": one letter apart, and only one of them is a name people have.
        guard f.count > 3, CorrectionBook.looksMisheard(f, g), PersonName.isKnown(f) != PersonName.isKnown(g) else { return nil }
        return PersonName.isKnown(f) ? (b, a) : (a, b)
    }

    private static let shorts: [Set<String>] = """
    александр саша шура|александра саша|алексей леша|анастасия настя|анатолий толя|анна аня|антонина тоня|артем тема|борис боря|валентина валя|валерий валера|
    василий вася|виктор витя|виктория вика|владимир вова володя|владислав влад|вячеслав слава|галина галя|геннадий гена|георгий гоша|григорий гриша|
    даниил даня данил|дарья даша|дмитрий дима|евгений женя|евгения женя|екатерина катя|елена лена|елизавета лиза|иван ваня|ирина ира|константин костя|
    ксения ксюша|леонид леня|людмила люда|любовь люба|маргарита рита|мария маша|михаил миша|надежда надя|наталья наташа|николай коля|ольга оля|павел паша|
    петр петя|роман рома|светлана света|семен сема|сергей сережа|софья соня|софия соня|станислав стас|степан степа|татьяна таня|федор федя|эдуард эдик|юлия юля|юрий юра|яков яша|
    michael mike|robert rob bob bobby|william will bill billy|james jim jimmy|john johnny jack|thomas tom tommy|daniel dan danny|matthew matt|nicholas nick|anthony tony|steven steve|stephen steve|gregory greg|edward ed eddie ted|
    joseph joe|joshua josh|jacob jake|zachary zach zack|benjamin ben|samuel sam|alexander alex|christopher chris|andrew andy drew|richard rich rick dick|timothy tim|kenneth ken|jeffrey jeff|david dave|charles charlie chuck|patrick pat|
    katherine kate katie kathy|catherine cathy kate|elizabeth liz lizzie beth betty|jennifer jen jenny|jessica jess jessie|rebecca becky|susan sue susie|margaret maggie meg peggy|samantha sam|victoria vicky tori|patricia pat patty|alexandra alex|deborah deb debbie|christina tina chris|amanda mandy|pamela pam
    """.split(separator: "|").map { Set($0.split(whereSeparator: \.isWhitespace).map(String.init)) }

    private static func short(_ a: String, _ b: String) -> Bool { a != b && shorts.contains { $0.contains(a) && $0.contains(b) } }
}

/// Everything known, one JSON object per line, ready for training or for another program.
enum GraphDataset {
    static func lines(_ graph: PeopleGraph, _ sources: [GraphSource], answers: [String: GraphAnswer]) -> String {
        let iso = ISO8601DateFormatter()
        var out: [[String: Any]] = []
        for n in graph.nodes { out.append(["type": "node", "id": n.id, "name": n.name, "kind": n.kind.rawValue, "detail": n.detail, "recordings": n.recordings, "last": iso.string(from: n.last)]) }
        for l in graph.links {
            out.append(["type": "link", "a": l.a, "b": l.b, "talks": l.talks, "mentions": l.mentions, "together": l.together, "a_owes": l.owes, "b_owes": l.owed,
                        "confirmed": l.confirmed, "evidence": l.evidence.map { ["recording": $0.recordingID.uuidString, "quote": $0.quote, "start": $0.start as Any? ?? NSNull()] as [String: Any] }])
        }
        for s in sources {
            for (p, open) in s.promises {
                out.append(["type": "promise", "recording": s.id.uuidString, "speaker": s.speaker?.raw ?? "", "mine": p.mine, "person": p.person, "quote": p.quote,
                            "due": p.due.map { iso.string(from: $0) } ?? "", "open": open])
            }
        }
        for a in answers.values.sorted(by: { $0.date < $1.date }) where a.verdict != .later {
            out.append(["type": "answer", "id": a.id, "question": a.question, "verdict": a.verdict.rawValue, "quote": a.quote ?? "", "date": iso.string(from: a.date)])
        }
        return out.compactMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys, .withoutEscapingSlashes]) }
            .map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n") + "\n"
    }
}
