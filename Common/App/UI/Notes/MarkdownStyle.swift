import SwiftUI
#if os(iOS)
import UIKit
typealias NoteFont = UIFont
typealias NoteColor = UIColor
typealias NoteEditActions = NSTextStorage.EditActions
#else
import AppKit
typealias NoteFont = NSFont
typealias NoteColor = NSColor
typealias NoteEditActions = NSTextStorageEditActions
#endif

/// What stands in place of a mark; `MarkdownLayout` draws it.
extension NSAttributedString.Key {
    /// A picture instead of its mark: the picture's name.
    static let notePicture = Self("murmeow.picture")
    /// The box of a to-do, ticked or not.
    static let noteBox = Self("murmeow.box")
    /// The dot of an item, by its depth.
    static let noteDot = Self("murmeow.dot")
    /// The bar beside a quote.
    static let noteBar = Self("murmeow.bar")
    /// The line under a row of a table.
    static let noteRow = Self("murmeow.row")
    /// A line across the page.
    static let noteRule = Self("murmeow.rule")
    /// Paper of another colour behind the letters: code, or what was marked.
    static let noteTint = Self("murmeow.tint")
}

/// How Markdown looks while it is written: as it does when it is read. The marks are there only around the cursor, and nothing
/// but them moves when it comes: those of a heading hang in the margin, a dash is a dot, brackets are a box.
@MainActor
enum MarkdownStyle {
    #if os(iOS)
    /// The margin the marks of headings hang in, and the smaller one on the right.
    static let gutter: CGFloat = 28
    private static let markSize: CGFloat = 11
    static let lineSpacing: CGFloat = 7
    #else
    static let gutter: CGFloat = 40
    private static let markSize: CGFloat = 13
    static let lineSpacing: CGFloat = 7
    #endif
    static let cursor = NoteColor(displayP3Red: 0, green: 0.75, blue: 1, alpha: 1)
    #if os(iOS)
    static let ink = UIColor.label, quiet = UIColor.secondaryLabel, faint = UIColor.tertiaryLabel, line = UIColor.separator
    #else
    static let ink = NSColor.labelColor, quiet = NSColor.secondaryLabelColor, faint = NSColor.tertiaryLabelColor, line = NSColor.separatorColor
    #endif
    /// From the edge of an item to its words, whatever its mark.
    private static let step: CGFloat = 26
    static let tint = ink.withAlphaComponent(0.07), marked = NoteColor(red: 1, green: 0.84, blue: 0, alpha: 0.38)

    // MARK: Letters

