import Foundation

/// The words a connection rests on, and where they sound.
struct Evidence: Hashable, Identifiable {
    var id = UUID()
    var recordingID: UUID
    var quote: String
    var start: Double?
    var end: Double?
    var date: Date
}

/// What the graph needs from one recording, prepared once.
struct GraphSource {
    var id: UUID
    var title: String
    var date: Date
    var speaker: Speaker?
    var sentences: [PromiseFinder.Sentence]
    var entities: [RecordingAnalysis.Entity]
    var promises: [(promise: Promise, open: Bool)]
    /// Capitalised words in their base form, and every word by its stem, with the sentences they are in.
    private var names: [String: [Int]] = [:]
    private var stems: [String: [Int]] = [:]

    init(id: UUID, title: String, date: Date, speaker: Speaker?, transcript: Transcript?, entities: [RecordingAnalysis.Entity], promises: [(promise: Promise, open: Bool)]) {
        self.id = id
        self.title = title
        self.date = date
        self.speaker = speaker
        self.entities = entities
        self.promises = promises
        sentences = transcript.map(PromiseFinder.sentences) ?? []
        for (i, s) in sentences.enumerated() {
            for (n, w) in s.text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).enumerated() {
                // Any word is capitalised at the start: "Любой" there is not Люба.
                if w.first?.isUppercase == true, n > 0 || PersonName.base(String(w)) == String(w) { names[CorrectionBook.key(PersonName.base(String(w))), default: []].append(i) }
                stems[PromiseRules.stem(CorrectionBook.key(String(w))), default: []].append(i)
            }
        }
    }

    /// Sentences naming someone. A looser match is only safe for names the analysis found in this very recording.
    func places(of name: String, own: Bool) -> [Int] {
        let words = CorrectionBook.key(name).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 1 }
        guard let first = words.first else { return [] }
        if own { return Array(Set(words.flatMap { stems[PromiseRules.stem($0)] ?? [] })).sorted() }
        // Another Олег is not Олег Северов unless the surname is there too.
        let hits = words.map { Set(names[$0] ?? []) }
        return words.count == 1 ? Array(Set(names[first] ?? [])).sorted() : Array(hits.dropFirst().reduce(hits[0]) { $0.intersection($1) }).sorted()
    }
}

/// Who talks to the user, who mentions whom, who is named together and who owes what.
struct PeopleGraph {
    static let me = "me"

    struct Node: Identifiable, Hashable {
        var id: String
        var name: String
        var kind: RecordingAnalysis.EntityKind
        var detail = ""
        var recordings = 0
        var last = Date.distantPast
    }

    struct Link: Identifiable, Hashable {
        var a: String
        var b: String
        var id: String { Self.id(a, b) }
        /// Voice messages between the two.
        var talks = 0
        /// Times one of them spoke about the other.
        var mentions = 0
        /// Sentences naming both.
        var together = 0
        /// Open promises from `a` to `b` and back.
        var owes = 0
        var owed = 0
        var last = Date.distantPast
        var evidence: [Evidence] = []
        /// The user said so.
        var confirmed = false

        var weight: Int { talks * 2 + mentions + together + (owes + owed) * 2 }
        func other(_ id: String) -> String { a == id ? b : a }
        static func id(_ a: String, _ b: String) -> String { min(a, b) + "|" + max(a, b) }
    }

    private(set) var nodes: [Node] = []
    private(set) var links: [Link] = []

    init() {}

