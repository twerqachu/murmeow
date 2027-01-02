import Foundation
import SwiftData

/// A recording as it lies in the library, to be read away from the screen's thread.
struct RawRecording: Sendable {
    var id: UUID
    var title: String
    var date: Date
    var speaker: Speaker?
    var transcript, analysis, promises, states: Data?
    /// Changes when any of the above does.
    var key: Int

    init(_ r: Recording) {
        (id, title, date, speaker, key) = (r.id, r.title, r.createdAt, r.speaker, r.graphKey)
        (transcript, analysis, promises, states) = (r.transcriptData, r.analysisData, r.promisesData, r.itemStateData)
    }

    private func read<T: Decodable>(_ d: Data?, as type: T.Type) -> T? { d.flatMap { try? JSONDecoder().decode(type, from: $0) } }
    private var entities: [RecordingAnalysis.Entity] { read(analysis, as: RecordingAnalysis.self)?.entities ?? [] }

    var graphSource: GraphSource {
        let states = read(states, as: [String: ItemState].self) ?? [:]
        let all = (read(promises, as: [Promise].self) ?? []).map { ($0, states[ItemState.key(.promise, $0.stateKey)] ?? ItemState()) }
        return GraphSource(id: id, title: title, date: date, speaker: speaker, transcript: read(transcript, as: Transcript.self), entities: entities,
                           promises: all.filter { $0.1.rating != -1 }.map { ($0.0, !$0.1.done) })
    }

    var boardSource: EntityBoard.Source {
        var all = entities
        // Whoever sent the message counts even if the analysis left them out.
        if let n = speaker?.name, !all.contains(where: { CorrectionBook.key($0.name) == CorrectionBook.key(n) }) { all.append(.init(kind: .person, name: n, detail: "")) }
        return EntityBoard.Source(id: id, title: title, date: date, transcript: transcript, entities: all, key: key)
    }
}

extension Recording {
    /// Neither deleted nor of a library that was closed: something that took a while may only then write to it.
    var isHere: Bool { modelContext != nil && !isDeleted }
}

extension Array {
    func inParts(of size: Int) -> [ArraySlice<Element>] { stride(from: 0, to: count, by: size).map { self[$0..<Swift.min(count, $0 + size)] } }
}
