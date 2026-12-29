#if os(macOS)
import AppKit

/// What stands in place of a mark while nobody writes in its line; `MarkdownTextView` draws it.
extension NSAttributedString.Key {
    /// A picture under or instead of its mark: the picture's name.
    static let notePicture = Self("murmeow.picture")
    /// The box of a to-do, ticked or not.
    static let noteBox = Self("murmeow.box")
    /// The line under a row of a table.
    static let noteRow = Self("murmeow.row")
}

/// How Markdown looks while it is written: a typewriter's page. All letters are of one size and one width, the marks stay in sight
/// but step back, and those of a heading hang in the margin, so that the text keeps one edge. Only addresses fold away.
@MainActor
enum MarkdownStyle {
    private static let size: CGFloat = 16
    static let font = NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    private static let strong = NSFont.monospacedSystemFont(ofSize: size, weight: .bold)
    /// The margin the marks of headings hang in.
    static let gutter: CGFloat = 40
    static let cursor = NSColor(displayP3Red: 0, green: 0.75, blue: 1, alpha: 1)
    static let faint = NSColor.tertiaryLabelColor
    private static let hidden: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 0.1), .foregroundColor: NSColor.clear]

    static let base: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: paragraph(),
    ]

    private static func paragraph(indent: CGFloat = 0, first: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 0, height: CGFloat? = nil) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = height == nil ? 8 : 0
        style.headIndent = gutter + indent
        style.firstLineHeadIndent = max(0, gutter + first)
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        if let height { (style.minimumLineHeight, style.maximumLineHeight) = (height, height) }
        return style
    }

    /// What the styles depend on besides the text.
    struct Page {
        var blocks: [MarkdownSyntax.Span] = []
        var tables: [NSRange] = []
        /// The lines somebody writes in: their marks are shown.
        var active: NSRange?
        var width: CGFloat = 600
        /// How large a picture is shown.
        var picture: (UUID) -> CGSize = { _ in CGSize(width: 200, height: 80) }

        func isActive(_ r: NSRange) -> Bool {
            guard let active else { return false }
            return NSIntersectionRange(active, r).length > 0 || NSLocationInRange(active.location, r) || r.location == active.location
        }
    }

    static func apply(to storage: NSTextStorage, range: NSRange, page: Page) {
        guard range.length > 0 else { return }
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes(base, range: range)
        let text = storage.string as NSString

        func hide(_ r: NSRange) { storage.addAttributes(hidden, range: r) }
        /// The whole line gives up its place.
        func fold(_ r: NSRange, height: CGFloat = 1) {
            hide(r)
            storage.addAttribute(.paragraphStyle, value: paragraph(height: height), range: r)
        }
        func dim(_ r: NSRange) { storage.addAttribute(.foregroundColor, value: faint, range: r) }
        func width(_ r: NSRange) -> CGFloat { storage.attributedSubstring(from: r).size().width }

        for span in MarkdownSyntax.spans(in: storage.string, range: range, blocks: page.blocks) {
            let r = span.range, line = text.lineRange(for: r), isActive = page.isActive(line)
            switch span.style {
            case .marker:
                // Of a link only its words are read.
                if !isActive, text.substring(with: r).contains(where: { "[]".contains($0) }) { hide(r) } else { dim(r) }
            case .rule: dim(r)
            case .heading(let level):
                storage.addAttribute(.font, value: strong, range: r)
                storage.addAttribute(.paragraphStyle, value: paragraph(first: -width(NSRange(location: line.location, length: min(level + 1, line.length)))), range: line)
            case .bold: addTrait(.bold, to: storage, r)
            case .italic: addTrait(.italic, to: storage, r)
            case .strikethrough: storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .highlight: storage.addAttribute(.backgroundColor, value: faint, range: r)
            case .code: storage.addAttributes([.backgroundColor: NSColor.quaternaryLabelColor], range: r)
            case .codeBlock:
                storage.addAttributes([.paragraphStyle: paragraph(indent: 14, first: 14)], range: r)
                // Its first and last line are nothing but marks.
                guard let whole = page.blocks.first(where: { $0.style == .codeBlock && NSIntersectionRange($0.range, r).length > 0 })?.range else { continue }
                let first = text.lineRange(for: NSRange(location: whole.location, length: 0)), last = text.lineRange(for: NSRange(location: NSMaxRange(whole), length: 0))
                for l in [first, last] {
                    let part = NSIntersectionRange(l, range), s = text.substring(with: l).drop { $0 == " " }
                    guard part.length > 0, s.hasPrefix("```") || s.hasPrefix("~~~") else { continue }
                    dim(part)
                }
            case .frontmatter:
                if page.isActive(r) { storage.addAttributes([.foregroundColor: faint], range: r) } else { fold(NSIntersectionRange(text.lineRange(for: r), range)) }
            case .link, .wikiLink:
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
                storage.addAttribute(.underlineColor, value: faint, range: r)
                // Of "Folder/Note|its name" only the name.
                if span.style == .wikiLink, !isActive {
                    let s = text.substring(with: r) as NSString, bar = s.range(of: "|"), slash = s.range(of: "/", options: .backwards)
                    let cut = bar.location != NSNotFound ? NSMaxRange(bar) : slash.location != NSNotFound ? NSMaxRange(slash) : 0
                    if cut > 0, cut < s.length { hide(NSRange(location: r.location, length: cut)) }
                }
            case .quote:
                // "[!TIP] Title" is a title with something to say.
                let s = text.substring(with: r)
                if let m = s.prefixMatch(of: /\[!\w+\][+-]?[ \t]+(?=\S)/) {
                    let n = (String(m.0) as NSString).length
                    storage.addAttributes([.font: strong], range: r)
                    dim(NSRange(location: r.location, length: n))
                }
            case .quoteMark:
                storage.addAttribute(.paragraphStyle, value: paragraph(indent: width(NSRange(location: line.location, length: NSMaxRange(r) - line.location))), range: line)
                dim(r)
            case .listMarker:
                var end = NSMaxRange(r)
                while end < NSMaxRange(line), text.character(at: end) == 32 || text.character(at: end) == 9 { end += 1 }
                // Two spaces are little to tell an item under another by.
                if r.location > line.location { storage.addAttribute(.kern, value: 6, range: NSRange(location: line.location, length: r.location - line.location)) }
                if end + 3 < NSMaxRange(line), ["[ ] ", "[x] ", "[X] "].contains(text.substring(with: NSRange(location: end, length: 4))) {
                    // The box says it all: the dash before it is never seen.
                    let box = NSRange(location: end, length: 3)
                    hide(NSRange(location: r.location, length: end - r.location))
                    storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.clear, .noteBox: text.character(at: end + 1) != 32], range: box)
                    end += 4
                } else { dim(r) }
                // Further lines of an item start under its text, not under its mark
                storage.addAttribute(.paragraphStyle, value: paragraph(indent: width(NSRange(location: line.location, length: end - line.location))), range: line)
            case .done:
                storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: r)
            case .picture(let id):
                let h = page.picture(id).height
                storage.addAttribute(.notePicture, value: id.uuidString, range: r)
                if isActive {
                    storage.addAttribute(.foregroundColor, value: faint, range: r)
                    storage.addAttribute(.paragraphStyle, value: paragraph(after: h + 14), range: line)
                } else {
                    hide(line)
                    storage.addAttribute(.notePicture, value: id.uuidString, range: r)
                    storage.addAttribute(.paragraphStyle, value: paragraph(height: h + 14), range: line)
                }
            }
        }
        for t in page.tables where NSIntersectionRange(t, range).length > 0 { table(t, storage, page) }
    }

    /// Columns of a table stand under one another: the last letter of every cell is given the space that is missing.
    private static func table(_ range: NSRange, _ storage: NSTextStorage, _ page: Page) {
        let text = storage.string as NSString
        var rows: [(line: NSRange, bars: [Int])] = []
        text.enumerateSubstrings(in: range, options: [.byLines, .substringNotRequired]) { _, line, _, _ in
            var bars: [Int] = []
            for i in line.location..<NSMaxRange(line) where text.character(at: i) == 124 && (i == line.location || text.character(at: i - 1) != 92) { bars.append(i) }
            if bars.last.map({ $0 < NSMaxRange(line) - 1 }) == true { bars.append(NSMaxRange(line)) }
            rows.append((line, bars))
        }
        guard rows.count > 1 else { return }
        func plain() {
            storage.addAttributes([.font: font, .paragraphStyle: paragraph()], range: range)
            for r in rows { for b in r.bars where b < NSMaxRange(r.line) { storage.addAttribute(.foregroundColor, value: faint, range: NSRange(location: b, length: 1)) } }
        }
        guard !page.isActive(range) else { return plain() }
        addTrait(.bold, to: storage, rows[0].line)
        func cells(_ r: (line: NSRange, bars: [Int])) -> [NSRange] { zip(r.bars, r.bars.dropFirst()).map { NSRange(location: $0 + 1, length: $1 - $0 - 1) } }
        func width(_ c: NSRange) -> CGFloat { c.length == 0 ? 0 : ceil(storage.attributedSubstring(from: c).size().width) }
        let shown = rows.enumerated().filter { $0.offset != 1 }.map(\.element), all = shown.map(cells)
        var widths = [CGFloat](repeating: 0, count: all.map(\.count).max() ?? 0)
        for r in all { for (i, c) in r.enumerated() { widths[i] = max(widths[i], width(c) + 18) } }
        guard widths.reduce(0, +) < page.width else { return plain() }
        for (row, r) in zip(shown, all) {
            for b in row.bars where b < NSMaxRange(row.line) { storage.addAttributes(hidden, range: NSRange(location: b, length: 1)) }
            for (i, c) in r.enumerated() where i < r.count - 1 {
                // An empty cell has nothing but the bar before it.
                let at = c.length > 0 ? NSMaxRange(c) - 1 : c.location - 1
                storage.addAttribute(.kern, value: widths[i] - width(c), range: NSRange(location: at, length: 1))
            }
            storage.addAttributes([.paragraphStyle: paragraph(before: 3, after: 3), .noteRow: true], range: row.line)
        }
        let second = text.lineRange(for: rows[1].line)
        storage.addAttributes(hidden, range: second)
        storage.addAttribute(.paragraphStyle, value: paragraph(height: 1), range: second)
    }

    private static func addTrait(_ trait: NSFontDescriptor.SymbolicTraits, to storage: NSTextStorage, _ range: NSRange) {
        storage.enumerateAttribute(.font, in: range) { value, part, _ in
            guard let old = value as? NSFont else { return }
            let descriptor = old.fontDescriptor.withSymbolicTraits(old.fontDescriptor.symbolicTraits.union(trait))
            if let new = NSFont(descriptor: descriptor, size: old.pointSize) {
                storage.addAttribute(.font, value: new, range: part)
            }
        }
    }
}

