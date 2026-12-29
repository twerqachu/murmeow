import Foundation

/// Something to be reminded of. Found in a recording it is only a question; it is scheduled once the user
/// has said that it was understood correctly.
struct Reminder: Codable, Hashable, Identifiable {
    enum Status: String, Codable { case asked, on, declined, done }

    var id = UUID()
    var recording: UUID
    var promise: UUID?
    /// "Вы → Марина"; empty when it is about nobody else.
    var who = ""
    var text: String
    /// The words it comes from and where they sound.
    var quote: String
    var start: Double?
    var end: Double?
    var at: Date
    var status = Status.asked
}

/// What in a recording may be worth a reminder: promises and tasks that name a day, and whatever was asked for in so
/// many words ("напомни", "не забыть").
enum ReminderFinder {
    static let limit = 5

    static func find(recording: UUID, transcript: Transcript?, promises: [Promise], tasks: [TaskQuote], speaker: Speaker?, said: Date,
                     minutes: Int, now: Date = .now, calendar: Calendar = LibraryIndex.calendar) -> [Reminder] {
        var out: [Reminder] = []
        func add(_ quote: String, _ text: String, due: Date?, start: Double?, end: Double?, who: String = "", promise: UUID? = nil) {
            guard !out.contains(where: { CorrectionBook.key($0.quote) == CorrectionBook.key(quote) }) else { return }
            // Asked for without a day: tomorrow, and the user sees it before agreeing.
            guard let day = due ?? (asks(quote) ? calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) : nil),
                  day >= calendar.startOfDay(for: now) else { return }
            out.append(Reminder(recording: recording, promise: promise, who: who, text: text, quote: quote, start: start, end: end,
                                at: moment(day, quote, minutes: minutes, now: now, calendar: calendar)))
        }
        for p in promises { add(p.quote, p.text, due: p.due, start: p.start, end: p.end, who: p.who, promise: p.id) }
        for t in tasks { add(t.quote, t.task, due: DueDate.parse(t.quote, said: said, calendar: calendar), start: t.start, end: nil) }
        // In somebody else's message "напомни" is a request to the user only when it is known who speaks.
        if let transcript, speaker != nil, speaker != .several {
            for s in PromiseFinder.sentences(transcript) where asks(s.text) {
                add(s.text, bare(s.text), due: DueDate.parse(s.text, said: said, calendar: calendar), start: s.start, end: s.end)
            }
        }
        return Array(out.sorted { $0.at < $1.at }.prefix(limit))
    }

    /// "Напомни мне, пожалуйста, купить молоко" → "Купить молоко".
    static func bare(_ text: String) -> String {
        let t = PromiseFinder.tidy(text)
        if English.reads(text) {
            let s = t.replacingOccurrences(of: "^(?i)(?:please |can you |could you )*(?:remind me|don['’]t forget|do not forget|don['’]t let me forget|remember)(?: please)?,? (?:(?:to|about|that) )?", with: "", options: .regularExpression)
            return s.count > 3 ? s.capitalizedFirst : t
        }
        let s = t.replacingOccurrences(of: "^(?i)(?:напомни(?:те|ть)?|не забудь(?:те)?|не забыть)(?:,? мне)?(?:,? пожалуйста)?,? *(?:что |про то,? что )?", with: "", options: .regularExpression)
        return s.count > 3 ? s.capitalizedFirst : t
    }

    /// "Напомни", "не забыть", but not "он напомнил" or "напоминает".
    static func asks(_ text: String) -> Bool {
        let w = PromiseRules.words(text)
        if English.reads(text) {
            let t = " " + w.joined(separator: " ") + " "
            // "You remind me of her" asks for nothing.
            return [" remind me to ", " remind me about ", " remind me that ", " remind me tomorrow ", " remind me on ", " remind me in ", " remind me next ", " remind us ", " don't forget ", " do not forget ", " don't let me forget ", " note to self ", " set a reminder "].contains { t.contains($0) }
                || t.hasPrefix(" remind me ") && !t.hasPrefix(" remind me of ") || t.hasPrefix(" remember to ")
        }
        if w.contains(where: { ["напомни", "напомните", "напомнить", "напоминание", "remind"].contains($0) }) { return true }
        return zip(w, w.dropFirst()).contains { ["не", "don't"].contains($0) && ["забыть", "забудь", "забудьте", "forget"].contains($1) }
    }

    /// The hour that was named, otherwise the usual one; never in the past.
    static func moment(_ day: Date, _ text: String, minutes: Int, now: Date = .now, calendar: Calendar = LibraryIndex.calendar) -> Date {
        let m = time(in: text) ?? minutes
        let at = calendar.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: day) ?? day
        if at > now { return at }
        let evening = calendar.date(bySettingHour: 19, minute: 0, second: 0, of: now) ?? now
        return evening > now ? evening : calendar.date(byAdding: .hour, value: 1, to: now) ?? now
    }

    /// "В 15:30", "в 7 вечера", "в 10 часов"; a bare "в 5" may be anything.
    static func time(in text: String) -> Int? {
        if English.reads(text) { return English.time(in: text) }
        let s = CorrectionBook.key(text)
        guard let re = try? NSRegularExpression(pattern: "(?<![\\p{L}\\p{N}])(?:в|к)\\s+(\\d{1,2})(?::(\\d{2})(?!\\d)|\\s+(утра|дня|вечера|час))"),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        func part(_ i: Int) -> String? { Range(m.range(at: i), in: s).map { String(s[$0]) } }
        guard var h = part(1).flatMap({ Int($0) }), h < 24 else { return nil }
        let minute = part(2).flatMap { Int($0) } ?? 0
        if ["дня", "вечера"].contains(part(3)), h < 12 { h += 12 }
        return minute < 60 ? h * 60 + minute : nil
    }
}
