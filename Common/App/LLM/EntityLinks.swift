import Foundation

/// Where names, places, brands and dates stand in a piece of text, so they can be tapped.
enum EntityLinks {
    typealias Kind = RecordingAnalysis.EntityKind

    struct Link: Hashable, Sendable {
        /// In characters: the same text may be held by another string.
        var range: Range<Int>
        var kind: Kind
        /// As it is called: "Катя" for "Катей". For dates, as it was said.
        var name: String
    }

    /// What the user and the analysis have already settled about names.
    struct Settled: Hashable, Sendable {
        /// Found by the analysis and corrected by the user: they win over the model.
        var known: [RecordingAnalysis.Entity] = []
        var corrections: [Correction] = []
        /// Words the user said are no names at all.
        var words: Set<String> = []
        var recording: UUID?
    }

    static func find(in text: String, _ settled: Settled = .init(), model: EntityModel?, head: EntityModel.Head?) -> [Link] {
        let known = settled.known, book = CorrectionBook(settled.corrections)
        let words = EntityModel.words(text)
        guard !words.isEmpty else { return [] }
        var taken = [Link?](repeating: nil, count: words.count)
        func put(_ w: Range<Int>, _ kind: Kind, _ name: String) {
            guard w.allSatisfy({ taken[$0] == nil }) else { return }
            let from = text.distance(from: text.startIndex, to: words[w.lowerBound].lowerBound)
            let to = text.distance(from: text.startIndex, to: words[w.upperBound - 1].upperBound)
            for i in w { taken[i] = Link(range: from..<to, kind: kind, name: name) }
        }

        // Longer names first: "Олег Северов" before "Олег".
        let names = known.filter { e in
            // "Сайт" or "отчёт" found by the analysis are words, not names.
            e.kind != .date && (e.name.contains { $0.isUppercase } || PersonName.isKin(e.name))
        }.map { e in (e, EntityModel.words(e.name).map { String(e.name[$0]) }) }.sorted { $0.1.count > $1.1.count }
        for (e, parts) in names where !parts.isEmpty && parts.count <= words.count {
            for i in 0...(words.count - parts.count) where (0..<parts.count).allSatisfy({ same(String(text[words[i + $0]]), parts[$0], e.kind) }) {
                put(i..<(i + parts.count), e.kind, e.name)
            }
        }

        let all = words.map { String(text[$0]) }, english = English.reads(text)
        for i in words.indices where taken[i] == nil {
            // "Apple" at the start of an English sentence may be for lunch.
            if english, English.Names.opens(all, i), English.Names.ordinary.contains(all[i].lowercased()) { continue }
            guard let k = KnownNames.find(all[i...], opens: i == 0 || [".", "!", "?", "…"].contains(all[i - 1])), let r = book.resolve(.entity, k.name, in: settled.recording), !settled.words.contains(CorrectionBook.key(k.name)) else { continue }
            put(i..<(i + k.count), r.kind ?? k.kind, r.name)
        }

        // Dates that can be read by rule: "завтра", "в пятницу", "15 марта", "двадцать восьмого января".
        for i in words.indices where taken[i] == nil {
            if let n = DueDate.count(all[i...]) { put(i..<(i + n), .date, all[i..<(i + n)].joined(separator: " ")) }
        }

        if model != nil, english {
            // The small model reads only Russian.
            for s in English.Names.spans(text, words) {
                guard !settled.words.contains(CorrectionBook.key(s.name)), let r = book.resolve(.entity, s.name, in: settled.recording) else { continue }
                let full = known.filter { $0.kind != .date && EntityFinder.same($0.name, r.name) }
                if full.count == 1 { put(s.words, full[0].kind, full[0].name) } else if !settled.words.contains(CorrectionBook.key(r.name)) { put(s.words, r.kind ?? s.kind, r.name) }
            }
        } else if let model {
            for s in sentences(text, words) {
                let part = s.map { String(text[words[$0]]) }
                for span in EntityModel.spans(EntityModel.chances(model.features(part), head ?? model.base)) where span.sure > 0.9 {
                    let w = (s.lowerBound + span.words.lowerBound)..<(s.lowerBound + span.words.upperBound)
                    let heard = String(text[words[w.lowerBound].lowerBound..<words[w.upperBound - 1].upperBound])
                    guard heard.count > 1, heard.contains(where: { $0.isLetter || $0.isNumber }) else { continue }
                    if span.kind == .date { if DueDate.isTime(heard) { put(w, .date, heard) }; continue }
                    // Names are written with a capital; "контора" and "врач" are only words.
                    guard heard.contains(where: \.isUppercase) || PersonName.isKin(heard), !AnalysisService.isPlaceholder(heard) else { continue }
                    // "Мариной Антоном": two people, the recogniser lost the "и".
                    if span.kind == .person, w.count > 1, w.allSatisfy({ PersonName.isKnown(PersonName.base(all[$0])) }) {
                        for i in w { if let r = book.resolve(.entity, PersonName.base(all[i]), in: settled.recording) { put(i..<(i + 1), r.kind ?? .person, r.name) } }
                        continue
                    }
                    guard !settled.words.contains(CorrectionBook.key(heard)), let r = book.resolve(.entity, EntityFinder.base(heard, span.kind, in: text), in: settled.recording) else { continue }
                    // "Олег" of the text is "Олег Северов" of the analysis when there is only one.
                    let full = known.filter { $0.kind != .date && EntityFinder.same($0.name, r.name) }
                    if full.count == 1 { put(w, full[0].kind, full[0].name) } else if !settled.words.contains(CorrectionBook.key(r.name)) { put(w, r.kind ?? span.kind, r.name) }
                }
            }
        }

        var out: [Link] = []
        for case let l? in taken where out.last != l { out.append(l) }
        return out
    }

