import Foundation
import NaturalLanguage

/// Names in a transcript as the small entity model sees them.
enum EntityFinder {
    struct Mention {
        var sentence: String
        var words: [String]
        var span: EntityModel.Span
        /// As it was said: "Анной".
        var heard: String
        /// As it is called: "Анна".
        var name: String
        var start: Double?
        var end: Double?
        /// Chances of the 13 classes for the first word.
        var chances: [Float]
    }

    /// Every sentence with the chances of each of its words.
    static func read(_ t: Transcript, model: EntityModel, head: EntityModel.Head) -> [(line: PromiseFinder.Sentence, words: [String], ranges: [Range<String.Index>], p: [Float])] {
        PromiseFinder.sentences(t).compactMap { line in
            // The model was taught Russian: about an English line it only guesses, and would learn from answers to those guesses.
            if English.reads(line.text) { return nil }
            let ranges = Array(EntityModel.words(line.text).prefix(200))
            guard !ranges.isEmpty else { return nil }
            let words = ranges.map { String(line.text[$0]) }
            return (line, words, ranges, EntityModel.chances(model.features(words), head))
        }
    }

    static func mentions(in t: Transcript, model: EntityModel, head: EntityModel.Head) -> [Mention] {
        read(t, model: model, head: head).flatMap { line, words, ranges, p in
            EntityModel.spans(p).map { s in
                let heard = String(line.text[ranges[s.words.lowerBound].lowerBound..<ranges[s.words.upperBound - 1].upperBound])
                let c = EntityModel.classes
                return Mention(sentence: line.text, words: words, span: s, heard: heard, name: base(heard, s.kind, in: line.text), start: line.start, end: line.end,
                               chances: Array(p[s.words.lowerBound * c..<(s.words.lowerBound + 1) * c]))
            }
        }
    }

    /// Names good enough to appear without asking. On misheard speech the model is just as sure of
    /// "Джатско" as of "Дима", so its word alone is not enough: the rest becomes questions.
    static func entities(in t: Transcript, model: EntityModel, head: EntityModel.Head, confirmed: [String: EntityModel.Kind] = [:]) -> [(entity: RecordingAnalysis.Entity, sure: Float)] {
        let all = mentions(in: t, model: model, head: head).filter { $0.name.count > 1 && !AnalysisService.isPlaceholder($0.name) }
        let count = Dictionary(grouping: all) { CorrectionBook.key($0.name) }.mapValues(\.count)
        var out: [(entity: RecordingAnalysis.Entity, sure: Float)] = []
        for m in all {
            let key = CorrectionBook.key(m.name)
            let kind = confirmed[key] ?? m.span.kind
            guard confirmed[key] != nil || trusted(m.name, m.heard, m.span.kind, m.span.sure, times: count[key] ?? 1) else { continue }
            if let i = out.firstIndex(where: { same($0.entity.name, m.name) }) {
                if m.span.sure > out[i].sure { out[i].entity.kind = kind; out[i].sure = m.span.sure }
            } else { out.append((.init(kind: kind, name: m.name, detail: ""), m.span.sure)) }
        }
        return out
    }

    static func trusted(_ name: String, _ heard: String, _ kind: EntityModel.Kind, _ sure: Float, times: Int) -> Bool {
        guard sure > 0.95 else { return false }
        switch kind {
        case .person:
            return name.split(separator: " ").first.map { PersonName.isKnown(String($0)) } == true || PersonName.isKin(name)
        case .organization, .place, .product:
            if KnownNames.kind(of: name) == kind { return true }
            // Written with a capital and said more than once, or in Latin letters: a brand the recogniser knows.
            guard heard.first?.isUppercase == true, !PersonName.isKin(name) else { return false }
            return times > 1 || heard.unicodeScalars.allSatisfy { $0.value < 0x250 }
        default: return false
        }
    }

    /// Adds what the big model missed.
    static func complete(_ a: inout RecordingAnalysis, with found: [(entity: RecordingAnalysis.Entity, sure: Float)]) {
        for (heard, _) in found {
            var e = heard
            // "Трелло" is Trello, which may be there already.
            let words = EntityModel.words(e.name).map { String(e.name[$0]) }
            if let k = KnownNames.find(words[...]), k.count == words.count, k.kind == e.kind { e.name = k.name }
            if let i = a.entities.firstIndex(where: { same($0.name, e.name) }) {
                // The 2B model takes a company for a person now and then.
                if a.entities[i].kind != e.kind, a.entities[i].kind != .event { a.entities[i].kind = e.kind }
            } else { a.entities.append(e) }
        }
    }

    /// "Яндекса" and "Яндекс", "Олег" and "Олег Северов".
    static func same(_ a: String, _ b: String) -> Bool {
        func stems(_ s: String) -> Set<String> {
            Set(CorrectionBook.key(s).split { !$0.isLetter && !$0.isNumber }.filter { $0.count > 2 || $0.contains(where: \.isNumber) }.map { w in w.count > 4 ? String(w.prefix(max(4, w.count - 2))) : String(w.prefix(3)) })
        }
        if CorrectionBook.key(a) == CorrectionBook.key(b) { return true }
        let x = stems(a), y = stems(b)
        return !x.isEmpty && !y.isEmpty && (x.isSubset(of: y) || y.isSubset(of: x))
    }

    /// How it is called when nobody is doing anything with it.
    static func base(_ heard: String, _ kind: EntityModel.Kind, in sentence: String) -> String {
        switch kind {
        case .person: return PersonName.base(heard).capitalizedName
        case .organization, .place:
            guard !heard.contains(" "), let r = sentence.range(of: heard) else { return heard.capitalizedName }
            let tagger = NLTagger(tagSchemes: [.lemma])
            tagger.string = sentence
            tagger.setLanguage(.russian, range: sentence.startIndex..<sentence.endIndex)
            let lemma = tagger.tag(at: r.lowerBound, unit: .word, scheme: .lemma).0?.rawValue
            // A lemma of another word is worse than a wrong case.
            return (lemma.flatMap { CorrectionBook.key($0).prefix(3) == CorrectionBook.key(heard).prefix(3) ? $0 : nil } ?? heard).capitalizedName
        default: return heard
        }
    }
}

private extension String {
    var capitalizedName: String { prefix(1).uppercased() + dropFirst() }
}
