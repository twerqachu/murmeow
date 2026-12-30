import Foundation

/// Finds the Markdown in a note, for the editor to show it styled while the marks stay in the text.
enum MarkdownSyntax {
    enum Style: Equatable {
        case marker, linkMark, headingMark, heading(Int), bold, italic, strikethrough, code, link, wikiLink, quote, highlight, listMarker, done, codeBlock, frontmatter, rule, quoteMark, picture(UUID)
    }

    struct Span: Equatable {
        var range: NSRange
        var style: Style
        /// Of a mark and of what it marks: both with everything between them. The marks are shown while the cursor is in there.
        var whole: NSRange?
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
    }

    private static let fence = regex(#"^ {0,3}(`{3,}|~{3,})([^\n]*)$"#)
    private static let frontmatter = regex(#"\A---[ \t]*\n(?:[^\n]*\n)*?---[ \t]*$"#)
    private static let heading = regex(#"^(#{1,6}[ \t]+)(.+)$"#)
    private static let quote = regex(#"^([ \t]*(?:>[ \t]?)+)(.*)$"#)
    private static let list = regex(#"^[ \t]*([-*+]|\d{1,9}[.)])[ \t]+(?:(\[[ xX]\])[ \t]+(.*))?"#)
    private static let rule = regex(#"^[ \t]*(?:-{3,}|\*{3,}|_{3,})[ \t]*$"#)
    private static let code = regex(#"(?<!`)(`+)(?!`)(.+?)(?<!`)\1(?!`)"#)
    private static let link = regex(#"(!?\[)([^\]\n]*)(\]\([^)\n]+\))"#)
    private static let picture = regex(#"^[ \t]*!\[[^\]\n]*\]\(picture:([0-9A-Fa-f-]{36})\)[ \t]*$"#)
    private static let table = regex(#"^\|[^\n]*\n\|[ \t:|-]*-[ \t:|-]*$(?:\n\|[^\n]*)*"#)
    private static let wikiLink = regex(#"(!?\[\[)([^\]\n]+)(\]\])"#)
    private static let address = regex(#"https?://[^\s<>)\]]+"#)
    private static let emphasis: [(NSRegularExpression, Style)] = [
        (regex(#"(\*\*|(?<!\w)__)(?=\S)(.+?)(?<=\S)(\1)(?!\*)"#), .bold),
        (regex(#"(?<![*\\])(\*)(?=[^\s*])((?:[^*\n]|\*\*[^*\n]+\*\*)+?)(?<=\S)(\*)(?!\*)"#), .italic),
        (regex(#"(?<=\*\*)(\*)(?=[^\s*])([^*\n]+?)(\*)(?=\*\*)"#), .italic),
        (regex(#"(?<![\w_\\])(_)(?=[^\s_])([^_\n]+?)(?<=\S)(_)(?![\w_])"#), .italic),
        (regex(#"(~~)(?=\S)(.+?)(?<=\S)(~~)"#), .strikethrough),
        (regex(#"(==)(?=[^\s=])(.+?)(?<=[^\s=])(==)"#), .highlight),
    ]

    /// A line that belongs to no paragraph before it: an empty one, a heading, an item.
    private static let edge = #"[ \t]*(?:$|#{1,6}[ \t]|[-*+][ \t]|\d{1,9}[.)][ \t]|>|\||```|~~~|-{3,}|!\[)"#
    private static let edgeLine = regex("^" + edge)
    static func isRule(_ line: String) -> Bool { rule.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) != nil }
    static func isEdge(_ line: NSRange, in string: String) -> Bool { edgeLine.firstMatch(in: string, options: .anchored, range: line) != nil }

    /// The same marks around several lines of one paragraph. Only a pair that nothing in a line has claimed.
    private static let wide: [(NSRegularExpression, Style)] = [(#"\*\*"#, #"\*"#, Style.bold), ("~~", "~", .strikethrough), ("==", "=", .highlight)].map { mark, sign, style in
        let end = "\\n(?!\(edge))", word = "(?:(?!\(mark))(?:[^\\n]|\(end)))"
        return (regex("(?<!\(sign))(\(mark))(?=[^\\s\(sign)])(\(word)*?\(end)\(word)*?)(?<=[^\\s\(sign)])(\(mark))(?!\(sign))"), style)
    }

    /// Code blocks and the frontmatter: what spans lines, and where nothing else counts as Markdown.
    static func blocks(in string: String) -> [Span] {
        let text = string as NSString
        let all = NSRange(location: 0, length: text.length)
        var blocks: [Span] = []
        var start = 0
        if text.hasPrefix("---"), let match = frontmatter.firstMatch(in: string, range: all) {
            blocks.append(Span(range: match.range, style: .frontmatter))
            start = NSMaxRange(match.range)
        }
        var open: (location: Int, mark: String)?
        fence.enumerateMatches(in: string, range: NSRange(location: start, length: text.length - start)) { match, _, _ in
            guard let match else { return }
            let mark = text.substring(with: match.range(at: 1))
            let rest = text.substring(with: match.range(at: 2))
            if let current = open {
                guard mark.first == current.mark.first, mark.count >= current.mark.count, rest.allSatisfy(\.isWhitespace) else { return }
                blocks.append(Span(range: NSRange(location: current.location, length: NSMaxRange(match.range) - current.location), style: .codeBlock))
                open = nil
            } else if mark.first == "~" || !rest.contains("`") {
                open = (match.range.location, mark)
            }
        }
        if let open {
            blocks.append(Span(range: NSRange(location: open.location, length: text.length - open.location), style: .codeBlock))
        }
        return blocks
    }

    static func tables(in string: String, outside blocks: [Span]) -> [NSRange] {
        guard string.contains("|") else { return [] }
        return table.matches(in: string, range: NSRange(location: 0, length: (string as NSString).length)).map(\.range).filter { t in !blocks.contains { intersection($0.range, t) != nil } }
    }

    /// The styles within whole lines, in the order they are to be laid over one another.
    static func spans(in string: String, range: NSRange, blocks: [Span]) -> [Span] {
        var spans: [Span] = []
        var plain: [NSRange] = []
        var position = range.location
        for block in blocks {
            guard let part = intersection(block.range, range) else { continue }
            if part.location > position { plain.append(NSRange(location: position, length: part.location - position)) }
            spans.append(Span(range: part, style: block.style))
            position = max(position, NSMaxRange(part))
        }
        if position < NSMaxRange(range) { plain.append(NSRange(location: position, length: NSMaxRange(range) - position)) }
        for part in plain { addSpans(in: string, range: part, to: &spans) }
        return spans
    }

    private static func addSpans(in string: String, range: NSRange, to spans: inout [Span]) {
        func each(_ regex: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            // Look past the range's edges, so that a lookbehind sees what stands there
            regex.enumerateMatches(in: string, options: .withTransparentBounds, range: range) { match, _, _ in match.map(body) }
        }
        func add(_ range: NSRange, _ style: Style, _ whole: NSRange? = nil) {
            if range.location != NSNotFound, range.length > 0 { spans.append(Span(range: range, style: style, whole: whole)) }
        }

        each(heading) { match in
            add(match.range, .heading(self.string(match.range(at: 1), in: string).prefix { $0 == "#" }.count))
            add(match.range(at: 1), .headingMark)
        }
        each(quote) { match in
            add(match.range(at: 2), .quote)
            add(match.range(at: 1), .quoteMark)
        }
        var rules: [NSRange] = []
        each(rule) { match in
            rules.append(match.range)
            add(match.range, .rule)
        }
        each(list) { match in
            guard !rules.contains(where: { intersection($0, match.range) != nil }) else { return }
            add(match.range(at: 1), .listMarker)
            if match.range(at: 2).location != NSNotFound, self.string(match.range(at: 2), in: string) != "[ ]" {
                add(match.range(at: 3), .done)
            }
        }

        // Nothing inside code or an address is Markdown
        var taken = rules
        each(picture) { match in
            guard let id = UUID(uuidString: self.string(match.range(at: 1), in: string)) else { return }
            add(match.range, .picture(id))
            taken.append(match.range)
        }
        func isFree(_ range: NSRange) -> Bool { !taken.contains { intersection($0, range) != nil } }
        each(code) { match in
            add(match.range, .code)
            let marks = match.range(at: 1).length
            add(NSRange(location: match.range.location, length: marks), .marker, match.range)
            add(NSRange(location: NSMaxRange(match.range) - marks, length: marks), .marker, match.range)
            taken.append(match.range)
        }
        for (regex, style) in [(wikiLink, Style.wikiLink), (link, .link)] {
            each(regex) { match in
                guard isFree(match.range) else { return }
                // A picture from elsewhere is shown as it is written: hidden marks would leave nothing of it.
                let isPicture = self.string(match.range(at: 1), in: string).hasPrefix("!")
                add(match.range(at: 2), style, match.range)
                if !isPicture { add(match.range(at: 1), .linkMark, match.range); add(match.range(at: 3), .linkMark, match.range) }
                if style == .wikiLink { taken.append(match.range) } else { taken.append(match.range(at: 3)) }
            }
        }
        each(address) { match in
            guard isFree(match.range) else { return }
            add(match.range, .link)
            taken.append(match.range)
        }
        var pairs: [NSRange] = []
        for (regex, style) in emphasis + wide {
            each(regex) { match in
                let marks = [match.range(at: 1), match.range(at: 3)]
                guard marks.allSatisfy(isFree) else { return }
                if marks.contains(where: { m in pairs.contains { intersection($0, m) != nil } }) { return }
                pairs += marks
                add(match.range(at: 2), style, match.range)
                add(match.range(at: 1), .marker, match.range)
                add(match.range(at: 3), .marker, match.range)
            }
        }
    }

    enum Link: Equatable {
        case note(String), address(String)
    }

    /// Where the link at `location` leads.
    static func link(in string: String, at location: Int) -> Link? {
        let text = string as NSString
        guard location < text.length else { return nil }
        let line = text.lineRange(for: NSRange(location: location, length: 0))
        func match(_ regex: NSRegularExpression) -> NSTextCheckingResult? {
            regex.matches(in: string, range: line).first { NSLocationInRange(location, $0.range) }
        }
        if let match = match(wikiLink) { return .note(self.string(match.range(at: 2), in: string)) }
        if let match = match(link) {
            var target = self.string(match.range(at: 3), in: string).dropFirst(2).dropLast()
            if let title = target.firstRange(of: /[ \t]+"[^"]*"$/) { target = target[..<title.lowerBound] }
            let address = target.trimmingCharacters(in: CharacterSet(charactersIn: "<> "))
            if address.contains(/^[a-zA-Z][a-zA-Z0-9+.\-]*:/) { return .address(address) }
            return .note(address.removingPercentEncoding ?? address)
        }
        return match(address).map { .address(self.string($0.range, in: string)) }
    }

    private static func string(_ range: NSRange, in string: String) -> String {
        (string as NSString).substring(with: range)
    }

    private static func intersection(_ a: NSRange, _ b: NSRange) -> NSRange? {
        let range = NSIntersectionRange(a, b)
        return range.length > 0 ? range : nil
    }
}