    /// "Катей" is "Катя", "Казани" is "Казань"; "Катер" is neither.
    static func same(_ word: String, _ name: String, _ kind: Kind) -> Bool {
        let a = CorrectionBook.key(word), b = CorrectionBook.key(name)
        // Capital against capital: "Вера" the woman, not "вера" the feeling. "Мама" is "мама" all the same.
        // A company or a city the recogniser wrote small ("с мегафоном") is still the one the recording is about.
        guard word.first?.isUppercase == true || name.first?.isUppercase != true || PersonName.isKin(name) || (kind != .person && b.count > 4) else { return false }
        if a == b { return true }
        guard a.count > 2, b.count > 2 else { return false }
        if kind == .person, CorrectionBook.key(PersonName.base(word)) == CorrectionBook.key(PersonName.base(name)) { return true }
        guard a.unicodeScalars.contains(where: { $0.value > 0x400 }) else { return false }
        let common = zip(a, b).prefix { $0 == $1 }.count
        return common >= 3 && common >= b.count - 2 && a.count - common <= 3
            && endings.contains(String(a.dropFirst(common))) && endings.contains(String(b.dropFirst(common)))
    }

    static func isRussian(_ w: String) -> Bool { w.unicodeScalars.contains { $0.value > 0x400 } }

    private static let endings: Set<String> = Set("""
    а я о е ё у ю ы и й ь ой ей ою ею ом ем ём ам ям ах ях ами ями ов ев ого его ому ему ым им ых их ый ий ая яя ое ее ую юю ые ие ии ию ия ией
    """.split(whereSeparator: \.isWhitespace).map(String.init)).union([""])

    /// Word numbers of every sentence: the model was taught on single ones.
    private static func sentences(_ text: String, _ words: [Range<String.Index>]) -> [Range<Int>] {
        var out: [Range<Int>] = [], from = 0
        for i in words.indices {
            if [".", "!", "?", "…"].contains(text[words[i]]) || i - from >= 150 { out.append(from..<(i + 1)); from = i + 1 }
        }
        if from < words.count { out.append(from..<words.count) }
        return out
    }
}
