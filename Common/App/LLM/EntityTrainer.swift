import Accelerate
import Foundation

/// Trains the last layer of `EntityModel` on the user's answers, on the device, in a few seconds.
/// The examples that came with the model are rehearsed at the same time, so it does not forget
/// what it knew, and the new version is kept only if it is not worse.
enum EntityTrainer {
    /// One word the user has said something about.
    struct Example {
        var x: [Float]
        /// Classes it may be: one for "это организация", all but two for "это не организация".
        var allowed: Set<Int>
        /// Examples of the same name stay together when the result is checked.
        var name: String
    }

    struct Report: Codable, Equatable {
        var date = Date()
        var answers: Int
        /// Share of the words in the answers understood right by the model as it came, and after training.
        var before: Double
        var taught: Double
        /// The same words, each judged by a version that was not shown that name.
        var after: Double
        /// The same on the examples that came with the model.
        var baseBefore: Double
        var baseAfter: Double
        var kept: Bool
    }

    static func allowed(_ kind: EntityModel.Kind?, first: Bool) -> Set<Int> {
        guard let kind, let i = EntityModel.kinds.firstIndex(of: kind) else { return [0] }
        return [i * 2 + (first ? 1 : 2)]
    }

    static func not(_ kind: EntityModel.Kind) -> Set<Int> {
        guard let i = EntityModel.kinds.firstIndex(of: kind) else { return Set(0..<EntityModel.classes) }
        return Set(0..<EntityModel.classes).subtracting([i * 2 + 1, i * 2 + 2])
    }

    static func right(_ examples: [Example], _ head: EntityModel.Head) -> Double {
        guard !examples.isEmpty else { return 0 }
        return Double(correct(examples, head)) / Double(examples.count)
    }

    private static func correct(_ examples: [Example], _ head: EntityModel.Head) -> Int {
        let p = EntityModel.chances(examples.flatMap(\.x), head), c = EntityModel.classes
        return examples.indices.filter { i in
            let row = p[i * c..<(i + 1) * c]
            return examples[i].allowed.contains(row.indices.max { row[$0] < row[$1] }! - row.startIndex)
        }.count
    }