    init(_ sources: [GraphSource], answers: [String: GraphAnswer] = [:]) {
        var nodes: [String: Node] = [:], links: [String: Link] = [:]
        // Everyone ever named, so a name the analysis skipped in one recording is still found there.
        var everyone: [String: String] = [:]
        for s in sources {
            for n in s.entities.filter({ $0.kind == .person }).map(\.name) + [s.speaker?.name ?? ""] + s.promises.map(\.promise.person) where !n.isEmpty {
                everyone[CorrectionBook.key(n)] = everyone[CorrectionBook.key(n)] ?? n
            }
        }

        func link(_ a: String, _ b: String, _ date: Date, _ e: Evidence?, _ change: (inout Link) -> Void) {
            guard a != b else { return }
            let id = Link.id(a, b)
            var l = links[id] ?? Link(a: min(a, b), b: max(a, b))
            change(&l)
            l.last = max(l.last, date)
            if let e, l.evidence.count < 4, !l.evidence.contains(where: { $0.quote == e.quote }) { l.evidence.append(e) }
            links[id] = l
        }

        for s in sources.sorted(by: { $0.date > $1.date }) {
            func evidence(_ i: Int?) -> Evidence? {
                i.map { Evidence(recordingID: s.id, quote: s.sentences[$0].text, start: s.sentences[$0].start, end: s.sentences[$0].end, date: s.date) }
            }
            var present: [String: [Int]] = [:]
            func add(_ name: String, _ kind: RecordingAnalysis.EntityKind, _ detail: String, _ places: [Int]) {
                let key = CorrectionBook.key(name)
                guard !key.isEmpty, key != PeopleGraph.me, present[key] == nil else { return }
                present[key] = places
                var n = nodes[key] ?? Node(id: key, name: name, kind: kind)
                n.recordings += 1
                // "Пётр" over "Петр".
                if name.contains("ё"), !n.name.contains("ё") { n.name = name }
                if n.detail.isEmpty { n.detail = detail }
                n.last = max(n.last, s.date)
                nodes[key] = n
            }
            if let n = s.speaker?.name { add(n, .person, s.entities.first { CorrectionBook.key($0.name) == CorrectionBook.key(n) }?.detail ?? "", []) }
            for e in s.entities where [.person, .organization, .product].contains(e.kind) { add(e.name, e.kind, e.detail, s.places(of: e.name, own: true)) }
            for (key, name) in everyone where present[key] == nil {
                let found = s.places(of: name, own: false)
                if !found.isEmpty { add(name, .person, "", found) }
            }
            for (p, _) in s.promises where !p.person.isEmpty { add(p.person, .person, "", []) }

            // Who is speaking, if anybody knows.
            let voice: String? = switch s.speaker {
            case nil: nil
            case .me?, .several?: PeopleGraph.me
            case .person(let n)?: CorrectionBook.key(n)
            }
            if let voice, voice != PeopleGraph.me { link(voice, PeopleGraph.me, s.date, nil) { $0.talks += 1 } }
            for (key, places) in present where key != voice {
                if let voice, nodes[key]?.kind == .person { link(voice, key, s.date, evidence(places.first)) { $0.mentions += max(1, places.count) } }
            }
            let keys = present.keys.sorted()
            for (i, a) in keys.enumerated() {
                for b in keys[(i + 1)...] where nodes[a]?.kind == .person || nodes[b]?.kind == .person {
                    // "Олег" is heard inside every "Олег Северов".
                    if a.split(separator: " ").first == b.split(separator: " ").first { continue }
                    let both = Set(present[a]!).intersection(present[b]!).sorted()
                    if !both.isEmpty { link(a, b, s.date, evidence(both.first)) { $0.together += both.count } }
                }
            }
            for (p, open) in s.promises where !p.person.isEmpty {
                let who = CorrectionBook.key(p.person)
                link(PeopleGraph.me, who, s.date, Evidence(recordingID: s.id, quote: p.quote, start: p.start, end: p.end, date: s.date)) {
                    guard open else { return }
                    // `a` owes when the debtor sorts first.
                    if ($0.a == PeopleGraph.me) == p.mine { $0.owes += 1 } else { $0.owed += 1 }
                }
            }
        }

        for id in links.keys {
            switch answers["link:" + id]?.verdict {
            case .no: links[id] = nil
            case .yes: links[id]?.confirmed = true
            default: break
            }
        }
        self.links = links.values.sorted { ($0.weight, $0.last, $1.id) > ($1.weight, $1.last, $0.id) }
        self.nodes = nodes.values.sorted { ($0.recordings, $0.last, $1.id) > ($1.recordings, $1.last, $0.id) }
    }

    func node(_ id: String) -> Node? { nodes.first { $0.id == id } }
    func links(of id: String) -> [Link] { links.filter { $0.a == id || $0.b == id } }
    func name(_ id: String) -> String { id == Self.me ? loc("Вы") : node(id)?.name ?? id }

    // MARK: Picture

    /// The best connected ones; a picture of everybody says nothing.
    func core(limit: Int = 14) -> (nodes: [Node], links: [Link]) {
        var weight: [String: Int] = [:]
        for l in links { weight[l.a, default: 0] += l.weight; weight[l.b, default: 0] += l.weight }
        let top = nodes.filter { weight[$0.id] != nil || $0.kind == .person }
            .sorted { (weight[$0.id] ?? 0, $0.recordings, $1.id) > (weight[$1.id] ?? 0, $1.recordings, $0.id) }.prefix(limit)
        let ids = Set(top.map(\.id)).union([Self.me])
        return (Array(top), links.filter { ids.contains($0.a) && ids.contains($0.b) })
    }

