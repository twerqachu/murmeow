import Foundation

/// What Murmeow still wants to know about one recording and what it has been told since. One question at a time; it
/// ends when nothing important is missing, or when the user would rather not be asked.
struct FollowUp: Codable, Hashable, Identifiable {
    /// What can be missing. Each is asked about once at most.
    enum Gap: String, Codable, CaseIterable { case outcome, reason, who, plan, feeling }

    struct Question: Codable, Hashable, Identifiable {
        var id = UUID()
        var gap: Gap
        var text: String
        var asked = Date()
        var skipped = false
        /// The recording with the answer.
        var answer: UUID?
        /// The answer as a statement that makes sense on its own; nil until it has been read.
        var fact: String?
        /// When it was answered or skipped; earlier versions did not write it down.
        var closed: Date?
        var settled: Date { closed ?? asked }
        var isOpen: Bool { !skipped && answer == nil }
    }

    /// Enough is enough, whatever the model thinks.
    static let most = 3
    static let mostSkipped = 2

    var id: UUID { recording }
    var recording: UUID
    var questions: [Question] = []
    /// Nothing more to ask.
    var isWhole = false
    var checked = Date()

    var open: Question? { questions.first(where: \.isOpen) }
    var answered: [Question] { questions.filter { $0.answer != nil } }
    var facts: [String] { questions.compactMap(\.fact) }
    var hasUnread: Bool { questions.contains { $0.answer != nil && $0.fact == nil } }
    var isExhausted: Bool { answered.count >= Self.most || questions.filter(\.skipped).count >= Self.mostSkipped }

    /// After a question was turned down the next one waits for another day.
    func isDue(now: Date = .now) -> Bool {
        hasUnread || !isWhole && open == nil && now.timeIntervalSince(checked) > 20 * 3600
    }
}

/// A question to answer: about a recording, or from the book about a life.
struct OpenQuestion: Identifiable, Hashable {
    var id: UUID
    var recording: UUID
    var text: String
    var kind: ItemKind
}
