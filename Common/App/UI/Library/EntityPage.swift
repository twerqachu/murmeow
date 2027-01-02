import SwiftData
import SwiftUI

/// What opens when a name or a date in a text is tapped.
struct EntityPage: View {
    var ref: EntityRef

    var body: some View {
        if ref.kind == .person { PersonView(ref: PersonRef(name: ref.name)) } else { ThingView(ref: ref) }
    }
}

/// A place, company, product, event or date: what it is and where it was spoken of.
private struct ThingView: View {
    var ref: EntityRef
    @Query private var recordings: [Recording]
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    /// Follows a correction made from this very page.
    private var name: String { ref.kind == .date ? ref.name : CorrectionStore.shared.book.resolve(.entity, ref.name, in: nil)?.name ?? ref.name }

    var body: some View {
        let key = CorrectionBook.key(name)
        let entity = recordings.lazy.compactMap { $0.analysis?.entities.first { CorrectionBook.key($0.name) == key } }.first { !$0.detail.isEmpty }
        let kind = CorrectionStore.shared.book.resolve(.entity, ref.name, in: nil)?.kind ?? ref.kind
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 6) {
                        Label(ref.kind == .date ? loc("Дата или срок") : kind.one.capitalizedFirst, systemImage: kind.symbol).eyebrow()
                        Text(title).pageTitle()
                        if let s = subtitle ?? entity?.detail { Text(s).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    #if os(macOS)
                    HStack(spacing: 0) { actions(kind, entity?.detail ?? "") }.buttonStyle(.plain).foregroundStyle(.secondary)
                    #endif
                }
                if kind == .place, let url = mapURL {
                    Button { openURL(url) } label: { Label("Открыть в Картах", systemImage: "map") }.buttonStyle(.bordered)
                }
                if ref.kind != .date { EntityAround(name: name) }
                MentionList(ref: EntityRef(kind: kind, name: name, said: ref.said, recordingID: ref.recordingID))
            }
            .padding(.horizontal, 28)
            .padding(.top, 12)
            .padding(.bottom, 60)
            .pageColumn()
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background { AuroraBackground() }
        #if os(iOS)
        .pageBar(title) { actions(kind, entity?.detail ?? "") }
        #else
        .pageBar(title) {}
        #endif
    }

    /// In the bar on the phone, next to the title on the Mac.
    @ViewBuilder private func actions(_ kind: RecordingAnalysis.EntityKind, _ detail: String) -> some View {
        if ref.kind != .date {
            PinButton(name: name)
            Button { app.correcting = .init(field: .entity, name: name, kind: kind, detail: detail) } label: {
                Image(systemName: "pencil").frame(width: 34, height: 34).contentShape(.rect)
            }
            .accessibilityLabel("Исправить название")
        }
    }

    /// The day itself is what matters; how it was called goes below.
    private var title: String {
        guard ref.kind == .date else { return name }
        return ref.day.map { $0.formatted(.dateTime.day().month(.wide).locale(LibraryIndex.locale)) } ?? name.capitalizedFirst
    }

    private var subtitle: String? {
        guard ref.kind == .date else { return nil }
        guard let day = ref.day, let said = ref.said else { return ref.said.map { loc("Сказано \($0.formatted(.dateTime.day().month(.wide).locale(LibraryIndex.locale)))") } }
        return day.formatted(.dateTime.weekday(.wide).locale(LibraryIndex.locale)).capitalizedFirst + " · " + loc("«\(ref.name)», сказано \(said.formatted(.dateTime.day().month(.wide).locale(LibraryIndex.locale)))")
    }

    private var mapURL: URL? {
        var c = URLComponents(string: "https://maps.apple.com/")
        c?.queryItems = [.init(name: "q", value: name)]
        return c?.url
    }
}

/// Every recording where the name was said, with the words around it.
struct MentionList: View {
    var ref: EntityRef
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @State private var found: [Found]?

    private struct Found: Identifiable { var id: UUID; var quotes: [(start: Double?, text: AttributedString)] }

