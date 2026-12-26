import Foundation

/// Byte-pair tokenizer of CLIP, which reads the prompt for Stable Diffusion models.
struct ClipTokenizer {
    static let length = 77
    private static let start = 49406, end = 49407

    private let vocab: [String: Int]
    private let ranks: [String: Int]

    init(folder: URL) throws {
        vocab = try JSONDecoder().decode([String: Int].self, from: Data(contentsOf: folder.appending(path: "vocab.json")))
        let lines = try String(contentsOf: folder.appending(path: "merges.txt"), encoding: .utf8).split(separator: "\n").filter { !$0.hasPrefix("#version") }
        ranks = Dictionary(zip(lines.map(String.init), 0...), uniquingKeysWith: { a, _ in a })
    }

    /// Always `length` numbers. SD 1.x fills the rest with the end mark, SD 2.x with zeros.
    func encode(_ text: String, padding: Int = end) -> [Int] {
        var ids = [Self.start]
        // Prompts are plain English: anything outside ASCII has no use here.
        let plain = text.folding(options: .diacriticInsensitive, locale: nil).lowercased().filter(\.isASCII)
        for m in plain.matches(of: #/'s|'t|'re|'ve|'m|'ll|'d|[a-z]+|[0-9]|[^\sa-z0-9]+/#) { ids += pieces(String(m.output)) }
        ids = Array(ids.prefix(Self.length - 1)) + [Self.end]
        return ids + [Int](repeating: padding, count: Self.length - ids.count)
    }

    private func pieces(_ word: String) -> [Int] {
        var parts = word.map(String.init)
        parts[parts.count - 1] += "</w>"
        while parts.count > 1 {
            let best = parts.indices.dropLast().min { rank(parts, $0) < rank(parts, $1) }!
            guard rank(parts, best) < Int.max else { break }
            parts.replaceSubrange(best...best + 1, with: [parts[best] + parts[best + 1]])
        }
        return parts.compactMap { vocab[$0] }
    }

    private func rank(_ parts: [String], _ i: Int) -> Int { ranks[parts[i] + " " + parts[i + 1]] ?? .max }
}