    /// The size of the text, with the user's own scale and, on the iPhone, the system's.
    static var size: CGFloat {
        let own = StyleStore.shared.style.textScale
        #if os(iOS)
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: 17 * own)
        #else
        return 16 * own
        #endif
    }

    static func font(_ size: CGFloat, _ weight: NoteFont.Weight = .regular) -> NoteFont {
        let f = NoteFont.systemFont(ofSize: size, weight: weight)
        #if os(iOS)
        typealias Design = UIFontDescriptor.SystemDesign
        #else
        typealias Design = NSFontDescriptor.SystemDesign
        #endif
        let d: Design = switch StyleStore.shared.style.font { case .system: .default; case .serif: .serif; case .rounded: .rounded; case .mono: .monospaced }
        #if os(iOS)
        return f.fontDescriptor.withDesign(d).map { UIFont(descriptor: $0, size: size) } ?? f
        #else
        return f.fontDescriptor.withDesign(d).flatMap { NSFont(descriptor: $0, size: size) } ?? f
        #endif
    }

    private static func mono(_ size: CGFloat, _ weight: NoteFont.Weight = .regular) -> NoteFont { .monospacedSystemFont(ofSize: size, weight: weight) }

    static func heading(_ level: Int) -> NoteFont { font((size * [1.6, 1.32, 1.14][min(level, 3) - 1]).rounded(), level < 3 ? .bold : .semibold) }

    /// The font of the title over the text.
    static var title: Font { .system(size: (size * 1.85).rounded(), weight: .bold, design: StyleStore.shared.style.font.design) }

    /// `secret`: a locked note is shown as it is, and in a password every letter has to be told from another.
    static func base(secret: Bool = false) -> [NSAttributedString.Key: Any] {
        [.font: secret ? mono(size * 0.94) : font(size), .foregroundColor: ink, .paragraphStyle: paragraph()]
    }

    private static let hidden: [NSAttributedString.Key: Any] = [.font: NoteFont.systemFont(ofSize: 0.01), .foregroundColor: NoteColor.clear]

    private static func paragraph(indent: CGFloat = 0, first: CGFloat = 0, before: CGFloat = 0, after: CGFloat = 0, height: CGFloat? = nil, spacing: CGFloat = lineSpacing) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = height == nil ? spacing : 0
        style.headIndent = gutter + indent
        style.firstLineHeadIndent = max(4, gutter + first)
        #if os(iOS)
        // The Mac's text ends where its container does.
        style.tailIndent = -20
        #endif
        style.paragraphSpacingBefore = before
        style.paragraphSpacing = after
        if let height { (style.minimumLineHeight, style.maximumLineHeight) = (height, height) }
        return style
    }

    /// What the styles depend on besides the text.
    struct Page {
        var blocks: [MarkdownSyntax.Span] = []
        var tables: [NSRange] = []
        /// The lines somebody writes in.
        var active: NSRange?
        /// Where the cursor stands; nil while words are chosen, so that they do not run from under the pointer.
        var caret: Int?
        var width: CGFloat = 600
        /// How large a picture is shown.
        var picture: (UUID) -> CGSize = { _ in CGSize(width: 200, height: 80) }

        func isActive(_ r: NSRange) -> Bool {
            guard let active else { return false }
            return NSIntersectionRange(active, r).length > 0 || NSLocationInRange(active.location, r) || r.location == active.location
        }

        /// Whether the marks around this are to be seen: the cursor is inside or right beside them. A link has to be entered, or
        /// its long address would jump out whenever one goes on writing behind it.
        func isShown(_ s: MarkdownSyntax.Span) -> Bool {
            guard let w = s.whole, let caret else { return false }
            return switch s.style {
            case .linkMark, .link, .wikiLink: caret > w.location && caret < NSMaxRange(w)
            default: caret >= w.location && caret <= NSMaxRange(w)
            }
        }
    }

    static func apply(to storage: NSTextStorage, range: NSRange, page: Page) {
        guard range.length > 0 else { return }
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes(base(), range: range)
        let text = storage.string as NSString, size = size

        func set(_ k: NSAttributedString.Key, _ v: Any, _ r: NSRange) { storage.addAttribute(k, value: v, range: r) }
        func hide(_ r: NSRange) { storage.addAttributes(hidden, range: r) }
        func dim(_ r: NSRange) { set(.foregroundColor, faint, r) }
        func clear(_ r: NSRange) { set(.foregroundColor, NoteColor.clear, r) }
        func width(_ r: NSRange) -> CGFloat { storage.attributedSubstring(from: r).size().width }
        /// These letters take exactly so much room, whatever they are: the last one is given what is missing.
        func fit(_ r: NSRange, _ w: CGFloat) { set(.kern, w - width(r), NSRange(location: NSMaxRange(r) - 1, length: 1)) }

        for span in MarkdownSyntax.spans(in: storage.string, range: range, blocks: page.blocks) {
            let r = span.range, line = text.lineRange(for: r)
            switch span.style {
            case .marker, .linkMark: if page.isShown(span) { dim(r) } else { hide(r) }
            case .rule:
                if page.isActive(line) { dim(r) } else { clear(r); set(.noteRule, true, r) }
            case .heading(let level):
                set(.font, heading(level), r)
                set(.paragraphStyle, paragraph(before: line.location == 0 ? 0 : [8, 6, 4][min(level, 3) - 1], after: 2, spacing: 4), line)
            case .headingMark:
                guard page.isActive(line) else { hide(r); continue }
                storage.addAttributes([.font: mono(markSize), .foregroundColor: faint], range: r)
                guard let p = (storage.attribute(.paragraphStyle, at: r.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { continue }
                p.firstLineHeadIndent = max(4, gutter - width(r))
                set(.paragraphStyle, p, line)
            case .bold: addTrait(bold: true, to: storage, r)
            case .italic: addTrait(bold: false, to: storage, r)
            case .strikethrough: set(.strikethroughStyle, NSUnderlineStyle.single.rawValue, r)
            case .highlight: set(.noteTint, marked, r)
            case .code: storage.addAttributes([.font: mono(size * 0.9), .noteTint: tint], range: r)
            case .codeBlock:
                storage.addAttributes([.font: mono(size * 0.86), .paragraphStyle: paragraph(indent: 14, first: 14, spacing: 5)], range: r)
                // Its first and last line are nothing but marks: the language stays, and the room they take.
                guard let whole = page.blocks.first(where: { $0.style == .codeBlock && NSIntersectionRange($0.range, r).length > 0 })?.range else { continue }
                for l in [text.lineRange(for: NSRange(location: whole.location, length: 0)), text.lineRange(for: NSRange(location: NSMaxRange(whole), length: 0))] {
                    let part = NSIntersectionRange(l, range), s = text.substring(with: l), marks = (String(s.prefix { " `~".contains($0) }) as NSString).length
                    guard part.length > 0, s.drop(while: { $0 == " " }).hasPrefix("```") || s.drop(while: { $0 == " " }).hasPrefix("~~~") else { continue }
                    storage.addAttributes([.font: mono(size * 0.7, .medium), .foregroundColor: faint, .paragraphStyle: paragraph(indent: 14, first: 14, height: (size * 1.5).rounded())], range: part)
                    if !page.isActive(whole) { hide(NSIntersectionRange(NSRange(location: l.location, length: marks), part)) }
                }
            case .frontmatter:
                if page.isActive(r) { storage.addAttributes([.font: mono(size * 0.82), .foregroundColor: quiet], range: r) } else {
                    let all = NSIntersectionRange(text.lineRange(for: r), range)
                    hide(all)
                    set(.paragraphStyle, paragraph(height: 1), all)
                }
            case .link, .wikiLink:
                storage.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .underlineColor: faint], range: r)
                // Of "Folder/Note|its name" only the name.
                if span.style == .wikiLink, !page.isShown(span) {
                    let s = text.substring(with: r) as NSString, bar = s.range(of: "|"), slash = s.range(of: "/", options: .backwards)
                    let cut = bar.location != NSNotFound ? NSMaxRange(bar) : slash.location != NSNotFound ? NSMaxRange(slash) : 0
                    if cut > 0, cut < s.length { hide(NSRange(location: r.location, length: cut)) }
                }
            case .quote:
                // "[!TIP] Title" is a title with something to say.
                if let m = text.substring(with: r).prefixMatch(of: /\[!(\w+)\][+-]?(?:[ \t]+|$)/) {
                    let n = (String(m.0) as NSString).length, word = (String(m.1) as NSString).length
                    set(.font, font(size, .semibold), r)
                    storage.addAttributes([.font: mono(size * 0.7, .semibold), .foregroundColor: quiet], range: NSRange(location: r.location, length: n))
                    if page.caret.map({ $0 >= r.location && $0 < r.location + n }) != true {
                        hide(NSRange(location: r.location, length: 2))
                        hide(NSRange(location: r.location + 2 + word, length: 1))
                    }
                } else { set(.foregroundColor, quiet, r) }
            case .quoteMark:
                let depth = CGFloat(text.substring(with: r).filter { $0 == ">" }.count)
                clear(r)
                set(.noteBar, Int(depth), line)
                fit(r, 16 * depth)
                set(.paragraphStyle, paragraph(indent: 16 * depth), line)
            case .listMarker:
                var end = NSMaxRange(r), lead: CGFloat = 0
                while end < NSMaxRange(line), text.character(at: end) == 32 || text.character(at: end) == 9 { end += 1 }
                // What stands before it, a quote's bar or the spaces of its depth.
                let start = r.location - (text.substring(with: NSRange(location: line.location, length: r.location - line.location)) as NSString).length
                let before = NSRange(location: start, length: r.location - start), depth = Int((CGFloat(before.length) / 2).rounded())
                if before.length > 0 { fit(before, CGFloat(before.length) * 11); lead = CGFloat(before.length) * 11 }
                let isTask = end + 3 < NSMaxRange(line) + 1 && NSMaxRange(line) >= end + 4 && ["[ ] ", "[x] ", "[X] "].contains(text.substring(with: NSRange(location: end, length: 4)))
                if isTask {
                    // The box says it all: the dash before it is never seen.
                    let box = NSRange(location: end, length: 4)
                    hide(NSRange(location: r.location, length: end - r.location))
                    clear(box)
                    set(.noteBox, text.character(at: end + 1) != 32, NSRange(location: end, length: 3))
                    fit(box, step)
                    lead += step
                } else if text.character(at: r.location) < 48 || text.character(at: r.location) > 57 {
                    let dot = NSRange(location: r.location, length: end - r.location)
                    clear(dot)
                    set(.noteDot, depth, r)
                    fit(dot, step)
                    lead += step
                } else {
                    let number = NSRange(location: r.location, length: end - r.location)
                    storage.addAttributes([.font: digits(size), .foregroundColor: quiet], range: number)
                    let w = max(step, ceil(width(number)) + 2)
                    fit(number, w)
                    lead += w
                }
                // Further lines of an item start under its text, not under its mark.
                set(.paragraphStyle, paragraph(indent: lead), line)
            case .done: storage.addAttributes([.foregroundColor: quiet, .strikethroughStyle: NSUnderlineStyle.single.rawValue], range: r)
            case .picture(let id):
                hide(line)
                set(.notePicture, id.uuidString, r)
                set(.paragraphStyle, paragraph(height: page.picture(id).height + 14), line)
            }
        }
        for t in page.tables where NSIntersectionRange(t, range).length > 0 { table(t, storage, page) }
    }

    private static func digits(_ size: CGFloat) -> NoteFont { .monospacedDigitSystemFont(ofSize: size, weight: .regular) }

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
            storage.addAttributes([.font: mono(size * 0.86), .paragraphStyle: paragraph()], range: range)
            for r in rows { for b in r.bars where b < NSMaxRange(r.line) { storage.addAttribute(.foregroundColor, value: faint, range: NSRange(location: b, length: 1)) } }
        }
        guard !page.isActive(range) else { return plain() }
        addTrait(bold: true, to: storage, rows[0].line)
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

    private static func addTrait(bold: Bool, to storage: NSTextStorage, _ range: NSRange) {
        storage.enumerateAttribute(.font, in: range) { value, part, _ in
            guard let old = value as? NoteFont, old.pointSize > 1 else { return }
            #if os(iOS)
            let d = old.fontDescriptor, new = d.withSymbolicTraits(d.symbolicTraits.union(bold ? .traitBold : .traitItalic)).map { UIFont(descriptor: $0, size: old.pointSize) }
            #else
            let d = old.fontDescriptor, new = NSFont(descriptor: d.withSymbolicTraits(d.symbolicTraits.union(bold ? .bold : .italic)), size: old.pointSize)
            #endif
            if let new { storage.addAttribute(.font, value: new, range: part) }
        }
    }
}

