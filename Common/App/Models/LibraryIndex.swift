import Foundation

/// What the dashboard can narrow the library by.
enum Facet: Hashable, Identifiable {
    enum Mark: String, CaseIterable {
        case favorite, important, tasks
        var title: String {
            switch self {
            case .favorite: loc("Избранное")
            case .important: loc("Важное")
            case .tasks: loc("С задачами")
            }
        }
    }

    case mark(Mark)
    case person(String), tag(String), emotion(String), day(Date), entity(RecordingAnalysis.EntityKind, String)

    var id: Self { self }

    var label: String {
        switch self {
        case .person(let s), .emotion(let s), .entity(_, let s): s
        case .tag(let s): "#" + s
        case .mark(let m): m.title
        case .day(let d): d.formatted(.dateTime.day().month(.wide).locale(LibraryIndex.locale))
        }
    }
}

/// One recording, decoded once: the stored JSON is too slow to re-read on every keystroke.
struct RecordingDigest: Identifiable {
    struct Line { var start: Double; var text: String; var folded: String }

    var id: UUID
    var title: String
    var createdAt: Date
    var duration: Double
    var facets: Set<String>
    var people: [(name: String, role: String)] = []
    var entities: [(kind: RecordingAnalysis.EntityKind, name: String)] = []
    var tags: [String] = []
    var emotions: [String] = []
    var openItems = 0
    /// Still open, as the user sees them.
    var promises: [Promise] = []
    var sentiment: Double?
    var importance: Int?
    var tldr = ""
    /// The title of the recording it was added to.
    var parent: String?
    /// Still to be answered.
    var asked: String?
    var lines: [Line] = []
    /// Everything searchable except the transcript.
    private var folded: String

    init(id: UUID, title: String, createdAt: Date, duration: Double, transcript: Transcript?, analysis: RecordingAnalysis?,
         states: [String: ItemState] = [:], speaker: String? = nil, promises: [Promise] = [], favorite: Bool = false, added: [String] = [], parent: String? = nil, asked: String? = nil) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.duration = duration
        self.parent = parent
        self.asked = asked
        var words = [title]
        if let a = analysis {
            for e in a.entities where !e.name.trimmingCharacters(in: .whitespaces).isEmpty {
                if e.kind == .person { people.append((e.name, e.detail)) } else { entities.append((e.kind, e.name)) }
            }
            tags = a.tags.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "# ")) }.filter { !$0.isEmpty }
            emotions = a.sentiment.emotions
            sentiment = a.sentiment.score
            importance = a.importance
            tldr = a.tldr
            var items: [(ItemKind, String)] = a.actionItems.map { (.action, $0) }
            items += a.followUps.map { (.followUp, $0) }
            openItems = items.filter { kind, text in
                let s = states[ItemState.key(kind, text)] ?? ItemState()
                return !s.done && s.rating != -1
            }.count
            words.append(a.tldr)
            for part in [a.summary, a.actionItems, a.followUps, tags, emotions] { words += part }
            for e in a.entities { words += [e.name, e.detail] }
        }
        // What was told later belongs to it as well.
        words += added + [asked].compactMap(\.self)
        self.promises = promises
        // A sender or someone who owes something counts even when the analysis left them out.
        for n in [speaker ?? ""] + promises.map(\.person) where !n.isEmpty && !people.contains(where: { LibraryIndex.key(.person($0.name)) == LibraryIndex.key(.person(n)) }) {
            people.append((n, ""))
            words.append(n)
        }
        folded = LibraryIndex.fold(words.joined(separator: "\n"))
        lines = (transcript?.segments ?? []).map { Line(start: $0.start, text: $0.text.trimmingCharacters(in: .whitespaces), folded: LibraryIndex.fold($0.text)) }
        var keys: Set<String> = [LibraryIndex.key(.day(createdAt))]
        for p in people { keys.insert(LibraryIndex.key(.person(p.name))) }
        for t in tags { keys.insert(LibraryIndex.key(.tag(t))) }
        for e in emotions { keys.insert(LibraryIndex.key(.emotion(e))) }
        for e in entities { keys.insert(LibraryIndex.key(.entity(e.kind, e.name))) }
        if favorite { keys.insert(LibraryIndex.key(.mark(.favorite))) }
        if (importance ?? 0) >= 7 { keys.insert(LibraryIndex.key(.mark(.important))) }
        if analysis?.actionItems.isEmpty == false { keys.insert(LibraryIndex.key(.mark(.tasks))) }
        facets = keys
    }

    /// Every word must occur somewhere in the recording.
    func matches(_ words: [String]) -> Bool {
        words.allSatisfy { w in folded.contains(w) || lines.contains { $0.folded.contains(w) } }
    }

    /// Where the query was found: a transcript line when the words are there, else the TL;DR.
    func snippet(_ words: [String]) -> String {
        if !words.isEmpty, let line = lines.first(where: { l in words.contains { l.folded.contains($0) } }) {
            return "[\(TimeFormat.short(line.start))] \(line.text)"
        }
        return tldr.isEmpty ? lines.map(\.text).joined(separator: " ") : tldr
    }
}