/// Styles what was typed and the lines the cursor has come to or left; all of it only when a block was opened or closed.
@MainActor
final class MarkdownPainter: NSObject, @preconcurrency NSTextStorageDelegate {
    private(set) var page = MarkdownStyle.Page()
    /// What has changed since the text was last styled.
    private var edited: NSRange?
    private var lengthChange = 0
    /// Where a picture's bytes are.
    var source: ((UUID) -> NotesStore.Source)?
    private(set) var pictures: [UUID: NSImage] = [:]
    private var asked: Set<UUID> = []

    func textStorage(_ s: NSTextStorage, didProcessEditing mask: NSTextStorageEditActions, range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        if let e = edited {
            let end = max(NSMaxRange(e) + delta, NSMaxRange(range)), start = min(e.location, range.location)
            edited = NSRange(location: start, length: max(0, end - start))
        } else { edited = range }
        lengthChange += delta
    }

    func paint(_ v: NSTextView) {
        // Text still being composed, as in Japanese, is left alone.
        guard !v.hasMarkedText(), let edited, let storage = v.textStorage else { return }
        let text = storage.string, blocks = MarkdownSyntax.blocks(in: text), tables = MarkdownSyntax.tables(in: text, outside: blocks)
        let oldEnd = NSMaxRange(edited) - lengthChange, change = lengthChange
        func moved(_ r: NSRange) -> NSRange {
            var r = r
            if r.location >= oldEnd { r.location += change } else if NSMaxRange(r) >= oldEnd { r.length = max(0, r.length + change) }
            return r
        }
        let same = blocks == page.blocks.map { MarkdownSyntax.Span(range: moved($0.range), style: $0.style) } && tables == page.tables.map(moved)
        let before = page.active.map(moved)
        (page.blocks, page.tables, self.edited, lengthChange) = (blocks, tables, nil, 0)
        page.active = active(v)
        let all = NSRange(location: 0, length: storage.length)
        apply(same ? [NSIntersectionRange(edited, all), before, page.active].compactMap(\.self) : [all], v)
        focus(v, again: true)
    }

