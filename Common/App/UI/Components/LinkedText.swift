import SwiftUI

/// A name, place, brand or date tapped in a text.
struct EntityRef: Hashable, Identifiable {
    var id: Self { self }
    var kind: RecordingAnalysis.EntityKind
    var name: String
    /// When it was said: "завтра" means nothing without it.
    var said: Date?
    var recordingID: UUID?

    var day: Date? { kind == .date ? said.flatMap { DueDate.day(name, said: $0) } : nil }

    fileprivate static func url(_ l: EntityLinks.Link) -> URL? {
        var c = URLComponents()
        c.scheme = "murmur"
        c.host = "name"
        c.queryItems = [.init(name: "kind", value: l.kind.rawValue), .init(name: "name", value: l.name)]
        return c.url
    }

    fileprivate init?(_ url: URL, said: Date, recordingID: UUID) {
        guard url.scheme == "murmur", let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              let kind = q.first(where: { $0.name == "kind" })?.value.flatMap(RecordingAnalysis.EntityKind.init), let name = q.first(where: { $0.name == "name" })?.value else { return nil }
        self.init(kind: kind, name: name, said: said, recordingID: recordingID)
    }

    init(kind: RecordingAnalysis.EntityKind, name: String, said: Date? = nil, recordingID: UUID? = nil) {
        self.kind = kind
        self.name = name
        self.said = said
        self.recordingID = recordingID
    }
}

extension EnvironmentValues {
    /// nil where names in texts are not tapped.
    @Entry var settledNames: EntityLinks.Settled?
}

private struct LinksNames: ViewModifier {
    var recording: Recording
    var open: (EntityRef) -> Void

    func body(content: Content) -> some View {
        let settled = EntityLinks.Settled(
            known: recording.analysis?.entities ?? [],
            corrections: CorrectionStore.shared.book.items.filter { $0.field == .entity },
            words: Set(EntityLearner.shared.answers.filter { $0.verdict == .nothing }.map { CorrectionBook.key($0.question.name) }),
            recording: recording.id)
        content
            .environment(\.settledNames, settled)
            .environment(\.openURL, OpenURLAction { url in
                guard let ref = EntityRef(url, said: recording.createdAt, recordingID: recording.id) else { return .systemAction }
                open(ref)
                return .handled
            })
    }
}

extension View {
    /// Names and dates in every `LinkedText` inside can be tapped.
    func linksNames(of recording: Recording, open: @escaping (EntityRef) -> Void) -> some View { modifier(LinksNames(recording: recording, open: open)) }
}

/// Text whose names and dates are underlined and can be tapped. It is there at once; the links
/// come a moment later, so a long transcript never waits for the model.
struct LinkedText: View {
    private var text: AttributedString
    @Environment(\.settledNames) private var settled
    @State private var found: Found?

    fileprivate struct Key: Hashable { var text: String; var settled: EntityLinks.Settled; var head: Int }
    private struct Found { var key: Key; var links: [EntityLinks.Link] }

    init(_ text: AttributedString) { self.text = text }
    init(_ text: String) { self.text = AttributedString(text) }

    var body: some View {
        let key = settled.map { Key(text: String(text.characters), settled: $0, head: EntityLearner.shared.report?.date.hashValue ?? 0) }
        let links = key.flatMap { k in found?.key == k ? found?.links : LinkCache.shared[k] } ?? []
        Text(links.isEmpty ? text : linked(links))
            .tint(Theme.ink)
            .task(id: key) {
                guard let key, LinkCache.shared[key] == nil else { return }
                let head = EntityLearner.shared.head
                let links = await Task.detached(priority: .userInitiated) {
                    EntityLinks.find(in: key.text, key.settled, model: EntityModel.shared, head: head)
                }.value
                LinkCache.shared[key] = links
                found = Found(key: key, links: links)
            }
    }

    private func linked(_ links: [EntityLinks.Link]) -> AttributedString {
        var out = text
        for l in links {
            let from = out.characters.index(out.startIndex, offsetBy: l.range.lowerBound), to = out.characters.index(from, offsetBy: l.range.count)
            // Timestamps and labels of the Markdown itself: "0:00", "TL;DR:".
            if out[from..<to].runs.contains(where: { $0.inlinePresentationIntent.map { !$0.isDisjoint(with: [.code, .stronglyEmphasized]) } == true }) { continue }
            // The word being spoken keeps its solid line.
            let spoken = out[from..<to].runs.contains { $0.underlineStyle != nil }
            out[from..<to].link = EntityRef.url(l)
            if !spoken { out[from..<to].underlineStyle = Text.LineStyle(pattern: .dot, color: .secondary) }
        }
        return out
    }
}

@MainActor
private final class LinkCache {
    static let shared = LinkCache()
    private var items: [LinkedText.Key: [EntityLinks.Link]] = [:]

    subscript(key: LinkedText.Key) -> [EntityLinks.Link]? {
        get { items[key] }
        set {
            if items.count > 3000 { items = [:] }
            items[key] = newValue
        }
    }
}
