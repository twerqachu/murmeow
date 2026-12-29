import Foundation

/// Finds promises in a transcript by grammar alone, without the language model: a 2B model turned
/// every fifth promise around and reworded the rest. What the user sees is what was said, word for
/// word, and it is ready at once.
enum PromiseFinder {
    struct Sentence: Equatable {
        var text: String
        var start: Double?
        var end: Double?
        /// The next line continues the same sentence.
        var opens = false
    }

    static func find(in transcript: Transcript, speaker: Speaker, said: Date, people: [String], strict: Bool = false) -> [Promise] {
        guard speaker != .several else { return [] }
        let lines = sentences(transcript)
        var found: [Promise] = []
        for c in PromiseRules.candidates(lines, speaker: speaker, people: people, strict: strict) {
            let p = build(c, lines, speaker, said, people)
            // Someone else's dealings with a stranger.
            if speaker != .me, c.subject == .third, p.person.isEmpty { continue }
            if !found.contains(where: { $0.mine == p.mine && $0.person == p.person && Promise.stems($0.quote) == Promise.stems(p.quote) }) { found.append(p) }
        }
        return found
    }

    private static func build(_ c: PromiseRules.Candidate, _ lines: [Sentence], _ speaker: Speaker, _ said: Date, _ people: [String]) -> Promise {
        let line = lines[c.line]
        // Names from this line first, then from the ones before it: "она" was named earlier.
        func nearest(back: Int = 4) -> String {
            for i in stride(from: c.line, through: max(0, c.line - back), by: -1) {
                if let n = PromiseRules.named(PromiseRules.words(lines[i].text), people).first(where: { $0 != speaker.name }) { return PersonName.base(n) }
            }
            return ""
        }
        let mine: Bool, person: String
        switch (speaker, c.subject) {
        case (.person(let s), .me): (mine, person) = (false, s)
        case (.person(let s), .you): (mine, person) = (true, s)
        case (_, .me) where c.person != nil, (_, .you) where c.person != nil, (_, .third) where c.person != nil: (mine, person) = (c.subject == .me, c.person ?? "")
        case (_, .me):
            // "Ему", "тебе": whoever that is was named nearby.
            (mine, person) = (true, nearest(back: PromiseRules.pointsBack(line.text) ? 4 : 1))
        case (_, .you), (_, .third): (mine, person) = (false, nearest())
        }
        return Promise(mine: mine, person: person, text: tidy(line.text), due: DueDate.parse(line.text, said: said),
                       quote: line.text, start: line.start, end: line.end)
    }

    /// The same words without the run-up: "Ну слушай, я завтра пришлю." → "Я завтра пришлю".
    static func tidy(_ s: String) -> String {
        let fillers: Set = ["ну", "а", "и", "но", "так", "вот", "слушай", "слушайте", "смотри", "короче", "окей", "ок", "ладно", "хорошо", "да", "значит", "тогда", "в общем", "привет", "hey", "ok", "okay", "well", "so", "and", "but", "um", "uh", "yeah", "alright", "anyway", "also", "oh"]
        var words = s.split(whereSeparator: \.isWhitespace).map(String.init)
        while words.count > 3, let w = words.first, fillers.contains(CorrectionBook.key(w).trimmingCharacters(in: .punctuationCharacters)) { words.removeFirst() }
        let out = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " .,;:—-"))
        return out.prefix(1).uppercased() + out.dropFirst()
    }

    // MARK: Sentences with their place in the audio

    static func sentences(_ t: Transcript) -> [Sentence] {
        var out: [Sentence] = []
        var text = "", start: Double?, end: Double?
        func flush() {
            let s = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if s.contains(where: \.isLetter) { out.append(Sentence(text: s, start: start, end: end)) }
            text = ""; start = nil; end = nil
        }
        // "Я найду врача, а ты соберёшь анализы" holds two promises: one line each.
        func turns(_ next: [String]) -> Bool {
            if English.turns(after: text, next) { return true }
            guard text.hasSuffix(","), let first = next.first else { return false }
            if first == "а", next.count > 1 { return ["я", "ты", "мы", "вы", "он", "она", "они"].contains(next[1]) }
            return first == "я" || first == "ты"
        }
        let all = t.segments.flatMap(words)
        for (i, w) in all.enumerated() {
            // A long silence starts a new thought even without a full stop.
            if let e = end, w.end > 0, w.start - e > 1.5 { flush() }
            if turns(all[i..<min(all.count, i + 4)].map { PromiseRules.words($0.text).first ?? "" }) {
                flush()
                if !out.isEmpty { out[out.count - 1].opens = true }
            }
            let piece = w.text.trimmingCharacters(in: .whitespaces)
            text += (text.isEmpty ? "" : " ") + piece
            if w.end > 0 { start = start ?? w.start; end = w.end }
            if piece.last.map({ ".!?…".contains($0) }) == true && !English.isAbbreviation(piece, next: i + 1 < all.count ? all[i + 1].text.trimmingCharacters(in: .whitespaces) : nil) || text.count > 260 { flush() }
        }
        flush()
        return out
    }

    /// Word timings when they still match the text, otherwise spread evenly over the segment.
    private static func words(_ s: TranscriptSegment) -> [(text: String, start: Double, end: Double)] {
        func letters(_ x: String) -> String { x.filter { $0.isLetter || $0.isNumber } }
        if let w = s.words, !w.isEmpty, letters(w.map(\.text).joined()) == letters(s.text) { return w.map { ($0.text, $0.start, $0.end) } }
        let parts = s.text.split(whereSeparator: \.isWhitespace).map(String.init)
        let total = Double(max(1, parts.map(\.count).reduce(0, +)))
        var at = s.start
        return parts.map { p in
            let from = at
            at += (s.end - s.start) * Double(p.count) / total
            return (p, from, at)
        }
    }
}