    static func train(_ model: EntityModel, _ examples: [Example]) -> (head: EntityModel.Head, report: Report) {
        let old = model.examples("train"), check = model.examples("check")
        let checks = check.y.indices.map { i in
            Example(x: Array(check.x[i * EntityModel.width..<(i + 1) * EntityModel.width]), allowed: [check.y[i]], name: "")
        }
        // Names are dealt into five groups; each is judged by a version that never saw it.
        let names = Array(Set(examples.map(\.name))).sorted()
        let groups = min(5, names.count)
        let group = Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0 % max(1, groups)) })
        func judged(_ strength: Float) -> Double {
            guard groups > 1 else { return 0 }
            var good = 0
            for g in 0..<groups {
                let test = examples.filter { group[$0.name] == g }
                good += correct(test, fit(model.base, old, examples.filter { group[$0.name] != g }, strength: strength))
            }
            return Double(good) / Double(examples.count)
        }
        let before = right(examples, model.base), baseBefore = right(checks, model.base)
        // How much to trust the answers is itself chosen by that check; on a tie, the gentler one.
        var best: (strength: Float, score: Double) = (0.4, judged(0.4))
        for s in [Float(1)] {
            let r = judged(s)
            if r > best.score + 0.001 { best = (s, r) }
        }
        let head = fit(model.base, old, examples, strength: best.strength)
        let baseAfter = right(checks, head)
        // With ten answers one word is ten percent, so a single miss proves nothing.
        let slack = max(1.01 / Double(examples.count), 0.1)
        let kept = groups > 1 && best.score >= before - slack && baseAfter >= baseBefore - 0.01
        return (kept ? head : model.base,
                Report(answers: examples.count, before: before, taught: right(examples, head), after: groups > 1 ? best.score : before, baseBefore: baseBefore, baseAfter: baseAfter, kept: kept))
    }

    /// The same words in the places of other words. Without this the layer learns the sentence
    /// by heart and does not know the name in the next one.
    private static func elsewhere(_ new: [Example], _ old: (x: [Float], y: [Int])) -> [Example] {
        let d = EntityModel.width, h = EntityModel.size, n = old.y.count
        guard n > 0 else { return [] }
        let byName = Dictionary(grouping: new, by: \.name)
        var out: [Example] = [], k = 0
        for e in new {
            // "Вера" that is a name here and a word there depends on the sentence.
            guard let all = byName[e.name], e.allowed.count == 1, !(all.contains { $0.allowed == [0] } && all.contains { $0.allowed != [0] }) else { continue }
            for _ in 0..<copies {
                k = (k + 1031) % n
                out.append(Example(x: Array(old.x[k * d..<k * d + h]) + e.x[h...], allowed: e.allowed, name: e.name))
            }
        }
        return out
    }

    private static let copies = 3

    /// Adam over everything at once: rehearsed examples weigh 1 together, the user's `strength`.
    static func fit(_ base: EntityModel.Head, _ old: (x: [Float], y: [Int]), _ new: [Example], strength: Float, steps: Int = 120) -> EntityModel.Head {
        guard !new.isEmpty else { return base }
        let new = new + elsewhere(new, old)
        let d = EntityModel.width, c = EntityModel.classes, n = old.y.count + new.count
        var x = old.x
        x.reserveCapacity(n * d)
        for e in new { x += e.x }
        // 1 where the class is allowed.
        var mask = [Float](repeating: 0, count: n * c), weight = [Float](repeating: 1 / Float(max(1, old.y.count)), count: n)
        for (i, y) in old.y.enumerated() { mask[i * c + y] = 1 }
        for (i, e) in new.enumerated() {
            for y in e.allowed { mask[(old.y.count + i) * c + y] = 1 }
            weight[old.y.count + i] = strength / Float(new.count)
        }
        var head = base
        var mw = [Float](repeating: 0, count: c * d), vw = mw, away = mw, mb = [Float](repeating: 0, count: c), vb = mb, part = mb
        let hold = (0..<c * d).map { Float($0 % d < EntityModel.size ? 0.002 : 0.0001) }
        for step in 1...steps {
            // Slope of -log(chance of the allowed classes).
            var g = EntityModel.chances(x, head)
            g.withUnsafeMutableBufferPointer { g in
                mask.withUnsafeBufferPointer { mask in
                    for i in 0..<n {
                        let row = g.baseAddress! + i * c, may = mask.baseAddress! + i * c
                        var s: Float = 0
                        vDSP_dotpr(row, 1, may, 1, &s, vDSP_Length(c))
                        // row * (1 - may / s) * weight
                        var k = -1 / max(s, 1e-6), one: Float = 1, w = weight[i]
                        vDSP_vsmsa(may, 1, &k, &one, &part, 1, vDSP_Length(c))
                        vDSP_vmul(row, 1, part, 1, row, 1, vDSP_Length(c))
                        vDSP_vsmul(row, 1, &w, row, 1, vDSP_Length(c))
                    }
                }
            }
            var gt = [Float](repeating: 0, count: c * n), gw = [Float](repeating: 0, count: c * d), gb = [Float](repeating: 0, count: c)
            vDSP_mtrans(g, 1, &gt, 1, vDSP_Length(c), vDSP_Length(n))
            vDSP_mmul(gt, 1, x, 1, &gw, 1, vDSP_Length(c), vDSP_Length(d), vDSP_Length(n))
            for k in 0..<c { gt.withUnsafeBufferPointer { p in vDSP_sve(p.baseAddress! + k * n, 1, &gb[k], vDSP_Length(n)) } }
            // The shipped weights pull back, so that ten answers cannot turn everything over.
            // The half about sentences is held tighter than the half about the words themselves.
            vDSP_vsub(base.w, 1, head.w, 1, &away, 1, vDSP_Length(c * d))
            vDSP_vma(away, 1, hold, 1, gw, 1, &gw, 1, vDSP_Length(c * d))
            adam(&head.w, gw, &mw, &vw, step)
            adam(&head.b, gb, &mb, &vb, step)
        }
        return head
    }

    private static func adam(_ x: inout [Float], _ g: [Float], _ m: inout [Float], _ v: inout [Float], _ step: Int) {
        let n = vDSP_Length(x.count)
        var keepM: Float = 0.9, addM: Float = 0.1, keepV: Float = 0.999, addV: Float = 0.001, tiny: Float = 1e-7, count = Int32(x.count)
        vDSP_vsmsma(m, 1, &keepM, g, 1, &addM, &m, 1, n)
        var t = [Float](repeating: 0, count: x.count), root = t
        vDSP_vsq(g, 1, &t, 1, n)
        vDSP_vsmsma(v, 1, &keepV, t, 1, &addV, &v, 1, n)
        vvsqrtf(&root, v, &count)
        // move = rate * (m / a) / (sqrt(v / b) + tiny)
        var b = 1 / (1 - pow(0.999, Float(step))).squareRoot(), rate = -0.004 / (1 - pow(0.9, Float(step)))
        vDSP_vsmsa(root, 1, &b, &tiny, &root, 1, n)
        vDSP_vdiv(root, 1, m, 1, &t, 1, n)
        vDSP_vsma(t, 1, &rate, x, 1, &x, 1, n)
    }
}
