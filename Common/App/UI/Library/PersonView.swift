import SwiftData
import SwiftUI

/// What to remember before talking to someone: who owes what, and what the last talk was about.
struct PersonView: View {
    var ref: PersonRef
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @Environment(AppModel.self) private var app
    @Environment(AudioPlayer.self) private var player
    @State private var showDone = false

    private struct Owed: Identifiable {
        var id: UUID { promise.id }
        var recording: Recording
        var promise: Promise
        var state: ItemState
    }

    /// Follows a rename made from this very page.
    private var name: String { CorrectionStore.shared.book.resolve(.entity, ref.name, in: nil)?.name ?? ref.name }

    var body: some View {
        let key = CorrectionBook.key(name)
        let theirs = recordings.filter { $0.concerns(key) }
        let owed = !Blocks.shared.tasks ? [] : theirs.flatMap { r in
            r.promises.filter { CorrectionBook.key($0.person) == key }.map { Owed(recording: r, promise: $0, state: r.state($0)) }
        }.filter { $0.state.rating != -1 }.sorted { ($0.promise.due ?? .distantFuture) < ($1.promise.due ?? .distantFuture) }
        let open = owed.filter { !$0.state.done }, done = owed.filter(\.state.done)
        let role = theirs.lazy.compactMap { r in r.analysis?.entities.first { CorrectionBook.key($0.name) == key && !$0.detail.isEmpty }?.detail }.first ?? ""

        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(name).pageTitle()
                        if !role.isEmpty { Text(role).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    #if os(macOS)
                    HStack(spacing: 0) { actions(role) }.buttonStyle(.plain).foregroundStyle(.secondary)
                    #endif
                }
                if open.isEmpty, Blocks.shared.tasks {
                    Text(done.isEmpty ? "Обещаний пока нет" : "Все обещания выполнены").foregroundStyle(.secondary)
                }
                list(loc("Вы обещали"), open.filter(\.promise.mine))
                list(loc("Вам обещали"), open.filter { !$0.promise.mine })
                let links = app.graph.links(of: key).filter { $0.a != PeopleGraph.me && $0.b != PeopleGraph.me }
                EntityAround(name: name, except: Set(links.prefix(6).flatMap { [$0.a, $0.b] }))
                if !links.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        SectionTitle(title: loc("Связи"), symbol: "").padding(.bottom, 4)
                        ForEach(links.prefix(6)) { LinkRow(link: $0, from: key) }
                    }
                }
                if let last = theirs.first { talk(last) } else { MentionList(ref: EntityRef(kind: .person, name: name)) }
                if theirs.count > 1 { others(Array(theirs.dropFirst())) }
                if !done.isEmpty {
                    if showDone { list(loc("Выполнено"), done) } else {
                        Button("Показать выполненное · \(done.count)") { withAnimation(Theme.motion) { showDone = true } }
                            .buttonStyle(.plain).font(.subheadline).foregroundStyle(.secondary)
                    }
                }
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
        .pageBar(name) { actions(role) }
        #else
        .pageBar(name) {}
        #endif
        .onDisappear { player.stopClip() }
    }

    /// In the bar on the phone, next to the name on the Mac.
    @ViewBuilder private func actions(_ role: String) -> some View {
        PinButton(name: name)
        Button { app.correcting = .init(field: .entity, name: name, kind: .person, detail: role) } label: {
            Image(systemName: "pencil").frame(width: 34, height: 34).contentShape(.rect)
        }
        .accessibilityLabel("Исправить имя")
    }

    @ViewBuilder
    private func list(_ title: String, _ items: [Owed]) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: title, symbol: "").padding(.bottom, 4)
                ForEach(items) { o in
                    PromiseRow(recording: o.recording, promise: o.promise, showsPerson: false)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
            }
        }
    }

    private func talk(_ r: Recording) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle(title: loc("Последний разговор"), symbol: "")
            NavigationLink { RecordingPage(id: r.id) } label: {
                VStack(alignment: .leading, spacing: 6) {
                    RecordingMeta(date: r.createdAt, duration: r.hasAudio ? r.duration : nil, mood: r.analysis?.sentiment.score)
                    Text(r.title).font(.headline)
                    if let t = r.analysis?.tldr, !t.isEmpty { Text(t).font(.reading).foregroundStyle(.secondary).lineSpacing(2) }
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(RowButtonStyle())
        }
    }

    private func others(_ list: [Recording]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle(title: loc("Раньше"), symbol: "").padding(.bottom, 4)
            ForEach(list) { r in
                NavigationLink { RecordingPage(id: r.id) } label: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(r.title).lineLimit(1)
                        Spacer(minLength: 12)
                        Text(RelativeAge.short(r.createdAt)).font(.footnote).foregroundStyle(.secondary).fixedSize()
                    }
                    .padding(.vertical, 12)
                }
                .buttonStyle(RowButtonStyle())
                Rectangle().fill(Theme.line).frame(height: 1)
            }
        }
    }
}
