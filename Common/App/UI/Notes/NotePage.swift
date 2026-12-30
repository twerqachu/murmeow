import SwiftUI

/// Markdown laid out for reading. Tasks can be ticked here, links open notes, and the fields of a locked note can be copied.
struct NotePage: View {
    var note: Note
    var text: String
    /// With the place in the text where it was asked for.
    var edit: (Int?) -> Void
    var follow: (String) -> Void
    /// It is not in the store: nothing here can be ticked or filled in.
    private var isForReading = false

    /// With the fields and the covered secrets of a locked one.
    init(web n: WebNote) {
        self.init(note: Note(modified: n.modified, sealed: Data()), body: n.body, edit: { _ in }, follow: { _ in })
        isForReading = true
    }

    init(note: Note, body: String, edit: @escaping (Int?) -> Void, follow: @escaping (String) -> Void) {
        (self.note, text, self.edit, self.follow) = (note, body, edit, follow)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(NoteBlock.pieces(text).enumerated()), id: \.offset) { _, p in
                // Fields of a locked note have buttons, a picture opens, and a rule is nothing to write in.
                switch p.block {
                case .picture, .rule: row(p.block)
                case _ where note.isLocked: row(p.block)
                default: row(p.block).frame(maxWidth: .infinity, alignment: .leading).contentShape(.rect).onTapGesture { edit(NoteBlock.end(ofLine: p.last, in: text)) }
                }
            }
        }
        .font(Font(MarkdownStyle.font(MarkdownStyle.size)))
        .lineSpacing(MarkdownStyle.lineSpacing)
        .environment(\.openURL, OpenURLAction { url in
            if NoteAnchor(url.absoluteString) != nil { follow(url.absoluteString); return .handled }
            guard url.scheme == Self.scheme else { return .systemAction }
            if let t = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first?.value { follow(t) }
            return .handled
        })
    }

    @ViewBuilder private func row(_ b: NoteBlock) -> some View {
        switch b {
        case .heading(let n, let s):
            line(s).font(Font(MarkdownStyle.heading(n))).padding(.top, n < 3 ? 12 : 6).accessibilityAddTraits(.isHeader)
        case .text(let s): line(s)
        case .bullet(let level, let s):
            if note.isLocked, let f = NoteField(s), !isForReading || !f.value.isEmpty { NoteFieldRow(field: f) { edit(nil) } } else { item(level) { Text(verbatim: "•").foregroundStyle(.secondary) } _: { line(s) } }
        case .number(let level, let n, let s): item(level) { Text(verbatim: n).monospacedDigit().foregroundStyle(.secondary) } _: { line(s) }
        case .task(let at, let level, let done, let s):
            item(level) {
                Button { NotesStore.shared.write(note.id) { $0.body = NoteBlock.toggleTask($0.body, line: at) } } label: {
                    Image(systemName: done ? "checkmark.square.fill" : "square").contentShape(.rect.inset(by: -10))
                }
                .buttonStyle(.plain)
                .disabled(isForReading)
                .accessibilityLabel(done ? "Сделано" : "Не сделано")
            } _: { line(s).strikethrough(done).foregroundStyle(done ? .secondary : .primary) }
        case .quote(let l): aside { line(l.joined(separator: "\n")).foregroundStyle(.secondary) }
        case .callout(let kind, let title, let l):
            VStack(alignment: .leading, spacing: 6) {
                Label { line(title.isEmpty ? Self.name(kind) : title) } icon: { Image(systemName: Self.symbol(kind)) }.font(.headline)
                if !l.isEmpty { line(l.joined(separator: "\n")) }
            }
            .glassCard(padding: 14)
            .padding(.vertical, 6)
        case .code(let lang, let s):
            VStack(alignment: .leading, spacing: 8) {
                if !lang.isEmpty { Text(verbatim: lang).eyebrow() }
                ScrollView(.horizontal) { Text(verbatim: s).font(.footnote).fontDesign(.monospaced).textSelection(.enabled) }.scrollIndicators(.hidden)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.faint, in: Theme.card)
            .padding(.vertical, 6)
        case .table(let rows):
            ScrollView(.horizontal) {
                Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                        GridRow { ForEach(Array(r.enumerated()), id: \.offset) { _, c in line(c).fontWeight(i == 0 ? .semibold : .regular) } }
                        if i < rows.count - 1 { Rectangle().fill(Theme.line).frame(height: 1).gridCellUnsizedAxes(.horizontal) }
                    }
                }
                .font(.subheadline)
            }
            .scrollIndicators(.hidden)
            .padding(.vertical, 6)
        case .picture(let id): NotePicture(source: NotesStore.shared.source(id, in: note.id))
        case .rule: Rectangle().fill(Theme.line).frame(height: 1).padding(.vertical, 8)
        }
    }

    private func item(_ level: Int, @ViewBuilder _ mark: () -> some View, @ViewBuilder _ words: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) { mark(); words() }.padding(.leading, CGFloat(min(level, 6)) * 20)
    }

    private func aside(@ViewBuilder _ words: () -> some View) -> some View {
        words().padding(.leading, 16).overlay(alignment: .leading) { Capsule().fill(.tertiary).frame(width: 3) }
    }

    private func line(_ s: String) -> some View {
        Text(Self.inline(s)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    private static func symbol(_ kind: String) -> String {
        switch kind {
        case "tip": "lightbulb"
        case "important": "exclamationmark.circle"
        case "warning", "caution": "exclamationmark.triangle"
        default: "info.circle"
        }
    }

    private static func name(_ kind: String) -> String {
        switch kind {
        case "tip": loc("Совет")
        case "important": loc("Важно")
        case "warning", "caution": loc("Осторожно")
        default: loc("Заметка")
        }
    }

    // MARK: Inside a line

    private static let scheme = "murmeow-note"

    static func inline(_ s: String) -> AttributedString {
        let linked = s.replacing(/\[\[([^\]|\n]+)(?:\|([^\]\n]+))?\]\]/) { m -> String in
            var u = URLComponents()
            u.scheme = scheme; u.host = "open"
            let target = String(m.1.split(separator: "#").first ?? m.1).trimmingCharacters(in: .whitespaces)
            u.queryItems = [URLQueryItem(name: "note", value: target)]
            // Brackets of the address would end the link early.
            let address = (u.string ?? "").replacing("(", with: "%28").replacing(")", with: "%29")
            return "[\(m.2.map(String.init) ?? NoteMarks.name(target))](\(address))"
        }
        var out = (try? AttributedString(markdown: linked, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
        for r in out.runs where r.link != nil { out[r.range].underlineStyle = .single }
        for r in out.runs where r.inlinePresentationIntent?.contains(.code) == true { out[r.range].backgroundColor = Color.primary.opacity(0.07) }
        while let a = out.range(of: "=="), let b = out[a.upperBound...].range(of: "=="), a.upperBound < b.lowerBound {
            out[a.upperBound..<b.lowerBound].backgroundColor = Color(red: 1, green: 0.84, blue: 0).opacity(0.38)
            out.removeSubrange(b)
            out.removeSubrange(a)
        }
        return out
    }
}

/// Tapped, it fills the screen.
private struct NotePicture: View {
    var source: NotesStore.Source
    @State private var image: CGImage?
    @State private var isMissing = false
    @State private var whole = false
    private struct Turn: Equatable { var source: NotesStore.Source, arrivals: Int }

    var body: some View {
        Group {
            if let image {
                Button { whole = true } label: { Image(decorative: image, scale: 1).resizable().scaledToFit().clipShape(Theme.card) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Картинка")
                    .frame(maxWidth: 560, maxHeight: 480, alignment: .leading)
            } else {
                Label(isMissing ? "Картинки пока нет на этом устройстве" : "Картинка", systemImage: "photo").font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .background(Theme.faint, in: Theme.card)
            }
        }
        .padding(.vertical, 6)
        .task(id: Turn(source: source, arrivals: NotesStore.shared.arrivals)) {
            image = await Self.load(source)
            isMissing = image == nil
        }
        .sheet(isPresented: $whole) { if let image { WholePicture(image: image) } }
    }

    @concurrent private static func load(_ s: NotesStore.Source) async -> CGImage? { s.load().flatMap { NoteImage.image($0, side: 2048) } }
}

private struct WholePicture: View {
    var image: CGImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1
    @GestureState private var pinch: CGFloat = 1

    var body: some View {
        NavigationStack {
            GeometryReader { g in
                let s = max(1, min(6, scale * pinch))
                ScrollView([.horizontal, .vertical]) {
                    Image(decorative: image, scale: 1).resizable().scaledToFit().frame(width: g.size.width * s, height: g.size.height * s)
                }
                .scrollIndicators(.hidden)
                .gesture(MagnifyGesture().updating($pinch) { v, p, _ in p = v.magnification }.onEnded { scale = max(1, min(6, scale * $0.magnification)) })
                .onTapGesture(count: 2) { withAnimation(Theme.motion) { scale = scale > 1 ? 1 : 2.5 } }
            }
            .background(Theme.paper)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Готово") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 640, idealWidth: 900, minHeight: 480, idealHeight: 680)
        #endif
        .coversSecrets()
    }
}

/// A card number, a password: covered until tapped, and copied for a minute only.
private struct NoteFieldRow: View {
    var field: NoteField
    var edit: () -> Void
    @State private var shown = false
    @State private var copied = false

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: field.label).font(.subheadline).foregroundStyle(.secondary)
                    if field.value.isEmpty {
                        Button("Добавить", action: edit).buttonStyle(.plain).foregroundStyle(.tertiary)
                    } else {
                        Text(verbatim: field.isSecret && !shown ? field.covered : field.shown)
                            .fontDesign(field.isSecret ? .monospaced : StyleStore.shared.style.font.design)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
                if field.isSecret {
                    Button(shown ? "Скрыть" : "Показать", systemImage: shown ? "eye.slash" : "eye") { shown.toggle() }
                }
                if !field.value.isEmpty {
                    Button("Скопировать", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        Secrets.copy(field.copied)
                        copied = true
                        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
                    }
                }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(RingButtonStyle(size: 36))
            Rectangle().fill(Theme.line).frame(height: 1)
        }
    }
}
