import Foundation

/// What the buttons over the keyboard do to the text. Ranges are counted as the text view counts them.
struct NoteEdit: Equatable {
    var text: String
    var range: NSRange

    init(_ text: String, _ range: NSRange) { (self.text, self.range) = (text, range) }

    private var ns: NSString { text as NSString }

    /// Bold and the like: on, or off when it is there already.
    func wrapped(_ mark: String) -> NoteEdit {
        let n = (mark as NSString).length, end = NSMaxRange(range)
        if range.location >= n, end + n <= ns.length,
           ns.substring(with: NSRange(location: range.location - n, length: n)) == mark, ns.substring(with: NSRange(location: end, length: n)) == mark {
            let inside = ns.substring(with: range)
            return NoteEdit(ns.replacingCharacters(in: NSRange(location: range.location - n, length: range.length + 2 * n), with: inside), NSRange(location: range.location - n, length: range.length))
        }
        return NoteEdit(ns.replacingCharacters(in: range, with: mark + ns.substring(with: range) + mark), NSRange(location: range.location + n, length: range.length))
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
