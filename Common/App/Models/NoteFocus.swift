import Foundation

/// For who asks for it: while a note is written only the sentence or the paragraph under the cursor is dark, the rest steps back.
enum NoteFocus: String, CaseIterable {
    case off, sentence, paragraph

    static let key = "note.focus"
    static var now: NoteFocus { UserDefaults.standard.string(forKey: key).flatMap(Self.init) ?? .off }

    /// What stays dark; nil when everything does.
    func lit(_ string: String, _ chosen: NSRange) -> NSRange? {
        let text = string as NSString
        guard self != .off, NSMaxRange(chosen) <= text.length else { return nil }
        let lines = text.lineRange(for: chosen)
        guard self == .sentence else { return lines }
        var out: NSRange?
        text.enumerateSubstrings(in: lines, options: [.bySentences, .substringNotRequired]) { _, _, r, _ in
            // Behind the last full stop the cursor is still in the sentence it has ended.
            let isTouched = NSIntersectionRange(r, chosen).length > 0 || chosen.location >= r.location && chosen.location < NSMaxRange(r) || chosen.location == NSMaxRange(lines) && NSMaxRange(r) == chosen.location
            if isTouched { out = out.map { NSUnionRange($0, r) } ?? r }
        }
        return out ?? lines
    }
}
