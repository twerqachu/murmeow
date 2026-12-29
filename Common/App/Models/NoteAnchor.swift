import Foundation

/// What a word in a note can lead to besides another note: `[Оле](murmur://person/Оля)`.
/// Names stay readable in the text; recordings and notebooks are known by their number, so they may be renamed.
enum NoteAnchor: Hashable, Identifiable {
    case name(RecordingAnalysis.EntityKind, String), notebook(UUID), recording(UUID)

    var id: Self { self }

    init?(_ address: String) {
        guard address.hasPrefix("murmur://") else { return nil }
        let parts = address.dropFirst(9).split(separator: "/", maxSplits: 1)
        guard parts.count == 2, let last = String(parts[1]).removingPercentEncoding, !last.isEmpty else { return nil }
        switch parts[0] {
        case "recording": guard let id = UUID(uuidString: last) else { return nil }; self = .recording(id)
        case "notebook": guard let id = UUID(uuidString: last) else { return nil }; self = .notebook(id)
        default: guard let k = RecordingAnalysis.EntityKind(rawValue: String(parts[0])) else { return nil }; self = .name(k, last)
        }
    }

    var address: String {
        switch self {
        case .recording(let id): "murmur://recording/\(id.uuidString.lowercased())"
        case .notebook(let id): "murmur://notebook/\(id.uuidString.lowercased())"
        // Only what would end the link early is written in another way.
        case .name(let k, let n): "murmur://\(k.rawValue)/" + n.map { c in c.isLetter || c.isNumber || "-_.".contains(c) ? String(c) : String(c).addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "" }.joined()
        }
    }

    /// Whether a word may stand for this name, as "Олей" for Оля: they begin alike and differ in the ending.
    static func resembles(_ word: String, _ name: String) -> Bool {
        let a = word.lowercased().trimmingCharacters(in: .whitespacesAndNewlines), b = name.lowercased()
        guard a.count > 1, b.count > 1 else { return false }
        if b == a || a.count > 2 && b.contains(a) || b.count > 2 && a.contains(b) { return true }
        let same = zip(a, b).prefix { $0 == $1 }.count
        return same >= 2 && same >= min(a.count, b.count) - (min(a.count, b.count) > 4 ? 2 : 1) && abs(a.count - b.count) < 4
    }
}

extension NoteEdit {
    /// The link that is chosen, or in which the cursor stands.
    var linkHere: (range: NSRange, shown: String)? {
        let all = text as NSString, line = all.lineRange(for: NSRange(location: range.location, length: 0)), s = all.substring(with: line)
        for m in s.matches(of: /(!?)(?:\[\[(?:[^\]|\n]*\|)?([^\]\n]+)\]\]|\[([^\]\n]*)\]\([^)\n]+\))/) where m.1.isEmpty {
            let r = NSRange(m.range, in: s), whole = NSRange(location: line.location + r.location, length: r.length)
            guard NSIntersectionRange(whole, range).length > 0 || range.location > whole.location && range.location < NSMaxRange(whole) else { continue }
            return (whole, String(m.2 ?? m.3 ?? ""))
        }
        return nil
    }

    /// What is to become a link: the chosen words of one line, without the mark of a list and the spaces around.
    var linkable: (range: NSRange, shown: String) {
        if let l = linkHere { return l }
        let all = text as NSString
        var start = range.location, end = NSMaxRange(range)
        func isSpace(_ i: Int) -> Bool { [9, 10, 13, 32].contains(all.character(at: i)) }
        while start < end, isSpace(start) { start += 1 }
        let line = all.lineRange(for: NSRange(location: start, length: 0))
        if start < end, all.substring(with: NSRange(location: line.location, length: start - line.location)).allSatisfy(\.isWhitespace),
           let m = all.substring(with: NSRange(location: start, length: end - start)).prefixMatch(of: /(?:#{1,6} |[-*+] \[[ xX]\] |[-*+] |\d+[.)] |> )[ \t]*/) { start += (String(m.0) as NSString).length }
        end = max(start, min(end, NSMaxRange(line)))
        while end > start, isSpace(end - 1) { end -= 1 }
        let r = NSRange(location: start, length: end - start)
        return (r, all.substring(with: r).filter { $0 != "[" && $0 != "]" })
    }

    /// With nothing chosen the link is called by what it leads to.
    func linked(title: String, _ mark: (String) -> String) -> NoteEdit {
        let l = linkable
        return inserted(mark(l.shown.isEmpty ? title.filter { !"[]\n".contains($0) } : l.shown), in: l.range)
    }

    /// The words stay, the link goes.
    func unlinked() -> NoteEdit { linkHere.map { inserted($0.shown, in: $0.range) } ?? self }
}
