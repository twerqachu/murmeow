import Foundation

/// "сегодня", "вчера", "3 дня назад", "2 недели назад": how long ago something happened, the way people say it.
enum RelativeAge {
    static func short(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        // Whole calendar days: what was said last night is yesterday's, however few hours have passed.
        let from = calendar.startOfDay(for: date), to = calendar.startOfDay(for: now)
        let gap = calendar.dateComponents([.year, .month], from: from, to: to)
        let days = calendar.dateComponents([.day], from: from, to: to).day ?? 0
        if days < 1 { return loc("сегодня") }
        if days == 1 { return loc("вчера") }
        if days < 7 { return loc("\(days) дней назад") }
        if let years = gap.year, years > 0 { return years == 1 ? loc("год назад") : loc("\(years) лет назад") }
        if let months = gap.month, months > 0 { return months == 1 ? loc("месяц назад") : loc("\(months) месяцев назад") }
        return days < 14 ? loc("неделю назад") : loc("\(days / 7) недель назад")
    }
}