// MARK: - What stands for the marks

/// Draws the boxes, dots, bars, cards and pictures behind the text, the same on every device.
final class MarkdownLayout: NSLayoutManager {
    weak var painter: MarkdownPainter?

    private func each(_ key: NSAttributedString.Key, in range: NSRange, _ body: (NSRange, Any) -> Void) {
        guard let textStorage else { return }
        textStorage.enumerateAttribute(key, in: NSIntersectionRange(range, NSRange(location: 0, length: textStorage.length))) { v, r, _ in if let v { body(r, v) } }
    }

    /// Where the letters stand, from the top of the text.
    func baseline(_ i: Int) -> CGFloat {
        let g = glyphIndexForCharacter(at: i)
        return lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY + location(forGlyphAt: g).y
    }

    func place(of r: NSRange) -> CGRect {
        guard let c = textContainers.first else { return .zero }
        return boundingRect(forGlyphRange: glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: c)
    }

    private func lines(_ r: NSRange) -> CGRect {
        var out = CGRect.null
        enumerateLineFragments(forGlyphRange: glyphRange(forCharacterRange: r, actualCharacterRange: nil)) { f, _, _, _, _ in out = out.union(f) }
        return out
    }

    private func fill(_ r: CGRect, _ radius: CGFloat, _ color: NoteColor) {
        color.setFill()
        #if os(iOS)
        UIBezierPath(roundedRect: r, cornerRadius: radius).fill()
        #else
        NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius).fill()
        #endif
    }

    override func drawBackground(forGlyphRange glyphs: NSRange, at o: CGPoint) {
        super.drawBackground(forGlyphRange: glyphs, at: o)
        MainActor.assumeIsolated { draw(characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), o) }
    }

    @MainActor private func draw(_ seen: NSRange, _ o: CGPoint) {
        guard let painter, let textContainer = textContainers.first, let textStorage, textStorage.length > 0 else { return }
        let left = o.x + MarkdownStyle.gutter, width = painter.page.width
        func moved(_ r: CGRect) -> CGRect { r.offsetBy(dx: o.x, dy: o.y) }
        func font(_ i: Int) -> NoteFont { textStorage.attribute(.font, at: i, effectiveRange: nil) as? NoteFont ?? MarkdownStyle.font(MarkdownStyle.size) }

        for b in painter.page.blocks where b.style == .codeBlock && NSIntersectionRange(b.range, seen).length > 0 {
            let r = moved(lines(b.range))
            fill(CGRect(x: left, y: r.minY, width: width, height: r.height), 10, MarkdownStyle.tint)
        }
        each(.noteTint, in: seen) { r, color in
            guard let color = color as? NoteColor else { return }
            let g = glyphRange(forCharacterRange: r, actualCharacterRange: nil)
            enumerateEnclosingRects(forGlyphRange: g, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: textContainer) { box, _ in
                // Around the letters, not the whole height of the line.
                let i = self.characterIndexForGlyph(at: self.glyphIndex(for: CGPoint(x: box.midX, y: box.midY), in: textContainer)), f = font(i), y = self.baseline(i)
                self.fill(moved(CGRect(x: box.minX - 1.5, y: y - f.ascender - 1, width: box.width + 3, height: f.ascender - f.descender + 2)), 4, color)
            }
        }
        each(.noteRow, in: seen) { r, _ in
            let r = moved(lines(r))
            fill(CGRect(x: left, y: r.maxY - 1, width: width, height: 1), 0, MarkdownStyle.line)
        }
        each(.noteRule, in: seen) { r, _ in
            let r = moved(lines(r))
            fill(CGRect(x: left, y: r.midY.rounded() - 2, width: width, height: 1), 0, MarkdownStyle.line)
        }
        each(.noteBar, in: seen) { r, depth in
            // Lines one under another make one bar, whose end is where the letters end.
            var last = NSRange(location: 0, length: 0)
            let isLast = NSMaxRange(r) >= textStorage.length || textStorage.attribute(.noteBar, at: NSMaxRange(r), longestEffectiveRange: &last, in: NSRange(location: NSMaxRange(r), length: textStorage.length - NSMaxRange(r))) == nil
            let r = moved(lines(r))
            for d in 0..<(depth as? Int ?? 1) { fill(CGRect(x: left + CGFloat(d) * 16, y: r.minY, width: 3, height: r.height - (isLast ? MarkdownStyle.lineSpacing : 0)), 1.5, MarkdownStyle.faint) }
        }
        each(.noteDot, in: seen) { r, depth in
            let p = moved(place(of: r)), y = o.y + baseline(r.location) - font(r.location).xHeight / 2, s = (MarkdownStyle.size * 0.32).rounded()
            let box = CGRect(x: p.minX + 6, y: y - s / 2, width: s, height: s)
            if (depth as? Int ?? 0) % 2 == 0 { fill(box, s / 2, MarkdownStyle.quiet) } else {
                MarkdownStyle.quiet.setStroke()
                #if os(iOS)
                let c = UIBezierPath(ovalIn: box.insetBy(dx: 0.5, dy: 0.5))
                #else
                let c = NSBezierPath(ovalIn: box.insetBy(dx: 0.5, dy: 0.5))
                #endif
                c.lineWidth = 1
                c.stroke()
            }
        }
        each(.noteBox, in: seen) { r, done in
            let p = moved(place(of: r)), y = o.y + baseline(r.location) - font(r.location).capHeight / 2, isDone = done as? Bool == true, s = MarkdownStyle.size * 1.06
            guard let i = Self.box(isDone, s) else { return }
            i.draw(in: CGRect(x: p.minX, y: y - i.size.height / 2, width: i.size.width, height: i.size.height))
        }
        each(.notePicture, in: seen) { r, name in
            guard let id = (name as? String).flatMap(UUID.init(uuidString:)) else { return }
            let l = moved(lines(r)), size = painter.shownSize(id), place = CGRect(x: left, y: l.maxY - size.height - 7, width: size.width, height: size.height)
            guard let i = painter.pictures[id] else { return fill(place, 10, MarkdownStyle.tint) }
            #if os(iOS)
            guard let c = UIGraphicsGetCurrentContext() else { return }
            c.saveGState()
            UIBezierPath(roundedRect: place, cornerRadius: 10).addClip()
            UIImage(cgImage: i).draw(in: place)
            c.restoreGState()
            #else
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: place, xRadius: 10, yRadius: 10).addClip()
            NSImage(cgImage: i, size: size).draw(in: place, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
            #endif
        }
    }

    @MainActor private static func box(_ isDone: Bool, _ size: CGFloat) -> PlatformImage? {
        let name = isDone ? "checkmark.square.fill" : "square"
        #if os(iOS)
        return UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .regular))?.withTintColor(MarkdownStyle.quiet, renderingMode: .alwaysOriginal)
        #else
        let look = NSImage.SymbolConfiguration(pointSize: size, weight: .regular).applying(.init(paletteColors: isDone ? [.textBackgroundColor, MarkdownStyle.quiet] : [MarkdownStyle.quiet]))
        return NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(look)
        #endif
    }

    #if os(iOS)
    private typealias PlatformImage = UIImage
    #else
    private typealias PlatformImage = NSImage
    #endif
}