    private var lit: NSRange?

    /// All but the sentence or the paragraph in hand steps back. It is laid over the styles and changes nothing in them.
    func focus(_ v: NSTextView, again: Bool = false) {
        guard let layout = v.layoutManager, let storage = v.textStorage else { return }
        let new = v.window?.firstResponder === v ? NoteFocus.now.lit(storage.string, v.selectedRange()) : nil
        guard again || new != lit else { return }
        lit = new
        let all = NSRange(location: 0, length: storage.length)
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
        guard let new else { return }
        for part in [NSRange(location: 0, length: new.location), NSRange(location: NSMaxRange(new), length: all.length - NSMaxRange(new))] where part.length > 0 {
            storage.enumerateAttribute(.foregroundColor, in: part) { color, r, _ in
                // What is hidden stays so.
                if color as? NSColor != .clear { layout.addTemporaryAttribute(.foregroundColor, value: MarkdownStyle.faint, forCharacterRange: r) }
            }
        }
    }

    /// The cursor has moved, or left.
    func look(_ v: NSTextView) {
        guard edited == nil, !v.hasMarkedText() else { return }
        let new = active(v)
        guard new != page.active else { return focus(v) }
        let old = page.active
        page.active = new
        apply([old, new].compactMap(\.self), v)
        focus(v, again: true)
    }

