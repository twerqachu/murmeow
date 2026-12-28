#if os(macOS)
import AppKit

/// What stands in place of a mark while nobody writes in its line; `MarkdownTextView` draws it.
extension NSAttributedString.Key {
    /// A picture under or instead of its mark: the picture's name.
    static let notePicture = Self("murmeow.picture")
    /// The box of a to-do, ticked or not.
    static let noteBox = Self("murmeow.box")
    static let noteBullet = Self("murmeow.bullet")
    /// A line across the page.
    static let noteRule = Self("murmeow.rule")
    /// The bar beside a quote.
    static let noteBar = Self("murmeow.bar")
    /// The line under a row of a table.
    static let noteRow = Self("murmeow.row")
}

/// How Markdown looks while it is written: like the finished page. The marks show only where the cursor is.
@MainActor
enum MarkdownStyle {
    private static let size: CGFloat = 16
    private static let font = NSFont.systemFont(ofSize: size)
    private static let codeFont = NSFont.monospacedSystemFont(ofSize: size - 2.5, weight: .regular)
    private static let hidden: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 0.1), .foregroundColor: NSColor.clear]

    static let base: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: paragraph(),
    ]

    private static func paragraph(indent: CGFloat = 0, first: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 0, height: CGFloat? = nil) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = height == nil ? 5 : 0
        style.headIndent = indent
        style.firstLineHeadIndent = first
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        if let height { (style.minimumLineHeight, style.maximumLineHeight) = (height, height) }
        return style
    }

    private static func headingFont(_ level: Int) -> NSFont {
        .systemFont(ofSize: [26, 21, 18, 16, 16, 16][min(max(level, 1), 6) - 1], weight: .semibold)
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
        func width(_ r: NSRange) -> CGFloat { storage.attributedSubstring(from: r).size().width }

        for span in MarkdownSyntax.spans(in: storage.string, range: range, blocks: page.blocks) {
            let r = span.range, line = text.lineRange(for: r), isActive = page.isActive(line)
            switch span.style {
            case .marker:
                if isActive { storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: r) } else { hide(r) }
            case .rule:
                if isActive { storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: r) } else {
                    storage.addAttributes([.foregroundColor: NSColor.clear, .noteRule: true], range: r)
                }
            case .heading(let level):
                storage.addAttribute(.font, value: headingFont(level), range: r)
                storage.addAttribute(.paragraphStyle, value: paragraph(before: r.location == 0 ? 0 : level < 3 ? 14 : 8, after: 2), range: line)
            case .bold: addTrait(.bold, to: storage, r)
            case .italic: addTrait(.italic, to: storage, r)
            case .strikethrough: storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .highlight: storage.addAttribute(.backgroundColor, value: NSColor.tertiaryLabelColor, range: r)
            case .code: storage.addAttributes([.font: codeFont, .backgroundColor: NSColor.quaternaryLabelColor], range: r)
            case .codeBlock:
                storage.addAttributes([.font: codeFont, .paragraphStyle: paragraph(indent: 14, first: 14)], range: r)
                // Its first and last line are nothing but marks.
                guard let whole = page.blocks.first(where: { $0.style == .codeBlock && NSIntersectionRange($0.range, r).length > 0 })?.range else { continue }
                let first = text.lineRange(for: NSRange(location: whole.location, length: 0)), last = text.lineRange(for: NSRange(location: NSMaxRange(whole), length: 0))
                let isShown = page.isActive(whole)
                for l in [first, last] {
                    let part = NSIntersectionRange(l, range), s = text.substring(with: l).drop { $0 == " " }
                    guard part.length > 0, s.hasPrefix("```") || s.hasPrefix("~~~") else { continue }
                    if isShown { storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: part) } else { fold(part, height: 10) }
                }
            case .frontmatter:
                if page.isActive(r) { storage.addAttributes([.font: codeFont, .foregroundColor: NSColor.tertiaryLabelColor], range: r) } else { fold(NSIntersectionRange(text.lineRange(for: r), range)) }
            case .link, .wikiLink:
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
                storage.addAttribute(.underlineColor, value: NSColor.tertiaryLabelColor, range: r)
                // Of "Folder/Note|its name" only the name.
                if span.style == .wikiLink, !isActive {
                    let s = text.substring(with: r) as NSString, bar = s.range(of: "|"), slash = s.range(of: "/", options: .backwards)
                    let cut = bar.location != NSNotFound ? NSMaxRange(bar) : slash.location != NSNotFound ? NSMaxRange(slash) : 0
                    if cut > 0, cut < s.length { hide(NSRange(location: r.location, length: cut)) }
                }
            case .quote:
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r)
                storage.addAttributes([.paragraphStyle: paragraph(indent: 16, first: 16), .noteBar: true], range: line)
                // "[!TIP] Title" is a title with something to say.
                let s = text.substring(with: r)
                if let m = s.prefixMatch(of: /\[!\w+\][+-]?[ \t]+(?=\S)/) {
                    let n = (String(m.0) as NSString).length
                    storage.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: .semibold), .foregroundColor: NSColor.labelColor], range: r)
                    if !isActive { hide(NSRange(location: r.location, length: n)) }
                }
            case .quoteMark:
                storage.addAttributes([.paragraphStyle: paragraph(indent: 16, first: 16), .noteBar: true], range: line)
                if isActive { storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: r) } else { hide(r) }
            case .listMarker:
                var end = NSMaxRange(r)
                while end < NSMaxRange(line), text.character(at: end) == 32 || text.character(at: end) == 9 { end += 1 }
                let mark = text.substring(with: r)
                // Two spaces are little to tell an item under another by.
                if r.location > line.location { storage.addAttribute(.kern, value: 6, range: NSRange(location: line.location, length: r.location - line.location)) }
                if end + 3 < NSMaxRange(line), ["[ ] ", "[x] ", "[X] "].contains(text.substring(with: NSRange(location: end, length: 4))) {
                    // The box says it all: the dash before it is never seen.
                    let box = NSRange(location: end, length: 3)
                    hide(NSRange(location: r.location, length: end - r.location))
                    storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular), .foregroundColor: NSColor.clear, .noteBox: text.character(at: end + 1) != 32], range: box)
                    end += 4
                } else if mark.first?.isNumber == true {
                    storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: r)
                } else {
                    storage.addAttributes([.font: codeFont, .foregroundColor: NSColor.clear, .noteBullet: true], range: r)
                }
                // Further lines of an item start under its text, not under its mark
                storage.addAttribute(.paragraphStyle, value: paragraph(indent: width(NSRange(location: line.location, length: end - line.location)), after: 2), range: line)
            case .done:
                storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: r)
            case .picture(let id):
                let h = page.picture(id).height
                storage.addAttribute(.notePicture, value: id.uuidString, range: r)
                if isActive {
                    storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: r)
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
            let mono = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
            storage.addAttributes([.font: mono, .paragraphStyle: paragraph()], range: range)
            for r in rows { for b in r.bars where b < NSMaxRange(r.line) { storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: NSRange(location: b, length: 1)) } }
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
    }

    /// The cursor has moved, or left.
    func look(_ v: NSTextView) {
        guard edited == nil, !v.hasMarkedText() else { return }
        let new = active(v)
        guard new != page.active else { return }
        let old = page.active
        page.active = new
        apply([old, new].compactMap(\.self), v)
    }

    func paintAll(_ v: NSTextView) {
        guard edited == nil, !v.hasMarkedText() else { return }
        apply([NSRange(location: 0, length: v.textStorage?.length ?? 0)], v)
    }

    private func apply(_ ranges: [NSRange], _ v: NSTextView) {
        guard let storage = v.textStorage else { return }
        let text = storage.string as NSString, all = NSRange(location: 0, length: text.length)
        page.width = v.textContainer?.size.width ?? 600
        page.picture = { [weak self, weak v] id in self?.size(id, v) ?? .zero }
        var done: [NSRange] = []
        for r in ranges {
            var r = text.lineRange(for: NSRange(location: min(r.location, all.length), length: max(0, min(NSMaxRange(r), all.length) - min(r.location, all.length))))
            for b in page.blocks.map(\.range) + page.tables where touches(b, r) { r = NSUnionRange(r, text.lineRange(for: b)) }
            guard !done.contains(where: { NSUnionRange($0, r) == $0 }) else { continue }
            MarkdownStyle.apply(to: storage, range: r, page: page)
            done.append(r)
        }
        v.typingAttributes = MarkdownStyle.base
        v.needsDisplay = true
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
#endif
