#if os(macOS)
import AppKit

/// How Markdown looks while it is written: headings large, bold bold, and the marks pale beside them.
@MainActor
enum MarkdownStyle {
    private static let size: CGFloat = 15
    private static let font = NSFont.systemFont(ofSize: size)
    private static let codeFont = NSFont.monospacedSystemFont(ofSize: size - 1.5, weight: .regular)

    static let base: [NSAttributedString.Key: Any] = [
        .font: font,
        .foregroundColor: NSColor.labelColor,
        .paragraphStyle: paragraph(),
    ]

    private static func paragraph(indent: CGFloat = 0, before: CGFloat = 0) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 4
        style.headIndent = indent
        style.paragraphSpacingBefore = before
        return style
    }

    private static func headingFont(_ level: Int) -> NSFont {
        .systemFont(ofSize: [26, 21, 18, 16, 15, 15][min(max(level, 1), 6) - 1], weight: .bold)
    }

    static func apply(to storage: NSTextStorage, range: NSRange, blocks: [MarkdownSyntax.Span]) {
        guard range.length > 0 else { return }
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.setAttributes(base, range: range)
        let text = storage.string as NSString

        for span in MarkdownSyntax.spans(in: storage.string, range: range, blocks: blocks) {
            switch span.style {
            case .marker:
                storage.addAttribute(.foregroundColor, value: NSColor.tertiaryLabelColor, range: span.range)
            case .heading(let level):
                storage.addAttribute(.font, value: headingFont(level), range: span.range)
                let before: CGFloat = span.range.location == 0 ? 0 : 8
                storage.addAttribute(.paragraphStyle, value: paragraph(before: before), range: text.lineRange(for: span.range))
            case .bold:
                addTrait(.bold, to: storage, span.range)
            case .italic:
                addTrait(.italic, to: storage, span.range)
            case .strikethrough:
                storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: span.range)
            case .highlight:
                storage.addAttribute(.backgroundColor, value: NSColor.tertiaryLabelColor, range: span.range)
            case .code:
                storage.addAttributes([.font: codeFont, .backgroundColor: NSColor.quaternaryLabelColor], range: span.range)
            case .codeBlock:
                storage.addAttributes([.font: codeFont, .foregroundColor: NSColor.secondaryLabelColor], range: span.range)
            case .frontmatter:
                storage.addAttributes([.font: codeFont, .foregroundColor: NSColor.tertiaryLabelColor], range: span.range)
            case .link, .wikiLink:
                storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: span.range)
                storage.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: span.range)
            case .quote:
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: span.range)
            case .listMarker:
                storage.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: span.range)
                let line = text.lineRange(for: span.range)
                var end = NSMaxRange(span.range)
                while end < NSMaxRange(line), text.character(at: end) == 32 { end += 1 }
                // Further lines of an item start under its text, not under its mark
                let prefix = text.substring(with: NSRange(location: line.location, length: end - line.location))
                let width = (prefix as NSString).size(withAttributes: [.font: font]).width
                storage.addAttribute(.paragraphStyle, value: paragraph(indent: width), range: line)
            case .taskMark:
                storage.addAttributes([.font: codeFont, .foregroundColor: NSColor.secondaryLabelColor], range: span.range)
            case .done:
                storage.addAttributes([
                    .foregroundColor: NSColor.secondaryLabelColor,
                    .strikethroughStyle: NSUnderlineStyle.single.rawValue,
                ], range: span.range)
            }
        }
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

/// Styles what was typed, and everything below it only when a block of code was opened or closed.
@MainActor
final class MarkdownPainter: NSObject, @preconcurrency NSTextStorageDelegate {
    private(set) var blocks: [MarkdownSyntax.Span] = []
    /// What has changed since the text was last styled.
    private var edited: NSRange?
    private var lengthChange = 0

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
        let text = storage.string, new = MarkdownSyntax.blocks(in: text), oldEnd = NSMaxRange(edited) - lengthChange
        let expected = blocks.map { b -> MarkdownSyntax.Span in
            var b = b
            if b.range.location >= oldEnd { b.range.location += lengthChange } else if NSMaxRange(b.range) >= oldEnd { b.range.length += lengthChange }
            return b
        }
        let all = NSRange(location: 0, length: storage.length)
        let range = new == expected ? (text as NSString).lineRange(for: NSIntersectionRange(edited, all)) : all
        (blocks, self.edited, lengthChange) = (new, nil, 0)
        MarkdownStyle.apply(to: storage, range: range, blocks: new)
        v.typingAttributes = MarkdownStyle.base
    }

    func isCode(at i: Int) -> Bool { blocks.contains { NSLocationInRange(i, $0.range) } }
}
#endif
