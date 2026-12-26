import Foundation
import NaturalLanguage

/// Named-entity pass with Apple's NaturalLanguage framework (on device, no model download).
enum EntityTagger {
    static func entities(in text: String) -> [RecordingAnalysis.Entity] {
        guard !text.isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found: [String: RecordingAnalysis.Entity] = [:]
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType, options: options) { tag, range in
            let kind: RecordingAnalysis.EntityKind? = switch tag {
            case .personalName?: .person
            case .placeName?: .place
            case .organizationName?: .organization
            default: nil
            }
            let name = String(text[range]).trimmingCharacters(in: .punctuationCharacters)
            if let kind, name.count > 1, !AnalysisService.isPlaceholder(name) {
                found[name.lowercased()] = found[name.lowercased()] ?? .init(kind: kind, name: name, detail: "")
            }
            return true
        }
        return Array(found.values).sorted { $0.name < $1.name }
    }
}