    func paintAll(_ v: NSTextView) {
        guard edited == nil, !v.hasMarkedText() else { return }
        apply([NSRange(location: 0, length: v.textStorage?.length ?? 0)], v)
        focus(v, again: true)
    }

    private func apply(_ ranges: [NSRange], _ v: NSTextView) {
        guard let storage = v.textStorage else { return }
        let text = storage.string as NSString, all = NSRange(location: 0, length: text.length)
        page.width = (v.textContainer?.size.width ?? 600) - MarkdownStyle.gutter
        page.picture = { [weak self, weak v] id in self?.size(id, v) ?? .zero }
        var done: [NSRange] = []
        for r in ranges {
            var r = text.lineRange(for: NSRange(location: min(r.location, all.length), length: max(0, min(NSMaxRange(r), all.length) - min(r.location, all.length))))
            r = paragraph(r, storage.string)
            for b in page.blocks.map(\.range) + page.tables where touches(b, r) { r = NSUnionRange(r, text.lineRange(for: b)) }
            guard !done.contains(where: { NSUnionRange($0, r) == $0 }) else { continue }
            MarkdownStyle.apply(to: storage, range: r, page: page)
            done.append(r)
        }
        v.typingAttributes = MarkdownStyle.base
        v.needsDisplay = true
    }