    private struct Source: Sendable { var id: UUID; var date: Date; var transcript: Data?; var tldr: String; var named: Bool }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let found {
                SectionTitle(title: ref.kind == .date ? loc("Об этом дне") : loc("Где говорили"), symbol: "").padding(.bottom, 4)
                if found.isEmpty { Text("Больше нигде не упоминается").foregroundStyle(.secondary).padding(.vertical, 8) }
                ForEach(found) { f in
                    if let r = recordings.first(where: { $0.id == f.id }) { row(r, f) }
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
        }
        .task(id: [ref.hashValue, recordings.count]) {
            let key = CorrectionBook.key(ref.name)
            let all = recordings.map { r in
                Source(id: r.id, date: r.createdAt, transcript: r.transcriptData, tldr: r.analysis?.tldr ?? "",
                       named: ref.kind != .date && r.analysis?.entities.contains { CorrectionBook.key($0.name) == key } == true)
            }
            found = await Self.look(for: ref, in: all)
        }
    }

    private func row(_ r: Recording, _ f: Found) -> some View {
        NavigationLink { RecordingPage(id: r.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text(r.title).font(.headline).lineLimit(2)
                    Spacer(minLength: 12)
                    Text(RelativeAge.short(r.createdAt)).font(.footnote).foregroundStyle(.secondary).fixedSize()
                }
                ForEach(Array(f.quotes.enumerated()), id: \.offset) { _, q in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(q.start.map(TimeFormat.short) ?? "—").font(.subheadline.monospacedDigit()).foregroundStyle(.secondary).fixedSize().frame(minWidth: 44, alignment: .leading)
                        Text(q.text).font(.reading).lineSpacing(2)
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(RowButtonStyle())
    }

    @concurrent nonisolated private static func look(for ref: EntityRef, in all: [Source]) async -> [Found] {
        var out: [Found] = []
        for s in all { if let f = look(for: ref, in: s) { out.append(f) } }
        return out
    }

    /// By spelling alone, without the model: this runs over the whole library.
    nonisolated private static func look(for ref: EntityRef, in s: Source) -> Found? {
        let settled = EntityLinks.Settled(known: ref.kind == .date ? [] : [.init(kind: ref.kind, name: ref.name, detail: "")])
        var quotes: [(Double?, AttributedString)] = []
        let t = s.transcript.flatMap { try? JSONDecoder().decode(Transcript.self, from: $0) }
        for line in t.map(PromiseFinder.sentences) ?? [] where quotes.count < 3 {
            let hits = EntityLinks.find(in: line.text, settled, model: nil, head: nil).filter { l in
                if ref.kind != .date { return l.kind == ref.kind && l.name == ref.name }
                // The same day under any name, or the same words from the same recording.
                if let day = ref.day { return DueDate.day(l.name, said: s.date) == day }
                return false
            }
            // "В этом году" names no day: only its own words can be looked for.
            let same = ref.kind == .date && ref.day == nil && s.id == ref.recordingID ? line.text.range(of: ref.name) : nil
            guard !hits.isEmpty || same != nil else { continue }
            var a = AttributedString(line.text)
            a.foregroundColor = .secondary
            func ink(_ from: Int, _ count: Int) {
                let i = a.characters.index(a.startIndex, offsetBy: from)
                a[i..<a.characters.index(i, offsetBy: count)].foregroundColor = .primary
            }
            hits.forEach { ink($0.range.lowerBound, $0.range.count) }
            if let same { ink(line.text.distance(from: line.text.startIndex, to: same.lowerBound), ref.name.count) }
            quotes.append((line.start, a))
        }
        // The analysis names it, though not in words that can be found.
        if quotes.isEmpty, s.named { var a = AttributedString(s.tldr); a.foregroundColor = .secondary; quotes = [(nil, a)] }
        return quotes.isEmpty ? nil : Found(id: s.id, quotes: quotes.map { (start: $0.0, text: $0.1) })
    }
}
