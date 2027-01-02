import Observation
import SwiftUI

/// Everything the user can change about the look and the visible features.
/// Produced by the local LLM from a plain-language prompt, or edited by hand.
struct AppStyle: Codable, Equatable {
    enum FontChoice: String, Codable, CaseIterable, Identifiable {
        case system, serif, rounded, mono
        var id: String { rawValue }
        var title: String {
            switch self {
            case .system: loc("Системный")
            case .serif: loc("С засечками")
            case .rounded: loc("Скруглённый")
            case .mono: loc("Моноширинный")
            }
        }
        var design: Font.Design {
            switch self {
            case .system: .default
            case .serif: .serif
            case .rounded: .rounded
            case .mono: .monospaced
            }
        }
    }

    /// Features that can be hidden. Raw values are what the LLM returns.
    enum Feature: String, Codable, CaseIterable, Identifiable {
        case pixels = "home_pixel_strip"
        case openItems = "home_tasks"
        case tasks, followUps = "follow_ups", moments = "key_moments", entities, tags
        case metrics = "mood_and_importance", perspectives, transcript, picture

        var id: String { rawValue }
        var title: String {
            switch self {
            case .pixels: loc("Полоска из квадратиков")
            case .openItems: loc("Рекомендации в поиске")
            case .tasks: loc("Задачи")
            case .followUps: loc("Фоллоуапы")
            case .moments: loc("Ключевые моменты")
            case .entities: loc("Сущности")
            case .tags: loc("Теги")
            case .metrics: loc("Тональность и важность")
            case .perspectives: loc("Психолог, доктор, собеседник")
            case .transcript: loc("Вкладка «Текст»")
            case .picture: loc("Картинка к записи")
            }
        }
    }

    /// Hex like "#1A1A1A"; nil keeps the monochrome default.
    var accentHex: String?
    var backgroundHex: String?
    var font: FontChoice = .system
    /// 0.85…1.3, applied to the main reading text.
    var textScale: Double = 1
    var hidden: Set<Feature> = []
    /// The prompt that produced this style, shown back to the user.
    var prompt: String = ""
    var note: String = ""

    static let `default` = AppStyle()

    /// Changes whenever anything visual changes; used to rebuild the view tree.
    var renderKey: String {
        "\(accentHex ?? "-")|\(backgroundHex ?? "-")|\(font.rawValue)|\(textScale)|\(hidden.map(\.rawValue).sorted())"
    }
}

extension Font {
    /// Main reading text, scaled by the user's style.
    @MainActor static var reading: Font {
        let s = StyleStore.shared.style
        #if os(macOS)
        return .system(size: 13.5 * s.textScale, design: s.font.design)
        #else
        // Grows with the system's text size.
        return .system(.body, design: s.font.design).scaled(by: s.textScale)
        #endif
    }

    /// The big title of a page; on the iPhone it grows with the system's text size too.
    static var pageTitle: Font {
        #if os(macOS)
        .system(size: 30, weight: .semibold)
        #else
        .system(.largeTitle, weight: .semibold).scaled(by: 30.0 / 34)
        #endif
    }
}

@MainActor
@Observable
final class StyleStore {
    static let shared = StyleStore()
    private static let key = "ui.style"

    private(set) var style: AppStyle

    private init() {
        style = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AppStyle.self, from: $0) } ?? .default
    }

    func set(_ s: AppStyle) {
        style = s
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: Self.key)
    }

    func update(_ change: (inout AppStyle) -> Void) {
        var s = style
        change(&s)
        set(s)
    }

    func isHidden(_ f: AppStyle.Feature) -> Bool { style.hidden.contains(f) }

    var accent: Color? { style.accentHex.flatMap(Color.init(hex:)) }
    var background: Color? { style.backgroundHex.flatMap(Color.init(hex:)) }
}

extension Color {
    init?(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }
}

/// Turns a plain-language request ("тёплый, как бумажный блокнот, без психолога") into an AppStyle.
enum StyleDesigner {
    static func design(from prompt: String, current: AppStyle, engine: LLMEngine) async throws -> AppStyle {
        let features = AppStyle.Feature.allCases.map(\.rawValue).joined(separator: ", ")
        let system = """
        You configure the look of a minimalist voice-notes app from the user's wish. The default look is \
        monochrome: black ink on white paper, hairlines, system font. Change only what the user asks for. \
        Pick colours with good contrast (text stays readable). Reply with ONE JSON object:
        {
          "accent": "#RRGGBB for buttons, lines and highlights, or null to keep black/white",
          "background": "#RRGGBB page background, or null to keep the system white/black",
          "font": "system|serif|rounded|mono",
          "text_scale": 0.85 to 1.3,
          "hide": ["features to hide, only from: \\(features)"],
          "show": ["features to show again, from the same list"],
          "note": "one short sentence in Russian describing what you changed"
        }
        Current: accent \\(current.accentHex ?? "null"), background \\(current.backgroundHex ?? "null"), \\
        font \\(current.font.rawValue), text_scale \\(current.textScale), hidden [\\(current.hidden.map(\\.rawValue).joined(separator: ", "))].
        """
        let o = try await engine.analyze(system: system, user: prompt, onProgress: { _ in })
        var s = current
        s.prompt = prompt
        if o.keys.contains("accent") { s.accentHex = validHex(o["accent"]) }
        if o.keys.contains("background") { s.backgroundHex = validHex(o["background"]) }
        if let f = (o["font"] as? String).flatMap({ AppStyle.FontChoice(rawValue: $0.lowercased()) }) { s.font = f }
        if let n = (o["text_scale"] as? NSNumber)?.doubleValue { s.textScale = min(1.3, max(0.85, n)) }
        for name in o["hide"] as? [String] ?? [] { if let f = AppStyle.Feature(rawValue: name) { s.hidden.insert(f) } }
        for name in o["show"] as? [String] ?? [] { if let f = AppStyle.Feature(rawValue: name) { s.hidden.remove(f) } }
        s.note = (o["note"] as? String) ?? ""
        return s
    }

    private static func validHex(_ v: Any?) -> String? {
        guard let s = v as? String, Color(hex: s) != nil else { return nil }
        return s.hasPrefix("#") ? s.uppercased() : "#" + s.uppercased()
    }
}