// MARK: - When it is styled

extension NoteTextView {
    #if os(iOS)
    var words: String { text }
    var chosen: NSRange { get { selectedRange } set { selectedRange = newValue } }
    var isWriting: Bool { isFirstResponder }
    var isComposing: Bool { markedTextRange != nil }
    var storage: NSTextStorage? { textStorage }
    var lettersWidth: CGFloat { textContainer.size.width - MarkdownStyle.gutter - 20 }
    #else
    var words: String { string }
    var chosen: NSRange { get { selectedRange() } set { setSelectedRange(newValue) } }
    var isWriting: Bool { window?.firstResponder === self }
    var isComposing: Bool { hasMarkedText() }
    var storage: NSTextStorage? { textStorage }
    var lettersWidth: CGFloat { (textContainer?.size.width ?? 600) - MarkdownStyle.gutter }
    #endif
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
    /// The sizes on the page have changed.
    var resized: (() -> Void)?
    private(set) var pictures: [UUID: CGImage] = [:]
    private var asked: Set<UUID> = []

    func textStorage(_ s: NSTextStorage, didProcessEditing mask: NoteEditActions, range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        if let e = edited {
            let end = max(NSMaxRange(e) + delta, NSMaxRange(range)), start = min(e.location, range.location)
            edited = NSRange(location: start, length: max(0, end - start))
        } else { edited = range }
        lengthChange += delta
    }

