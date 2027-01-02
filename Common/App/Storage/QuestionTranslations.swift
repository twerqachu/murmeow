import Foundation
import Observation

/// Questions are thought up in the language of the recording, but asked in the language of the interface. The original
/// stays what a question is known by; this is only what is shown.
@MainActor
@Observable
final class QuestionTranslations {
    static let shared = QuestionTranslations()

    /// By language, then by original.
    private var all: [String: [String: String]] = [:]
    @ObservationIgnored private let url = FileStore.root.appending(path: "question-translations.json")

    private init() {
        if let data = try? Data(contentsOf: url), let s = try? JSONDecoder().decode([String: [String: String]].self, from: data) { all = s }
    }

    private static var language: String { UILanguage.isRussian ? "ru" : "en" }

    static func isForeign(_ question: String) -> Bool { FollowUpWriter.isCyrillic(question) != UILanguage.isRussian }

    /// nil while a question in another language is not translated yet.
    subscript(question: String) -> String? { Self.isForeign(question) ? all[Self.language]?[question] ?? Chapter.Aspect.twin(of: question) : question }

    /// For questions that are on the screen anyway.
    func shown(_ question: String) -> String { self[question] ?? question }

    /// Tasks are answered in the same way, but they are the words of the recording.
    func shown(_ target: ReplyTarget) -> String { target.kind == .context ? loc("Контекст") : [.memory, .question].contains(target.kind) ? shown(target.text) : target.text }

    func keep(_ text: String, for question: String) {
        all[Self.language, default: [:]][question] = text
        try? JSONEncoder().encode(all).write(to: url, options: .atomic)
    }
}

extension Chapter.Aspect {
    /// The same ready-made question in the other language.
    static func twin(of question: String) -> String? {
        for a in allCases {
            let ru = a.spare(russian: true), en = a.spare(russian: false)
            if let i = ru.firstIndex(of: question) { return en[i] }
            if let i = en.firstIndex(of: question) { return ru[i] }
        }
        return nil
    }

    /// When a translation has failed: less to the point, but in the right language.
    func plain(russian: Bool) -> String { spare(russian: russian)[0] }
}

extension FollowUp.Gap {
    func plain(russian: Bool) -> String {
        switch self {
        case .outcome: russian ? "Чем это закончилось?" : "How did it turn out?"
        case .reason: russian ? "Почему вы так решили?" : "Why did you decide that?"
        case .who: russian ? "О ком или о чём здесь речь?" : "Who or what is this about?"
        case .plan: russian ? "Что вы решили с этим делать?" : "What have you decided to do about it?"
        case .feeling: russian ? "Что вы тогда почувствовали?" : "What did you feel then?"
        }
    }
}
