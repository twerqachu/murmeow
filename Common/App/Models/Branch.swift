import Foundation

/// A recording and everything asked and added since, laid out like a history in git: a question leaves the line,
/// its answer comes back to it. An answer with answers of its own has a line of its own.
struct Branch {
    struct Reply { var id: UUID; var to: ReplyTarget; var date: Date }

    struct Row: Identifiable {
        enum Kind: Hashable { case start(UUID), question(ReplyTarget), open(OpenQuestion), answer(UUID, to: ReplyTarget), add(UUID) }

        var kind: Kind
        /// Where its square stands. All but the first are joined to the lane on the left.
        var lane = 0
        /// The line of its own lane goes on above and below the square.
        var up = false
        var down = false
        /// The lane on the left goes on below.
        var parentDown = false
        /// Lanes further left that only pass by.
        var passing: Set<Int> = []

        var id: Kind { kind }
    }

    private(set) var rows: [Row] = []
    var lanes: Int { (rows.map(\.lane).max() ?? 0) + 1 }

    /// `adding`: the recording something can be added to right here; its line ends with the place for it.
    init(from root: UUID, replies: [Reply], adding: UUID? = nil, open: (UUID) -> OpenQuestion?) {
        let children = Dictionary(grouping: replies.sorted { $0.date < $1.date }, by: \.to.recordingID)
        var met: Set<UUID> = [root]

        /// `on`: the lane goes on after the last of these as well.
        func walk(_ id: UUID, _ lane: Int, on: Bool, _ passing: Set<Int>) {
            var asked: [(to: ReplyTarget, answers: [UUID])] = []
            for r in children[id] ?? [] where met.insert(r.id).inserted {
                if let i = asked.firstIndex(where: { $0.to.id == r.to.id }) { asked[i].answers.append(r.id) } else { asked.append((r.to, [r.id])) }
            }
            let waiting = open(id), adds = id == adding
            for (i, q) in asked.enumerated() {
                let more = on || waiting != nil || adds || i < asked.count - 1
                rows.append(Row(kind: .question(q.to), lane: lane + 1, down: true, parentDown: true, passing: passing))
                for (j, a) in q.answers.enumerated() {
                    let again = j < q.answers.count - 1, inside = children[a]?.contains { !met.contains($0.id) } == true || open(a) != nil || a == adding
                    rows.append(Row(kind: .answer(a, to: q.to), lane: lane + 1, up: true, down: again || inside, parentDown: more || again, passing: passing))
                    if inside { walk(a, lane + 1, on: again, more || again ? passing.union([lane]) : passing) }
                }
            }
            if let waiting { rows.append(Row(kind: .open(waiting), lane: lane + 1, parentDown: on || adds, passing: passing)) }
            if adds { rows.append(Row(kind: .add(id), lane: lane + 1, parentDown: on, passing: passing)) }
        }

        walk(root, 0, on: false, [])
        rows.insert(Row(kind: .start(root), down: !rows.isEmpty), at: 0)
    }
}

extension [Recording] {
    /// The main line: answers and additions stay with the recording they belong to, as long as it is there.
    var mainLine: [Recording] {
        guard contains(where: { $0.replyToData != nil }) else { return self }
        let ids = Set(map(\.id))
        return filter { r in
            guard r.replyToData != nil, let to = r.replyTo else { return true }
            return !ids.contains(to.recordingID)
        }
    }
}
