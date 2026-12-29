import Foundation

/// What the user's own reactions say about what is worth offering. Counted, not trained: a few dozen answers are too
/// few for a model, and what was counted can be shown to the user and taken back.
struct Taste: Equatable {
    /// Where a suggested task comes from.
    enum Source: Hashable {
        /// Stands on no words of the recording: advice the model made up.
        case invented
        /// Said, but only "обсудить" or "подумать", with no day.
        case vague
        /// An errand or a day. Never hidden: missing one costs more than a needless line.
        case plain
    }

    private(set) var dislikes: Set<Source> = []
    private(set) var fewerPromises = false

    init(_ events: [FeedbackLog.Event] = [], since: Date = .distantPast) {
        let events = events.filter { $0.ts > since }
        // The latest word on each task counts, however often it was judged.
        var latest: [String: FeedbackLog.Event] = [:]
        for e in events where [.action, .followUp].contains(e.kind) && (e.signal.isPositive || e.signal.isNegative) { latest[CorrectionBook.key(e.text)] = e }
        var count: [Source: (good: Int, all: Int)] = [:]
        for e in latest.values {
            let s = Self.source(e.text, quoted: e.context == Self.quoted)
            count[s, default: (0, 0)].all += 1
            if e.signal.isPositive { count[s]!.good += 1 }
        }
        dislikes = Set(count.filter { $0.key != .plain && $0.value.all >= 5 && $0.value.good * 5 <= $0.value.all }.keys)
        let last = events.filter { $0.kind == .promise }.suffix(10)
        fewerPromises = last.filter(\.signal.isNegative).count >= 8
    }

    /// Context of a judged task that has the user's words under it. Earlier versions did not write it down, and had no such tasks.
    static let quoted = "quoted"

    func hides(_ task: String, quoted: Bool) -> Bool { dislikes.contains(Self.source(task, quoted: quoted)) }

    static func source(_ task: String, quoted: Bool) -> Source {
        guard quoted else { return .invented }
        let first = CorrectionBook.key(task).split { !$0.isLetter }.first.map(String.init) ?? ""
        return soft.contains(where: first.hasPrefix) && !DueDate.isTime(task) ? .vague : .plain
    }

    private static let soft = ["обсуд", "подума", "обдума", "оцени", "рассмотр", "поразмы", "осмысл", "уточни", "discuss", "think", "consider", "reflect", "evaluate", "explore", "clarify"]

    // MARK: Questions about earlier recordings

    /// Questions skipped one after another, up to now.
    static func skippedInARow(_ all: [FollowUp.Question], since: Date = .distantPast) -> [FollowUp.Question] {
        all.filter { !$0.isOpen && $0.settled > since }.sorted { $0.settled > $1.settled }.prefix { $0.skipped && $0.answer == nil }.map(\.self)
    }

    /// Three in a row are a hint: then a day of silence, two, four, at most two weeks. An answer ends it.
    static func silentUntil(_ all: [FollowUp.Question], since: Date = .distantPast) -> Date? {
        let row = skippedInARow(all, since: since)
        guard row.count >= 3, let last = row.first?.settled else { return nil }
        return last.addingTimeInterval(min(14, pow(2, Double(row.count - 3))) * 86400)
    }

    /// Not one answer to three questions about recordings of one notebook: it holds something else than the user's own affairs.
    static func isQuiet(_ about: [FollowUp.Question], since: Date = .distantPast) -> Bool {
        let settled = about.filter { !$0.isOpen && $0.settled > since }
        return settled.count >= 3 && settled.allSatisfy { $0.answer == nil }
    }
}
