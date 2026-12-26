import Foundation
import Observation

/// What each recording sounds like, and which speakers were worked out from that rather than told by the user.
@MainActor
@Observable
final class VoiceStore {
    struct Entry: Codable {
        /// Nil when there was too little speech to tell.
        var print: VoicePrint?
        var guessed = false
    }

    static let shared = VoiceStore()
    private(set) var entries: [UUID: Entry] = [:]

    @ObservationIgnored private let url = FileStore.root.appending(path: "voices.json")

    private init() {
        if let data = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([UUID: Entry].self, from: data) { entries = saved }
    }

    subscript(id: UUID) -> Entry? { entries[id] }

    func isGuessed(_ id: UUID) -> Bool { entries[id]?.guessed == true }

    func keep(_ print: VoicePrint?, for id: UUID) { entries[id, default: .init()].print = print; save() }

    func setGuessed(_ on: Bool, _ id: UUID) {
        guard entries[id] != nil, isGuessed(id) != on else { return }
        entries[id]?.guessed = on
        save()
    }

    func forget(_ id: UUID) { if entries.removeValue(forKey: id) != nil { save() } }

    private func save() { try? JSONEncoder().encode(entries).write(to: url, options: .atomic) }
}

/// Whose voice it is, judged by the recordings whose speaker is certain.
struct VoiceBook {
    enum Verdict: Equatable {
        case known(Speaker)
        /// Clear speech of someone never named before: worth one question.
        case new
        /// Too little speech to ask about.
        case silence
    }

    /// The same person scored 0.47–0.95 on real recordings of 5 seconds to 28 minutes, different people at most 0.28.
    static let same: Float = 0.5

    private var voices: [(speaker: Speaker, vector: [Float])] = []

    init(_ certain: [(speaker: Speaker, print: VoicePrint)]) {
        let all = certain.filter { $0.speaker != .several && $0.print.share >= 0.6 }.map { (speaker: $0.speaker, vector: $0.print.voices[0].vector) }
        // One slip of the finger must not teach a wrong voice: it stands alone among the person's others.
        voices = all.enumerated().filter { i, v in
            let others = all.enumerated().filter { $0.offset != i && $0.element.speaker == v.speaker }.map { VoicePrint.likeness($0.element.vector, v.vector) }
            return others.count < 2 || others.max()! >= 0.4
        }.map(\.element)
    }

    func whose(_ v: [Float]) -> Speaker? {
        var best: [Speaker: Float] = [:]
        for k in voices { best[k.speaker] = max(best[k.speaker] ?? -1, VoicePrint.likeness(k.vector, v)) }
        let order = best.sorted { $0.value > $1.value }
        guard let first = order.first, first.value >= Self.same, order.count < 2 || first.value - order[1].value >= 0.08 else { return nil }
        return first.key
    }

    func verdict(_ p: VoicePrint?) -> Verdict {
        guard let p, let main = p.voices.first else { return .silence }
        let second = p.voices.dropFirst().first, talk = second.map { $0.seconds >= 8 } ?? false
        if p.share < 0.6, talk { return .known(.several) }
        if let s = whose(main.vector) { return .known(s) }
        // The user's own voice in the second place: a talk with somebody.
        if talk, let second, second.seconds / p.total >= 0.25, whose(second.vector) != nil { return .known(.several) }
        return main.seconds >= 3 ? .new : .silence
    }
}