    /// Positions in a unit square with the user in the middle. The same graph always looks the same.
    /// Several starts are tried and the clearest picture wins: circles apart, lines clear of other circles.
    static func layout(_ nodes: [Node], _ links: [Link], aspect: Double) -> [String: CGPoint] {
        let ids = [me] + nodes.map(\.id)
        guard ids.count > 1 else { return [me: CGPoint(x: 0.5, y: 0.5)] }
        let index = Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, $0) })
        let pairs = links.compactMap { l in index[l.a].flatMap { a in index[l.b].map { (a, $0) } } }
        var best: (cost: Double, at: [SIMD2<Double>]) = (.infinity, [])
        for start in 0..<10 {
            let at = settle(ids.count, pairs, aspect: aspect, turn: Double(start) * 0.63)
            let c = cost(at, pairs)
            if c < best.cost { best = (c, at) }
            if c == 0 { break }
        }
        return Dictionary(uniqueKeysWithValues: ids.enumerated().map { ($1, CGPoint(x: best.at[$0].x / aspect + 0.5, y: best.at[$0].y + 0.5)) })
    }

    private static let apart = 0.27, clear = 0.11

    /// How far `p` is from the line, if it is beside it.
    private static func offset(_ p: SIMD2<Double>, _ a: SIMD2<Double>, _ b: SIMD2<Double>) -> SIMD2<Double>? {
        let v = b - a, t = ((p - a) * v).sum() / max(0.0001, (v * v).sum())
        return t > 0 && t < 1 ? p - a - v * t : nil
    }

    private static func length(_ v: SIMD2<Double>) -> Double { (v * v).sum().squareRoot() }

    private static func cost(_ at: [SIMD2<Double>], _ pairs: [(Int, Int)]) -> Double {
        var c = 0.0
        for i in at.indices { for j in at.indices where j > i { c += max(0, apart - length(at[i] - at[j])) * 3 } }
        for (a, b) in pairs { for k in at.indices where k != a && k != b { if let o = offset(at[k], at[a], at[b]) { c += max(0, clear - 0.02 - length(o)) } } }
        return c
    }

    private static func settle(_ n: Int, _ pairs: [(Int, Int)], aspect: Double, turn: Double) -> [SIMD2<Double>] {
        var at = [SIMD2<Double>(0, 0)]
        for i in 1..<n {
            // Sunflower order spreads any number of points evenly.
            let r = 0.32 + 0.16 * Double(i) / Double(n), angle = Double(i) * 2.399963 + turn
            at.append([r * cos(angle) * aspect, r * sin(angle)])
        }
        let ideal = 0.95 * (aspect / Double(n)).squareRoot(), steps = 220
        for step in 0..<steps {
            var move = [SIMD2<Double>](repeating: [0, 0], count: n)
            for i in 0..<n {
                for j in 0..<n where i != j {
                    let v = at[i] - at[j], d = max(0.01, length(v))
                    move[i] += v / d * (ideal * ideal / d + max(0, apart - d) * 12)
                }
            }
            for (i, j) in pairs {
                let v = at[i] - at[j], d = max(0.01, length(v)), pull = v / d * (d * d / ideal * 0.7)
                move[i] -= pull
                move[j] += pull
                // A line running through someone else's circle would look like a connection with them.
                for k in 0..<n where k != i && k != j {
                    guard let o = offset(at[k], at[i], at[j]) else { continue }
                    let d = length(o)
                    guard d < clear else { continue }
                    let push = (d > 0.001 ? o / d : SIMD2(-v.y, v.x) / max(0.01, length(v))) * (clear - d) * 24
                    move[k] += push
                    // The user stays in the middle, so there the line has to give way.
                    move[i] -= push / 2
                    move[j] -= push / 2
                }
            }
            let heat = 0.05 * (1 - Double(step) / Double(steps))
            for i in 1..<n {
                let d = max(0.0001, length(move[i]))
                at[i] += move[i] / d * min(d, heat)
                at[i] = [min(aspect / 2, max(-aspect / 2, at[i].x)), min(0.5, max(-0.5, at[i].y))]
            }
        }
        return at
    }
}
