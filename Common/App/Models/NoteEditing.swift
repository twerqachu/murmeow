import Foundation

/// What the buttons over the keyboard do to the text. Ranges are counted as the text view counts them.
struct NoteEdit: Equatable {
    var text: String
    var range: NSRange

    init(_ text: String, _ range: NSRange) { (self.text, self.range) = (text, range) }

    private var ns: NSString { text as NSString }

    /// Bold and the like: on, or off when it is there already. Every line gets marks of its own, inside the mark of a list
    /// and without the spaces around: across lines, or beside a space, they would mean nothing.
    func wrapped(_ mark: String) -> NoteEdit {
        let n = (mark as NSString).length, end = NSMaxRange(range), chosen = ns.substring(with: range)
        if Self.closes(ns.substring(to: range.location).reversed(), mark), Self.closes(ns.substring(from: end), mark) {
            return NoteEdit(ns.replacingCharacters(in: NSRange(location: range.location - n, length: range.length + 2 * n), with: chosen), NSRange(location: range.location - n, length: range.length))
        }
        guard range.length > 0 else { return NoteEdit(ns.replacingCharacters(in: range, with: mark + mark), NSRange(location: range.location + n, length: 0)) }

        // Half of a pair right beside what is chosen belongs to it.
        if ["**", "~~"].contains(mark) {
            // Hidden marks are so narrow that the pointer can get between their two signs.
            func splits(_ i: Int) -> Bool { i > 0 && i < ns.length && ns.substring(with: NSRange(location: i - 1, length: 2)) == mark }
            if range.length > 0, splits(range.location) || splits(end) {
                let start = splits(range.location) ? range.location - 1 : range.location, stop = splits(end) ? end + 1 : end
                return NoteEdit(text, NSRange(location: start, length: stop - start)).wrapped(mark)
            }
            let line = ns.lineRange(for: range), isOdd = { (s: String) in s.components(separatedBy: mark).count % 2 == 0 }
            let before = ns.substring(with: NSRange(location: line.location, length: range.location - line.location)), after = ns.substring(with: NSRange(location: end, length: NSMaxRange(line) - end))
            let left = before.hasSuffix(mark) && isOdd(before) ? n : 0, right = after.hasPrefix(mark) && isOdd(after) ? n : 0
            if left + right > 0 { return NoteEdit(text, NSRange(location: range.location - left, length: range.length + left + right)).wrapped(mark) }
        }

        let isMany = chosen.contains("\n")
        var lines = chosen.components(separatedBy: "\n").enumerated().map { i, l -> (lead: String, words: String, tail: String) in
            let isWhole = i > 0 || startsLine
            let m = isWhole ? l.prefixMatch(of: /\s*(?:#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+[.)] |> )?\s*/) : l.prefixMatch(of: /\s*/)
            let lead = m.map { String($0.0) } ?? "", rest = l.dropFirst(lead.count), tail = String(rest.reversed().prefix { $0.isWhitespace }.reversed())
            let words = String(rest.dropLast(tail.count))
            // Fences, rules and tables are no words.
            if words.isEmpty || isWhole && (words.hasPrefix("```") || words.hasPrefix("|") || words.allSatisfy { $0 == "-" }) { return (l, "", "") }
            return (lead, words, tail)
        }
        guard lines.contains(where: { !$0.words.isEmpty }) else { return self }
        let isOff = lines.allSatisfy { $0.words.isEmpty || Self.isWrapped($0.words, mark) }
        for i in lines.indices where !lines[i].words.isEmpty {
            let w = lines[i].words
            if isOff { lines[i].words = String(w.dropFirst(mark.count).dropLast(mark.count)) } else if !Self.isWrapped(w, mark) {
                // Marks inside, or half of a pair that began in another line, would break the new pair. "a == b" is no mark.
                let bare = ["**", "~~"].contains(mark) ? w.replacing(mark, with: "") : w
                lines[i].words = bare.isEmpty ? "" : mark + bare + mark
            }
        }
        let done = lines.map { $0.lead + $0.words + $0.tail }.joined(separator: "\n"), text = ns.replacingCharacters(in: range, with: done)
        if isMany { return NoteEdit(text, NSRange(location: range.location, length: (done as NSString).length)) }
        let inside = isOff ? 0 : n
        return NoteEdit(text, NSRange(location: range.location + (lines[0].lead as NSString).length + inside, length: (lines[0].words as NSString).length - 2 * inside))
    }

    /// Whether the text goes on with this mark. Of the stars one is for italic and two for bold.
    private static func closes(_ s: some Sequence<Character>, _ mark: String) -> Bool {
        guard mark.first == "*" else { return s.prefix(mark.count).elementsEqual(mark) }
        let stars = s.prefix(3).prefix { $0 == "*" }.count
        return mark.count == 1 ? stars % 2 == 1 : stars >= 2
    }

    private static func isWrapped(_ s: String, _ mark: String) -> Bool {
        s.count > 2 * mark.count && closes(s, mark) && closes(s.reversed(), mark) && !s.dropFirst(mark.count).dropLast(mark.count).trimmingCharacters(in: ["*"]).contains(mark)
    }

    /// Every chosen line gets this in front, in place of another mark; taken off when all have it.
    func marked(_ mark: String) -> NoteEdit {
        let all = ns.lineRange(for: range)
        var lines = ns.substring(with: all).components(separatedBy: "\n")
        let tail = lines.count > 1 && lines.last == ""
        if tail { lines.removeLast() }
        func bare(_ l: String) -> (indent: String, rest: String) {
            let m = l.wholeMatch(of: /(\s*)(?:#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+[.)] |> )?(.*)/)!
            return (String(m.1), String(m.2))
        }
        let off = lines.allSatisfy { $0.drop { $0 == " " || $0 == "\t" }.hasPrefix(mark) && bare($0).indent + mark + bare($0).rest == $0 }
        let done = lines.map { let b = bare($0); return b.indent + (off ? "" : mark) + b.rest }.joined(separator: "\n")
        let change = (done as NSString).length - (lines.joined(separator: "\n") as NSString).length
        let text = ns.replacingCharacters(in: all, with: done + (tail ? "\n" : ""))
        let end = all.location + (done as NSString).length
        return NoteEdit(text, range.length > 0 ? NSRange(location: all.location, length: end - all.location) : NSRange(location: min(end, max(all.location, range.location + change)), length: 0))
    }

    /// Nothing stands before the cursor in its line.
    var startsLine: Bool { range.location == 0 || ns.character(at: range.location - 1) == 10 }

    /// `back`: how far before its end the cursor is left.
    func inserted(_ s: String, in place: NSRange? = nil, back: Int = 0) -> NoteEdit {
        let p = place ?? range
        return NoteEdit(ns.replacingCharacters(in: p, with: s), NSRange(location: p.location + (s as NSString).length - back, length: 0))
    }

    /// Return inside a list goes on with it, and in an empty item moves it out or ends the list. nil: an ordinary new line.
    func returned() -> NoteEdit? {
        guard range.length == 0 else { return nil }
        let whole = ns.lineRange(for: range), before = ns.substring(with: NSRange(location: whole.location, length: range.location - whole.location))
        guard let m = before.wholeMatch(of: /(\s*)([-*+] \[[ xX]\] |[-*+] |(\d{1,9})([.)]) |> )(.*)/) else { return nil }
        let after = ns.substring(with: NSRange(location: range.location, length: NSMaxRange(whole) - range.location)).trimmingCharacters(in: .whitespacesAndNewlines)
        if m.5.isEmpty, after.isEmpty {
            if !m.1.isEmpty, m.2 != "> ", let out = indented(outward: true) { return out.numbered() }
            return NoteEdit(ns.replacingCharacters(in: NSRange(location: whole.location, length: range.location - whole.location), with: ""), NSRange(location: whole.location, length: 0)).numbered()
        }
        let next = if let n = m.3.flatMap({ Int($0) }) { "\(n + 1)\(m.4 ?? ".") " } else if m.2.contains("[") { String(m.2.prefix(2)) + "[ ] " } else { String(m.2) }
        return inserted("\n" + m.1 + next).numbered()
    }

    /// The numbers after the cursor's line go on from it, as far as its list goes.
    private func numbered() -> NoteEdit {
        let line = ns.lineRange(for: range)
        guard let m = ns.substring(with: line).prefixMatch(of: #/( *)(\d{1,8})[.)] /#) else { return self }
        let depth = m.1.count
        var n = Int(m.2) ?? 0, at = NSMaxRange(line), out = text as NSString
        while at < out.length {
            let l = out.lineRange(for: NSRange(location: at, length: 0)), s = out.substring(with: l), space = s.prefix { $0 == " " }.count
            // What lies under an item does not count, and anything else ends the list.
            if space > depth, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { at = NSMaxRange(l); continue }
            guard space == depth, let d = s.prefixMatch(of: #/ *(\d{1,8})[.)] /#) else { break }
            n += 1
            let old = String(d.1), place = NSRange(location: l.location + space, length: (old as NSString).length)
            out = out.replacingCharacters(in: place, with: "\(n)") as NSString
            at = NSMaxRange(out.lineRange(for: NSRange(location: l.location, length: 0)))
        }
        return NoteEdit(out as String, range)
    }

    /// The marks at the start of a line that are drawn instead of shown: a dash, a box, the bar of a quote. A cursor among them would be nowhere.
    static func hiddenLead(_ line: String) -> Int {
        line.prefixMatch(of: /[ \t]*(?:(?:>[ \t]?)+(?:[-*+] (?:\[[ xX]\] )?)?|[-*+][ \t]+(?:\[[ xX]\][ \t]+)?)/).map { (String($0.0) as NSString).length } ?? 0
    }

    /// Where a cursor put among the hidden marks belongs: behind them, or, on its way left, at the end of the line above.
    func settled(from old: NSRange) -> Int? {
        guard range.length == 0, range.location <= ns.length else { return nil }
        let line = ns.lineRange(for: range), at = range.location - line.location, lead = Self.hiddenLead(ns.substring(with: line))
        guard at < lead, !MarkdownSyntax.isRule(ns.substring(with: line)) else { return nil }
        let isLeaving = old.length == 0 && old.location == line.location + lead && at == lead - 1 && at > 0
        return isLeaving && line.location > 0 ? line.location - 1 : line.location + lead
    }

    /// Backspace where the sign before the cursor is not to be seen: the mark goes as a whole. nil: an ordinary one.
    func erased() -> NoteEdit? {
        guard range.length == 0, range.location > 0 else { return nil }
        let line = ns.lineRange(for: range), before = ns.substring(with: NSRange(location: line.location, length: range.location - line.location)), after = ns.substring(from: range.location)
        if before.wholeMatch(of: /[ \t]*!\[[^\]\n]*\]\(picture:[0-9A-Fa-f-]{36}\)[ \t]*/) != nil { return inserted("", in: NSRange(location: line.location, length: range.location - line.location)) }
        if let m = before.wholeMatch(of: /([ \t]*)(?:[-*+] \[[ xX]\] |[-*+] |\d{1,9}[.)] |((?:> ?)*)> ?|#{1,6} )/) {
            if m.2 == nil, !m.1.isEmpty, let out = indented(outward: true) { return out }
            let keep = String(m.1) + (m.2.map(String.init) ?? "")
            return inserted(keep, in: NSRange(location: line.location, length: range.location - line.location))
        }
        for mark in ["**", "~~", "==", "*", "`"] where before.hasSuffix(mark) && after.hasPrefix(mark) {
            let n = (mark as NSString).length
            return NoteEdit(ns.replacingCharacters(in: NSRange(location: range.location - n, length: 2 * n), with: ""), NSRange(location: range.location - n, length: 0))
        }
        // Behind a link: it turns back into its words.
        if before.hasSuffix(")") || before.hasSuffix("]]"), let l = NoteEdit(text, NSRange(location: range.location - 1, length: 0)).linkHere, NSMaxRange(l.range) == range.location { return inserted(l.shown, in: l.range) }
        return nil
    }

    /// A sign typed over chosen words stands on both sides of them; words typed behind a picture go under it. nil: as typed.
    func typed(_ s: String) -> NoteEdit? {
        let chosen = ns.substring(with: range)
        if range.length > 0 {
            guard !chosen.contains("\n"), let (a, b) = ["*": ("*", "*"), "_": ("_", "_"), "`": ("`", "`"), "~": ("~~", "~~"), "=": ("==", "=="), "[": ("[", "]")][s] else { return nil }
            return NoteEdit(ns.replacingCharacters(in: range, with: a + chosen + b), NSRange(location: range.location + (a as NSString).length, length: range.length))
        }
        let line = ns.lineRange(for: range), before = ns.substring(with: NSRange(location: line.location, length: range.location - line.location))
        if !s.isEmpty, !s.hasPrefix("\n"), before.wholeMatch(of: /[ \t]*!\[[^\]\n]*\]\(picture:[0-9A-Fa-f-]{36}\)[ \t]*/) != nil { return inserted("\n" + s) }
        // "[] " is quicker than "- [ ] ".
        if s == " ", let m = before.wholeMatch(of: /([ \t]*)(?:[-*+] )?\[\]/) { return inserted(m.1 + "- [ ] ", in: NSRange(location: line.location, length: range.location - line.location)) }
        return nil
    }

    /// An address pasted over chosen words makes them a link. nil: an ordinary paste.
    func pasted(_ s: String) -> NoteEdit? {
        let u = s.trimmingCharacters(in: .whitespacesAndNewlines), chosen = ns.substring(with: range)
        guard !chosen.trimmingCharacters(in: .whitespaces).isEmpty, !chosen.contains(/[\n\[\]]/), !chosen.contains("://"), linkHere == nil, u.wholeMatch(of: /https?:\/\/[^\s()<>]+/) != nil else { return nil }
        return inserted("[\(chosen)](\(u))")
    }

    /// Return at the end of "- Label: value" goes to the next label while that one has no value yet.
    func nextField() -> NoteEdit? {
        let end = NSMaxRange(range)
        guard range.length == 0, end < ns.length, ns.substring(with: NSRange(location: end, length: 1)) == "\n" else { return nil }
        let next = ns.lineRange(for: NSRange(location: end + 1, length: 0)), line = ns.substring(with: next).trimmingCharacters(in: .newlines)
        guard line.wholeMatch(of: /- [^:]{1,40}:\s*/) != nil else { return nil }
        return NoteEdit(text, NSRange(location: next.location + (line as NSString).length, length: 0))
    }

    /// Tab inside a list moves the chosen items under the one above, Shift-Tab back. nil: an ordinary Tab.
    func indented(outward: Bool) -> NoteEdit? {
        let all = ns.lineRange(for: range)
        var lines = ns.substring(with: all).components(separatedBy: "\n")
        let tail = lines.count > 1 && lines.last == ""
        if tail { lines.removeLast() }
        guard lines.contains(where: { $0.prefixMatch(of: /\s*(?:[-*+]|\d{1,9}[.)])\s/) != nil }) else { return nil }
        // As far as the words of the item above stand from its mark.
        let step = lines[0].prefixMatch(of: /\s*\d/) != nil ? 3 : 2
        let done = lines.map { l in
            if !outward { return l.isEmpty ? l : String(repeating: " ", count: step) + l }
            return l.hasPrefix("\t") ? String(l.dropFirst()) : String(l.dropFirst(min(step, l.prefix { $0 == " " }.count)))
        }
        let text = ns.replacingCharacters(in: all, with: done.joined(separator: "\n") + (tail ? "\n" : ""))
        let first = (done[0] as NSString).length - (lines[0] as NSString).length, whole = (text as NSString).length - ns.length
        let start = max(all.location, range.location + first)
        return NoteEdit(text, NSRange(location: start, length: range.length == 0 ? 0 : max(0, NSMaxRange(range) + whole - start)))
    }

    /// The box of a to-do under the pointer is ticked or cleared; the cursor stays. nil: there is none.
    func ticked(at i: Int) -> NoteEdit? {
        guard i < ns.length else { return nil }
        let line = ns.lineRange(for: NSRange(location: i, length: 0))
        guard let m = ns.substring(with: line).prefixMatch(of: /(\s*(?:[-*+]|\d{1,9}[.)])\s+\[)([ xX])\]\s/) else { return nil }
        let mark = line.location + (String(m.1) as NSString).length
        guard (mark - 1...mark + 1).contains(i) else { return nil }
        return NoteEdit(ns.replacingCharacters(in: NSRange(location: mark, length: 1), with: m.2 == " " ? "x" : " "), range)
    }

    /// A heading of this level, or plain text when it is one already.
    func heading(_ level: Int) -> NoteEdit { marked(String(repeating: "#", count: level) + " ") }

    enum Ask: Equatable { case link(String, NSRange), command(String, NSRange) }

    /// "[[pla" asks for a note, "/ta" at the start of a line for a block.
    var ask: Ask? {
        guard range.length == 0 else { return nil }
        let start = ns.lineRange(for: range).location
        let before = ns.substring(with: NSRange(location: start, length: range.location - start))
        if let m = before.firstMatch(of: /\[\[([^\[\]]*)$/) {
            let n = (String(m.0) as NSString).length
            return .link(String(m.1), NSRange(location: range.location - n, length: n))
        }
        if let m = before.wholeMatch(of: /\s*(\/([\p{L}\d]*))/) {
            let n = (String(m.1) as NSString).length
            return .command(String(m.2), NSRange(location: range.location - n, length: n))
        }
        return nil
    }

    /// What was asked for gives way to the answer, wherever it stands now; when it is gone, the answer goes to the cursor.
    func answered(_ change: (NoteEdit) -> NoteEdit) -> NoteEdit {
        switch ask {
        case .link(_, let place), .command(_, let place): change(inserted("", in: place))
        case nil: change(self)
        }
    }
}
