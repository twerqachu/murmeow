import Foundation
import Observation

/// The library as the search sees it. Read away from the screen's thread, and only what has changed since the last time;
/// ready before the tab is opened.
@MainActor @Observable
final class LibraryDigests {
    static let shared = LibraryDigests()

    struct Source: Equatable, Sendable {
        var id: UUID, title: String, createdAt: Date, duration: Double
        var transcript: Data?, analysis: Data?
        var states: [String: ItemState], speaker: String?, promises: [Promise], favorite: Bool
        var added: [String], parent: String?, asked: String?

        nonisolated func read() -> RecordingDigest {
            RecordingDigest(id: id, title: title, createdAt: createdAt, duration: duration,
                            transcript: transcript.flatMap { try? JSONDecoder().decode(Transcript.self, from: $0) },
                            analysis: analysis.flatMap { try? JSONDecoder().decode(RecordingAnalysis.self, from: $0) },
                            states: states, speaker: speaker, promises: promises, favorite: favorite, added: added, parent: parent, asked: asked)
        }
    }

    private(set) var all: [RecordingDigest] = []
    @ObservationIgnored private var known: [UUID: (source: Source, digest: RecordingDigest)] = [:]
    @ObservationIgnored private var reading: Task<Void, Never>?

    func update(_ sources: [Source]) {
        reading?.cancel()
        let stale = sources.filter { known[$0.id]?.source != $0 }
        guard !stale.isEmpty else { settle(sources, []); return }
        reading = Task {
            let fresh = await Self.read(stale)
            if !Task.isCancelled { settle(sources, fresh) }
        }
    }

    private func settle(_ sources: [Source], _ fresh: [RecordingDigest]) {
        let new = Dictionary(fresh.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let same = fresh.isEmpty && all.map(\.id) == sources.map(\.id)
        known = Dictionary(sources.compactMap { s in (new[s.id] ?? known[s.id]?.digest).map { (s.id, (s, $0)) } }, uniquingKeysWith: { a, _ in a })
        if !same { all = sources.compactMap { known[$0.id]?.digest } }
    }

    @concurrent nonisolated private static func read(_ sources: [Source]) async -> [RecordingDigest] { sources.map { $0.read() } }
}
