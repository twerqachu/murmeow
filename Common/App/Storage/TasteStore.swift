import Foundation
import Observation

/// The taste learned so far, kept in step with the log of reactions and the skipped questions.
@MainActor
@Observable
final class TasteStore {
    static let shared = TasteStore()
    private(set) var taste = Taste()
    /// Nothing before this counts: the user wanted a fresh start.
    private(set) var since = Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: key))

    @ObservationIgnored private static let key = "taste.since"

    private init() { reload() }

    func reload() {
        let fresh = Taste(FeedbackLog.events(), since: since)
        if fresh != taste { taste = fresh }
    }

    /// The answers themselves stay; only what was concluded from them goes.
    func startOver() {
        since = .now
        UserDefaults.standard.set(since.timeIntervalSince1970, forKey: Self.key)
        reload()
    }

    // MARK: Questions

    private var questions: [FollowUp.Question] { FollowUpStore.shared.all.values.flatMap(\.questions) }

    var silentUntil: Date? { Taste.silentUntil(questions, since: since) }
    /// After three skipped in a row one question at a time is plenty.
    var asksLess: Bool { Taste.skippedInARow(questions, since: since).count >= 3 }

    var quietNotebooks: [Notebook] {
        let all = FollowUpStore.shared.all
        return NotebookStore.shared.notebooks.filter { n in !n.isLife && Taste.isQuiet(n.entries.flatMap { all[$0.recording]?.questions ?? [] }, since: since) }
    }

    // MARK: In words

    /// For the user to read and take back.
    var lines: [String] {
        var out = quietNotebooks.map { loc("Не спрашиваю о записях из блокнота «\($0.name)»") }
        if asksLess { out.append(loc("Спрашиваю реже: последние вопросы вы пропустили")) }
        if taste.dislikes.contains(.invented) { out.append(loc("Не предлагаю задач, которых вы не называли сами")) }
        if taste.dislikes.contains(.vague) { out.append(loc("Не предлагаю «обсудить» и «подумать» без срока")) }
        if taste.fewerPromises { out.append(loc("Обещания в ваших заметках показываю, только если назван день или сказано «обещаю»")) }
        return out
    }
}
