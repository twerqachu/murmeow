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
