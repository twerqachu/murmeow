import Accelerate
import Foundation

/// The small open model that finds names: rubert-tiny2 (MIT) fine-tuned for voice notes
/// (see /Training). Three transformer layers run on the CPU in milliseconds; on the device only
/// the last layer is trained further, see `EntityTrainer`.
final class EntityModel: @unchecked Sendable {
    typealias Kind = RecordingAnalysis.EntityKind
    static let kinds: [Kind] = [.person, .organization, .place, .product, .event, .date]
    static let classes = 13
    static let size = 312
    /// What the last layer sees: the word in its sentence, then the word by itself. The second half
    /// is unused as the model comes; it is where names particular to the user are learnt.
    static let width = 624

    /// One row per class: `width` weights and the bias.
    struct Head: Codable, Equatable {
        var w: [Float]
        var b: [Float]
    }

    /// nil when the file is missing: then the app works as it did without the model.
    static let shared = Bundle.main.url(forResource: "entities", withExtension: "bin").flatMap(EntityModel.init)

    private struct Tensor: Decodable { var at: Int; var shape: [Int]; var kind: String }
    private struct Header: Decodable { var labels: [String]; var tensors: [String: Tensor] }

    private struct Dense {
        /// Transposed for row vectors.
        var w: [Float], b: [Float], from: Int, to: Int
        func callAsFunction(_ x: [Float], _ n: Int) -> [Float] {
            var out = [Float](repeating: 0, count: n * to)
            vDSP_mmul(x, 1, w, 1, &out, 1, vDSP_Length(n), vDSP_Length(to), vDSP_Length(from))
            out.withUnsafeMutableBufferPointer { o in
                for i in 0..<n { vDSP_vadd(o.baseAddress! + i * to, 1, b, 1, o.baseAddress! + i * to, 1, vDSP_Length(to)) }
            }
            return out
        }
    }

    private struct Layer { var q: Dense, k: Dense, v: Dense, o: Dense, up: Dense, down: Dense; var n1: ([Float], [Float]), n2: ([Float], [Float]) }

    private let data: Data
    private let start: Int
    private let tensors: [String: Tensor]
    private let vocab: [String: Int32]
    private let layers: [Layer]
    private let positions: [Float]
    private let norm: ([Float], [Float])
    let base: Head

