import CryptoKit
import Foundation

struct NoteText: Codable, Equatable {
    var title = ""
    var body = ""
    /// What the pictures of a locked note are sealed with, by picture: each has a key of its own.
    var pictureKeys: [String: Data]?
}

/// A Markdown note. An open one keeps its words in `text`; a locked one has only `sealed`, see `NoteVault`,
/// and nothing about it but the dates and the pin can be read without the key.
struct Note: Codable, Identifiable, Equatable {
    var id = UUID()
    var created = Date.now
    var modified = Date.now
    var pinned = false
    /// Where its document lies in the shared database or in what was imported: "Work/Projects", empty at the top. The user
    /// sees notebooks instead, see `NotesStore.shelve`; the path stays, because others find the document by it.
    /// Locked notes have none: its name would say what they are about.
    var folder = ""
    /// The `folder` for which the note was put into a notebook. Where the two differ, that has yet to be done.
    var shelved: String?
    var text: NoteText?
    var sealed: Data?
    /// Under which key it is sealed, see `NoteVault.Header`.
    var vault: UUID?
    /// The note this was split off from when two devices had changed it at once. The sealed text still belongs to that one.
    var origin: UUID?
    /// The pictures in the text. Known for a locked note as well, or a device could not bring them before it is opened.
    var pictures: [UUID]?
    /// Another version of a note that was locked elsewhere while this one was typed here. Until the vault is open there is no
    /// key to seal it with: it stays on this device, unseen and unsent.
    var waits: Bool?
    /// Prints of what it said before, as far as other devices may have seen it. Where two places are synced with, an older
    /// text comes by one of them after a newer one came by the other: by this it is known for an older one, not a rival.
    var steps: [String]?

    /// What it says now.
    var step: String {
        let d = sealed ?? Data(((text?.title ?? "") + "\n" + (text?.body ?? "")).utf8)
        return SHA256.hash(data: d).prefix(8).map { String(format: "%02x", $0) }.joined()
    }
    /// To be called before the words are replaced.
    mutating func leaveStep() { steps = Self.steps(steps, [step]) }
    static func steps(_ a: [String]?, _ b: [String]?) -> [String]? {
        guard let b, !b.isEmpty else { return a }
        return Array(((a ?? []).filter { !b.contains($0) } + b).suffix(100))
    }

    var isLocked: Bool { sealed != nil }
}

/// What a locked note can start from.
enum NoteTemplate: CaseIterable {
    case card, login, document, blank

    var title: String {
        switch self {
        case .card: loc("Карта")
        case .login: loc("Пароль")
        case .document: loc("Документ")
        case .blank: loc("Пустая")
        }
    }

    var symbol: String {
        switch self {
        case .card: "creditcard"
        case .login: "key"
        case .document: "person.text.rectangle"
        case .blank: "lock.doc"
        }
    }

    var text: NoteText {
        let fields: [String] = switch self {
        case .card: [loc("Номер карты"), loc("Срок"), loc("Имя на карте"), "CVV", loc("PIN-код")]
        case .login: [loc("Сайт"), loc("Логин"), loc("Пароль")]
        case .document: [loc("Имя"), loc("Номер"), loc("Выдан"), loc("Действует до")]
        case .blank: []
        }
        return NoteText(title: self == .blank ? "" : title, body: fields.map { "- \($0): " }.joined(separator: "\n"))
    }
}

/// "- Label: value" in a locked note: shown as a row that can be copied, with secrets covered.
struct NoteField: Equatable {
    var label: String
    var value: String

