import Foundation

/// The user's own words in place of what the model wrote. They outlive every new analysis, and the difference between
/// the two is what the model is taught by.
struct OwnSummary: Codable, Hashable {
    var tldr: String
    var summary: [String]
    /// What the model had written.
    var modelTldr: String
    var modelSummary: [String]
    var date = Date()
}

extension RecordingAnalysis {
    mutating func keep(_ o: OwnSummary?) {
        guard let o else { return }
        own = o
        tldr = o.tldr
        summary = o.summary
    }
}

/// What one correction of a summary says about the mistakes in it.
struct SummaryLesson: Equatable {
    struct Rename: Equatable { var from: String; var to: String }
    /// People the model made up.
    var gone: [String] = []
    var renamed: [Rename] = []
    /// Other words, not only another order: the rest of the analysis no longer fits.
    var isRewritten = false

    var isEmpty: Bool { gone.isEmpty && renamed.isEmpty && !isRewritten }

    init(was: [String], now: [String], heard: String) {
        let a = was.joined(separator: "\n"), b = now.joined(separator: "\n")
        let old = Self.capitals(a), new = Self.capitals(b)
        let left = old.filter { o in !new.contains { CorrectionBook.key($0) == CorrectionBook.key(o) } }
        let came = new.filter { n in !old.contains { CorrectionBook.key($0) == CorrectionBook.key(n) } }
        // One for one: another name for the same person. A name that only got shorter or longer says nothing.
        if left.count == 1, came.count == 1, CorrectionBook.looksMisheard(left[0], came[0]) || !Self.isHeard(left[0], heard) && PersonName.isKnown(left[0]) {
            renamed = [Rename(from: left[0], to: came[0])]
        } else {
            // Someone who is in the recording may just not be worth a line.
            gone = left.filter { PersonName.isKnown($0) && !Self.isHeard($0, heard) }
        }
        let x = Self.words(a), y = Self.words(b)
        isRewritten = !x.isEmpty && Double(x.symmetricDifference(y).count) > Double(x.count + y.count) * 0.25
    }

    private static func isHeard(_ name: String, _ heard: String) -> Bool { PersonName.isNamed(name, in: heard) }

    /// Names, as far as capitals tell: the first word of a sentence only when it is a known one.
    private static func capitals(_ text: String) -> [String] {
        var out: [String] = [], opens = true
        text.enumerateSubstrings(in: text.startIndex..., options: .byWords) { w, r, whole, _ in
            guard let w else { return }
            let base = PersonName.base(w)
            if w.first?.isUppercase == true, w.count > 2, !opens || PersonName.isKnown(base) && CorrectionBook.key(base) == CorrectionBook.key(w), !out.contains(base) { out.append(base) }
            opens = text[r.upperBound..<whole.upperBound].contains { ".!?…\n".contains($0) }
        }
        return out
    }

    private static func words(_ s: String) -> Set<String> { Set(CorrectionBook.key(s).split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 3 }.map { String($0.prefix(5)) }) }
}

/// How the user likes a summary, read off their corrections. Counted, not trained, like `Taste`. The corrections
/// themselves are never shown to the model: a small one would retell them in every new recording.
struct SummaryTaste: Equatable {
    /// At most so many words in the short version.
    private(set) var most: Int?
    private(set) var isLonger = false
    /// "Я", not "автор".
    private(set) var firstPerson = false

    var isEmpty: Bool { self == SummaryTaste() }

    /// Nothing before this counts: the user has taken the conclusions back.
    static var since: Date {
        get { Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: "summary.taste.since")) }
        set { UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: "summary.taste.since") }
    }

    init(_ all: [OwnSummary] = [], since: Date = .distantPast) {
        let last = all.filter { $0.date > since && !$0.tldr.isEmpty && !$0.modelTldr.isEmpty }.sorted { $0.date > $1.date }.prefix(6)
        guard !last.isEmpty else { return }
        func count(_ s: String) -> Int { s.split(whereSeparator: \.isWhitespace).count }
        // One short line may be about that one recording.
        if last.count >= 2 {
            let shorter = last.filter { Double(count($0.tldr)) <= Double(count($0.modelTldr)) * 0.7 }, longer = last.filter { Double(count($0.tldr)) >= Double(count($0.modelTldr)) * 1.5 }
            if shorter.count >= 2, shorter.count * 3 >= last.count * 2 { most = max(6, shorter.map { count($0.tldr) }.max()!) }
            if longer.count >= 2, longer.count * 3 >= last.count * 2 { isLonger = true }
        }
        let told = last.filter { Self.has($0.modelTldr, #"автор\p{L}*|the author|the speaker"#) }
        firstPerson = !told.isEmpty && told.filter { Self.has($0.tldr, #"я|мы|мне|меня|мной|мой|моя|мои|нас|нам|I|we|my"#) && !Self.has($0.tldr, #"автор\p{L}*|the author|the speaker"#) }.count * 2 > told.count
    }

    private static func has(_ s: String, _ words: String) -> Bool { s.range(of: "(?<!\\p{L})(\(words))(?!\\p{L})", options: [.regularExpression, .caseInsensitive]) != nil }

    var prompt: String {
        var out: [String] = []
        if let most { out.append("\"tldr\" is one sentence of at most \(most) words.") }
        if isLonger { out.append("\"tldr\" is 2-3 sentences with the details that matter.") }
        if firstPerson { out.append("Write \"tldr\" and \"summary\" in the first person, as the speaker would.") }
        return out.isEmpty ? "" : "\nThe user prefers: " + out.joined(separator: " ")
    }

    /// For the user to read.
    var lines: [String] {
        var out: [String] = []
        if let most { out.append(loc("Коротко — не длиннее \(most) слов")) }
        if isLonger { out.append(loc("Коротко — подробнее, в два-три предложения")) }
        if firstPerson { out.append(loc("Пишу от первого лица, а не «автор»")) }
        return out
    }
}