    init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), data.count > 4 else { return nil }
        let n = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard data.count > n + 4, let header = try? JSONDecoder().decode(Header.self, from: data[4..<(4 + n)]), header.labels.count == Self.classes else { return nil }
        self.data = data
        start = 4 + n
        tensors = header.tensors
        let origin = 4 + n, all = header.tensors
        func floats(_ name: String) -> [Float] {
            guard let t = all[name] else { return [] }
            let count = t.shape.reduce(1, *), at = origin + t.at
            return data.withUnsafeBytes { raw in
                let p = raw.baseAddress! + at
                if t.kind == "f32" { return Array(UnsafeBufferPointer(start: p.assumingMemoryBound(to: Float.self), count: count)) }
                var out = [Float](repeating: 0, count: count)
                out.withUnsafeMutableBytes { o in
                    var src = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: p), height: 1, width: vImagePixelCount(count), rowBytes: count * 2)
                    var dst = vImage_Buffer(data: o.baseAddress!, height: 1, width: vImagePixelCount(count), rowBytes: count * 4)
                    vImageConvert_Planar16FtoPlanarF(&src, &dst, 0)
                }
                return out
            }
        }
        func dense(_ name: String) -> Dense {
            let w = floats(name + ".weight"), s = all[name + ".weight"]?.shape ?? [0, 0]
            var t = [Float](repeating: 0, count: w.count)
            vDSP_mtrans(w, 1, &t, 1, vDSP_Length(s[1]), vDSP_Length(s[0]))
            return Dense(w: t, b: floats(name + ".bias"), from: s[1], to: s[0])
        }
        func pair(_ name: String) -> ([Float], [Float]) { (floats(name + ".weight"), floats(name + ".bias")) }
        layers = (0..<3).map { i in
            Layer(q: dense("\(i).q"), k: dense("\(i).k"), v: dense("\(i).v"), o: dense("\(i).o"), up: dense("\(i).up"), down: dense("\(i).down"), n1: pair("\(i).n1"), n2: pair("\(i).n2"))
        }
        positions = floats("pos")
        norm = pair("norm")
        let w = floats("head.weight")
        base = Head(w: (0..<Self.classes).flatMap { w[$0 * Self.size..<($0 + 1) * Self.size] + [Float](repeating: 0, count: Self.size) }, b: floats("head.bias"))
        guard let v = all["vocab"] else { return nil }
        var vocab: [String: Int32] = [:]
        vocab.reserveCapacity(90_000)
        for (i, line) in data[(origin + v.at)..<(origin + v.at + v.shape[0])].split(separator: 10, omittingEmptySubsequences: false).enumerated() {
            vocab[String(decoding: line, as: UTF8.self)] = Int32(i)
        }
        self.vocab = vocab
    }

    // MARK: Words

    /// Letters and digits together, every other sign on its own: the way the model was trained.
    static func words(_ text: String) -> [Range<String.Index>] {
        var out: [Range<String.Index>] = [], from: String.Index?
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i], next = text.index(after: i)
            if c.isLetter || c.isNumber { from = from ?? i } else {
                if let f = from { out.append(f..<i); from = nil }
                if !c.isWhitespace { out.append(i..<next) }
            }
            i = next
        }
        if let f = from { out.append(f..<text.endIndex) }
        return out
    }

    func pieces(_ word: String) -> [Int32] {
        // Letter by letter as the vocabulary has them: "й" is one sign, not "и" with a mark.
        let u = Array(word.precomposedStringWithCanonicalMapping.unicodeScalars)
        var out: [Int32] = [], at = 0
        while at < u.count {
            var end = u.count, id: Int32?
            while end > at {
                var s = String.UnicodeScalarView()
                s.append(contentsOf: u[at..<end])
                id = vocab[(at > 0 ? "##" : "") + String(s)]
                if id != nil { break }
                end -= 1
            }
            guard let id else { return [1] }
            out.append(id)
            at = end
        }
        return Array(out.prefix(12))
    }

    // MARK: Network

    /// What the model makes of every word: `width` numbers each.
    func features(_ words: [String]) -> [Float] {
        var ids: [Int32] = [2], first: [Int] = []
        for w in words { first.append(ids.count); ids += pieces(w) }
        ids.append(3)
        ids = Array(ids.prefix(512))
        let n = ids.count, d = Self.size
        var x = embed(ids)
        vDSP_vadd(x, 1, positions, 1, &x, 1, vDSP_Length(n * d))
        Self.normalize(&x, norm, n, d)
        for l in layers {
            var y = l.o(attention(l.q(x, n), l.k(x, n), l.v(x, n), n), n)
            vDSP_vadd(x, 1, y, 1, &y, 1, vDSP_Length(n * d))
            Self.normalize(&y, l.n1, n, d)
            var up = l.up(y, n)
            Self.gelu(&up)
            x = l.down(up, n)
            vDSP_vadd(x, 1, y, 1, &x, 1, vDSP_Length(n * d))
            Self.normalize(&x, l.n2, n, d)
        }
        var out: [Float] = []
        out.reserveCapacity(words.count * Self.width)
        for (i, f) in first.enumerated() {
            guard f < n else { out += [Float](repeating: 0, count: Self.width); continue }
            out += x[f * d..<(f + 1) * d]
            out += alone(Array(ids[f..<min(i + 1 < first.count ? first[i + 1] : n - 1, n)]))
        }
        return out
    }

    /// The word itself, whatever is around it; its beginning counts most, endings change.
    private func alone(_ pieces: [Int32]) -> [Float] {
        let e = embed(pieces), d = Self.size
        var out = [Float](repeating: 0, count: d)
        for i in pieces.indices {
            var k = 1 / Float(i + 1)
            e.withUnsafeBufferPointer { p in vDSP_vsma(p.baseAddress! + i * d, 1, &k, out, 1, &out, 1, vDSP_Length(d)) }
        }
        var square: Float = 0
        vDSP_svesq(out, 1, &square, vDSP_Length(d))
        var k = 10 / max(1e-6, square.squareRoot())
        vDSP_vsmul(out, 1, &k, &out, 1, vDSP_Length(d))
        return out
    }

    private func embed(_ ids: [Int32]) -> [Float] { rows("emb", ids.map(Int.init)) }

    /// Rows of a table packed into bytes with one scale per row.
    private func rows(_ name: String, _ index: [Int]) -> [Float] {
        guard let t = tensors[name] else { return [] }
        let d = t.shape[1]
        var out = [Float](repeating: 0, count: index.count * d)
        data.withUnsafeBytes { raw in
            let scales = (raw.baseAddress! + start + t.at).assumingMemoryBound(to: Float.self)
            let bytes = (raw.baseAddress! + start + t.at + t.shape[0] * 4).assumingMemoryBound(to: Int8.self)
            out.withUnsafeMutableBufferPointer { o in
                for (i, r) in index.enumerated() {
                    let to = o.baseAddress! + i * d
                    var s = scales[r]
                    vDSP_vflt8(bytes + r * d, 1, to, 1, vDSP_Length(d))
                    vDSP_vsmul(to, 1, &s, to, 1, vDSP_Length(d))
                }
            }
        }
        return out
    }

    /// Examples that come with the model: what it must not forget, and what it is checked on.
    func examples(_ name: String) -> (x: [Float], y: [Int]) {
        guard let x = tensors[name + ".x"], let y = tensors[name + ".y"] else { return ([], []) }
        let at = start + y.at
        return (rows(name + ".x", Array(0..<x.shape[0])), data[at..<(at + y.shape[0])].map(Int.init))
    }

    private func attention(_ q: [Float], _ k: [Float], _ v: [Float], _ n: Int) -> [Float] {
        let h = 12, d = Self.size, s = d / h
        var out = [Float](repeating: 0, count: n * d)
        var a = [Float](repeating: 0, count: n * s), bt = a, c = a, y = a
        var w = [Float](repeating: 0, count: n * n)
        func cut(_ from: [Float], _ head: Int, _ to: inout [Float]) {
            from.withUnsafeBufferPointer { f in vDSP_mmov(f.baseAddress! + head * s, &to, vDSP_Length(s), vDSP_Length(n), vDSP_Length(d), vDSP_Length(s)) }
        }
        var scale = 1 / Float(s).squareRoot()
        for i in 0..<h {
            cut(q, i, &a)
            cut(k, i, &c)
            vDSP_mtrans(c, 1, &bt, 1, vDSP_Length(s), vDSP_Length(n))
            vDSP_mmul(a, 1, bt, 1, &w, 1, vDSP_Length(n), vDSP_Length(n), vDSP_Length(s))
            vDSP_vsmul(w, 1, &scale, &w, 1, vDSP_Length(n * n))
            Self.softmax(&w, n, n)
            cut(v, i, &c)
            vDSP_mmul(w, 1, c, 1, &y, 1, vDSP_Length(n), vDSP_Length(s), vDSP_Length(n))
            out.withUnsafeMutableBufferPointer { o in vDSP_mmov(y, o.baseAddress! + i * s, vDSP_Length(s), vDSP_Length(n), vDSP_Length(s), vDSP_Length(d)) }
        }
        return out
    }

    static func softmax(_ x: inout [Float], _ rows: Int, _ cols: Int) {
        x.withUnsafeMutableBufferPointer { p in
            for r in 0..<rows {
                let row = p.baseAddress! + r * cols
                var top: Float = 0, sum: Float = 0, count = Int32(cols)
                vDSP_maxv(row, 1, &top, vDSP_Length(cols))
                top = -top
                vDSP_vsadd(row, 1, &top, row, 1, vDSP_Length(cols))
                vvexpf(row, row, &count)
                vDSP_sve(row, 1, &sum, vDSP_Length(cols))
                vDSP_vsdiv(row, 1, &sum, row, 1, vDSP_Length(cols))
            }
        }
    }

    private static func normalize(_ x: inout [Float], _ n: ([Float], [Float]), _ rows: Int, _ d: Int) {
        x.withUnsafeMutableBufferPointer { p in
            for r in 0..<rows {
                let row = p.baseAddress! + r * d
                var mean: Float = 0, square: Float = 0
                vDSP_meanv(row, 1, &mean, vDSP_Length(d))
                mean = -mean
                vDSP_vsadd(row, 1, &mean, row, 1, vDSP_Length(d))
                vDSP_measqv(row, 1, &square, vDSP_Length(d))
                var k = 1 / (square + 1e-12).squareRoot()
                vDSP_vsmul(row, 1, &k, row, 1, vDSP_Length(d))
                vDSP_vma(row, 1, n.0, 1, n.1, 1, row, 1, vDSP_Length(d))
            }
        }
    }

    private static func gelu(_ x: inout [Float]) {
        x.withUnsafeMutableBufferPointer { p in for i in 0..<p.count { p[i] *= 0.5 * (1 + erff(p[i] * 0.70710678)) } }
    }

    /// Chances of the 13 classes for every row of features.
    static func chances(_ x: [Float], _ head: Head) -> [Float] {
        let n = x.count / width
        guard n > 0 else { return [] }
        var t = [Float](repeating: 0, count: head.w.count), out = [Float](repeating: 0, count: n * classes)
        vDSP_mtrans(head.w, 1, &t, 1, vDSP_Length(width), vDSP_Length(classes))
        vDSP_mmul(x, 1, t, 1, &out, 1, vDSP_Length(n), vDSP_Length(classes), vDSP_Length(width))
        out.withUnsafeMutableBufferPointer { o in
            for i in 0..<n { vDSP_vadd(o.baseAddress! + i * classes, 1, head.b, 1, o.baseAddress! + i * classes, 1, vDSP_Length(classes)) }
        }
        softmax(&out, n, classes)
        return out
    }

    // MARK: Names

    struct Span: Hashable {
        /// Numbers of the words.
        var words: Range<Int>
        var kind: Kind
        /// How sure the model is, 0…1.
        var sure: Float
    }

    static func spans(_ p: [Float]) -> [Span] {
        var out: [Span] = [], n = p.count / classes
        n = max(0, n)
        for i in 0..<n {
            let row = p[i * classes..<(i + 1) * classes]
            let c = row.indices.max { row[$0] < row[$1] }! - row.startIndex
            guard c > 0 else { continue }
            let kind = kinds[(c - 1) / 2]
            // Beginning and middle together: the question is what it is, not where it starts.
            let sure = row[row.startIndex + (c - 1) / 2 * 2 + 1] + row[row.startIndex + (c - 1) / 2 * 2 + 2]
            if c % 2 == 0, let last = out.last, last.words.upperBound == i, last.kind == kind {
                out[out.count - 1] = Span(words: last.words.lowerBound..<(i + 1), kind: kind, sure: min(last.sure, sure))
            } else {
                out.append(Span(words: i..<(i + 1), kind: kind, sure: sure))
            }
        }
        return out
    }
}
