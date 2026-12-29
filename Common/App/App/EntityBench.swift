#if DEBUG
import Foundation

/// `Murmur -MurmurNamesBench Training/eval/entities.txt -MurmurBenchModel <gguf> -MurmurBenchWay all|ask -MurmurBenchOut out.json`
/// Runs the notes through the analysis (`all`) or only the question about names (`ask`) and quits.
enum EntityBench {
    private struct Row: Codable { struct Item: Codable { var kind, name, who: String }; var n: Int; var way: String; var seconds: Double; var items: [Item]; var raw: String }

    static func runIfAsked() async {
        let d = UserDefaults.standard
        guard let path = d.string(forKey: "MurmurNamesBench"), let model = d.string(forKey: "MurmurBenchModel"), let out = d.string(forKey: "MurmurBenchOut") else { return }
        #if canImport(llama)
        let notes = ((try? String(contentsOfFile: path, encoding: .utf8)) ?? "").split(separator: "\n").filter { !$0.hasPrefix("#") && !$0.hasPrefix("=") }.map(String.init)
        let engine = LlamaEngine(modelURL: URL(fileURLWithPath: model), displayName: "bench")
        let way = d.string(forKey: "MurmurBenchWay") ?? "ask"
        var rows: [Row] = []
        let shard = (d.string(forKey: "MurmurBenchPart") ?? "0/1").split(separator: "/").compactMap { Int($0) }
        for (i, text) in notes.enumerated() where i / 2 % shard[1] == shard[0] {
            let start = Date()
            var items: [Row.Item] = [], raw = ""
            if way == "ask" {
                let f = (try? await NameReader.read(text, engine: engine)) ?? []
                let kept = NameReader.settle(f, in: text, model: EntityModel.shared, head: nil)
                items = kept.map { .init(kind: $0.kind.rawValue, name: $0.name, who: $0.detail) }
                raw = f.map { "\($0.name)|\($0.kind.rawValue)|\($0.detail)" }.joined(separator: "; ")
            } else {
                let t = Transcript(engineName: "", modelID: "", language: "ru", segments: [.init(start: 0, end: Double(text.count) / 14, text: text)])
                let a = try? await AnalysisService.analyze(transcript: t, duration: Double(text.count) / 14, engine: engine, options: .init(perspectives: [], outputLanguage: "ru"), progress: { _, _, _ in })
                items = a?.entities.map { .init(kind: $0.kind.rawValue, name: $0.name, who: $0.detail) } ?? []
                raw = a?.tldr ?? "FAILED"
            }
            rows.append(Row(n: i + 1, way: way, seconds: Date().timeIntervalSince(start), items: items, raw: raw))
            try? JSONEncoder().encode(rows).write(to: URL(fileURLWithPath: out))
        }
        await engine.unload()
        #endif
        exit(0)
    }
}
#endif