    /// With the lines around, as far as bold can reach from one to another. The nearest ones always: the edge may be new.
    private func paragraph(_ r: NSRange, _ string: String) -> NSRange {
        let text = string as NSString
        var start = r.location, end = NSMaxRange(r)
        while start > 0 {
            let line = text.lineRange(for: NSRange(location: start - 1, length: 0))
            start = line.location
            if MarkdownSyntax.isEdge(line, in: string) { break }
        }
        while end < text.length {
            let line = text.lineRange(for: NSRange(location: end, length: 0))
            end = NSMaxRange(line)
            if MarkdownSyntax.isEdge(line, in: string) { break }
        }
        return NSRange(location: start, length: end - start)
    }

    private func touches(_ a: NSRange, _ b: NSRange) -> Bool { NSIntersectionRange(a, b).length > 0 }

    /// The line of the cursor, with the whole block it belongs to. Nothing while a longer passage is chosen: it is there to be read.
    private func active(_ v: NSTextView) -> NSRange? {
        guard v.window?.firstResponder === v else { return nil }
        let text = v.string as NSString, at = v.selectedRange()
        guard NSMaxRange(at) <= text.length else { return nil }
        var r = text.lineRange(for: at)
        if at.length > 0, text.substring(with: at).contains("\n") { return nil }
        for b in page.blocks.map(\.range) + page.tables where touches(b, r) || at.location >= b.location && at.location <= NSMaxRange(b) { r = NSUnionRange(r, text.lineRange(for: b)) }
        return r
    }

    private func size(_ id: UUID, _ v: NSTextView?) -> CGSize {
        let most = CGSize(width: min(560, max(100, page.width)), height: 440)
        if let i = pictures[id] {
            let k = min(1, most.width / i.size.width, most.height / i.size.height)
            return CGSize(width: i.size.width * k, height: i.size.height * k)
        }
        if asked.insert(id).inserted, let s = source?(id) {
            Task { [weak self, weak v] in
                guard let i = await Self.load(s), let self else { return }
                // On a Retina screen every point has two dots.
                self.pictures[id] = NSImage(cgImage: i, size: CGSize(width: i.width / 2, height: i.height / 2))
                if let v { self.paintAll(v); (v as? MarkdownTextView)?.measure() }
            }
        }
        return CGSize(width: min(320, most.width), height: 120)
    }

    /// Pictures may have come from another device.
    func askAgain() { asked = Set(pictures.keys) }

    @concurrent private static func load(_ s: NotesStore.Source) async -> CGImage? { s.load().flatMap { NoteImage.image($0, side: 1600) } }

    func shownSize(_ id: UUID) -> CGSize { size(id, nil) }
    func isCode(at i: Int) -> Bool { page.blocks.contains { NSLocationInRange(i, $0.range) } }
}
#else
import UIKit

/// The same page on iPhone and iPad: one size and width of letters, marks and addresses step back, and so does all that is not being written.
@MainActor
final class MarkdownPainter {
    static let margin: CGFloat = 28
    static let cursor = UIColor(displayP3Red: 0, green: 0.75, blue: 1, alpha: 1)
    /// Longer notes stay plain: all of it is styled anew with every letter.
    private static let most = 40_000
    private var blocks: [MarkdownSyntax.Span] = []
    private var last: (lit: NSRange?, line: NSRange?)?

    static func font(_ weight: UIFont.Weight = .regular) -> UIFont {
        UIFontMetrics(forTextStyle: .body).scaledFont(for: .monospacedSystemFont(ofSize: 16, weight: weight))
    }