    func paint(_ v: NoteTextView) {
        // Text still being composed, as in Japanese, is left alone.
        guard !v.isComposing, let edited, let storage = v.storage else { return }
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
        (page.active, page.caret) = (active(v), caret(v))
        let all = NSRange(location: 0, length: storage.length)
        apply(same ? [NSIntersectionRange(edited, all), before, page.active].compactMap(\.self) : [all], v)
        focus(v, again: true)
    }

    private var lit: NSRange?

    /// All but the sentence or the paragraph in hand steps back, for who has asked for it.
    func focus(_ v: NoteTextView, again: Bool = false) {
        guard let storage = v.storage else { return }
        let new = v.isWriting ? NoteFocus.now.lit(storage.string, v.chosen) : nil
        guard again || new != lit else { return }
        let old = lit, all = NSRange(location: 0, length: storage.length)
        lit = new
        func outside(_ new: NSRange, _ body: (NSRange) -> Void) {
            for part in [NSRange(location: 0, length: new.location), NSRange(location: NSMaxRange(new), length: all.length - NSMaxRange(new))] where part.length > 0 {
                // What is hidden stays so.
                storage.enumerateAttribute(.foregroundColor, in: part) { color, r, _ in if color as? NoteColor != .clear { body(r) } }
            }
        }
        #if os(iOS)
        // There is nothing to lay over the text here: it is styled anew, and then the rest of it made pale.
        if old != nil, old != new { apply([all], v) }
        if let new { storage.beginEditing(); outside(new) { storage.addAttribute(.foregroundColor, value: MarkdownStyle.faint, range: $0) }; storage.endEditing() }
        #else
        guard let layout = v.layoutManager else { return }
        if old != nil || new != nil { layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all) }
        if let new { outside(new) { layout.addTemporaryAttribute(.foregroundColor, value: MarkdownStyle.faint, forCharacterRange: $0) } }
        #endif
    }

    /// The cursor has moved, or left.
    func look(_ v: NoteTextView) {
        guard edited == nil, !v.isComposing, let storage = v.storage else { return }
        let new = active(v), caret = caret(v)
        guard new != page.active || caret != page.caret else { return focus(v) }
        let old = page
        (page.active, page.caret) = (new, caret)
        // Within a line only the marks that come up or go make a difference.
        if old.active == new, let new {
            let spans = MarkdownSyntax.spans(in: storage.string, range: new, blocks: page.blocks)
            let isCallout = (storage.string as NSString).substring(with: new).contains("[!")
            guard isCallout || spans.contains(where: { old.isShown($0) != page.isShown($0) }) else { return focus(v) }
        }
        apply([old.active, new].compactMap(\.self), v)
        focus(v, again: true)
    }

    func paintAll(_ v: NoteTextView) {
        guard edited == nil, !v.isComposing else { return }
        apply([NSRange(location: 0, length: v.storage?.length ?? 0)], v)
        focus(v, again: true)
    }

    private func apply(_ ranges: [NSRange], _ v: NoteTextView) {
        guard let storage = v.storage else { return }
        let text = storage.string as NSString, all = NSRange(location: 0, length: text.length)
        page.width = v.lettersWidth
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
        v.typingAttributes = MarkdownStyle.base()
        #if os(macOS)
        v.needsDisplay = true
        #endif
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

    private func caret(_ v: NoteTextView) -> Int? { v.isWriting && v.chosen.length == 0 ? v.chosen.location : nil }

    /// The line of the cursor, with the whole block it belongs to. Nothing while a longer passage is chosen: it is there to be read.
    private func active(_ v: NoteTextView) -> NSRange? {
        guard v.isWriting else { return nil }
        let text = v.words as NSString, at = v.chosen
        guard NSMaxRange(at) <= text.length else { return nil }
        var r = text.lineRange(for: at)
        if at.length > 0, text.substring(with: at).contains("\n") { return nil }
        for b in page.blocks.map(\.range) + page.tables where touches(b, r) || at.location >= b.location && at.location <= NSMaxRange(b) { r = NSUnionRange(r, text.lineRange(for: b)) }
        return r
    }

    private func size(_ id: UUID, _ v: NoteTextView?) -> CGSize {
        let most = CGSize(width: min(560, max(100, page.width)), height: 440)
        if let i = pictures[id] {
            // On a Retina screen every point has two dots.
            let w = CGFloat(i.width) / 2, h = CGFloat(i.height) / 2, k = min(1, most.width / w, most.height / h)
            return CGSize(width: w * k, height: h * k)
        }
        if asked.insert(id).inserted, let s = source?(id) {
            Task { [weak self, weak v] in
                guard let i = await Self.load(s), let self else { return }
                self.pictures[id] = i
                if let v { self.paintAll(v); self.resized?() }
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
