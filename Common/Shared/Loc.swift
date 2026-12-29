import Foundation

/// Words the interface says, in the language of the system. The Russian text is the key; translations are in `Resources/Localizable.xcstrings`.
func loc(_ text: LocalizedStringResource) -> String { String(localized: text) }

enum UILanguage {
    /// The translation in use, "ru" or "en". What the system speaks, or what is chosen for Murmur in its settings.
    static let code = Bundle.main.preferredLocalizations.first ?? "en"
    static var isRussian: Bool { code.hasPrefix("ru") }

    /// "ru" or "en" when chosen for the app alone, "" when it follows the system.
    static var chosen: String {
        get {
            let own = Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0)?["AppleLanguages"] as? [String] }
            return own?.first.map { $0.hasPrefix("ru") ? "ru" : "en" } ?? ""
        }
        set { newValue.isEmpty ? UserDefaults.standard.removeObject(forKey: "AppleLanguages") : UserDefaults.standard.set([newValue], forKey: "AppleLanguages") }
    }
    static let atStart = chosen

    /// Dates and numbers next to that text.
    static let locale: Locale = isRussian ? Locale(identifier: "ru_RU")
        : Locale.current.language.languageCode?.identifier == code ? .current : Locale(identifier: "en_US")
}