    private static func paragraph(first: CGFloat = 0, indent: CGFloat = 0) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        p.lineSpacing = 7
        // Not against the very edge of the screen.
        p.firstLineHeadIndent = max(8, margin + first)
        p.headIndent = margin + indent
        return p
    }

    static var base: [NSAttributedString.Key: Any] { [.font: font(), .foregroundColor: UIColor.label, .paragraphStyle: paragraph()] }

    func isCode(at i: Int) -> Bool { blocks.contains { NSLocationInRange(i, $0.range) } }

    /// `again`: the text itself has changed.
    func paint(_ v: UITextView, again: Bool) {
        // Text still being composed, as in Japanese, is left alone.
        guard v.markedTextRange == nil else { return }
        let storage = v.textStorage, string = storage.string, text = string as NSString, all = NSRange(location: 0, length: text.length)
        let isLong = text.length > Self.most, chosen = v.selectedRange
        let line = v.isFirstResponder && NSMaxRange(chosen) <= text.length ? text.lineRange(for: chosen) : nil
        let lit = v.isFirstResponder && !isLong ? NoteFocus.now.lit(string, chosen) : nil
        guard again || last == nil || last?.lit != lit || last?.line != line else { return }
        if isLong, !again, last != nil { return }
        last = (lit, line)
        if again || blocks.isEmpty { blocks = isLong ? [] : MarkdownSyntax.blocks(in: string) }

        storage.beginEditing()
        storage.setAttributes(Self.base, range: all)
        let faint = UIColor.tertiaryLabel, strong = Self.font(.bold)
        func dim(_ r: NSRange) { storage.addAttribute(.foregroundColor, value: faint, range: r) }
        func width(_ from: Int, _ to: Int) -> CGFloat { ceil((text.substring(with: NSRange(location: from, length: to - from)) as NSString).size(withAttributes: [.font: strong]).width) }
        func trait(_ t: UIFontDescriptor.SymbolicTraits, _ r: NSRange) {
            storage.enumerateAttribute(.font, in: r) { f, part, _ in
                guard let f = f as? UIFont, let d = f.fontDescriptor.withSymbolicTraits(f.fontDescriptor.symbolicTraits.union(t)) else { return }
                storage.addAttribute(.font, value: UIFont(descriptor: d, size: 0), range: part)
            }
        }
        for s in isLong ? [] : MarkdownSyntax.spans(in: string, range: all, blocks: blocks) {
            let r = s.range, whole = text.lineRange(for: r)
            switch s.style {
            case .marker:
                // An address is long and says nothing: it is seen only in the line in hand.
                if NSIntersectionRange(whole, line ?? NSRange(location: 0, length: 0)).length == 0, text.substring(with: r).hasPrefix("](") {
                    storage.addAttributes([.font: UIFont.systemFont(ofSize: 0.1), .foregroundColor: UIColor.clear], range: NSRange(location: r.location + 1, length: r.length - 1))
                    dim(NSRange(location: r.location, length: 1))
                } else { dim(r) }
            case .rule, .frontmatter, .picture: dim(r)
            case .heading(let level):
                storage.addAttribute(.font, value: strong, range: r)
                storage.addAttribute(.paragraphStyle, value: Self.paragraph(first: -width(whole.location, min(NSMaxRange(whole), whole.location + level + 1))), range: whole)
            case .bold: trait(.traitBold, r)
            case .italic: trait(.traitItalic, r)
            case .strikethrough: storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .highlight: storage.addAttribute(.backgroundColor, value: UIColor.tertiaryLabel, range: r)
            case .code: storage.addAttribute(.backgroundColor, value: UIColor.quaternarySystemFill, range: r)
            case .codeBlock: storage.addAttribute(.foregroundColor, value: UIColor.secondaryLabel, range: r)
            case .link, .wikiLink: storage.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: faint], range: r)
            case .quote: break
            case .quoteMark, .listMarker:
                var end = NSMaxRange(r)
                while end < NSMaxRange(whole), [9, 32].contains(text.character(at: end)) { end += 1 }
                storage.addAttribute(.paragraphStyle, value: Self.paragraph(indent: width(whole.location, end)), range: whole)
                dim(r)
            case .done: storage.addAttributes([.foregroundColor: UIColor.secondaryLabel, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: r)
            }
        }
        if let lit {
            for part in [NSRange(location: 0, length: lit.location), NSRange(location: NSMaxRange(lit), length: all.length - NSMaxRange(lit))] where part.length > 0 {
                storage.enumerateAttribute(.foregroundColor, in: part) { c, r, _ in if c as? UIColor != .clear { dim(r) } }
            }
        }
        storage.endEditing()
        v.typingAttributes = Self.base
    }
}
#endif