    init?(_ s: String) {
        guard let m = s.wholeMatch(of: /([^:\[\]`*]{1,40}):(?:\s+(.*))?\s*/) else { return nil }
        label = m.1.trimmingCharacters(in: .whitespaces)
        value = (m.2.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
        if label.isEmpty { return nil }
    }

    private var digits: String { value.filter { $0.isNumber } }

    /// 12 to 19 digits with the check digit in its place.
    var isCardNumber: Bool {
        guard value.allSatisfy({ $0.isASCII && $0.isNumber || $0 == " " || $0 == "-" }), (12...19).contains(digits.count) else { return false }
        let sum = digits.reversed().enumerated().reduce(0) { s, x in
            let d = x.element.wholeNumberValue ?? 0, v = x.offset % 2 == 1 ? d * 2 : d
            return s + (v > 9 ? v - 9 : v)
        }
        return sum % 10 == 0
    }

    var isSecret: Bool {
        guard !value.isEmpty else { return false }
        let l = label.lowercased()
        return isCardNumber || ["cvv", "cvc", "pin", "пин", "парол", "passw", "код", "code", "ключ", "key", "secret", "секрет", "token", "токен"].contains { l.contains($0) }
    }

    var covered: String { isCardNumber ? "•••• " + digits.suffix(4) : "••••••" }
    var shown: String {
        guard isCardNumber else { return value }
        return stride(from: 0, to: digits.count, by: 4).map { String(digits.dropFirst($0).prefix(4)) }.joined(separator: " ")
    }
    /// Forms take the number without spaces.
    var copied: String { isCardNumber ? digits : value }
}

/// Links between notes and tags inside them.
enum NoteMarks {
    struct Link: Equatable { var target: String; var shown: String }

    static func links(_ body: String) -> [Link] {
        prose(body).matches(of: /\[\[([^\]|#\n]+)(?:#[^\]|\n]*)?(?:\|([^\]\n]+))?\]\]/).map { m in
            let t = m.1.trimmingCharacters(in: .whitespaces)
            return Link(target: t, shown: m.2.map { $0.trimmingCharacters(in: .whitespaces) } ?? name(t))
        }
    }

    /// "Work/Plan.md" → "Plan".
    static func name(_ target: String) -> String {
        let last = target.split(separator: "/").last.map(String.init) ?? target
        return last.lowercased().hasSuffix(".md") ? String(last.dropLast(3)) : last
    }

    static func tags(_ body: String) -> [String] {
        var out: [String] = []
        func add(_ s: some StringProtocol) {
            let t = s.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " '\"#"))
            if !t.isEmpty, !t.allSatisfy(\.isNumber), !out.contains(t) { out.append(t) }
        }
        if let line = frontMatter(body).first(where: { $0.lowercased().hasPrefix("tags:") }) {
            line.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " []")).split(separator: ",").forEach { add($0) }
        }
        for m in prose(body).matches(of: /(?:^|[\s(>])#([\p{L}\p{N}][\p{L}\p{N}_\/\-]{0,31})/.anchorsMatchLineEndings()) { add(m.1) }
        return out
    }

    /// The lines between "---" at the very top.
    static func frontMatter(_ body: String) -> [String] {
        let lines = body.components(separatedBy: "\n")
        guard lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---") else { return [] }
        return Array(lines[1..<end])
    }

    /// Without code, where nothing is a link or a tag.
    private static func prose(_ body: String) -> String {
        body.replacing(/```[\s\S]*?(?:```|$)/, with: " ").replacing(/`[^`\n]+`/, with: " ").replacing(/https?:\/\/\S+/, with: " ")
    }

    /// Links to a renamed note follow it.
    static func relink(_ body: String, from old: String, to new: String) -> String {
        body.replacing(/\[\[([^\]|#\n]+)((?:#[^\]|\n]*)?(?:\|[^\]\n]+)?)\]\]/) { m in
            m.1.trimmingCharacters(in: .whitespaces).lowercased() == old.lowercased() ? "[[\(new)\(m.2)]]" : String(m.0)
        }
    }

    /// The first words, for the list.
    /// The pictures of the note itself: `![](picture:<id>)`.
    static func pictures(_ body: String) -> [UUID] {
        var seen = Set<UUID>()
        return body.matches(of: /!\[[^\]\n]*\]\(picture:([0-9A-Fa-f-]{36})\)/).compactMap { UUID(uuidString: String($0.1)) }.filter { seen.insert($0).inserted }
    }

    static func mark(_ picture: UUID) -> String { "![](picture:\(picture.uuidString.lowercased()))" }

    /// The same words with other pictures.
    static func swap(_ body: String, _ names: [UUID: UUID]) -> String {
        body.replacing(/picture:([0-9A-Fa-f-]{36})/) { m in UUID(uuidString: String(m.1)).flatMap { names[$0] }.map { "picture:\($0.uuidString.lowercased())" } ?? String(m.0) }
    }

    static func snippet(_ body: String) -> String {
        for b in NoteBlock.parse(body) {
            switch b {
            case .text(let s), .bullet(_, let s), .number(_, _, let s), .task(_, _, _, let s): return plain(s)
            case .quote(let l): return plain(l.joined(separator: " "))
            default: continue
            }
        }
        return ""
    }

    static func plain(_ s: String) -> String {
        s.replacing(/\[\[(?:[^\]|]*\|)?([^\]]+)\]\]/) { String($0.1) }.replacing(/!?\[([^\]\n]*)\]\([^)\n]*\)/) { String($0.1) }.replacing(/[*`]|==|~~/, with: "").replacing("\n", with: " ")
    }
}

/// Markdown in pieces, one for every row on the page.
enum NoteBlock: Equatable {
    case heading(Int, String)
    case text(String)
    case bullet(Int, String)
    case number(Int, String, String)
    /// `line` is where it stands in the text, so that it can be ticked.
    case task(line: Int, Int, done: Bool, String)
    case quote([String])
    case callout(String, title: String, [String])
    case code(String, String)
    case table([[String]])
    case rule
    case picture(UUID)

    static func parse(_ body: String) -> [NoteBlock] { pieces(body).map(\.block) }

    /// With the last line of each, so that it can be found in the text.
    static func pieces(_ body: String) -> [(block: NoteBlock, last: Int)] {
        let lines = body.components(separatedBy: "\n")
        let top = NoteMarks.frontMatter(body)
        var i = top.isEmpty ? 0 : top.count + 2, out: [(block: NoteBlock, last: Int)] = [], text: [String] = []
        func add(_ b: NoteBlock, _ last: Int) { out.append((b, min(last, lines.count - 1))) }
        func close() { if !text.isEmpty { add(.text(text.joined(separator: "\n")), i - 1); text = [] } }
        while i < lines.count {
            let line = lines[i], t = line.trimmingCharacters(in: .whitespaces)
            let level = line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2
            if t.isEmpty { close(); i += 1; continue }
            if t.hasPrefix("```") {
                close()
                var code: [String] = []
                i += 1
                while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces) != "```" { code.append(lines[i]); i += 1 }
                i += 1
                add(.code(t.dropFirst(3).trimmingCharacters(in: .whitespaces), code.joined(separator: "\n")), i - 2)
                continue
            }
            if t.hasPrefix(">") {
                close()
                var said: [String] = []
                while i < lines.count, case let q = lines[i].trimmingCharacters(in: .whitespaces), q.hasPrefix(">") {
                    said.append(q.dropFirst().trimmingCharacters(in: .whitespaces)); i += 1
                }
                if let m = said[0].wholeMatch(of: /\[!(\w+)\][+-]?\s*(.*)/) { add(.callout(m.1.lowercased(), title: String(m.2), Array(said.dropFirst())), i - 1) } else { add(.quote(said), i - 1) }
                continue
            }
            if t.contains("|"), i + 1 < lines.count, lines[i + 1].contains("-"), lines[i + 1].contains("|"), lines[i + 1].allSatisfy({ "|-: \t".contains($0) }) {
                close()
                var rows = [cells(t)]
                i += 2
                while i < lines.count, lines[i].contains("|") { rows.append(cells(lines[i])); i += 1 }
                let width = rows[0].count
                add(.table(rows.map { Array(($0 + Array(repeating: "", count: width)).prefix(width)) }), i - 1)
                continue
            }
            if t.wholeMatch(of: /!\[[^\]]*\]\(picture:[0-9A-Fa-f-]{36}\)/) != nil, let p = NoteMarks.pictures(t).first { close(); add(.picture(p), i) }
            else if t.wholeMatch(of: /(?:-{3,}|\*{3,}|_{3,})/) != nil { close(); add(.rule, i) }
            else if let m = t.wholeMatch(of: /(#{1,6})\s+(.*)/) { close(); add(.heading(m.1.count, String(m.2)), i) }
            else if let m = t.wholeMatch(of: /[-*+] \[([ xX])\](?:\s+(.*))?/) { close(); add(.task(line: i, level, done: m.1 != " ", String(m.2 ?? "")), i) }
            else if let m = t.wholeMatch(of: /[-*+]\s+(.*)/) { close(); add(.bullet(level, String(m.1)), i) }
            else if let m = t.wholeMatch(of: /(\d{1,9}[.)])\s+(.*)/) { close(); add(.number(level, String(m.1), String(m.2)), i) }
            else { text.append(t) }
            i += 1
        }
        close()
        return out
    }

    private static func cells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
    }