/// Counts over a set of recordings: the numbers, people, tags and dates of the dashboard.
struct LibraryIndex {
    struct Count: Identifiable {
        var facet: Facet
        var detail = ""
        var count = 0
        /// Open promises to this person and from them.
        var mine = 0
        var theirs = 0
        var last = Date.distantPast
        var id: Facet { facet }
    }

    static let locale = UILanguage.locale
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.locale = locale
        c.firstWeekday = UILanguage.isRussian ? 2 : Calendar.current.firstWeekday
        return c
    }()

    var recordings: [RecordingDigest]
    var people: [Count] = []
    var tags: [Count] = []
    var emotions: [Count] = []
    var entities: [(kind: RecordingAnalysis.EntityKind, items: [Count])] = []
    var days: [Date: Int] = [:]
    var duration = 0.0
    var openItems = 0
    /// Average tone; nil when nothing has been analysed.
    var sentiment: Double?

    init(_ all: [RecordingDigest], query: String = "", facets: [Facet] = []) {
        let words = Self.words(query), keys = facets.map(Self.key)
        recordings = all.filter { r in keys.allSatisfy(r.facets.contains) && r.matches(words) }

        var found: [String: Count] = [:]
        for r in recordings {
            duration += r.duration
            openItems += r.openItems
            days[Self.calendar.startOfDay(for: r.createdAt), default: 0] += 1
            // A name repeated inside one recording counts once.
            var seen = Set<String>()
            func add(_ facet: Facet, _ detail: String = "") {
                let key = Self.key(facet)
                var c = found[key] ?? Count(facet: facet)
                if seen.insert(key).inserted { c.count += 1 }
                if r.createdAt >= c.last || c.detail.isEmpty, !detail.isEmpty { c.detail = detail }
                c.last = max(c.last, r.createdAt)
                found[key] = c
            }
            r.people.forEach { add(.person($0.name), $0.role) }
            for p in r.promises where !p.person.isEmpty {
                let key = Self.key(.person(p.person))
                if p.mine { found[key]?.mine += 1 } else { found[key]?.theirs += 1 }
            }
            r.tags.forEach { add(.tag($0)) }
            r.emotions.forEach { add(.emotion($0)) }
            r.entities.forEach { add(.entity($0.kind, $0.name)) }
        }
        let tones = recordings.compactMap(\.sentiment)
        sentiment = tones.isEmpty ? nil : tones.reduce(0, +) / Double(tones.count)

        let sorted = found.values.sorted { ($0.count, $0.last, $1.facet.label) > ($1.count, $1.last, $0.facet.label) }
        var byKind: [RecordingAnalysis.EntityKind: [Count]] = [:]
        for c in sorted {
            switch c.facet {
            case .person: people.append(c)
            case .tag: tags.append(c)
            case .emotion: emotions.append(c)
            case .entity(let kind, _): byKind[kind, default: []].append(c)
            case .day, .mark: break
            }
        }
        // Those with something still open come first.
        people = people.filter { $0.mine + $0.theirs > 0 } + people.filter { $0.mine + $0.theirs == 0 }
        entities = RecordingAnalysis.EntityKind.allCases.compactMap { k in byKind[k].map { (k, $0) } }
    }

    static func words(_ query: String) -> [String] { fold(query).split(whereSeparator: \.isWhitespace).map(String.init) }

    /// Case-insensitive, "ё" equals "е".
    static func fold(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "ё", with: "е") }

    static func key(_ f: Facet) -> String {
        func k(_ prefix: String, _ s: String) -> String { prefix + ":" + fold(s.trimmingCharacters(in: .whitespaces)) }
        return switch f {
        case .person(let s): k("person", s)
        case .tag(let s): k("tag", s)
        case .mark(let m): k("mark", m.rawValue)
        case .emotion(let s): k("emotion", s)
        case .entity(let kind, let s): k(kind.rawValue, s)
        case .day(let d): "day:\(Int(calendar.startOfDay(for: d).timeIntervalSince1970))"
        }
    }
}
