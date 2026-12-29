import Observation
import SwiftUI

/// Whole features that can be switched off; questions stay off until they are good enough. Apart from the style,
/// so that a style reset does not change them. Everything already collected is kept and returns with the switch.
@MainActor
@Observable
final class Blocks {
    static let shared = Blocks()
    nonisolated static let questionsKey = "show.questions", tasksKey = "show.tasks"

    /// "Всё ли так?", the quiz, and "Чей это голос?" that comes by itself.
    var questions: Bool { didSet { UserDefaults.standard.set(questions, forKey: Self.questionsKey) } }
    /// Tasks, follow-ups and promises. On unless switched off.
    var tasks: Bool { didSet { UserDefaults.standard.set(tasks, forKey: Self.tasksKey) } }

    private init() {
        questions = UserDefaults.standard.bool(forKey: Self.questionsKey)
        tasks = Self.exportsTasks
    }

    nonisolated static var exportsTasks: Bool { UserDefaults.standard.object(forKey: tasksKey) == nil || UserDefaults.standard.bool(forKey: tasksKey) }
}