    static func toggleTask(_ body: String, line: Int) -> String {
        var lines = body.components(separatedBy: "\n")
        guard lines.indices.contains(line), let m = lines[line].firstMatch(of: /[-*+] \[([ xX])\]/) else { return body }
        lines[line].replaceSubrange(m.1.startIndex..<m.1.endIndex, with: m.1 == " " ? "x" : " ")
        return lines.joined(separator: "\n")
    }
}

extension NoteBlock {
    /// Where a line ends, as a text view counts.
    static func end(ofLine n: Int, in body: String) -> Int {
        let lines = body.components(separatedBy: "\n").prefix(n + 1)
        return lines.reduce(-1) { $0 + ($1 as NSString).length + 1 }
    }

    /// The headings of a text and where they stand, as a text view counts.
    static func headings(_ body: String) -> [(level: Int, title: String, at: Int)] {
        var out: [(level: Int, title: String, at: Int)] = [], at = 0, isCode = false
        for l in body.components(separatedBy: "\n") {
            if l.hasPrefix("```") || l.hasPrefix("~~~") { isCode.toggle() }
            if !isCode, let m = l.wholeMatch(of: /(#{1,6}) +(\S.*)/) { out.append((m.1.count, NoteMarks.plain(String(m.2)), at)) }
            at += (l as NSString).length + 1
        }
        return out
    }
}
