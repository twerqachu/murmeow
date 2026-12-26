import Foundation

/// Words the interface says, in the language of the system. The Russian text is the key; translations are in `Resources/Localizable.xcstrings`.
func loc(_ text: LocalizedStringResource) -> String { String(localized: text) }

enum UILanguage {
    /// The translation in use, "ru" or "en". What the system speaks, or what is chosen for Murmur in its settings.
    static let code = Bundle.main.preferredLocalizations.first ?? "en"
    static var isRussian: Bool { code.hasPrefix("ru") }

    /// Dates and numbers next to that text.
    static let locale: Locale = isRussian ? Locale(identifier: "ru_RU")
        : Locale.current.language.languageCode?.identifier == code ? .current : Locale(identifier: "en_US")
}
