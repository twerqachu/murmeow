import SwiftUI

/// Search screen block: open tasks and follow-ups from every recording, useful ones first.
/// Answered items and those rated "not useful" are gone from here but stay in their recording.
struct OpenItemsSection: View {
    var recordings: [Recording]
    /// In a notebook they are ticked off, and have a title of their own.
    var ticks = false
    @State private var showAll = false
    @State private var allPromises = false
    @AppStorage(Prefs.knowsSwipes) private var knowsSwipes = false

    private struct Item: Identifiable {
        var id: String { recording.id.uuidString + kind.rawValue + text }
        var recording: Recording
        var kind: ItemKind
        var text: String
        var state: ItemState
    }

    private var open: [Item] {
        let taste = TasteStore.shared.taste
        return recordings.flatMap { rec -> [Item] in
            guard let a = rec.analysis else { return [] }
            // "Скинуть смету" says the same as the promise above it.
            let promised = rec.promises.filter { rec.state($0).rating != -1 }
            return a.actionItems.filter { t in !promised.contains { $0.covers(t) } }.map { Item(recording: rec, kind: .action, text: $0, state: rec.state(.action, $0)) }
                + a.followUps.filter { t in !promised.contains { $0.covers(t) } }.map { Item(recording: rec, kind: .followUp, text: $0, state: rec.state(.followUp, $0)) }
        }
        .filter { !$0.state.done && $0.state.rating != -1 }
        // The kind the user keeps turning down stays in its recording, where a good one can still be rated.
        .filter { $0.state.rating == 1 || !taste.hides($0.text, quoted: $0.recording.analysis?.quote(for: $0.text) != nil) }
        .sorted { ($0.state.rating ?? 0, $0.recording.createdAt) > ($1.state.rating ?? 0, $1.recording.createdAt) }
    }

    private struct Owed: Identifiable {
        var id: UUID { promise.id }
        var recording: Recording
        var promise: Promise
    }

    /// The nearest deadline first, then the latest said.
    private var promises: [Owed] {
        recordings.flatMap { r in r.openPromises.map { Owed(recording: r, promise: $0) } }
            .sorted { ($0.promise.due ?? .distantFuture, $1.recording.createdAt) < ($1.promise.due ?? .distantFuture, $0.recording.createdAt) }
    }

    /// How much is still to do in these recordings.
    static func count(_ recordings: [Recording]) -> Int { let s = Self(recordings: recordings); return s.promises.count + s.open.count }

    var body: some View {
        let promises = promises
        if !promises.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                SectionTitle(title: loc("Обещания"), symbol: "")
                ForEach(allPromises ? promises : Array(promises.prefix(3))) { o in
                    PromiseRow(recording: o.recording, promise: o.promise, ticks: ticks)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
                if promises.count > 3 {
                    Button(allPromises ? "Свернуть" : "Ещё \(promises.count - 3)") { withAnimation(Theme.motion) { allPromises.toggle() } }
                        .buttonStyle(.plain)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 12)
                }
            }
            .padding(.bottom, 8)
        }
        let open = open
        if !open.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if ticks { SectionTitle(title: loc("Задачи"), symbol: "") }
                ForEach(showAll ? open : Array(open.prefix(5))) { item in
                    TaskRow(recording: item.recording, kind: item.kind, text: item.text, ticks: ticks)
                    Rectangle().fill(Theme.line).frame(height: 1)
                }
                if open.count > 5 {
                    Button(showAll ? "Свернуть" : "Показать ещё") {
                        withAnimation(Theme.motion) { showAll.toggle() }
                    }
                    .buttonStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.top, 12)
                }
                if !knowsSwipes {
                    Text("Смахните вправо, если полезно, влево, если нет. Нажмите, чтобы ответить.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.top, 12)
                }
            }
            .padding(.bottom, 8)
        }
    }
}
