import Foundation

/// Who talks when: tenths of a second, each with the voice heard most in it.
struct VoiceTurns: Equatable {
    static var me: String { loc("Я") }
    private static let step = 0.1

    /// How each voice sounds, the one that talks most first.
    private(set) var voices: [[Float]] = []
    /// Votes for each voice by tenth of a second.
    private var votes: [[Int]] = []

    init?(_ all: [VoiceReader.Stretch], length: Double) {
        // A cough or a word from the television is not a person. The windows overlap, so seconds count about twice.
        let groups = VoiceReader.groups(all.map(\.voice)).filter { $0.seconds / 1.67 >= 4 }
        guard !groups.isEmpty, length > 0 else { return nil }
        voices = groups.map(\.vector)
        votes = Array(repeating: Array(repeating: 0, count: groups.count), count: Int(length / Self.step) + 1)
        for (g, group) in groups.enumerated() {
            for m in group.members { for r in all[m].at {
                for t in max(0, Int(r.lowerBound / Self.step))..<max(0, min(votes.count, Int((r.upperBound / Self.step).rounded(.up)))) where t >= 0 { votes[t][g] += 1 }
            } }
        }
    }

    /// The voice heard most between two moments; nil when it was quiet or everybody talked at once.
    func voice(from: Double, to: Double) -> Int? {
        let a = max(0, Int(from / Self.step)), b = min(votes.count - 1, max(a, Int(to / Self.step)))
        guard a <= b else { return nil }
        var sum = Array(repeating: 0, count: voices.count)
        for t in a...b { for v in sum.indices { sum[v] += votes[t][v] } }
        guard let most = sum.max(), most > 0 else { return nil }
        return sum.firstIndex(of: most)
    }

    /// Lines get a name; a line in which the voice changes is cut there, when it is known which word was said when.
    func label(_ t: Transcript, _ names: [String]) -> Transcript {
        var out = t, last: Int?
        out.segments = t.segments.flatMap { s -> [TranscriptSegment] in
            guard let words = s.words, words.count > 1, Self.bare(words.map(\.text).joined()) == Self.bare(s.text) else {
                last = voice(from: s.start, to: s.end) ?? last
                var s = s
                s.speaker = last.map { names[$0] }
                return [s]
            }
            var runs: [(voice: Int?, words: [TranscriptWord])] = []
            for w in words {
                let v = voice(from: w.start, to: w.end) ?? runs.last?.voice ?? last
                if let r = runs.last, r.voice == v || r.voice == nil { runs[runs.count - 1].words.append(w); runs[runs.count - 1].voice = v } else { runs.append((v, [w])) }
            }
            // A single short word in the middle of someone's speech is more often a slip than an answer.
            var i = 0
            while runs.count > 1, i < runs.count {
                let r = runs[i]
                if r.words.last!.end - r.words[0].start < 0.6 {
                    if i > 0 { runs[i - 1].words += r.words } else { runs[1].words = r.words + runs[1].words }
                    runs.remove(at: i)
                    if i > 0, i < runs.count, runs[i].voice == runs[i - 1].voice { runs[i - 1].words += runs[i].words; runs.remove(at: i) }
                } else { i += 1 }
            }
            last = runs.last?.voice ?? last
            guard runs.count > 1 else { var s = s; s.speaker = runs[0].voice.map { names[$0] }; return [s] }
            var rest = s.text[...]
            return runs.map { r in
                TranscriptSegment(start: r.words[0].start, end: r.words.last!.end, text: Self.take(r.words, from: &rest),
                                  speaker: r.voice.map { names[$0] }, words: r.words)
            }
        }
        return out
    }

    /// The next piece of a line that these words make up, written as it was in the line: the words alone do not know
    /// whether "$2" and ",000" stood together.
    private static func take(_ words: [TranscriptWord], from text: inout Substring) -> String {
        var left = bare(words.map(\.text).joined()).count, end = text.startIndex
        while left > 0, end < text.endIndex { if !text[end].isWhitespace { left -= 1 }; end = text.index(after: end) }
        defer { text = text[end...] }
        return text[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func bare(_ s: String) -> String { s.filter { !$0.isWhitespace } }
}
