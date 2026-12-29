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

    /// Return inside a list goes on with it, and in an empty item ends it. nil: an ordinary new line.
    func returned() -> NoteEdit? {
        guard range.length == 0 else { return nil }
        let whole = ns.lineRange(for: range), before = ns.substring(with: NSRange(location: whole.location, length: range.location - whole.location))
        guard let m = before.wholeMatch(of: /(\s*)([-*+] \[[ xX]\] |[-*+] |(\d{1,9})([.)]) |> )(.*)/) else { return nil }
        if m.5.isEmpty { return NoteEdit(ns.replacingCharacters(in: NSRange(location: whole.location, length: range.location - whole.location), with: ""), NSRange(location: whole.location, length: 0)) }
        let next = if let n = m.3.flatMap({ Int($0) }) { "\(n + 1)\(m.4 ?? ".") " } else if m.2.contains("[") { String(m.2.prefix(2)) + "[ ] " } else { String(m.2) }
        return inserted("\n" + m.1 + next)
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
