import Foundation

/// "«Сбер» — это организация?": one word of a real sentence the model is asked about.
struct EntityQuestion: Codable, Hashable, Identifiable {
    var id: String { "\(recordingID)|\(CorrectionBook.key(words.joined(separator: " ")))|\(from)" }
    var recordingID: UUID
    var words: [String]
    /// First and last word of the name.
    var from: Int
    var to: Int
    var kind: RecordingAnalysis.EntityKind
    var name: String
    var heard: String
    var sentence: String
    var start: Double?
    var end: Double?
    /// 0 when the model has no doubt.
    var doubt: Float

    /// The most useful ones first: what the model doubts, then the same names in other sentences.
    static func all(_ transcripts: [(id: UUID, transcript: Transcript, entities: [RecordingAnalysis.Entity])], model: EntityModel, head: EntityModel.Head, answered: Set<String>) -> [EntityQuestion] {
        var out: [EntityQuestion] = []
        for (id, t, known) in transcripts {
            for (line, words, ranges, p) in EntityFinder.read(t, model: model, head: head) {
                let c = EntityModel.classes
                var taken = Set<Int>()
                func add(_ r: Range<Int>, _ kind: EntityModel.Kind, _ doubt: Float) {
                    guard taken.isDisjoint(with: r) else { return }
                    taken.formUnion(r)
                    let heard = String(line.text[ranges[r.lowerBound].lowerBound..<ranges[r.upperBound - 1].upperBound])
                    guard heard.contains(where: { $0.isLetter || $0.isNumber }) else { return }
                    out.append(.init(recordingID: id, words: words, from: r.lowerBound, to: r.upperBound - 1, kind: kind, name: EntityFinder.base(heard, kind, in: line.text), heard: heard,
                                     sentence: line.text, start: line.start, end: line.end,
                                     // Sure, but nobody has heard of it: worth asking.
                                     doubt: EntityFinder.trusted(EntityFinder.base(heard, kind, in: line.text), heard, kind, 1, times: 1) ? doubt : max(doubt, 0.5)))
                }
                for s in EntityModel.spans(p) {
                    // "Анной Олегом": an "и" was lost, ask about each.
                    let two = s.kind == .person && s.words.count > 1 && s.words.allSatisfy { PersonName.isKnown(PersonName.base(words[$0])) }
                    if two { for i in s.words { add(i..<(i + 1), s.kind, 1 - s.sure) } } else { add(s.words, s.kind, 1 - s.sure) }
                }
                // What the big model found and the small one did not.
                for e in known where EntityModel.kinds.contains(e.kind) {
                    let parts = CorrectionBook.key(e.name).split { !$0.isLetter && !$0.isNumber }
                    // Without the ending: "Яндекса" and "Яндекс".
                    let want: [String] = parts.filter { $0.count > 2 }.map { String($0.prefix(max(3, $0.count - 2))) }
                    guard let first = want.first, let i = words.firstIndex(where: { CorrectionBook.key($0).hasPrefix(first) }) else { continue }
                    var end = i + 1
                    while end < words.count, end - i < want.count, CorrectionBook.key(words[end]).hasPrefix(want[end - i]) { end += 1 }
                    if end - i == want.count { add(i..<end, e.kind, 0.6) }
                }
                // A capital letter in the middle of a sentence is suspicious by itself.
                for i in words.indices.dropFirst() {
                    guard words[i].first?.isUppercase == true, words[i].count > 2, words[i - 1].contains(where: \.isLetter) else { continue }
                    let row = Array(p[i * c..<(i + 1) * c])
                    var best = 0, top: Float = -1
                    for k in 0..<6 {
                        let chance: Float = row[k * 2 + 1] + row[k * 2 + 2]
                        if chance > top { (best, top) = (k, chance) }
                    }
                    add(i..<(i + 1), EntityModel.kinds[best], 0.5)
                }
            }
        }
        // First each name once, then again in other sentences; dates are easy, so they wait.
        var seen: [String: Int] = [:]
        let fresh = out.filter { !answered.contains($0.id) }.sorted { ($0.doubt, $1.id) > ($1.doubt, $0.id) }
        let rounds: [(q: EntityQuestion, round: Int, place: Int)] = fresh.enumerated().map { i, q in
            let k = CorrectionBook.key(q.name)
            seen[k, default: 0] += 1
            return (q, seen[k]! + (q.kind == .date ? 1 : 0), i)
        }
        return rounds.sorted { ($0.round, $0.place) < ($1.round, $1.place) }.map(\.q)
    }
}

struct EntityAnswer: Codable, Hashable {
    enum Verdict: Codable, Hashable {
        case kind(RecordingAnalysis.EntityKind)
        /// Just a word.
        case nothing
        /// Not what was suggested, but the user did not say what.
        case not
        case unsure
    }
    var question: EntityQuestion
    var verdict: Verdict
    var date = Date()
}
